// VISTA fixed-point vector normalization unit (Step 3c, radix-4 serial datapath).
// One request at a time: two restoring sqrt steps per clock (4 radicand bits/cycle,
// 9 clocks for a 36-bit l2) followed, for vector requests, by a two-bit-per-clock
// serial magnitude divider over the three components (8 clocks each).  Both phases
// share the same two cascaded 21-bit compare/subtract units and remainder registers.
// Clients hold op_a/b/c stable on the selected op_tag until resp_valid.
module vista_norm (
    input  wire               clk,
    input  wire               rst,
    input  wire               req_valid,
    output wire               req_ready,
    input  wire [1:0]         req_tag,
    input  wire               req_sqrt_only,
    input  wire [35:0]        req_l2,
    output wire [1:0]         op_tag,
    input  wire signed [17:0] op_a,
    input  wire signed [17:0] op_b,
    input  wire signed [17:0] op_c,
    output reg                resp_valid = 0,
    output reg  [1:0]         resp_tag = 0,
    output reg  signed [15:0] resp_qa = 0,
    output reg  signed [15:0] resp_qb = 0,
    output reg  signed [15:0] resp_qc = 0,
    output reg  [17:0]        resp_sqrt = 0
);
    localparam [2:0]
        S_IDLE  = 3'd0,
        S_Q     = 3'd1,
        S_DPREP = 3'd2,
        S_DIV   = 3'd3,
        S_FIN   = 3'd4;

    reg [2:0]  st = S_IDLE;
    reg [1:0]  tag_r = 0;
    reg        is_sqrt = 0;
    reg [35:0] l2sh = 0;
    reg [19:0] rem = 0;
    reg [17:0] qreg = 0;
    reg [17:0] d_ln = 0;
    reg [1:0]  comp = 0;
    reg [3:0]  cnt = 0;
    reg        fin_neg = 0;

    assign op_tag = tag_r;
    assign req_ready = (st == S_IDLE);

    wire signed [17:0] cur_raw = (comp == 2'd0) ? op_a :
                                 (comp == 2'd1) ? op_b : op_c;
    wire cur_neg = cur_raw[17];
    wire [17:0] cur_mag = cur_neg ? (~cur_raw + 18'd1) : cur_raw;

    wire mode_q = (st == S_Q);

    // ---- first restoring step (sqrt uses 2 radicand bits; division brings in mag[0] first)
    wire [20:0] op_a1 = mode_q ? {rem[18:0], l2sh[35:34]} :
                        ({2'b0, rem[17:0], 1'b0} |
                         ((cnt == 4'd0) ? {20'b0, cur_mag[0]} : 21'd0));
    wire [20:0] op_b1 = mode_q ? {1'b0, qreg, 2'b01} : {3'b0, d_ln};
    wire [21:0] diff1 = {1'b0, op_a1} - {1'b0, op_b1};
    wire        ge1 = !diff1[21];
    wire [20:0] rem1 = ge1 ? diff1[20:0] : op_a1;

    // ---- second restoring step in the same clock
    wire [17:0] q_s1 = {qreg[16:0], ge1};
    wire [20:0] sq_a2 = {rem1[18:0], l2sh[33:32]};
    wire [20:0] sq_b2 = {1'b0, q_s1, 2'b01};
    wire [20:0] dv_a2 = {2'b0, rem1[17:0], 1'b0};
    wire [20:0] dv_b2 = {3'b0, d_ln};
    wire [20:0] op_a2 = mode_q ? sq_a2 : dv_a2;
    wire [20:0] op_b2 = mode_q ? sq_b2 : dv_b2;
    wire [21:0] diff2 = {1'b0, op_a2} - {1'b0, op_b2};
    wire        ge2 = !diff2[21];
    wire [20:0] rem2 = ge2 ? diff2[20:0] : op_a2;

    wire [17:0] q_sqrt2 = {qreg[15:0], ge1, ge2};
    wire [17:0] q_div2  = {2'b0, qreg[13:0], ge1, ge2};

    function signed [15:0] fin_q;
        input [15:0] qmag;
        input [17:0] remv;
        input        neg;
        reg [17:0] qf;
        reg signed [18:0] sv;
        begin
            qf = {2'b0, qmag};
            if (neg && (remv != 18'd0)) qf = qf + 18'd1;
            sv = neg ? -$signed({1'b0, qf}) : $signed({1'b0, qf});
            if (sv > 19'sd32767) fin_q = 16'sd32767;
            else if (sv < -19'sd32767) fin_q = -16'sd32767;
            else fin_q = sv[15:0];
        end
    endfunction
    wire signed [15:0] qfin_r = fin_q(qreg[15:0], rem[17:0], fin_neg);

    always @(posedge clk) begin
        if (rst) begin
            st <= S_IDLE; tag_r <= 0; is_sqrt <= 0; l2sh <= 0; rem <= 0; qreg <= 0;
            d_ln <= 0; comp <= 0; cnt <= 0; fin_neg <= 0;
            resp_valid <= 0; resp_tag <= 0; resp_qa <= 0; resp_qb <= 0; resp_qc <= 0; resp_sqrt <= 0;
        end else begin
            resp_valid <= 1'b0;
            case (st)
                S_IDLE: if (req_valid) begin
                    tag_r <= req_tag; is_sqrt <= req_sqrt_only;
                    l2sh <= req_l2; rem <= 0; qreg <= 0; cnt <= 0;
                    st <= S_Q;
                end
                S_Q: begin
                    l2sh <= {l2sh[31:0], 4'b00};
                    qreg <= q_sqrt2;
                    rem  <= {1'b0, rem2[18:0]};
                    if (cnt == 4'd8) begin
                        cnt <= 0;
                        if (is_sqrt) begin
                            resp_valid <= 1'b1; resp_tag <= tag_r;
                            resp_qa <= 16'sd0; resp_qb <= 16'sd0; resp_qc <= 16'sd0;
                            resp_sqrt <= q_sqrt2;
                            st <= S_IDLE;
                        end else begin
                            d_ln <= (q_sqrt2 == 18'd0) ? 18'd1 : q_sqrt2;
                            qreg <= 0; comp <= 0;
                            st <= S_DPREP;
                        end
                    end else cnt <= cnt + 4'd1;
                end
                S_DPREP: begin
                    rem <= {3'b0, cur_mag[17:1]};
                    qreg <= 0;
                    cnt <= 0;
                    st <= S_DIV;
                end
                S_DIV: begin
                    rem <= {1'b0, rem2[18:0]};
                    qreg <= q_div2;
                    if (cnt == 4'd7) begin
                        fin_neg <= cur_neg;
                        st <= S_FIN;
                    end else cnt <= cnt + 4'd1;
                end
                S_FIN: begin
                    if (comp == 2'd0) resp_qa <= qfin_r;
                    else if (comp == 2'd1) resp_qb <= qfin_r;
                    else resp_qc <= qfin_r;
                    if (comp == 2'd2) begin
                        resp_valid <= 1'b1; resp_tag <= tag_r; resp_sqrt <= 18'd0;
                        st <= S_IDLE;
                    end else begin
                        comp <= comp + 2'd1;
                        st <= S_DPREP;
                    end
                end
                default: st <= S_IDLE;
            endcase
        end
    end
endmodule
