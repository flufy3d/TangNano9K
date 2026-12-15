// VISTA primary height-field raymarch scheduler (Step 3b).
//
// A ring of N=19 pixel contexts rotates once per clock (one packed 143-bit record per
// stage, kept in flip-flops).  Stage 0 issues a height request for the context there; the
// height unit's fixed latency places the result in cycle C11, when the context is at
// stage 11.  The result pipeline:
//   C11 -> 12: capture raw height result (hres12)
//   C12 -> 13: max(h,0), diff = py - hh, below, dh = diff>>1 side regs
//   C13 -> 14: hit -> DONE / stay -> S_STEP; step_low/high side regs (t*7 >> 7)
//   C14 -> 15: clip dh -> step side reg
//   C15 -> 16: t += step, iteration count++; state S_MUL
//   C16 -> 17: three 16x16 signed products dx*nt, dy*nt, dz*nt (MULT18X18)
//   C17 -> 18: new px/py/pz = cam + (product >> 15), gone/56-step -> ACTIVE/DONE
//   C18 -> 0 : DONE offered on res_*; a free slot (EMPTY, or DONE with res_ready)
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
    localparam integer N  = 19;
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
    // The 12-cycle delay from stage 0 to stage 12 lives in a block RAM circular
    // buffer; stages 13..18 and 0 stay in flip-flops.
    reg [CW-1:0] s0 = 0, s13 = 0, s14 = 0, s15 = 0, s16 = 0, s17 = 0, s18 = 0;
    reg [143:0] dmem [0:511] /* synthesis syn_ramstyle = "block_ram" */;
    reg [143:0] c12_mem = 0;
    reg [8:0] wptr = 0;
    reg [11:0] dvalid = 0;
    wire [8:0] raddr = wptr - 9'd11;
    wire [CW-1:0] c12_raw = c12_mem[CW-1:0];
    wire [CW-1:0] c12 = {c12_raw[CW-1:3], dvalid[11] ? c12_raw[2:0] : 3'b000};
    wire [CW-1:0] c0  = s0;
    wire [CW-1:0] c13 = s13;
    wire [CW-1:0] c14 = s14;
    wire [CW-1:0] c15 = s15;
    wire [CW-1:0] c16 = s16;
    wire [CW-1:0] c17 = s17;
    wire [CW-1:0] c18 = s18;

    wire [2:0] st0  = c0[O_ST +: 3];
    wire [2:0] st12 = c12[O_ST +: 3];
    wire [2:0] st13 = c13[O_ST +: 3];
    wire [2:0] st14 = c14[O_ST +: 3];
    wire [2:0] st15 = c15[O_ST +: 3];
    wire [2:0] st16 = c16[O_ST +: 3];
    wire [2:0] st17 = c17[O_ST +: 3];
    wire [2:0] st18 = c18[O_ST +: 3];

    // ------------------------------------------------------------ stage 0: height request
    assign h_req_valid = (st0 == S_ACTIVE);
    assign h_req_x = {{2{c0[O_PX+17]}}, c0[O_PX +: 18]};
    assign h_req_z = {{2{c0[O_PZ+17]}}, c0[O_PZ +: 18]};

    // ------------------------------------------------------------ side registers
    reg signed [15:0] hres12 = 0;   // raw height result aligned with stage 12
    reg signed [17:0] hh13 = 0;     // max(h,0) aligned with stage 13
    reg act13 = 0, zero13 = 0;
    reg [18:0] dh14 = 0;            // aligned with stage 14
    reg [11:0] slow14 = 0, shigh14 = 0;
    reg [11:0] step15 = 0;          // aligned with stage 15
    reg signed [31:0] prx17 = 0, pry17 = 0, prz17 = 0; // aligned with stage 17

    // ------------------------------------------------------------ stage 12: max(h,0)
    wire signed [17:0] hh12_c = (hres12 > 16'sd0) ? {{2{hres12[15]}}, hres12} : 18'sd0;
    wire zero12_c = (hres12 <= 16'sd0);

    // ------------------------------------------------------------ stage 13: diff + low/high
    wire signed [17:0] py13 = c13[O_PY +: 18];
    wire signed [18:0] diff13_c = {py13[17], py13} - {hh13[17], hh13};
    wire below13_c = (diff13_c <= 19'sd0);
    wire [18:0] dh13_c = {1'b0, diff13_c[18:1]};
    wire [14:0] t13u = c13[O_TT +: 15];
    wire [17:0] t13e = {3'b0, t13u};
    wire [17:0] t7_13 = (t13e << 3) - t13e;         // t * 7
    wire [10:0] t7sh13 = t7_13[17:7];               // floor(t*14 / 256)
    wire [11:0] slow_c = 12'd12 + {5'b0, t13u[14:8]};
    wire [11:0] shigh_c = 12'd154 + {1'b0, t7sh13};

    // ------------------------------------------------------------ stage 14: clip step
    wire [11:0] step_sel14 = (|dh14[18:11]) ? shigh14 :
                             ({1'b0, dh14[10:0]} < slow14) ? slow14 :
                             ({1'b0, dh14[10:0]} > shigh14) ? shigh14 :
                             {1'b0, dh14[10:0]};

    // ------------------------------------------------------------ stage 15: new t
    wire [15:0] nt_sum15 = {1'b0, c15[O_TT +: 15]} + {4'b0, step15};
    wire [14:0] nt15 = nt_sum15[14:0];

    // ------------------------------------------------------------ stage 16: products
    wire signed [15:0] dx16 = c16[O_DX +: 16];
    wire signed [15:0] dy16 = c16[O_DY +: 16];
    wire signed [15:0] dz16 = c16[O_DZ +: 16];
    wire signed [15:0] nt16_s = {1'b0, c16[O_TT +: 15]};
    wire signed [31:0] prx16 = dx16 * nt16_s;
    wire signed [31:0] pry16 = dy16 * nt16_s;
    wire signed [31:0] prz16 = dz16 * nt16_s;

    // ------------------------------------------------------------ stage 17: coordinates
    wire signed [31:0] sx17 = prx17 >>> 15;
    wire signed [31:0] sy17 = pry17 >>> 15;
    wire signed [31:0] sz17 = prz17 >>> 15;
    wire signed [17:0] px17n = cam_x + sx17[17:0];
    wire signed [17:0] py17n = cam_y + sy17[17:0];
    wire signed [17:0] pz17n = cam_z + sz17[17:0];
    wire signed [15:0] dy17 = c17[O_DY +: 16];
    wire gone17 = (c17[O_TT +: 15] > TMAX_Q88) |
                  ((py17n > HMAX_Q88) & (dy17 > 16'sd0));
    wire last17 = (c17[O_IT +: 6] >= 6'd56);

    // ------------------------------------------------------------ stage 18 output / refill
    assign res_valid = (st18 == S_DONE);
    assign res_hit   = c18[O_HIT];
    assign res_water = c18[O_WAT];
    assign res_t     = c18[O_TT +: 15];
    assign res_px    = c18[O_PX +: 18];
    assign res_py    = c18[O_PY +: 18];
    assign res_pz    = c18[O_PZ +: 18];
    assign res_pix   = c18[O_PIX +: 15];
    assign res_dx    = c18[O_DX +: 16];
    assign res_dy    = c18[O_DY +: 16];
    assign res_dz    = c18[O_DZ +: 16];

    wire free18 = (st18 == S_EMPTY) || ((st18 == S_DONE) && res_ready);
    assign ray_ready = free18;

    // ------------------------------------------------------------ next words
    reg [CW-1:0] w14, w16, w18, w0;
    always @(*) begin
        // stage 14: classify stage 13 result; then S_STEP
        w14 = c13;
        if (act13) begin
            if (below13_c) begin
                w14 = {c13[O_WAT], 1'b1, c13[O_IT +: 6], c13[O_TT +: 15],
                       c13[O_PZ +: 18], hh13, c13[O_PX +: 18],
                       c13[O_DZ +: 16], c13[O_DY +: 16], c13[O_DX +: 16],
                       c13[O_PIX +: 15], S_DONE};
                w14[O_WAT] = zero13;
            end else begin
                w14[O_ST +: 3] = S_STEP;
            end
        end

        // stage 16: new t / iteration count / S_MUL
        w16 = c15;
        if (st15 == S_STEP) begin
            w16[O_ST +: 3] = S_MUL;
            w16[O_TT +: 15] = nt15;
            w16[O_IT +: 6] = c15[O_IT +: 6] + 6'd1;
        end

        // stage 18: land new coordinates / final state
        w18 = c17;
        if (st17 == S_MUL) begin
            w18[O_PX +: 18] = px17n;
            w18[O_PY +: 18] = py17n;
            w18[O_PZ +: 18] = pz17n;
            w18[O_ST +: 3] = (gone17 || last17) ? S_DONE : S_ACTIVE;
        end

        // stage 0: accept a ray into a free slot, or pass the final context on
        w0 = c18;
        if (free18) begin
            w0[O_ST +: 3] = S_EMPTY;
            if (ray_valid) begin
                w0 = {1'b0, 1'b0, 6'd0, 15'd0, cam_z, cam_y, cam_x,
                      ray_dz, ray_dy, ray_dx, ray_pix, S_ACTIVE};
            end
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            s0 <= 0; s13 <= 0; s14 <= 0; s15 <= 0; s16 <= 0; s17 <= 0; s18 <= 0;
            wptr <= 0; dvalid <= 0;
            hres12 <= 0; hh13 <= 0; act13 <= 0; zero13 <= 0;
            dh14 <= 0; slow14 <= 0; shigh14 <= 0; step15 <= 0;
            prx17 <= 0; pry17 <= 0; prz17 <= 0;
        end else begin
            // 12-cycle delay line in block RAM
            dmem[wptr] <= {1'b0, c0};
            c12_mem <= dmem[raddr];
            wptr <= wptr + 9'd1;
            dvalid <= {dvalid[10:0], 1'b1};
            // stages 13..18 and 0
            s13 <= c12;
            s14 <= w14;
            s15 <= c14;
            s16 <= w16;
            s17 <= c16;
            s18 <= w18;
            s0  <= w0;

            // aligned side registers
            hres12 <= h_rsp_h;
            hh13 <= hh12_c;
            act13 <= (st12 == S_ACTIVE);
            zero13 <= zero12_c;
            dh14 <= dh13_c;
            slow14 <= slow_c;
            shigh14 <= shigh_c;
            step15 <= step_sel14;
            prx17 <= prx16; pry17 <= pry16; prz17 <= prz16;
        end
    end

    wire unused_rsp_valid = h_rsp_valid;
endmodule
