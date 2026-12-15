// VISTA raster ray generator (Step 3c) - bit-exact with model/vista.py::ray_dirs.
//
// Emits rays in raster order, pixel index packed {y[6:0], x[7:0]}.  The camera basis
// multiplies and the l2=a^2+b^2+c^2 squares for normalization use shared multiplier
// client slot 0 (two DSP nodes), and normalization uses tag 0.  The d14 vector is held
// stable on hold_x/y/z until the norm response arrives.
module vista_raygen (
    input  wire               clk,
    input  wire               rst,
    input  wire               start,
    output reg                done = 0,
    input  wire signed [15:0] f_x, f_y, f_z,
    input  wire signed [15:0] r_x, r_y, r_z,
    input  wire signed [15:0] u_x, u_y, u_z,
    // shared multiplier client 0
    output wire               m_req_valid,
    input  wire               m_req_ready,
    output reg  signed [17:0] m_req_a = 0,
    output reg  signed [17:0] m_req_b = 0,
    input  wire               m_resp_valid,
    input  wire signed [35:0] m_resp_p,
    // shared normalization unit (tag 0)
    output wire               n_req_valid,
    input  wire               n_req_ready,
    output wire [1:0]         n_req_tag,
    output wire [35:0]        n_req_l2,
    output wire signed [17:0] hold_x, hold_y, hold_z,
    input  wire               n_resp_valid,
    input  wire [1:0]         n_resp_tag,
    input  wire signed [15:0] n_resp_qa,
    input  wire signed [15:0] n_resp_qb,
    input  wire signed [15:0] n_resp_qc,
    // ray output
    output reg                ray_valid = 0,
    input  wire               ray_ready,
    output reg  signed [15:0] ray_dx = 0,
    output reg  signed [15:0] ray_dy = 0,
    output reg  signed [15:0] ray_dz = 0,
    output reg  [14:0]        ray_pix = 0
);
    localparam [5:0]
        ST_IDLE=6'd0, ST_ROW_REQ=6'd1, ST_ROW_WAIT=6'd2,
        ST_RP0_REQ=6'd3, ST_RP0_WAIT=6'd4, ST_RP1_REQ=6'd5, ST_RP1_WAIT=6'd6,
        ST_RP2_REQ=6'd7, ST_RP2_WAIT=6'd8,
        ST_AX_REQ=6'd9, ST_AX_WAIT=6'd10,
        ST_M0_REQ=6'd11, ST_M0_WAIT=6'd12, ST_M1_REQ=6'd13, ST_M1_WAIT=6'd14,
        ST_M2_REQ=6'd15, ST_M2_WAIT=6'd16,
        ST_SQ0_REQ=6'd17, ST_SQ0_WAIT=6'd18, ST_SQ1_REQ=6'd19, ST_SQ1_WAIT=6'd20,
        ST_SQ2_REQ=6'd21, ST_SQ2_WAIT=6'd22,
        ST_NORM_REQ=6'd23, ST_NORM_WAIT=6'd24, ST_OUT=6'd25;

    reg [5:0] st = ST_IDLE;
    reg [7:0] x = 0;
    reg [6:0] y = 0;
    reg [14:0] pix = 0;
    reg signed [15:0] ay = 0, ax = 0;
    reg signed [31:0] base_x = 0, base_y = 0, base_z = 0;
    reg signed [31:0] pr0 = 0, pr1 = 0, pr2 = 0;
    reg signed [17:0] d14x = 0, d14y = 0, d14z = 0;
    reg [35:0] l2_acc = 0, l2_reg = 0;

    // projection ROM: AX at 0..199, AY at 256..375
    reg [8:0] scr_addr;
    wire signed [15:0] scr_q;
    always @(*) begin
        case (st)
            ST_ROW_REQ: scr_addr = {2'b10, y};
            ST_AX_REQ:  scr_addr = {1'b0, x};
            default:    scr_addr = 9'd0;
        endcase
    end
    vista_rom_screen u_scr (.clk(clk), .addr(scr_addr), .q(scr_q));

    assign n_req_tag = 2'd0;
    assign n_req_l2 = l2_reg;
    assign hold_x = d14x;
    assign hold_y = d14y;
    assign hold_z = d14z;
    assign n_req_valid = (st == ST_NORM_REQ);

    // multiplier request operands (combinational by state)
    wire m_state_req = (st == ST_RP0_REQ) || (st == ST_RP1_REQ) || (st == ST_RP2_REQ) ||
                       (st == ST_M0_REQ)  || (st == ST_M1_REQ)  || (st == ST_M2_REQ)  ||
                       (st == ST_SQ0_REQ) || (st == ST_SQ1_REQ) || (st == ST_SQ2_REQ);
    assign m_req_valid = m_state_req;

    wire signed [17:0] U0 = {{2{u_x[15]}}, u_x};
    wire signed [17:0] U1 = {{2{u_y[15]}}, u_y};
    wire signed [17:0] U2 = {{2{u_z[15]}}, u_z};
    wire signed [17:0] R0 = {{2{r_x[15]}}, r_x};
    wire signed [17:0] R1 = {{2{r_y[15]}}, r_y};
    wire signed [17:0] R2 = {{2{r_z[15]}}, r_z};
    wire signed [17:0] AY18 = {{2{ay[15]}}, ay};
    wire signed [17:0] AX18 = {{2{ax[15]}}, ax};
    wire signed [31:0] f0e = {{1{f_x[15]}}, f_x, 15'b0};
    wire signed [31:0] f1e = {{1{f_y[15]}}, f_y, 15'b0};
    wire signed [31:0] f2e = {{1{f_z[15]}}, f_z, 15'b0};
    wire signed [32:0] sum_x = $signed({base_x[31], base_x}) + $signed({pr0[31], pr0});
    wire signed [32:0] sum_y = $signed({base_y[31], base_y}) + $signed({pr1[31], pr1});
    wire signed [32:0] sum_z_now = $signed({base_z[31], base_z}) +
                                   $signed({m_resp_p[31], m_resp_p[31:0]});

    always @(*) begin
        m_req_a = 18'sd0; m_req_b = 18'sd0;
        case (st)
            ST_RP0_REQ: begin m_req_a = U0; m_req_b = AY18; end
            ST_RP1_REQ: begin m_req_a = U1; m_req_b = AY18; end
            ST_RP2_REQ: begin m_req_a = U2; m_req_b = AY18; end
            ST_M0_REQ:  begin m_req_a = R0; m_req_b = AX18; end
            ST_M1_REQ:  begin m_req_a = R1; m_req_b = AX18; end
            ST_M2_REQ:  begin m_req_a = R2; m_req_b = AX18; end
            ST_SQ0_REQ: begin m_req_a = d14x; m_req_b = d14x; end
            ST_SQ1_REQ: begin m_req_a = d14y; m_req_b = d14y; end
            default:    begin m_req_a = d14z; m_req_b = d14z; end
        endcase
    end

    always @(posedge clk) begin
        if (rst) begin
            st <= ST_IDLE; done <= 0; x <= 0; y <= 0; pix <= 0;
            ay <= 0; ax <= 0; base_x <= 0; base_y <= 0; base_z <= 0;
            pr0 <= 0; pr1 <= 0; pr2 <= 0; d14x <= 0; d14y <= 0; d14z <= 0;
            l2_acc <= 0; l2_reg <= 0;
            ray_valid <= 0; ray_dx <= 0; ray_dy <= 0; ray_dz <= 0; ray_pix <= 0;
        end else begin
            done <= 1'b0;
            case (st)
                ST_IDLE: begin
                    ray_valid <= 1'b0;
                    if (start) begin x <= 0; y <= 0; pix <= 0; st <= ST_ROW_REQ; end
                end
                ST_ROW_REQ: st <= ST_ROW_WAIT;
                ST_ROW_WAIT: begin ay <= scr_q; st <= ST_RP0_REQ; end
                ST_RP0_REQ: if (m_req_ready) st <= ST_RP0_WAIT;
                ST_RP0_WAIT: if (m_resp_valid) begin
                    base_x <= f0e + $signed(m_resp_p[31:0]);
                    st <= ST_RP1_REQ;
                end
                ST_RP1_REQ: if (m_req_ready) st <= ST_RP1_WAIT;
                ST_RP1_WAIT: if (m_resp_valid) begin
                    base_y <= f1e + $signed(m_resp_p[31:0]);
                    st <= ST_RP2_REQ;
                end
                ST_RP2_REQ: if (m_req_ready) st <= ST_RP2_WAIT;
                ST_RP2_WAIT: if (m_resp_valid) begin
                    base_z <= f2e + $signed(m_resp_p[31:0]);
                    st <= ST_AX_REQ;
                end
                ST_AX_REQ: st <= ST_AX_WAIT;
                ST_AX_WAIT: begin ax <= scr_q; st <= ST_M0_REQ; end
                ST_M0_REQ: if (m_req_ready) st <= ST_M0_WAIT;
                ST_M0_WAIT: if (m_resp_valid) begin pr0 <= m_resp_p[31:0]; st <= ST_M1_REQ; end
                ST_M1_REQ: if (m_req_ready) st <= ST_M1_WAIT;
                ST_M1_WAIT: if (m_resp_valid) begin pr1 <= m_resp_p[31:0]; st <= ST_M2_REQ; end
                ST_M2_REQ: if (m_req_ready) st <= ST_M2_WAIT;
                ST_M2_WAIT: if (m_resp_valid) begin
                    pr2 <= m_resp_p[31:0];
                    d14x <= sum_x >>> 16;
                    d14y <= sum_y >>> 16;
                    d14z <= sum_z_now >>> 16;
                    st <= ST_SQ0_REQ;
                end
                ST_SQ0_REQ: if (m_req_ready) st <= ST_SQ0_WAIT;
                ST_SQ0_WAIT: if (m_resp_valid) begin l2_acc <= m_resp_p[35:0]; st <= ST_SQ1_REQ; end
                ST_SQ1_REQ: if (m_req_ready) st <= ST_SQ1_WAIT;
                ST_SQ1_WAIT: if (m_resp_valid) begin l2_acc <= l2_acc + m_resp_p[35:0]; st <= ST_SQ2_REQ; end
                ST_SQ2_REQ: if (m_req_ready) st <= ST_SQ2_WAIT;
                ST_SQ2_WAIT: if (m_resp_valid) begin
                    l2_reg <= l2_acc + m_resp_p[35:0];
                    st <= ST_NORM_REQ;
                end
                ST_NORM_REQ: if (n_req_ready) st <= ST_NORM_WAIT;
                ST_NORM_WAIT: if (n_resp_valid && n_resp_tag == 2'd0) begin
                    ray_dx <= n_resp_qa; ray_dy <= n_resp_qb; ray_dz <= n_resp_qc;
                    ray_pix <= {y, x}; ray_valid <= 1'b1;
                    st <= ST_OUT;
                end
                ST_OUT: if (ray_ready) begin
                    ray_valid <= 1'b0;
                    if (x == 8'd199 && y == 7'd119) begin
                        done <= 1'b1; st <= ST_IDLE;
                    end else begin
                        pix <= pix + 15'd1;
                        if (x == 8'd199) begin x <= 0; y <= y + 7'd1; st <= ST_ROW_REQ; end
                        else begin x <= x + 8'd1; st <= ST_AX_REQ; end
                    end
                end
                default: st <= ST_IDLE;
            endcase
        end
    end
endmodule
