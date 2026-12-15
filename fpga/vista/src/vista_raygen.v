// VISTA raster ray generator (Step 3c, streaming multiplier groups) - bit-exact with
// model/vista.py::ray_dirs.
//
// Emits rays in raster order, pixel index packed {y[6:0], x[7:0]}.  The three independent
// products of each group (U*AY row base, R*AX, d14^2) are issued back-to-back to the
// shared multiplier service (one clock latency) while responses are collected in order;
// normalization uses the shared radix-4 vector unit (tag 0).  The d14 vector is held on
// hold_x/y/z until the norm response arrives.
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
    localparam [3:0]
        ST_IDLE=4'd0, ST_ROW_REQ=4'd1, ST_ROW_WAIT=4'd2, ST_ROW_ISS=4'd3,
        ST_AX_REQ=4'd4, ST_AX_WAIT=4'd5, ST_PM_ISS=4'd6, ST_SQ_ISS=4'd7,
        ST_NORM_REQ=4'd8, ST_NORM_WAIT=4'd9, ST_OUT=4'd10;

    reg [3:0] st = ST_IDLE;
    reg [7:0] x = 0;
    reg [6:0] y = 0;
    // Row scan order interleaves the three horizontal bands (0..39, 40..79, 80..119)
    // so sky/land/water pixels reach the engines concurrently; ray_pix still carries the
    // real raster y, so the framebuffer layout and hash are unchanged.
    reg [5:0] ybase = 0;
    reg [1:0] yband = 0;
    reg signed [15:0] ay = 0, ax = 0;
    reg signed [31:0] base_x = 0, base_y = 0, base_z = 0;
    reg signed [31:0] pr0 = 0, pr1 = 0;
    reg signed [17:0] d14x = 0, d14y = 0, d14z = 0;
    reg [35:0] l2_acc = 0, l2_reg = 0;
    reg [1:0] mi = 0, ri = 0;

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

    wire group_state = (st == ST_ROW_ISS) || (st == ST_PM_ISS) || (st == ST_SQ_ISS);
    assign m_req_valid = group_state && (mi != 2'd3);

    wire signed [17:0] U0 = {{2{u_x[15]}}, u_x};
    wire signed [17:0] U1 = {{2{u_y[15]}}, u_y};
    wire signed [17:0] U2 = {{2{u_z[15]}}, u_z};
    wire signed [17:0] R0 = {{2{r_x[15]}}, r_x};
    wire signed [17:0] R1 = {{2{r_y[15]}}, r_y};
    wire signed [17:0] R2 = {{2{r_z[15]}}, r_z};
    wire signed [17:0] AY18 = {{2{ay[15]}}, ay};
    wire signed [17:0] AX18 = {{2{ax[15]}}, ax};
    wire signed [31:0] fx15 = {{1{f_x[15]}}, f_x, 15'b0};
    wire signed [31:0] fy15 = {{1{f_y[15]}}, f_y, 15'b0};
    wire signed [31:0] fz15 = {{1{f_z[15]}}, f_z, 15'b0};

    // d14 = ((f<<15) + r*ax + u*ay) >>> 16, computed in 33-bit signed sums
    wire signed [32:0] sum_x = $signed({base_x[31], base_x}) + $signed({pr0[31], pr0});
    wire signed [32:0] sum_y = $signed({base_y[31], base_y}) + $signed({pr1[31], pr1});
    wire signed [32:0] sum_z = $signed({base_z[31], base_z}) +
                               $signed({m_resp_p[31], m_resp_p[31:0]});
    wire signed [32:0] d14x_w = sum_x >>> 16;
    wire signed [32:0] d14y_w = sum_y >>> 16;
    wire signed [32:0] d14z_w = sum_z >>> 16;

    always @(*) begin
        m_req_a = 18'sd0; m_req_b = 18'sd0;
        case (st)
            ST_ROW_ISS: begin
                if (mi == 2'd0) begin m_req_a = U0; m_req_b = AY18; end
                else if (mi == 2'd1) begin m_req_a = U1; m_req_b = AY18; end
                else begin m_req_a = U2; m_req_b = AY18; end
            end
            ST_PM_ISS: begin
                if (mi == 2'd0) begin m_req_a = R0; m_req_b = AX18; end
                else if (mi == 2'd1) begin m_req_a = R1; m_req_b = AX18; end
                else begin m_req_a = R2; m_req_b = AX18; end
            end
            default: begin
                if (mi == 2'd0) begin m_req_a = d14x; m_req_b = d14x; end
                else if (mi == 2'd1) begin m_req_a = d14y; m_req_b = d14y; end
                else begin m_req_a = d14z; m_req_b = d14z; end
            end
        endcase
    end

    always @(posedge clk) begin
        if (rst) begin
            st <= ST_IDLE; done <= 0; x <= 0; y <= 0; ybase <= 0; yband <= 0; ay <= 0; ax <= 0;
            base_x <= 0; base_y <= 0; base_z <= 0; pr0 <= 0; pr1 <= 0;
            d14x <= 0; d14y <= 0; d14z <= 0; l2_acc <= 0; l2_reg <= 0;
            mi <= 0; ri <= 0;
            ray_valid <= 0; ray_dx <= 0; ray_dy <= 0; ray_dz <= 0; ray_pix <= 0;
        end else begin
            done <= 1'b0;
            case (st)
                ST_IDLE: begin
                    ray_valid <= 1'b0;
                    if (start) begin x <= 0; y <= 0; ybase <= 0; yband <= 0; st <= ST_ROW_REQ; end
                end
                ST_ROW_REQ: st <= ST_ROW_WAIT;
                ST_ROW_WAIT: begin
                    ay <= scr_q; mi <= 0; ri <= 0;
                    st <= ST_ROW_ISS;
                end
                ST_ROW_ISS: begin
                    if (m_req_valid && m_req_ready) mi <= mi + 2'd1;
                    if (m_resp_valid) begin
                        if (ri == 2'd0) base_x <= fx15 + $signed(m_resp_p[31:0]);
                        else if (ri == 2'd1) base_y <= fy15 + $signed(m_resp_p[31:0]);
                        else begin
                            base_z <= fz15 + $signed(m_resp_p[31:0]);
                            st <= ST_AX_REQ;
                        end
                        ri <= ri + 2'd1;
                    end
                end
                ST_AX_REQ: st <= ST_AX_WAIT;
                ST_AX_WAIT: begin
                    ax <= scr_q; mi <= 0; ri <= 0;
                    st <= ST_PM_ISS;
                end
                ST_PM_ISS: begin
                    if (m_req_valid && m_req_ready) mi <= mi + 2'd1;
                    if (m_resp_valid) begin
                        if (ri == 2'd0) pr0 <= m_resp_p[31:0];
                        else if (ri == 2'd1) pr1 <= m_resp_p[31:0];
                        else begin
                            d14x <= d14x_w[17:0];
                            d14y <= d14y_w[17:0];
                            d14z <= d14z_w[17:0];
                            mi <= 0; ri <= 0;
                            st <= ST_SQ_ISS;
                        end
                        if (ri != 2'd2) ri <= ri + 2'd1;
                    end
                end
                ST_SQ_ISS: begin
                    if (m_req_valid && m_req_ready) mi <= mi + 2'd1;
                    if (m_resp_valid) begin
                        if (ri == 2'd0) begin
                            l2_acc <= m_resp_p[35:0];
                            ri <= 2'd1;
                        end else if (ri == 2'd1) begin
                            l2_acc <= l2_acc + m_resp_p[35:0];
                            ri <= 2'd2;
                        end else begin
                            l2_reg <= l2_acc + m_resp_p[35:0];
                            ri <= 2'd0; mi <= 2'd0;
                            st <= ST_NORM_REQ;
                        end
                    end
                end
                ST_NORM_REQ: if (n_req_ready) st <= ST_NORM_WAIT;
                ST_NORM_WAIT: if (n_resp_valid && n_resp_tag == 2'd0) begin
                    ray_dx <= n_resp_qa; ray_dy <= n_resp_qb; ray_dz <= n_resp_qc;
                    ray_pix <= {y, x}; ray_valid <= 1'b1;
                    st <= ST_OUT;
                end
                ST_OUT: if (ray_ready) begin
                    ray_valid <= 1'b0;
                    if (x == 8'd199) begin
                        if (ybase == 6'd39 && yband == 2'd2) begin
                            done <= 1'b1; st <= ST_IDLE;
                        end else begin
                            x <= 0;
                            if (yband == 2'd2) begin
                                yband <= 2'd0;
                                ybase <= ybase + 6'd1;
                                y <= {1'b0, ybase} + 7'd1;
                            end else if (yband == 2'd0) begin
                                yband <= 2'd1;
                                y <= {1'b0, ybase} + 7'd40;
                            end else begin
                                yband <= 2'd2;
                                y <= {1'b0, ybase} + 7'd80;
                            end
                            st <= ST_ROW_REQ;
                        end
                    end else begin
                        x <= x + 8'd1; st <= ST_AX_REQ;
                    end
                end
                default: st <= ST_IDLE;
            endcase
        end
    end
endmodule
