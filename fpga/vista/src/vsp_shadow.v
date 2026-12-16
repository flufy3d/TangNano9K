// VSP soft shadow unit: the shadow march of model/vista.py shadow_land for the shading
// processor (CREQ SHADOW, see model/vsp.py).
//
//   st = 46, gmin = 184
//   up to 14 steps:  q   = origin + ((sun * st) >> 15)
//                    gap = q.y - max(height(q.x, q.z), 0)
//                    gmin = min(gmin, clip(gap, 0, 184))
//                    stop if gap < 5;  st += (clip(gap, 58, 767) * 205) >> 8;  stop if st > 4352
//   answer: gmin      (the model's soft = min(256, (gmin * 358) >> 8))
//
// One march per processor thread (8 contexts in distributed RAM).  A job is one step of one
// march: it starts when the march is requested or its height answer has arrived, takes five
// to eight clocks on the single datapath (one 18x18 multiplier for the three products of q)
// and ends with the next height request or the answer.  The jobs of the marches in flight
// take turns; the terrain height unit is shared with the primary march and the processor,
// which both go first.
module vsp_shadow (
    input  wire               clk,
    input  wire               rst,
    // sun direction, Q15: written by the setup program (OUT ports 13..15 -> x, y, z at
    // addresses 1, 2, 3)
    input  wire               sun_we,
    input  wire [1:0]         sun_wa,
    input  wire signed [15:0] sun_wd,
    // request from the processor (stage T2): a thread has at most one march in flight
    input  wire               req_valid,
    output wire               req_ready,
    input  wire [2:0]         req_thr,
    input  wire signed [17:0] req_x,
    input  wire [14:0]        req_y,
    input  wire signed [17:0] req_z,
    // terrain height unit
    output reg                h_req_valid = 0,
    output reg  signed [19:0] h_req_x = 0,
    output reg  signed [19:0] h_req_z = 0,
    output reg  [2:0]         h_req_ctx = 0,
    input  wire               h_req_ready,
    input  wire               h_rsp_valid,
    input  wire [2:0]         h_rsp_ctx,
    input  wire signed [15:0] h_rsp_h,
    // answer (a pulse): the smallest gap of the march, 0..184
    output wire               rsp_valid,
    output wire [2:0]         rsp_thr,
    output wire [7:0]         rsp_gmin
);
    localparam [12:0] ST0 = 13'd46, ST_MAX = 13'd4352;
    localparam [3:0]  STEPS = 4'd14;
    localparam [7:0]  GCAP = 8'd184;

    // ------------------------------------------------------------ per-march storage
    // origin (written by the request), last height (written by the height answer) and the
    // march state (written by the job): one writer each
    reg [17:0] o_x  [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [17:0] o_z  [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [14:0] o_y  [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [15:0] a_h  [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [16:0] d_qy [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [12:0] d_st [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [7:0]  d_gm [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [3:0]  d_n  [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [15:0] sun  [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
    integer i;
    initial for (i = 0; i < 16; i = i + 1) begin
        o_x[i] = 0; o_z[i] = 0; o_y[i] = 0; a_h[i] = 0; d_qy[i] = 0; d_st[i] = 0; d_gm[i] = 0; d_n[i] = 0;
        sun[i] = 0;
    end
    always @(posedge clk) if (sun_we) sun[{2'b00, sun_wa}] <= sun_wd;

    reg [7:0] busy = 0;         // march in flight
    reg [7:0] pend = 0;         // a job is waiting: new march, or the height answer is in
    reg [7:0] fresh = 0;        // ... and it is the first one of the march
    assign req_ready = !busy[req_thr];
    wire req_take = req_valid && req_ready;
    always @(posedge clk) begin
        if (req_take) begin
            o_x[{1'b0, req_thr}] <= req_x;
            o_z[{1'b0, req_thr}] <= req_z;
            o_y[{1'b0, req_thr}] <= req_y;
        end
        if (h_rsp_valid) a_h[{1'b0, h_rsp_ctx}] <= h_rsp_h;
    end

    // ------------------------------------------------------------ job selection (round robin)
    // registered: sel_r is the first waiting job at or after ptr as of the last clock; it is
    // taken if it is still waiting
    reg [2:0] ptr = 0;
    wire [7:0] pend_rot = (pend >> ptr) | (pend << (4'd8 - {1'b0, ptr}));
    wire [2:0] first = pend_rot[0] ? 3'd0 : pend_rot[1] ? 3'd1 : pend_rot[2] ? 3'd2 : pend_rot[3] ? 3'd3 :
                       pend_rot[4] ? 3'd4 : pend_rot[5] ? 3'd5 : pend_rot[6] ? 3'd6 : 3'd7;
    reg [2:0] sel_r = 0;
    always @(posedge clk) sel_r <= ptr + first;
    wire      any = pend[sel_r];

    // ------------------------------------------------------------ datapath
    //   S_RD  gap = q.y - height of the step just answered
    //   S_G1  its clips: step base, smallest gap, blocked
    //   S_G2  step = (clip * 205) >> 8        S_G3  st += step
    //   S_G4  finished?  (the multiplier already forms sun_x * st)
    //   S_M0  a new march starts here; also waits for the previous height request to go
    //   S_M2  q.x, S_M3  q.z, S_M4  q.y: store the state, request the height
    localparam [3:0] S_IDLE = 4'd0, S_RD = 4'd1, S_G1 = 4'd2, S_G2 = 4'd3, S_G3 = 4'd4, S_G4 = 4'd5,
                     S_M0 = 4'd6, S_M2 = 4'd7, S_M3 = 4'd8, S_M4 = 4'd9;
    reg [3:0]  state = S_IDLE;
    reg [2:0]  k = 0;
    reg [12:0] st = 0 /* synthesis syn_preserve = 1 */;
    reg [7:0]  gm = 0;
    reg [3:0]  n = 0;
    reg signed [16:0] gap = 0;
    reg [9:0]  gcl = 0;          // clip(gap, 58, 767), then the step
    reg        blk = 0;

    // march k's stored values
    wire [3:0]  ka   = {1'b0, k};
    wire [15:0] h_k  = a_h[ka];
    wire [14:0] gy_k = h_k[15] ? 15'd0 : h_k[14:0];
    wire signed [16:0] gap_w = $signed(d_qy[ka]) - $signed({2'b00, gy_k});

    // step = (clip(gap, 58, 767) * 205) >> 8,  205 = 128 + 64 + 8 + 4 + 1
    wire [17:0] gx205 = ({1'b0, gcl, 7'd0} + {2'b0, gcl, 6'd0}) + ({5'b0, gcl, 3'd0} + {6'b0, gcl, 2'd0}) +
                        {8'b0, gcl};
    wire        done_w = blk || (st > ST_MAX) || (n == STEPS);
    assign rsp_valid = (state == S_G4) && done_w;
    assign rsp_thr   = k;
    assign rsp_gmin  = gm;

    // the three products sun * st, one after the other: the product of the sun component
    // selected in one state is there in the next
    wire [1:0]  sun_ra = (state == S_M2) ? 2'd3 : (state == S_M3) ? 2'd2 : 2'd1;      // z, y, x
    wire [15:0] sun_q = sun[{2'b00, sun_ra}];
    wire signed [35:0] mp;
    vista_mult18r u_mul (.clk(clk), .a({{2{sun_q[15]}}, sun_q}), .b({5'b0, st}), .p(mp));
    wire signed [13:0] off = mp[28:15];                       // (sun * st) >> 15: below 4967 in size
    wire signed [19:0] qx_w = $signed(o_x[ka]) + off;
    wire signed [19:0] qz_w = $signed(o_z[ka]) + off;
    wire signed [16:0] qy_w = $signed({2'b00, o_y[ka]}) + off;

    always @(posedge clk) begin
        if (rst) begin
            state <= S_IDLE; busy <= 0; pend <= 0; fresh <= 0; ptr <= 0; h_req_valid <= 0;
        end else begin
            if (req_take) begin
                busy[req_thr] <= 1'b1; pend[req_thr] <= 1'b1; fresh[req_thr] <= 1'b1;
            end
            if (h_rsp_valid) pend[h_rsp_ctx] <= 1'b1;
            if (h_req_valid && h_req_ready) h_req_valid <= 1'b0;
            case (state)
                S_IDLE: if (any) begin
                    k <= sel_r; ptr <= sel_r + 3'd1;
                    pend[sel_r] <= 1'b0;
                    state <= S_RD;
                end
                S_RD: begin
                    if (fresh[k]) begin
                        fresh[k] <= 1'b0;
                        st <= ST0; gm <= GCAP; n <= 4'd0;
                        state <= S_M0;
                    end else begin
                        gap <= gap_w;
                        st <= d_st[ka]; gm <= d_gm[ka]; n <= d_n[ka] + 4'd1;
                        state <= S_G1;
                    end
                end
                S_G1: begin                          // the step just measured
                    gcl <= (gap < 17'sd58) ? 10'd58 : (gap > 17'sd767) ? 10'd767 : gap[9:0];
                    if (gap < 17'sd0) gm <= 8'd0;
                    else if (gap < $signed({9'd0, gm})) gm <= gap[7:0];
                    blk <= (gap < 17'sd5);
                    state <= S_G2;
                end
                S_G2: begin
                    gcl <= gx205[17:8];
                    state <= S_G3;
                end
                S_G3: begin
                    st <= st + {3'b0, gcl};
                    state <= S_G4;
                end
                S_G4: begin
                    if (done_w) begin                // (rsp_valid)
                        busy[k] <= 1'b0;
                        state <= S_IDLE;
                    end else state <= h_req_valid ? S_M0 : S_M2;
                end
                // a request still waiting for the height unit keeps h_req_x / h_req_z
                S_M0: if (!h_req_valid) state <= S_M2;
                S_M2: begin
                    h_req_x <= qx_w;                 // mp = sun_x * st
                    state <= S_M3;
                end
                S_M3: begin
                    h_req_z <= qz_w;                 // mp = sun_z * st
                    state <= S_M4;
                end
                S_M4: begin                          // mp = sun_y * st
                    h_req_valid <= 1'b1; h_req_ctx <= k;
                    state <= S_IDLE;
                end
                default: state <= S_IDLE;
            endcase
        end
    end
`ifdef VSP_SHADOW_TRACE
    integer tc = 0;
    always @(posedge clk) begin
        tc <= tc + 1;
        if (req_take) $display("%0d SH req thr %0d", tc, req_thr);
        if (state == S_IDLE && any) $display("%0d SH job ctx %0d fresh %0d pend %b", tc, sel_r, fresh[sel_r], pend);
        if (h_req_valid && h_req_ready) $display("%0d SH height granted ctx %0d", tc, h_req_ctx);
        if (h_rsp_valid) $display("%0d SH height answer ctx %0d h %0d", tc, h_rsp_ctx, h_rsp_h);
        if (rsp_valid) $display("%0d SH done thr %0d gmin %0d", tc, rsp_thr, rsp_gmin);
    end
`endif
    // march state of the step whose height is now requested
    always @(posedge clk) if (state == S_M4) begin
        d_qy[ka] <= qy_w;
        d_st[ka] <= st;
        d_gm[ka] <= gm;
        d_n[ka]  <= n;
    end
endmodule
