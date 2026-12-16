// VSP ray generator + normalise / square root / divide unit.
//
// Two users share one multiplier, one square-root engine and three dividers:
//   * the ray generator: for every pixel the model's ray_dirs():
//       d14 = ((f << 15) + r * AX[x] + u * AY[y]) >> 16,  ray = norm_q15(d14)
//     The pixels come in the order (y, x), (y + 40, x), (y + 80, x), (y, x + 1), ... for
//     y = 0..39: the three bands of the picture take turns, so that sky, land and water
//     pixels (and with them the load on the units) are mixed over the whole frame.
//   * the shading processor's CREQ instruction (model/vsp.py, Emu.step):
//       0 NORM   q = norm_q15(a[17:0], y, b[17:0])
//       1 SQRT   q0 = isqrt(a), a < 2^34                (0 for a negative a)
//       2 DIV3   q_i = (a[17:0] * (614, 1306, 2688)[i]) // b[17:0]
//       3 DIVG   q0 = a // b[26:0]          4 DIVG8  q0 = (a * 256) // b[26:0]
//     with floor division; the caller guarantees b >= 1 and quotients below 2^17.
//
// Three stages, each holding one job:
//   P  products through the one multiplier (ray: 6 products for d14, 3 squares; NORM: 3
//      squares; DIV3: 3 products, streamed straight into the dividers)
//   S  integer square root of the 36-bit sum of squares, two bits per clock (9 clocks)
//   D  three restoring dividers, one quotient bit per clock (18 clocks), then sign / floor
//      (two bits a clock were tried: cascaded steps miss the timing, three side-by-side
//      comparisons cost 350 logic cells for 3 % of the frame time)
// NORM and rays go P -> S -> D, SQRT answers from S, the divisions go P -> D.
//
// A coprocessor answer is a pulse that never waits, while a ray needs room downstream.
// So that a ray can never block a coprocessor job, at most two rays are in the unit, and
// the output buffer has room for both.  Coprocessor requests go first into stage P, and a
// ray only enters P while S is free, so that it does not sit there waiting for S.
module vsp_nd (
    input  wire               clk,
    input  wire               rst,
    // ray generator
    input  wire               ray_start,
    output wire               ray_busy,
    input  wire signed [15:0] f_x, f_y, f_z,
    input  wire signed [15:0] r_x, r_y, r_z,
    input  wire signed [15:0] u_x, u_y, u_z,
    output wire [9:0]         scr_addr,       // AX[x] at x, AY[y] at 256 + y; data one clock later
    input  wire signed [15:0] scr_q,
    output wire               ray_valid,
    input  wire               ray_ready,
    output wire signed [15:0] ray_dx, ray_dy, ray_dz,
    output wire [14:0]        ray_pix,        // {y[6:0], x[7:0]}
    // coprocessor
    input  wire               c_req_valid,
    output wire               c_req_ready,
    input  wire [2:0]         c_req_kind,
    input  wire signed [35:0] c_req_a,
    input  wire signed [35:0] c_req_b,
    input  wire signed [17:0] c_req_y,
    input  wire [2:0]         c_req_thr,
    output reg                c_rsp_valid = 0,
    output reg  [2:0]         c_rsp_thr = 0,
    output reg  signed [17:0] c_rsp_q0 = 0,
    output reg  signed [17:0] c_rsp_q1 = 0,
    output reg  signed [17:0] c_rsp_q2 = 0
);
    localparam [2:0] K_NORM = 3'd0, K_SQRT = 3'd1, K_DIV3 = 3'd2, K_DIVG = 3'd3, K_DIVG8 = 3'd4;

    // ------------------------------------------------------------ ray bookkeeping
    reg        ray_on = 0;                  // pixels left to start
    reg [7:0]  nx = 0;                      // next pixel to start
    reg [6:0]  ny = 0;
    reg [1:0]  rin = 0;                     // rays in the stages and in the output buffer (0..2)
    reg [7:0]  ox = 0;                      // pixel of the ray at the output
    reg [6:0]  oy = 0;
    assign ray_busy = ray_on | (rin != 2'd0);

    // ------------------------------------------------------------ stage P
    // step numbers of the product sequence (ps)
    localparam [4:0] P_AY = 5'd0,           // ray: latch AY, read AX
                     P_SQ0 = 5'd7,          // NORM enters here: squares of vx, vy, vz
                     P_WAITS = 5'd12,       // sum of squares / radicand ready: wait for stage S
                     P_MAG = 5'd13,         // SQRT and divisions: magnitude of the operand
                     P_D3WAIT = 5'd15, P_D3L0 = 5'd16,
                     P_DGWAIT = 5'd22;
    reg        p_valid = 0, p_ray = 0, p_neg = 0;
    reg        s_valid = 0;                 // stage S holds a job
    reg [2:0]  p_kind = 0, p_thr = 0;
    reg [4:0]  ps = 0;
    reg [7:0]  p_x = 0;
    reg signed [35:0] acc = 0;              // sums of products
    reg signed [35:0] num = 0;              // SQRT radicand / division numerator (magnitude)
    reg signed [17:0] vx = 0, vy = 0, vz = 0;
    reg signed [15:0] ay_r = 0, ax_r = 0;
    // multiplier operands: registers kept in fabric, right at the operand multiplexers
    reg signed [17:0] ma = 0 /* synthesis syn_preserve = 1 */;
    reg signed [17:0] mb = 0 /* synthesis syn_preserve = 1 */;
    wire signed [35:0] mp;
    vista_mult18r u_mul (.clk(clk), .a(ma), .b(mb), .p(mp));

    assign c_req_ready = !p_valid;
    wire take_c = c_req_valid && !p_valid;
    wire take_ray = !p_valid && !c_req_valid && ray_on && (rin != 2'd2) && !s_valid;
    assign scr_addr = (p_valid && p_ray && (ps == P_AY)) ? {2'b00, p_x} : {3'b010, ny};

    // operands of the next product
    reg signed [17:0] ma_n, mb_n;
    always @(*) begin
        case (ps)
            5'd1: begin ma_n = {{2{u_x[15]}}, u_x}; mb_n = {{2{ay_r[15]}}, ay_r}; end
            5'd2: begin ma_n = {{2{r_x[15]}}, r_x}; mb_n = {{2{ax_r[15]}}, ax_r}; end
            5'd3: begin ma_n = {{2{u_y[15]}}, u_y}; mb_n = {{2{ay_r[15]}}, ay_r}; end
            5'd4: begin ma_n = {{2{r_y[15]}}, r_y}; mb_n = {{2{ax_r[15]}}, ax_r}; end
            5'd5: begin ma_n = {{2{u_z[15]}}, u_z}; mb_n = {{2{ay_r[15]}}, ay_r}; end
            5'd6: begin ma_n = {{2{r_z[15]}}, r_z}; mb_n = {{2{ax_r[15]}}, ax_r}; end
            5'd7: begin ma_n = vx; mb_n = vx; end
            5'd8: begin ma_n = vy; mb_n = vy; end
            5'd9: begin ma_n = vz; mb_n = vz; end
            5'd16: begin ma_n = num[17:0]; mb_n = 18'sd614; end
            5'd17: begin ma_n = num[17:0]; mb_n = 18'sd1306; end
            default: begin ma_n = num[17:0]; mb_n = 18'sd2688; end
        endcase
    end
    // the one adder of the stage: acc + product, or a prepared operand + product
    // (f << 15 for steps 3, 5, 7 of a ray, 0 for step 9; prepared one step ahead)
    reg         adda_sel = 0;
    reg signed [35:0] adda_r = 0;
    wire signed [15:0] f_n = (ps == 5'd2) ? f_x : (ps == 5'd4) ? f_y : f_z;
    wire signed [35:0] add_a = adda_sel ? adda_r : acc;
    wire signed [35:0] p_sum = add_a + mp;
    wire signed [17:0] d14 = p_sum[33:16];
    // magnitude step of SQRT (negative -> 0) and of the divisions (DIVG8: * 256)
    wire signed [35:0] num_neg = -num;
    wire signed [35:0] num_abs = num[35] ? num_neg : num;
    wire signed [35:0] num_fix = (p_kind == K_SQRT) ? (num[35] ? 36'sd0 : num) :
                                 (p_kind == K_DIVG8) ? {num_abs[27:0], 8'd0} : num_abs;

    // ------------------------------------------------------------ stage S
    reg        s_ray = 0, s_done = 0, s_sqrt = 0;
    reg [2:0]  s_thr = 0;
    reg [4:0]  s_cnt = 0;
    reg [35:0] rad = 0;
    reg [17:0] root = 0;
    reg [18:0] srem = 0;
    reg signed [17:0] sx = 0, sy = 0, sz = 0;
    // two root bits per clock
    wire [20:0] s_t = {srem, rad[35:34]};
    wire [20:0] s_trial = {1'b0, root, 2'b01};
    wire [21:0] s_diff = {1'b0, s_t} - {1'b0, s_trial};
    wire        s_ge = !s_diff[21];
    wire [18:0] srem_a = s_ge ? s_diff[18:0] : s_t[18:0];
    wire [17:0] root_a = {root[16:0], s_ge};
    wire [20:0] s_t2 = {srem_a, rad[33:32]};
    wire [20:0] s_trial2 = {1'b0, root_a, 2'b01};
    wire [21:0] s_diff2 = {1'b0, s_t2} - {1'b0, s_trial2};
    wire        s_ge2 = !s_diff2[21];

    // ------------------------------------------------------------ stage D
    localparam [1:0] D_LOAD = 2'd0, D_RUN = 2'd1, D_FLAG = 2'd2, D_FIN = 2'd3;
    reg        d_valid = 0, d_ray = 0, d_unit = 0, d_one = 0;
    reg [1:0]  d_st = 0;
    reg [2:0]  d_thr = 0, d_neg = 0, d_rnz = 0;
    reg [4:0]  d_cnt = 0;
    reg [26:0] d_den = 0;
    reg [26:0] rem0 = 0;
    reg [17:0] rem1 = 0, rem2 = 0;
    reg [17:0] nq0 = 0, nq1 = 0, nq2 = 0;
    wire [27:0] t0 = {rem0, nq0[17]};
    wire [18:0] t1 = {rem1, nq1[17]};
    wire [18:0] t2 = {rem2, nq2[17]};
    wire [28:0] df0 = {1'b0, t0} - {2'b00, d_den};
    wire [19:0] df1 = {1'b0, t1} - {2'b00, d_den[17:0]};
    wire [19:0] df2 = {1'b0, t2} - {2'b00, d_den[17:0]};

    // who takes stage D next: S (a finished NORM / ray) before P (a division)
    wire s_to_d = s_valid && s_done && !s_sqrt && !d_valid;
    wire p_to_d = p_valid && !d_valid && !s_to_d && ((ps == P_D3WAIT) || (ps == P_DGWAIT));
    // magnitudes of the vector in S
    wire [17:0] mgx = sx[17] ? -sx : sx;
    wire [17:0] mgy = sy[17] ? -sy : sy;
    wire [17:0] mgz = sz[17] ? -sz : sz;

    // sign and floor of a finished quotient: -(mag + rnz) = ~mag + !rnz; unit vectors are
    // clamped to +-32767 (their magnitude is at most 32768)
    function signed [17:0] finq;
        input [17:0] mag;
        input        rnz;        // remainder not zero
        input        neg;
        input        clamp;
        reg [17:0] qn;
        reg        big;
        begin
            qn = ~mag + {17'd0, !rnz};
            big = (mag[17:15] != 3'd0) || (neg && rnz && (mag[14:0] == 15'h7FFF));
            if (clamp && big) finq = neg ? -18'sd32767 : 18'sd32767;
            else finq = neg ? qn : mag;
        end
    endfunction
    wire signed [17:0] fq0 = finq(nq0, d_rnz[0], d_neg[0], d_unit);
    wire signed [17:0] fq1 = finq(nq1, d_rnz[1], d_neg[1], d_unit);
    wire signed [17:0] fq2 = finq(nq2, d_rnz[2], d_neg[2], d_unit);

    // ------------------------------------------------------------ ray output buffer (2 rays)
    reg        ob0_v = 0, ob1_v = 0;
    reg signed [15:0] ob0_x = 0, ob0_y = 0, ob0_z = 0, ob1_x = 0, ob1_y = 0, ob1_z = 0;
    assign ray_valid = ob0_v;
    assign ray_dx = ob0_x;
    assign ray_dy = ob0_y;
    assign ray_dz = ob0_z;
    assign ray_pix = {oy, ox};
    wire ray_pop = ob0_v && ray_ready;
    wire d_fin = d_valid && (d_st == D_FIN);
    wire ray_push = d_fin && d_ray;
    // a finished ray goes to the head when that is (or is just becoming) empty
    wire push_head = ray_push && (!ob0_v || (ray_pop && !ob1_v));
    // answers: a finished division or NORM, else a finished square root
    wire d_rsp = d_fin && !d_ray;
    wire s_rsp = s_valid && s_done && s_sqrt && !d_rsp;

    always @(posedge clk) begin
        c_rsp_valid <= 1'b0;
        if (rst) begin
            ray_on <= 0; nx <= 0; ny <= 0; rin <= 0; ox <= 0; oy <= 0;
            p_valid <= 0; s_valid <= 0; s_done <= 0; d_valid <= 0;
            ob0_v <= 0; ob1_v <= 0;
        end else begin
            // -------------------------------------------------- frame start
            if (ray_start && !ray_busy) begin
                ray_on <= 1'b1; nx <= 0; ny <= 0; ox <= 0; oy <= 0;
            end
            // -------------------------------------------------- stage P: admission
            if (take_c) begin
                p_valid <= 1'b1; p_ray <= 1'b0;
                ps <= (c_req_kind == K_NORM) ? P_SQ0 : P_MAG;
            end else if (take_ray) begin
                p_valid <= 1'b1; p_ray <= 1'b1; ps <= P_AY;
                if (ny < 7'd80) ny <= ny + 7'd40;                       // next band
                else if (nx != 8'd199) begin ny <= ny - 7'd80; nx <= nx + 8'd1; end
                else if (ny == 7'd119) ray_on <= 1'b0;
                else begin ny <= ny - 7'd79; nx <= 8'd0; end
            end
            // -------------------------------------------------- stage P: sequence
            if (p_valid) begin
                case (ps)
                    5'd0, 5'd1, 5'd2, 5'd3, 5'd4, 5'd5, 5'd6, 5'd7, 5'd8, 5'd9, 5'd10, 5'd11:
                        ps <= ps + 5'd1;
                    P_WAITS: if (!s_valid) p_valid <= 1'b0;
                    P_MAG: ps <= (p_kind == K_SQRT) ? P_WAITS : (p_kind == K_DIV3) ? P_D3WAIT : P_DGWAIT;
                    P_D3WAIT: if (p_to_d) ps <= P_D3L0;
                    5'd16, 5'd17, 5'd18, 5'd19: ps <= ps + 5'd1;
                    5'd20: p_valid <= 1'b0;
                    P_DGWAIT: if (p_to_d) p_valid <= 1'b0;
                    default: ps <= P_WAITS;
                endcase
            end
            // -------------------------------------------------- stage S: square root
            if (p_valid && (ps == P_WAITS) && !s_valid) begin
                s_valid <= 1'b1; s_done <= 1'b0; s_cnt <= 5'd0;
            end
            if (s_valid && !s_done) begin
                s_cnt <= s_cnt + 5'd1;
                if (s_cnt == 5'd8) s_done <= 1'b1;
            end
            // -------------------------------------------------- stage D
            if (s_to_d) begin
                d_valid <= 1'b1; d_st <= D_RUN; d_cnt <= 5'd0;
                s_valid <= 1'b0; s_done <= 1'b0;
            end else if (p_to_d) begin
                d_valid <= 1'b1; d_cnt <= 5'd0;
                d_st <= (ps == P_DGWAIT) ? D_RUN : D_LOAD;
            end
            if (d_valid && (d_st == D_LOAD) && (ps == 5'd20)) d_st <= D_RUN;
            if (d_valid && (d_st == D_RUN)) begin
                d_cnt <= d_cnt + 5'd1;
                if (d_cnt == 5'd17) d_st <= D_FLAG;
            end
            if (d_valid && (d_st == D_FLAG)) d_st <= D_FIN;
            if (d_fin) d_valid <= 1'b0;                 // the result always has a place
            // -------------------------------------------------- answers
            if (d_rsp) c_rsp_valid <= 1'b1;
            else if (s_rsp) begin
                c_rsp_valid <= 1'b1;
                s_valid <= 1'b0; s_done <= 1'b0;
            end
            // -------------------------------------------------- ray output buffer
            if (ray_pop) begin
                ob0_v <= ob1_v; ob1_v <= 1'b0;
                if (oy < 7'd80) oy <= oy + 7'd40;
                else if (ox != 8'd199) begin oy <= oy - 7'd80; ox <= ox + 8'd1; end
                else begin oy <= oy - 7'd79; ox <= 8'd0; end
            end
            if (push_head) ob0_v <= 1'b1;
            else if (ray_push) ob1_v <= 1'b1;
            if (take_ray && !ray_pop) rin <= rin + 2'd1;
            else if (ray_pop && !take_ray) rin <= rin - 2'd1;
        end

        // ------------------------------------------------------ data registers (no reset)
        // stage P operands: captured every clock while the stage is free
        if (!p_valid) begin
            p_kind <= c_req_kind; p_thr <= c_req_thr;
            p_neg <= (c_req_kind == K_DIV3) ? c_req_a[17] : c_req_a[35];
            num <= (c_req_kind == K_DIV3) ? {{18{c_req_a[17]}}, c_req_a[17:0]} : c_req_a;
            vx <= c_req_a[17:0];
            // divisor: {vy[8:0], vz} for the divisions, y / z of the vector for NORM
            vy <= (c_req_kind == K_NORM) ? c_req_y : {9'd0, c_req_b[26:18]};
            vz <= c_req_b[17:0];
            p_x <= nx;
        end else begin
            case (ps)
                5'd0: ay_r <= scr_q;
                5'd1: ax_r <= scr_q;
                5'd3: acc <= p_sum;                         // (f_x << 15) + u_x AY
                5'd4: vx <= d14;                            // + r_x AX
                5'd5: acc <= p_sum;
                5'd6: vy <= d14;
                5'd7: if (p_ray) acc <= p_sum;
                5'd8: if (p_ray) vz <= d14;
                5'd9: acc <= p_sum;                         // vx^2
                5'd10: acc <= p_sum;                        // + vy^2
                5'd11: acc <= p_sum;                        // + vz^2
                P_MAG: num <= num_fix;
                default: ;
            endcase
        end
        ma <= ma_n;
        mb <= mb_n;
        adda_sel <= (p_ray && ((ps == 5'd2) || (ps == 5'd4) || (ps == 5'd6))) || (ps == 5'd8);
        adda_r <= (ps == 5'd8) ? 36'sd0 : {{5{f_n[15]}}, f_n, 15'd0};
        // stage S
        if (p_valid && (ps == P_WAITS) && !s_valid) begin
            s_ray <= p_ray; s_sqrt <= !p_ray && (p_kind == K_SQRT); s_thr <= p_thr;
            rad <= (!p_ray && (p_kind == K_SQRT)) ? num : acc;
            root <= 18'd0; srem <= 19'd0;
            sx <= vx; sy <= vy; sz <= vz;
        end else if (s_valid && !s_done) begin
            srem <= s_ge2 ? s_diff2[18:0] : s_t2[18:0];
            root <= {root_a[16:0], s_ge2};
            rad <= {rad[31:0], 4'b0000};
        end
        // stage D
        if (s_to_d) begin                               // unit vector: (v << 15) / ln
            d_ray <= s_ray; d_unit <= 1'b1; d_one <= 1'b0; d_thr <= s_thr;
            d_den <= {9'd0, (root == 18'd0) ? 18'd1 : root};
            d_neg <= {sz[17], sy[17], sx[17]};
            rem0 <= {12'd0, mgx[17:3]}; nq0 <= {mgx[2:0], 15'd0};
            rem1 <= {3'd0, mgy[17:3]};  nq1 <= {mgy[2:0], 15'd0};
            rem2 <= {3'd0, mgz[17:3]};  nq2 <= {mgz[2:0], 15'd0};
        end else if (p_to_d) begin
            d_ray <= 1'b0; d_unit <= 1'b0; d_thr <= p_thr;
            d_den <= {vy[8:0], vz};
            d_one <= (ps == P_DGWAIT);
            d_neg <= (ps == P_DGWAIT) ? {2'b00, p_neg} : {3{p_neg}};
            // one quotient |a| / den (the three products of DIV3 follow in D_LOAD)
            rem0 <= {10'd0, num[34:18]}; nq0 <= num[17:0];
            rem1 <= 18'd0; nq1 <= 18'd0; rem2 <= 18'd0; nq2 <= 18'd0;
        end else if (d_valid && (d_st == D_LOAD)) begin
            // |n| * K_i arrive in P steps 18, 19, 20
            if (ps == 5'd18) begin rem0 <= {9'd0, mp[35:18]}; nq0 <= mp[17:0]; end
            if (ps == 5'd19) begin rem1 <= mp[35:18]; nq1 <= mp[17:0]; end
            if (ps == 5'd20) begin rem2 <= mp[35:18]; nq2 <= mp[17:0]; end
        end else if (d_valid && (d_st == D_RUN)) begin
            rem0 <= df0[28] ? t0[26:0] : df0[26:0]; nq0 <= {nq0[16:0], !df0[28]};
            rem1 <= df1[19] ? t1[17:0] : df1[17:0]; nq1 <= {nq1[16:0], !df1[19]};
            rem2 <= df2[19] ? t2[17:0] : df2[17:0]; nq2 <= {nq2[16:0], !df2[19]};
        end
        d_rnz <= {rem2 != 18'd0, rem1 != 18'd0, rem0 != 27'd0};
        // answers
        if (d_rsp) begin
            c_rsp_thr <= d_thr;
            c_rsp_q0 <= fq0;
            c_rsp_q1 <= d_one ? 18'sd0 : fq1;
            c_rsp_q2 <= d_one ? 18'sd0 : fq2;
        end else if (s_rsp) begin
            c_rsp_thr <= s_thr;
            c_rsp_q0 <= root; c_rsp_q1 <= 18'sd0; c_rsp_q2 <= 18'sd0;
        end
        // ray output buffer data: the second entry moves up when the head is taken
        if (push_head) begin
            ob0_x <= fq0[15:0]; ob0_y <= fq1[15:0]; ob0_z <= fq2[15:0];
        end else if (ray_pop) begin
            ob0_x <= ob1_x; ob0_y <= ob1_y; ob0_z <= ob1_z;
        end
        if (ray_push && !push_head) begin
            ob1_x <= fq0[15:0]; ob1_y <= fq1[15:0]; ob1_z <= fq2[15:0];
        end
    end
endmodule
