// Signed floor divider for sky cloud projections, planet ring intersection and
// wide smoothstep interpolation.  a is signed 36-bit, b signed 27-bit; returns
// floor(a/b) saturated to +/-(2^24-1).  One restoring quotient bit per clock
// (24 clocks) shares one 28-bit compare/subtract datapath.
module vista_sky_div (
    input  wire               clk,
    input  wire               rst,
    input  wire               start,
    input  wire signed [35:0] a,
    input  wire signed [26:0] b,
    output reg                done = 0,
    output reg  signed [25:0] q = 0
);
    localparam [1:0] D_IDLE=2'd0, D_RUN=2'd1, D_FIN=2'd2;
    reg [1:0]  st = D_IDLE;
    reg        sgn = 0, rem_nz = 0;
    reg [26:0] den = 0;
    reg [23:0] lo = 0, qreg = 0;
    reg [27:0] rem = 0;
    reg [4:0]  cnt = 0;

    wire signed [35:0] a_abs_s = a[35] ? (~a + 36'd1) : a;
    wire [35:0] abs_a = a_abs_s;
    wire signed [26:0] b_abs_s = b[26] ? (~b + 27'd1) : b;
    wire [26:0] abs_b = b_abs_s;
    wire [11:0] hi = abs_a[35:24];
    wire        ovf_c = (abs_b == 27'd0) || ({15'b0, hi} >= abs_b);

    wire [27:0] den28 = {1'b0, den};
    wire [27:0] sh28  = {rem[26:0], lo[23]};
    wire [28:0] diff = {1'b0, sh28} - {1'b0, den28};
    wire        ge = !diff[28];
    wire [27:0] rem_n = ge ? diff[27:0] : sh28;
    wire [23:0] q_n = {qreg[22:0], ge};
    wire [23:0] lo_n = {lo[22:0], 1'b0};

    wire [24:0] qmag = {1'b0, qreg} + ((sgn && rem_nz) ? 25'd1 : 25'd0);
    wire signed [25:0] q_pos = $signed({1'b0, qmag});
    wire signed [25:0] q_neg = -$signed({1'b0, qmag});
    wire signed [25:0] q_sat_pos = 26'sd16777215;
    wire signed [25:0] q_sat_neg = -26'sd16777215;

    always @(posedge clk) begin
        if (rst) begin
            st <= D_IDLE; done <= 0; q <= 0; sgn <= 0; rem_nz <= 0;
            den <= 0; lo <= 0; qreg <= 0; rem <= 0; cnt <= 0;
        end else begin
            done <= 1'b0;
            case (st)
                D_IDLE: if (start) begin
                    sgn <= a[35] ^ b[26];
                    den <= abs_b;
                    lo <= abs_a[23:0];
                    rem <= {16'b0, hi};
                    qreg <= 0; cnt <= 0; rem_nz <= 0;
                    if (ovf_c) begin
                        q <= (a[35] ^ b[26]) ? q_sat_neg : q_sat_pos;
                        done <= 1'b1;
                    end else st <= D_RUN;
                end
                D_RUN: begin
                    rem <= rem_n;
                    qreg <= q_n;
                    lo <= lo_n;
                    if (cnt == 5'd23) begin
                        rem_nz <= (rem_n != 28'd0);
                        st <= D_FIN;
                    end else cnt <= cnt + 5'd1;
                end
                D_FIN: begin
                    q <= sgn ? q_neg : q_pos;
                    done <= 1'b1;
                    st <= D_IDLE;
                end
                default: st <= D_IDLE;
            endcase
        end
    end
endmodule
