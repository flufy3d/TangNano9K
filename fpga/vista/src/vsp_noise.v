// VSP value-noise unit: model/vista.py::noise2 for one request at a time, bit exact.
//
//   req_cfg 0..11  (k, ox, oz) of model/vsp.py NOISE_CFG:  n = noise2(x, z, k, VAL, ox, oz)
//   req_cfg 15     n = VAL[z & 63]
//
// Timing contract (the shading processor has no handshake on the answer): a request
// accepted in clock C (req_valid && req_ready) is answered with rsp_valid in clock C + 9,
// always.  A new request can be accepted 4 clocks after the previous one.
//
// Stages (s = clocks after the accept clock):
//   s1  cell coordinates; pair read at iz, weight read at fx
//   s2  {tz1,tz0} arrive: pair read at ix + tz0, weight read at fz; wx
//   s3  {h10,h00} arrive: pair read at ix + tz1; dh0 -> multiplier; wz
//   s4  {h11,h01} arrive: dh0 * wx; dh1 -> multiplier
//   s5  a = h00 + (p0 >> 8); dh1 * wx
//   s6  b = h01 + (p1 >> 8); (b - a) -> multiplier
//   s7  (b - a) * wz
//   s8  n = a + (p2 >> 8)
//   s9  rsp_valid
// The VAL pair table entry a is {VAL[(a+1) & 63], VAL[a]}; SST[k] is at sst_addr 1024 + k.
module vsp_noise (
    input  wire               clk,
    input  wire               rst,
    input  wire               req_valid,
    output wire               req_ready,
    input  wire [2:0]         req_thr,
    input  wire [3:0]         req_cfg,
    input  wire signed [19:0] req_x,
    input  wire signed [19:0] req_z,
    output reg                rsp_valid = 0,
    output reg  [2:0]         rsp_thr = 0,
    output reg  [7:0]         rsp_n = 0,
    output wire [5:0]         pair_addr,
    input  wire [15:0]        pair_q,
    output wire [10:0]        sst_addr,
    input  wire [8:0]         sst_q
);
    // request in stage s
    reg [8:1] v = 0;
    assign req_ready = !(v[1] | v[2] | v[3]);
    wire acc = req_valid && req_ready;

    // ------------------------------------------------------------ s0 -> s1: request register
    reg signed [19:0] x_r = 0, z_r = 0;
    reg [3:0] cfg_r = 0;
    reg [2:0] thr_a = 0, thr_b = 0;
    reg [1:0] k_c;
    reg [5:0] ox_c, oz_c;
    always @(*) begin
        case (cfg_r)
            4'd0:  begin k_c = 2'd3; ox_c = 6'd13; oz_c = 6'd27; end
            4'd1:  begin k_c = 2'd1; ox_c = 6'd2;  oz_c = 6'd3;  end
            4'd2:  begin k_c = 2'd1; ox_c = 6'd4;  oz_c = 6'd6;  end
            4'd3:  begin k_c = 2'd1; ox_c = 6'd14; oz_c = 6'd8;  end
            4'd4:  begin k_c = 2'd0; ox_c = 6'd3;  oz_c = 6'd11; end
            4'd5:  begin k_c = 2'd0; ox_c = 6'd9;  oz_c = 6'd2;  end
            4'd6:  begin k_c = 2'd0; ox_c = 6'd15; oz_c = 6'd23; end
            4'd7:  begin k_c = 2'd0; ox_c = 6'd5;  oz_c = 6'd5;  end
            4'd8:  begin k_c = 2'd0; ox_c = 6'd4;  oz_c = 6'd9;  end
            4'd9:  begin k_c = 2'd0; ox_c = 6'd19; oz_c = 6'd3;  end
            4'd10: begin k_c = 2'd0; ox_c = 6'd22; oz_c = 6'd17; end
            4'd11: begin k_c = 2'd0; ox_c = 6'd7;  oz_c = 6'd15; end
            default: begin k_c = 2'd0; ox_c = 6'd0; oz_c = 6'd0; end      // 15: plain VAL[z]
        endcase
    end
    // (x >> k): cell fraction = bits [7:0], cell number = bits [13:8] + offset
    wire [13:0] xs = (k_c == 2'd3) ? x_r[16:3] : (k_c == 2'd1) ? x_r[14:1] : x_r[13:0];
    wire [13:0] zs = (k_c == 2'd3) ? z_r[16:3] : (k_c == 2'd1) ? z_r[14:1] : z_r[13:0];
    wire [5:0] ix_c = xs[13:8] + ox_c;
    wire [5:0] iz_c = zs[13:8] + oz_c;
    wire       is15_c = (cfg_r == 4'd15);

    // ------------------------------------------------------------ s1 .. s3: table reads
    reg [5:0] ix_r = 0;
    reg [7:0] fz_r = 0;
    reg [7:0] tz1_r = 0;
    reg       is15_2 = 0, is15_3 = 0, is15_4 = 0, is15_5 = 0, is15_6 = 0;
    wire [5:0] h0_a = ix_r + pair_q[5:0];
    wire [5:0] h1_a = ix_r + tz1_r[5:0];
    assign pair_addr = v[1] ? (is15_c ? z_r[5:0] : iz_c) : (v[2] ? h0_a : h1_a);
    assign sst_addr = {3'b100, v[1] ? xs[7:0] : fz_r};
    wire [7:0] w_cl = sst_q[8] ? 8'd255 : sst_q[7:0];

    // ------------------------------------------------------------ interpolation
    reg [7:0] wx_r = 0, wz_r = 0, v15_r = 0;
    reg [7:0] h00_r = 0, h01_r = 0;
    reg signed [9:0] a_r = 0;
    reg signed [17:0] ma = 0 /* synthesis syn_preserve = 1 */;
    reg signed [17:0] mb = 0 /* synthesis syn_preserve = 1 */;
    wire signed [35:0] p;
    vista_mult18r u_mul (.clk(clk), .a(ma), .b(mb), .p(p));
    wire signed [8:0] dh_c = $signed({1'b0, pair_q[15:8]}) - $signed({1'b0, pair_q[7:0]});
    wire signed [9:0] ps = p[17:8];                      // (product >>> 8), 10 bits
    wire signed [9:0] a_c = $signed({2'b00, h00_r}) + ps;
    wire signed [9:0] b_c = $signed({2'b00, h01_r}) + ps;
    wire signed [9:0] dab_c = b_c - a_r;
    wire signed [9:0] n_c = a_r + ps;

    always @(posedge clk) begin
        if (rst) begin
            v <= 0; rsp_valid <= 1'b0;
        end else begin
            v <= {v[7:1], acc};
            rsp_valid <= v[8];
        end
        if (acc) begin
            x_r <= req_x; z_r <= req_z; cfg_r <= req_cfg; thr_a <= req_thr;
        end
        if (v[1]) begin                       // end of s1
            ix_r <= ix_c;
            fz_r <= is15_c ? 8'd0 : zs[7:0];
            is15_2 <= is15_c;
        end
        if (v[2]) begin                       // end of s2: {tz1, tz0}, SST[fx]
            tz1_r <= pair_q[15:8];
            wx_r <= w_cl;
            v15_r <= pair_q[7:0];
            is15_3 <= is15_2;
        end
        if (v[3]) begin                       // end of s3: {h10, h00}, SST[fz]
            h00_r <= pair_q[7:0];
            wz_r <= w_cl;
            ma <= {{9{dh_c[8]}}, dh_c};
            mb <= {10'd0, wx_r};
            is15_4 <= is15_3;
        end
        if (v[4]) begin                       // end of s4: {h11, h01}
            h01_r <= pair_q[7:0];
            ma <= {{9{dh_c[8]}}, dh_c};
            mb <= {10'd0, wx_r};
            thr_b <= thr_a;
            is15_5 <= is15_4;
        end
        if (v[5]) begin                       // end of s5: p = dh0 * wx
            a_r <= is15_5 ? $signed({2'b00, v15_r}) : a_c;
            is15_6 <= is15_5;
        end
        if (v[6]) begin                       // end of s6: p = dh1 * wx
            ma <= is15_6 ? 18'sd0 : {{9{dab_c[8]}}, dab_c[8:0]};
            mb <= {10'd0, wz_r};
        end
        if (v[8]) begin                       // end of s8: p = (b - a) * wz
            rsp_n <= n_c[7:0];
            rsp_thr <= thr_b;
        end
    end
endmodule
