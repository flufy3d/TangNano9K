// VISTA primary height-field raymarch scheduler (Step 3b).
//
// A ring of N=20 pixel contexts rotates once per clock (one packed 143-bit record per
// stage: stages 1..13 are a block-RAM delay line, stages 14..19 and 0 are flip-flops).
// Stage 0 issues a height request for the context there; the height unit's fixed latency
// H_LAT = 11 (LAT in vista_height.v) places the result on h_rsp_h in cycle C12, when the
// context is at stage 12.  H_LAT is the only place this latency is written down: the
// delay line is H_LAT+2 stages long and the ring H_LAT+9.  The stage numbers below and
// in the signal names are the ones for H_LAT = 11.  The result pipeline:
//   C12 -> 13: capture raw height result (hres13)
//   C13 -> 14: max(h,0), diff = py - hh, below, dh = diff>>1 side regs
//   C14 -> 15: hit -> DONE / stay -> S_STEP; step_low/high side regs (t*7 >> 7)
//   C15 -> 16: clip dh -> step side reg
//   C16 -> 17: t += step, iteration count++; state S_MUL
//   C17 -> 18: three 16x16 signed products dx*nt, dy*nt, dz*nt (MULT18X18)
//   C18 -> 19: new px/py/pz = cam + (product >> 15), gone/56-step -> ACTIVE/DONE
//   C19 -> 0 : DONE offered on res_*; a free slot (EMPTY, or DONE with res_ready)
//              accepts the next ray from ray_* at the same edge.
//
// Bit-exact with model/vista.py::march_primary: px/py/pz signed Q8.8 (18-bit), t Q8.8
// (15-bit), direction Q1.15 signed 16-bit.
module vista_march (
    input  wire               clk,
    input  wire               rst,
    output wire               h_req_valid,
    output wire signed [19:0] h_req_x,
    output wire signed [19:0] h_req_z,
    input  wire               h_rsp_valid,
    input  wire signed [15:0] h_rsp_h,
    input  wire signed [17:0] cam_x,
    input  wire signed [17:0] cam_y,
    input  wire signed [17:0] cam_z,
    input  wire               ray_valid,
    output wire               ray_ready,
    input  wire signed [15:0] ray_dx,
    input  wire signed [15:0] ray_dy,
    input  wire signed [15:0] ray_dz,
    input  wire [14:0]        ray_pix,
    output wire               res_valid,
    input  wire               res_ready,
    output wire               res_hit,
    output wire               res_water,
    output wire [14:0]        res_t,
    output wire signed [17:0] res_px,
    output wire signed [17:0] res_py,
    output wire signed [17:0] res_pz,
    output wire [14:0]        res_pix,
    output wire signed [15:0] res_dx,
    output wire signed [15:0] res_dy,
    output wire signed [15:0] res_dz
);
    // Height-unit latency (LAT in vista_height.v): a request presented at stage 0 in
    // cycle C0 is answered on h_rsp_h in cycle C<H_LAT+1>.  Its registered copy meets
    // the context at stage DLY, the output of the block-RAM delay line.
    localparam integer H_LAT = 11;
    localparam integer DLY   = H_LAT + 2;   // delay line: stage 0 -> stage DLY (13)
    localparam integer N     = DLY + 7;     // ring length (20): DLY + stages 14..19 + stage 0
    localparam [8:0]   RD_LAG = DLY - 1;    // read address distance behind the write pointer
    localparam integer CW = 143;
    localparam [2:0] S_EMPTY  = 3'd0,
                     S_ACTIVE = 3'd1,
                     S_DONE   = 3'd2,
                     S_STEP   = 3'd3,
                     S_MUL    = 3'd4;
    localparam [14:0] TMAX_Q88 = 15'd21760;          // 85 * 256
    localparam signed [17:0] HMAX_Q88 = 18'sd11776;  // 46 * 256
    localparam integer O_ST   = 0,   // 3
                       O_PIX  = 3,   // 15
                       O_DX   = 18,  // 16
                       O_DY   = 34,  // 16
                       O_DZ   = 50,  // 16
                       O_PX   = 66,  // 18
                       O_PY   = 84,  // 18
                       O_PZ   = 102, // 18
                       O_TT   = 120, // 15
                       O_IT   = 135, // 6
                       O_HIT  = 141, // 1
                       O_WAT  = 142; // 1

    // context word (MSB..LSB): water, hit, it[6], t[15], pz[18], py[18], px[18],
    // dz[16], dy[16], dx[16], pix[15], state[3]
    // The DLY-cycle delay from stage 0 to stage 13 lives in a block RAM circular
    // buffer; stages 14..19 and 0 stay in flip-flops.  dvalid masks the state field to
    // EMPTY until the first post-reset write has travelled through the delay line.
    reg [CW-1:0] s0 = 0, s14 = 0, s15 = 0, s16 = 0, s17 = 0, s18 = 0, s19 = 0;
    reg [143:0] dmem [0:511] /* synthesis syn_ramstyle = "block_ram" */;
    reg [143:0] c13_mem = 0;
    reg [8:0] wptr = 0;
    reg [DLY-1:0] dvalid = 0;
    wire [8:0] raddr = wptr - RD_LAG;
    wire [CW-1:0] c13_raw = c13_mem[CW-1:0];
    wire [CW-1:0] c13 = {c13_raw[CW-1:3], dvalid[DLY-1] ? c13_raw[2:0] : 3'b000};
    wire [CW-1:0] c0  = s0;
    wire [CW-1:0] c14 = s14;
    wire [CW-1:0] c15 = s15;
    wire [CW-1:0] c16 = s16;
    wire [CW-1:0] c17 = s17;
    wire [CW-1:0] c18 = s18;
    wire [CW-1:0] c19 = s19;

    wire [2:0] st0  = c0[O_ST +: 3];
    wire [2:0] st13 = c13[O_ST +: 3];
    wire [2:0] st14 = c14[O_ST +: 3];
    wire [2:0] st15 = c15[O_ST +: 3];
    wire [2:0] st16 = c16[O_ST +: 3];
    wire [2:0] st17 = c17[O_ST +: 3];
    wire [2:0] st18 = c18[O_ST +: 3];
    wire [2:0] st19 = c19[O_ST +: 3];

    // ------------------------------------------------------------ stage 0: height request
    assign h_req_valid = (st0 == S_ACTIVE);
    assign h_req_x = {{2{c0[O_PX+17]}}, c0[O_PX +: 18]};
    assign h_req_z = {{2{c0[O_PZ+17]}}, c0[O_PZ +: 18]};

    // ------------------------------------------------------------ side registers
    reg signed [15:0] hres13 = 0;   // raw height result aligned with stage 13
    reg signed [17:0] hh14 = 0;     // max(h,0) aligned with stage 14
    reg act14 = 0, zero14 = 0;
    reg [18:0] dh15 = 0;            // aligned with stage 15
    reg [11:0] slow15 = 0, shigh15 = 0;
    reg [11:0] step16 = 0;          // aligned with stage 16
    reg signed [31:0] prx18 = 0, pry18 = 0, prz18 = 0; // aligned with stage 18

    // ------------------------------------------------------------ stage 13: max(h,0)
    wire signed [17:0] hh13_c = (hres13 > 16'sd0) ? {{2{hres13[15]}}, hres13} : 18'sd0;
    wire zero13_c = (hres13 <= 16'sd0);

    // ------------------------------------------------------------ stage 14: diff + low/high
    wire signed [17:0] py14 = c14[O_PY +: 18];
    wire signed [18:0] diff14_c = {py14[17], py14} - {hh14[17], hh14};
    wire below14_c = (diff14_c <= 19'sd0);
    wire [18:0] dh14_c = {1'b0, diff14_c[18:1]};
    wire [14:0] t14u = c14[O_TT +: 15];
    wire [17:0] t14e = {3'b0, t14u};
    wire [17:0] t7_14 = (t14e << 3) - t14e;         // t * 7
    wire [10:0] t7sh14 = t7_14[17:7];               // floor(t*14 / 256)
    wire [11:0] slow_c = 12'd12 + {5'b0, t14u[14:8]};
    wire [11:0] shigh_c = 12'd154 + {1'b0, t7sh14};

    // ------------------------------------------------------------ stage 15: clip step
    wire [11:0] step_sel15 = (|dh15[18:11]) ? shigh15 :
                             ({1'b0, dh15[10:0]} < slow15) ? slow15 :
                             ({1'b0, dh15[10:0]} > shigh15) ? shigh15 :
                             {1'b0, dh15[10:0]};

    // ------------------------------------------------------------ stage 16: new t
    wire [15:0] nt_sum16 = {1'b0, c16[O_TT +: 15]} + {4'b0, step16};
    wire [14:0] nt16 = nt_sum16[14:0];

    // ------------------------------------------------------------ stage 17: products
    wire signed [15:0] dx17 = c17[O_DX +: 16];
    wire signed [15:0] dy17 = c17[O_DY +: 16];
    wire signed [15:0] dz17 = c17[O_DZ +: 16];
    wire signed [15:0] nt17_s = {1'b0, c17[O_TT +: 15]};
    wire signed [31:0] prx17 = dx17 * nt17_s;
    wire signed [31:0] pry17 = dy17 * nt17_s;
    wire signed [31:0] prz17 = dz17 * nt17_s;

    // ------------------------------------------------------------ stage 18: coordinates
    wire signed [31:0] sx18 = prx18 >>> 15;
    wire signed [31:0] sy18 = pry18 >>> 15;
    wire signed [31:0] sz18 = prz18 >>> 15;
    wire signed [17:0] px18n = cam_x + sx18[17:0];
    wire signed [17:0] py18n = cam_y + sy18[17:0];
    wire signed [17:0] pz18n = cam_z + sz18[17:0];
    wire signed [15:0] dy18 = c18[O_DY +: 16];
    wire gone18 = (c18[O_TT +: 15] > TMAX_Q88) |
                  ((py18n > HMAX_Q88) & (dy18 > 16'sd0));
    wire last18 = (c18[O_IT +: 6] >= 6'd56);

    // ------------------------------------------------------------ stage 19 output / refill
    assign res_valid = (st19 == S_DONE);
    assign res_hit   = c19[O_HIT];
    assign res_water = c19[O_WAT];
    assign res_t     = c19[O_TT +: 15];
    assign res_px    = c19[O_PX +: 18];
    assign res_py    = c19[O_PY +: 18];
    assign res_pz    = c19[O_PZ +: 18];
    assign res_pix   = c19[O_PIX +: 15];
    assign res_dx    = c19[O_DX +: 16];
    assign res_dy    = c19[O_DY +: 16];
    assign res_dz    = c19[O_DZ +: 16];

    wire free19 = (st19 == S_EMPTY) || ((st19 == S_DONE) && res_ready);
    // a new ray only enters a slot that is already empty, so that ray_ready does not depend
    // on res_ready (a handed-over slot is refilled one turn of the ring later)
    wire empty19 = (st19 == S_EMPTY);
    assign ray_ready = empty19;

    // ------------------------------------------------------------ next words
    reg [CW-1:0] w15, w17, w19, w0;
    always @(*) begin
        // stage 15: classify stage 14 result; then S_STEP
        w15 = c14;
        if (act14) begin
            if (below14_c) begin
                w15 = {c14[O_WAT], 1'b1, c14[O_IT +: 6], c14[O_TT +: 15],
                       c14[O_PZ +: 18], hh14, c14[O_PX +: 18],
                       c14[O_DZ +: 16], c14[O_DY +: 16], c14[O_DX +: 16],
                       c14[O_PIX +: 15], S_DONE};
                w15[O_WAT] = zero14;
            end else begin
                w15[O_ST +: 3] = S_STEP;
            end
        end

        // stage 17: new t / iteration count / S_MUL
        w17 = c16;
        if (st16 == S_STEP) begin
            w17[O_ST +: 3] = S_MUL;
            w17[O_TT +: 15] = nt16;
            w17[O_IT +: 6] = c16[O_IT +: 6] + 6'd1;
        end

        // stage 19: land new coordinates / final state
        w19 = c18;
        if (st18 == S_MUL) begin
            w19[O_PX +: 18] = px18n;
            w19[O_PY +: 18] = py18n;
            w19[O_PZ +: 18] = pz18n;
            w19[O_ST +: 3] = (gone18 || last18) ? S_DONE : S_ACTIVE;
        end

        // stage 0: accept a ray into a free slot, or pass the final context on
        w0 = c19;
        if (free19) w0[O_ST +: 3] = S_EMPTY;
        if (empty19 && ray_valid) begin
            w0 = {1'b0, 1'b0, 6'd0, 15'd0, cam_z, cam_y, cam_x,
                  ray_dz, ray_dy, ray_dx, ray_pix, S_ACTIVE};
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            s0 <= 0; s14 <= 0; s15 <= 0; s16 <= 0; s17 <= 0; s18 <= 0; s19 <= 0;
            wptr <= 0; dvalid <= 0;
            hres13 <= 0; hh14 <= 0; act14 <= 0; zero14 <= 0;
            dh15 <= 0; slow15 <= 0; shigh15 <= 0; step16 <= 0;
            prx18 <= 0; pry18 <= 0; prz18 <= 0;
        end else begin
            // DLY-cycle delay line in block RAM
            dmem[wptr] <= {1'b0, c0};
            c13_mem <= dmem[raddr];
            wptr <= wptr + 9'd1;
            dvalid <= {dvalid[DLY-2:0], 1'b1};
            // stages 14..19 and 0
            s14 <= c13;
            s15 <= w15;
            s16 <= c15;
            s17 <= w17;
            s18 <= c17;
            s19 <= w19;
            s0  <= w0;

            // aligned side registers
            hres13 <= h_rsp_h;
            hh14 <= hh13_c;
            act14 <= (st13 == S_ACTIVE);
            zero14 <= zero13_c;
            dh15 <= dh14_c;
            slow15 <= slow_c;
            shigh15 <= shigh_c;
            step16 <= step_sel15;
            prx18 <= prx17; pry18 <= pry17; prz18 <= prz17;
        end
    end

    wire unused_rsp_valid = h_rsp_valid;
endmodule
