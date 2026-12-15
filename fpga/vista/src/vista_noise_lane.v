// One value-noise interpolation lane of the VISTA height unit.
//
// The three pair-table reads per value are:
//   TZ : pair[iz]                 -> {tz1, tz0}      (address driven from x0/z0, cycle C0)
//   H0 : pair[(ix0 + tz0) & 63]   -> {h10, h00}      (cycle C1, from tz_q + ix1)
//   H1 : pair[(ix0 + tz1) & 63]   -> {h11, h01}      (cycle C1)
// The weights SST[fx], SST[fz] are read in C0 and available in C1; they are clamped to 8
// bits and registered at E2 to meet the hash results arriving in C2.
//
// Stage alignment (all registers updated at the named edge):
//   E1: ix1 <= ix_c                          (C1)
//   E2: wx2/wz2 <= clamp(weights from C1)    -> C2: hash pairs + weights are both job k
//   E3: ax3/bx3/wz3 <= horizontal interp     (C3)
//   E4: out_n <= vertical interp             (C4)
//
// Fixed-point semantics match model/vista.py::noise2 exactly: signed product followed by
// arithmetic right shift by 8 (floor division by 256), for both interpolation axes.
module vista_noise_lane #(
    parameter integer K  = 5,
    parameter integer OX = 3,
    parameter integer OZ = 7
) (
    input  wire               clk,
    input  wire               rst,
    input  wire signed [19:0] x0,
    input  wire signed [19:0] z0,
    // pair table read addresses (combinational for the current pipeline stage)
    output wire [5:0]         val_tz_a,
    output wire [5:0]         val_h0_a,
    output wire [5:0]         val_h1_a,
    input  wire [15:0]        val_tz_q,
    input  wire [15:0]        val_h0_q,
    input  wire [15:0]        val_h1_q,
    // smoothstep weight table
    output wire [7:0]         sst_wx_a,
    output wire [7:0]         sst_wz_a,
    input  wire [8:0]         sst_wx_q,
    input  wire [8:0]         sst_wz_q,
    output reg  [7:0]         out_n = 0
);
    localparam [5:0] OXM = OX;
    localparam [5:0] OZM = OZ;

    // ---- cycle C0: lane coordinates from the stage-0 x/z registers
    wire signed [19:0] xs = x0;
    wire signed [19:0] zs = z0;
    wire signed [19:0] ix_sh = xs >>> (K + 8);
    wire signed [19:0] iz_sh = zs >>> (K + 8);
    wire signed [19:0] fx_sh = xs >>> K;
    wire signed [19:0] fz_sh = zs >>> K;
    wire [5:0] ix_c = ix_sh[5:0] + OXM;
    wire [5:0] iz_c = iz_sh[5:0] + OZM;
    wire [7:0] fx_c = fx_sh[7:0];
    wire [7:0] fz_c = fz_sh[7:0];

    assign val_tz_a = iz_c;
    assign sst_wx_a = fx_c;
    assign sst_wz_a = fz_c;

    // ---- cycle C1: tz pair arrives, compute the two hash addresses
    reg [5:0] ix1 = 0;
    wire [8:0] h0_sum = {3'b0, ix1} + {1'b0, val_tz_q[7:0]};
    wire [8:0] h1_sum = {3'b0, ix1} + {1'b0, val_tz_q[15:8]};
    assign val_h0_a = h0_sum[5:0];
    assign val_h1_a = h1_sum[5:0];

    // ---- cycle C2: hash pairs + weights -> horizontal interpolation
    // Keep the weight registers outside the DSP blocks.  Gowin 1.9.12.04 otherwise
    // shares one MULT9X9 internal B register with another multiplier through the
    // SIB/SOB cascade (BSEL=1), which produces wrong/unstable results on GW1NR-9C
    // even though the synthesized netlist simulates correctly.
    // Keep the weight registers outside the DSP blocks.  Gowin 1.9.12.04 otherwise
    // shares one MULT9X9 internal B register with another multiplier through the
    // SIB/SOB cascade (BSEL=1), which produces wrong/unstable results on GW1NR-9C
    // even though the synthesized netlist simulates correctly.
    reg [7:0] wx2 = 0 /* synthesis syn_preserve = 1 */;
    reg [7:0] wz2 = 0 /* synthesis syn_preserve = 1 */;
    wire [7:0] h00 = val_h0_q[7:0];
    wire [7:0] h10 = val_h0_q[15:8];
    wire [7:0] h01 = val_h1_q[7:0];
    wire [7:0] h11 = val_h1_q[15:8];

    // 9x9 signed multipliers (inferred as MULT9X9): differences fit signed 9-bit
    // (-255..255) and weights 0..255 fit positive signed 9-bit.
    wire signed [8:0] dh0 = $signed({1'b0, h10}) - $signed({1'b0, h00});
    wire signed [8:0] dh1 = $signed({1'b0, h11}) - $signed({1'b0, h01});
    wire signed [8:0] wx_s = {1'b0, wx2};
    wire signed [17:0] p0 = dh0 * wx_s;
    wire signed [17:0] p1 = dh1 * wx_s;
    wire signed [17:0] p0s = p0 >>> 8;
    wire signed [17:0] p1s = p1 >>> 8;
    wire signed [9:0] h00_e = {2'b0, h00};
    wire signed [9:0] h01_e = {2'b0, h01};
    wire signed [9:0] a_c = h00_e + p0s[9:0];
    wire signed [9:0] b_c = h01_e + p1s[9:0];

    reg signed [9:0] ax3 = 0, bx3 = 0;
    reg [7:0] wz3 = 0 /* synthesis syn_preserve = 1 */;

    // ---- cycle C3: vertical interpolation
    wire signed [10:0] dab11 = bx3 - ax3;
    wire signed [8:0]  dab = dab11[8:0];
    wire signed [8:0]  wz_s = {1'b0, wz3};
    wire signed [17:0] p2 = dab * wz_s;
    wire signed [17:0] p2s = p2 >>> 8;
    wire signed [9:0]  ax10 = ax3;
    wire signed [9:0]  n_c = ax10 + p2s[9:0];

    wire [7:0] wx_cl = sst_wx_q[8] ? 8'd255 : sst_wx_q[7:0];
    wire [7:0] wz_cl = sst_wz_q[8] ? 8'd255 : sst_wz_q[7:0];

    always @(posedge clk) begin
        if (rst) begin
            ix1 <= 0; wx2 <= 0; wz2 <= 0;
            ax3 <= 0; bx3 <= 0; wz3 <= 0; out_n <= 0;
        end else begin
            ix1 <= ix_c;
            wx2 <= wx_cl;
            wz2 <= wz_cl;
            ax3 <= a_c;
            bx3 <= b_c;
            wz3 <= wz2;
            out_n <= n_c[7:0];
        end
    end
endmodule
