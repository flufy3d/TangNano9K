// VISTA terrain height unit: bit-exact model/vista.py::World.height, one height per clock.
//
// 5 parallel noise lanes (II=1) share 8 replicated 16-bit VAL pair tables (15 read ports)
// and 5 replicated 9-bit SST tables (10 read ports).  The smoothstep table contents are
// generated at boot by vista_sst_loader (bit-serial arithmetic, no ROM).  VAL pairs are
// loaded through val_we/val_waddr/val_wdata.
//
// Pipeline (one input per clock; output valid appears in cycle C11 after the E0 sample,
// i.e. LAT = 11 below.  vista_march.v aligns its context ring to this latency through
// its H_LAT constant, which must be kept equal to LAT):
//   E0: stage-0 x/z
//   E1..E5: lanes (coordinates, three table reads, pair differences, 3 interpolations
//       each)
//   E6: n1/n2 and ridge distances m = 255-|2n-255|
//   E7: base partial products n1*169, n2*87; ridge squares
//   E8: base = (p1+p2)>>8; rr = (r1*128 + r2*79 + r3*49)>>8
//   E9: base term ((base-120)*17)>>1; mask = sstep(base,107,163) via 57-entry case;
//       delay rr
//   E10: product (mask*rr)>>8 (one MULT9X9 between fabric registers)
//   E11: h = base_term + ((prod>>8)*35) - 205 -> out_h
module vista_height #(
    parameter integer TW = 12
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    input  wire signed [19:0] in_x,
    input  wire signed [19:0] in_z,
    input  wire [TW-1:0]      in_tag,
    output wire               out_valid,
    output reg  signed [15:0] out_h = 0,
    output wire [TW-1:0]      out_tag,
    // the same valid / tag one clock before out_valid (lets a client register the strobe)
    output wire               pre_valid,
    output wire [TW-1:0]      pre_tag,
    // VAL pair table load (64 entries, entry a = {VAL[a+1], VAL[a]})
    input  wire               val_we,
    input  wire [5:0]         val_waddr,
    input  wire [15:0]        val_wdata,
    output wire               sst_ready,
    // SST loader write bus shared with the shading noise engine's weight table copy
    output wire               sst_we_o,
    output wire [8:0]         sst_waddr_o,
    output wire [8:0]         sst_wdata_o,
    // spare 16th read port of the replicated VAL pair table (shading noise engine)
    input  wire [5:0]         aux_addr,
    output wire [15:0]        aux_pair
);
    localparam integer SW = 5;   // 5 lanes
    localparam integer LAT = 11; // out_valid/out_h/out_tag appear in cycle C<LAT> (edge E<LAT>)

    // ------------------------------------------------------------ SST table init loader
    wire       sst_we;
    wire [8:0] sst_waddr;
    wire [8:0] sst_wdata;
    assign sst_we_o = sst_we;
    assign sst_waddr_o = sst_waddr;
    assign sst_wdata_o = sst_wdata;
    vista_sst_loader u_sst_load (
        .clk(clk), .rst(rst), .we(sst_we), .waddr(sst_waddr), .wdata(sst_wdata),
        .ready(sst_ready)
    );

    // ------------------------------------------------------------ stage 0 input registers
    reg signed [19:0] x0 = 0, z0 = 0;
    reg [LAT:0] vp = 0;
    reg [TW-1:0] tag_p [0:LAT];
    integer ti;
    always @(posedge clk) begin
        if (rst) begin
            x0 <= 0; z0 <= 0; vp <= 0;
            for (ti = 0; ti <= LAT; ti = ti + 1) tag_p[ti] <= 0;
        end else begin
            x0 <= in_x;
            z0 <= in_z;
            vp[0] <= in_valid;
            tag_p[0] <= in_tag;
            for (ti = 1; ti <= LAT; ti = ti + 1) begin
                vp[ti] <= vp[ti-1];
                tag_p[ti] <= tag_p[ti-1];
            end
        end
    end

    // ------------------------------------------------------------ table read buses
    wire [16*9-1:0]  pair_raddr;
    wire [16*16-1:0] pair_rdata;
    wire [10*9-1:0]  sst_raddr;
    wire [10*9-1:0]  sst_rdata;

    // per-lane read addresses and noise results
    wire [SW*6-1:0] l_tz_a, l_h0_a, l_h1_a;
    wire [SW*8-1:0] l_wx_a, l_wz_a;
    wire [SW*8-1:0] l_n;

    // ------------------------------------------------------------ 5 noise lanes
    vista_noise_lane #(.K(5), .OX(3),  .OZ(7)) u_l0 (
        .clk(clk), .rst(rst), .x0(x0), .z0(z0),
        .val_tz_a(l_tz_a[0*6 +: 6]), .val_h0_a(l_h0_a[0*6 +: 6]), .val_h1_a(l_h1_a[0*6 +: 6]),
        .val_tz_q(pair_rdata[0*16 +: 16]), .val_h0_q(pair_rdata[1*16 +: 16]), .val_h1_q(pair_rdata[2*16 +: 16]),
        .sst_wx_a(l_wx_a[0*8 +: 8]), .sst_wz_a(l_wz_a[0*8 +: 8]),
        .sst_wx_q(sst_rdata[0*9 +: 9]), .sst_wz_q(sst_rdata[1*9 +: 9]),
        .out_n(l_n[0*8 +: 8])
    );
    vista_noise_lane #(.K(4), .OX(11), .OZ(2)) u_l1 (
        .clk(clk), .rst(rst), .x0(x0), .z0(z0),
        .val_tz_a(l_tz_a[1*6 +: 6]), .val_h0_a(l_h0_a[1*6 +: 6]), .val_h1_a(l_h1_a[1*6 +: 6]),
        .val_tz_q(pair_rdata[3*16 +: 16]), .val_h0_q(pair_rdata[4*16 +: 16]), .val_h1_q(pair_rdata[5*16 +: 16]),
        .sst_wx_a(l_wx_a[1*8 +: 8]), .sst_wz_a(l_wz_a[1*8 +: 8]),
        .sst_wx_q(sst_rdata[2*9 +: 9]), .sst_wz_q(sst_rdata[3*9 +: 9]),
        .out_n(l_n[1*8 +: 8])
    );
    vista_noise_lane #(.K(4), .OX(17), .OZ(4)) u_l2 (
        .clk(clk), .rst(rst), .x0(x0), .z0(z0),
        .val_tz_a(l_tz_a[2*6 +: 6]), .val_h0_a(l_h0_a[2*6 +: 6]), .val_h1_a(l_h1_a[2*6 +: 6]),
        .val_tz_q(pair_rdata[6*16 +: 16]), .val_h0_q(pair_rdata[7*16 +: 16]), .val_h1_q(pair_rdata[8*16 +: 16]),
        .sst_wx_a(l_wx_a[2*8 +: 8]), .sst_wz_a(l_wz_a[2*8 +: 8]),
        .sst_wx_q(sst_rdata[4*9 +: 9]), .sst_wz_q(sst_rdata[5*9 +: 9]),
        .out_n(l_n[2*8 +: 8])
    );
    vista_noise_lane #(.K(3), .OX(9),  .OZ(23)) u_l3 (
        .clk(clk), .rst(rst), .x0(x0), .z0(z0),
        .val_tz_a(l_tz_a[3*6 +: 6]), .val_h0_a(l_h0_a[3*6 +: 6]), .val_h1_a(l_h1_a[3*6 +: 6]),
        .val_tz_q(pair_rdata[9*16 +: 16]), .val_h0_q(pair_rdata[10*16 +: 16]), .val_h1_q(pair_rdata[11*16 +: 16]),
        .sst_wx_a(l_wx_a[3*8 +: 8]), .sst_wz_a(l_wz_a[3*8 +: 8]),
        .sst_wx_q(sst_rdata[6*9 +: 9]), .sst_wz_q(sst_rdata[7*9 +: 9]),
        .out_n(l_n[3*8 +: 8])
    );
    vista_noise_lane #(.K(2), .OX(29), .OZ(1)) u_l4 (
        .clk(clk), .rst(rst), .x0(x0), .z0(z0),
        .val_tz_a(l_tz_a[4*6 +: 6]), .val_h0_a(l_h0_a[4*6 +: 6]), .val_h1_a(l_h1_a[4*6 +: 6]),
        .val_tz_q(pair_rdata[12*16 +: 16]), .val_h0_q(pair_rdata[13*16 +: 16]), .val_h1_q(pair_rdata[14*16 +: 16]),
        .sst_wx_a(l_wx_a[4*8 +: 8]), .sst_wz_a(l_wz_a[4*8 +: 8]),
        .sst_wx_q(sst_rdata[8*9 +: 9]), .sst_wz_q(sst_rdata[9*9 +: 9]),
        .out_n(l_n[4*8 +: 8])
    );

    // ------------------------------------------------------------ replicated tables
    genvar gl;
    generate
        for (gl = 0; gl < 5; gl = gl + 1) begin : g_map
            // pair ports: 3 per lane (TZ, H0, H1); port 15 unused
            assign pair_raddr[(3*gl+0)*9 +: 9] = {3'b0, l_tz_a[gl*6 +: 6]};
            assign pair_raddr[(3*gl+1)*9 +: 9] = {3'b0, l_h0_a[gl*6 +: 6]};
            assign pair_raddr[(3*gl+2)*9 +: 9] = {3'b0, l_h1_a[gl*6 +: 6]};
            // sst ports: 2 per lane (weight x, weight z)
            assign sst_raddr[(2*gl+0)*9 +: 9] = {1'b0, l_wx_a[gl*8 +: 8]};
            assign sst_raddr[(2*gl+1)*9 +: 9] = {1'b0, l_wz_a[gl*8 +: 8]};
        end
    endgenerate
    assign pair_raddr[15*9 +: 9] = {3'b0, aux_addr};
    assign aux_pair = pair_rdata[15*16 +: 16];

    vista_pair_tbl u_pair (
        .clk(clk), .we(val_we), .waddr(val_waddr), .wdata(val_wdata),
        .raddr(pair_raddr), .rdata(pair_rdata)
    );
    vista_sst_tbl u_sst (
        .clk(clk), .we(sst_we), .waddr(sst_waddr), .wdata(sst_wdata),
        .raddr(sst_raddr), .rdata(sst_rdata)
    );

    // ------------------------------------------------------------ height combiner
    wire [7:0] n1 = l_n[0*8 +: 8];
    wire [7:0] n2 = l_n[1*8 +: 8];
    wire [7:0] nr1 = l_n[2*8 +: 8];
    wire [7:0] nr2 = l_n[3*8 +: 8];
    wire [7:0] nr3 = l_n[4*8 +: 8];

    function [7:0] ridge_m;
        input [7:0] n;
        reg [8:0] n2x, ab;
        begin
            n2x = {n, 1'b0};
            ab = (n2x >= 9'd255) ? (n2x - 9'd255) : (9'd255 - n2x);
            ridge_m = (9'd255 - ab) & 8'hFF;
        end
    endfunction

    // sstep(base,107,163) for base = 107..163, indexed by d = clamp(base-107,0,56).
    // Values are SST[floor(d*256/56)] from model/vista.py (d=55,56 -> 256).
    function [8:0] sstep_mask;
        input [5:0] d;
        begin
            case (d)
                6'd0:  sstep_mask = 9'd0;
                6'd1:  sstep_mask = 9'd0;
                6'd2:  sstep_mask = 9'd1;
                6'd3:  sstep_mask = 9'd2;
                6'd4:  sstep_mask = 9'd4;
                6'd5:  sstep_mask = 9'd5;
                6'd6:  sstep_mask = 9'd8;
                6'd7:  sstep_mask = 9'd11;
                6'd8:  sstep_mask = 9'd14;
                6'd9:  sstep_mask = 9'd18;
                6'd10: sstep_mask = 9'd21;
                6'd11: sstep_mask = 9'd25;
                6'd12: sstep_mask = 9'd29;
                6'd13: sstep_mask = 9'd35;
                6'd14: sstep_mask = 9'd40;
                6'd15: sstep_mask = 9'd45;
                6'd16: sstep_mask = 9'd51;
                6'd17: sstep_mask = 9'd56;
                6'd18: sstep_mask = 9'd62;
                6'd19: sstep_mask = 9'd67;
                6'd20: sstep_mask = 9'd74;
                6'd21: sstep_mask = 9'd81;
                6'd22: sstep_mask = 9'd87;
                6'd23: sstep_mask = 9'd94;
                6'd24: sstep_mask = 9'd100;
                6'd25: sstep_mask = 9'd107;
                6'd26: sstep_mask = 9'd113;
                6'd27: sstep_mask = 9'd121;
                6'd28: sstep_mask = 9'd128;
                6'd29: sstep_mask = 9'd134;
                6'd30: sstep_mask = 9'd141;
                6'd31: sstep_mask = 9'd147;
                6'd32: sstep_mask = 9'd155;
                6'd33: sstep_mask = 9'd161;
                6'd34: sstep_mask = 9'd168;
                6'd35: sstep_mask = 9'd175;
                6'd36: sstep_mask = 9'd181;
                6'd37: sstep_mask = 9'd187;
                6'd38: sstep_mask = 9'd193;
                6'd39: sstep_mask = 9'd199;
                6'd40: sstep_mask = 9'd204;
                6'd41: sstep_mask = 9'd210;
                6'd42: sstep_mask = 9'd216;
                6'd43: sstep_mask = 9'd220;
                6'd44: sstep_mask = 9'd226;
                6'd45: sstep_mask = 9'd230;
                6'd46: sstep_mask = 9'd234;
                6'd47: sstep_mask = 9'd238;
                6'd48: sstep_mask = 9'd242;
                6'd49: sstep_mask = 9'd245;
                6'd50: sstep_mask = 9'd247;
                6'd51: sstep_mask = 9'd250;
                6'd52: sstep_mask = 9'd252;
                6'd53: sstep_mask = 9'd254;
                6'd54: sstep_mask = 9'd255;
                6'd55: sstep_mask = 9'd256;
                default: sstep_mask = 9'd256;
            endcase
        end
    endfunction

    // ---- E6 registers: inputs to the base and ridge chains
    reg [7:0] n1_6 = 0, n2_6 = 0;
    reg [7:0] m6_1 = 0, m6_2 = 0, m6_3 = 0;
    reg [6:0] hl6_1 = 0, hl6_2 = 0, hl6_3 = 0;

    // ---- C6 combinational: base partials and ridge squares (shift-add logic, no DSP)
    wire [15:0] n1e = {8'b0, n1_6};
    wire [15:0] n2e = {8'b0, n2_6};
    wire [15:0] pb1_a = (n1e << 7) + (n1e << 5);
    wire [15:0] pb1_b = (n1e << 3) + n1e;
    wire [15:0] pb2_a = (n2e << 6) + (n2e << 4);
    wire [15:0] pb2_b = (n2e << 2) + (n2e << 1) + n2e;
    wire [15:0] pb1_c = pb1_a + pb1_b;
    wire [15:0] pb2_c = pb2_a + pb2_b;

    // 8x8 unsigned multipliers built from radix-4 partial products in explicit add
    // trees (logic only, no DSP): used for the three ridge squares and mask*rr so
    // that their 4 MULT9X9 slots are freed for the shading multipliers.
    function [9:0] digit_mul;
        input [1:0] dg;
        input [7:0] a;
        input [9:0] a3;
        begin
            case (dg)
                2'd0: digit_mul = 10'd0;
                2'd1: digit_mul = {2'b0, a};
                2'd2: digit_mul = {1'b0, a, 1'b0};
                default: digit_mul = a3;
            endcase
        end
    endfunction
    function [15:0] mul8u;
        input [7:0] a;
        input [7:0] b;
        reg [9:0] a3, d0, d1, d2, d3;
        reg [15:0] s01, s23;
        begin
            a3 = {2'b0, a} + {1'b0, a, 1'b0};
            d0 = digit_mul(b[1:0], a, a3);
            d1 = digit_mul(b[3:2], a, a3);
            d2 = digit_mul(b[5:4], a, a3);
            d3 = digit_mul(b[7:6], a, a3);
            s01 = {6'b0, d0} + {4'b0, d1, 2'b0};
            s23 = {2'b0, d2, 4'b0} + {d3, 6'b0};
            mul8u = s01 + s23;
        end
    endfunction
    function [15:0] mul9u8;
        input [8:0] a;
        input [7:0] b;
        reg [9:0] a3, d0, d1, d2, d3;
        reg [15:0] a_lo, s01, s23, s0123;
        begin
            // a is 0..256 (mask9); low 8 bits and bit8 handled as separate term
            a3 = {2'b0, a[7:0]} + {1'b0, a[7:0], 1'b0};
            d0 = digit_mul(b[1:0], a[7:0], a3);
            d1 = digit_mul(b[3:2], a[7:0], a3);
            d2 = digit_mul(b[5:4], a[7:0], a3);
            d3 = digit_mul(b[7:6], a[7:0], a3);
            a_lo = a[8] ? {b[7:0], 8'b0} : 16'd0;
            s01 = {6'b0, d0} + {4'b0, d1, 2'b0};
            s23 = {2'b0, d2, 4'b0} + {d3, 6'b0};
            s0123 = s01 + s23;
            mul9u8 = s0123 + a_lo;
        end
    endfunction
    function [5:0] sq3;
        input [2:0] h;
        begin
            case (h)
                3'd0: sq3 = 6'd0;   3'd1: sq3 = 6'd1;
                3'd2: sq3 = 6'd4;   3'd3: sq3 = 6'd9;
                3'd4: sq3 = 6'd16;  3'd5: sq3 = 6'd25;
                3'd6: sq3 = 6'd36;  default: sq3 = 6'd49;
            endcase
        end
    endfunction
    function [7:0] sq4;
        input [3:0] l;
        begin
            case (l)
                4'd0: sq4 = 8'd0;    4'd1: sq4 = 8'd1;
                4'd2: sq4 = 8'd4;    4'd3: sq4 = 8'd9;
                4'd4: sq4 = 8'd16;   4'd5: sq4 = 8'd25;
                4'd6: sq4 = 8'd36;   4'd7: sq4 = 8'd49;
                4'd8: sq4 = 8'd64;   4'd9: sq4 = 8'd81;
                4'd10: sq4 = 8'd100; 4'd11: sq4 = 8'd121;
                4'd12: sq4 = 8'd144; 4'd13: sq4 = 8'd169;
                4'd14: sq4 = 8'd196; default: sq4 = 8'd225;
            endcase
        end
    endfunction
    // ridge_m() always produces an even value m=2a, and only (m*m)>>8 is
    // needed: (m*m)>>8 == (a*a)>>6.  Split a = 16H + L (H 3-bit, L 4-bit):
    // 4H^2 + ((32HL + L^2) >> 6).
    // The square is split over two stages: sq_hl() runs in E6 right behind ridge_m(), the
    // two additions of sq_hi() in E7.
    function [6:0] sq_hl;          // H * L (3-bit x 4-bit)
        input [7:0] m;
        reg [2:0] h;
        reg [3:0] l;
        begin
            h = m[7:5];
            l = m[4:1];
            sq_hl = ({3'b0, l} & {7{h[0]}}) +
                    ({2'b0, l, 1'b0} & {7{h[1]}}) +
                    ({1'b0, l, 2'b0} & {7{h[2]}});
        end
    endfunction
    function [7:0] sq_hi;          // 4H^2 + ((32HL + L^2) >> 6)
        input [6:0] hl;
        input [2:0] h;
        input [3:0] l;
        reg [11:0] t;
        begin
            t = {hl, 5'b0} + {4'b0, sq4(l)};
            sq_hi = {sq3(h), 2'b00} + {2'b0, t[11:6]};
        end
    endfunction
    wire [7:0] rm1 = ridge_m(nr1);
    wire [7:0] rm2 = ridge_m(nr2);
    wire [7:0] rm3 = ridge_m(nr3);
    wire [7:0] sqh1 = sq_hi(hl6_1, m6_1[7:5], m6_1[4:1]);
    wire [7:0] sqh2 = sq_hi(hl6_2, m6_2[7:5], m6_2[4:1]);
    wire [7:0] sqh3 = sq_hi(hl6_3, m6_3[7:5], m6_3[4:1]);

    // ---- E7 registers
    reg [15:0] pb1_7 = 0, pb2_7 = 0;
    reg [7:0] r1_7 = 0, r2_7 = 0, r3_7 = 0;

    // ---- C7 combinational: base and weighted ridge mix
    wire [16:0] base_sum = {1'b0, pb1_7} + {1'b0, pb2_7};
    wire [7:0]  base_c = base_sum[15:8];

    wire [15:0] r1e = {8'b0, r1_7};
    wire [15:0] r2e = {8'b0, r2_7};
    wire [15:0] r3e = {8'b0, r3_7};
    wire [15:0] pr1 = r1e << 7;                                   // *128
    wire [15:0] pr2 = ((r2e << 6) + (r2e << 4)) - r2e;            // *79
    wire [15:0] pr3 = ((r3e << 5) + (r3e << 4)) + r3e;            // *49
    wire [16:0] rr_sum_ab = {1'b0, pr1} + {1'b0, pr2};
    wire [16:0] rr_sum = rr_sum_ab + {1'b0, pr3};
    wire [7:0]  rr_c = rr_sum[15:8];

    // ---- E8 registers
    reg [7:0] base8 = 0, rr8 = 0;

    // ---- C8: base term and sstep mask; delay rr
    wire signed [8:0] bm = $signed({1'b0, base8}) - 9'sd120;
    wire signed [12:0] bm_e = {{4{bm[8]}}, bm};
    wire signed [12:0] bm17 = (bm_e <<< 4) + bm_e;
    wire signed [12:0] bt_c = bm17 >>> 1;

    wire [5:0] d_c = (base8 <= 8'd107) ? 6'd0 :
                     (base8 >= 8'd163) ? 6'd56 : (base8 - 8'd107);
    wire [8:0] mask_c = sstep_mask(d_c);

    // ---- E9 registers
    // mask9/rr9 are the operands of the mask*rr MULT9X9 and prod10 takes its product.
    // syn_preserve keeps all three in fabric; otherwise they are packed into the DSP's
    // A/B/output registers, which puts a DSP route on both the C8 mask logic and the
    // C10 final fold.
    reg signed [12:0] bt9 = 0;
    reg [8:0] mask9 = 0 /* synthesis syn_preserve = 1 */;
    reg [7:0] rr9 = 0 /* synthesis syn_preserve = 1 */;

    // ---- C9: mask*rr (0..256 times 0..255 fits 16 bits; one MULT9X9)
    wire [15:0] prod_lo = mask9 * rr9;

    // ---- E10 registers
    reg [7:0] prod10 = 0 /* synthesis syn_preserve = 1 */;       // (mask*rr) >> 8
    reg signed [12:0] bt10 = 0;

    // ---- C10: final fold
    wire [8:0]  prod_sh = {1'b0, prod10};
    wire [15:0] p8e = {7'b0, prod_sh};
    wire [15:0] sc_a = (p8e << 5) + (p8e << 1);
    wire [15:0] scaled = sc_a + p8e;                              // *35
    wire signed [15:0] bt_ext = {{3{bt10[12]}}, bt10};
    wire signed [15:0] scaled_s = $signed(scaled);
    wire signed [15:0] h_c = bt_ext + scaled_s - 16'sd205;

    always @(posedge clk) begin
        if (rst) begin
            n1_6 <= 0; n2_6 <= 0; m6_1 <= 0; m6_2 <= 0; m6_3 <= 0; hl6_1 <= 0; hl6_2 <= 0; hl6_3 <= 0;
            pb1_7 <= 0; pb2_7 <= 0; r1_7 <= 0; r2_7 <= 0; r3_7 <= 0;
            base8 <= 0; rr8 <= 0;
            bt9 <= 0; mask9 <= 0; rr9 <= 0;
            prod10 <= 0; bt10 <= 0; out_h <= 0;
        end else begin
            // E6
            n1_6 <= n1;
            n2_6 <= n2;
            m6_1 <= rm1;
            m6_2 <= rm2;
            m6_3 <= rm3;
            hl6_1 <= sq_hl(rm1);
            hl6_2 <= sq_hl(rm2);
            hl6_3 <= sq_hl(rm3);
            // E7
            pb1_7 <= pb1_c;
            pb2_7 <= pb2_c;
            r1_7  <= sqh1;
            r2_7  <= sqh2;
            r3_7  <= sqh3;
            // E8
            base8 <= base_c;
            rr8   <= rr_c;
            // E9
            bt9   <= bt_c;
            mask9 <= mask_c;
            rr9   <= rr8;
            // E10
            prod10 <= prod_lo[15:8];
            bt10   <= bt9;
            // E11
            out_h <= h_c;
        end
    end

    assign out_valid = vp[LAT];
    assign out_tag   = tag_p[LAT];
    assign pre_valid = vp[LAT-1];
    assign pre_tag   = tag_p[LAT-1];
endmodule
