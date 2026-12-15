// Iterative signed 18x18 -> 36 multiplier (radix-16, 4 bits per clock, 5 clocks).
// Uses shift/add logic only so it never consumes a DSP block.
module vista_mul18 (
    input  wire               clk,
    input  wire               rst,
    input  wire               start,
    output reg                busy = 0,
    input  wire signed [17:0] a,
    input  wire signed [17:0] b,
    output reg  signed [35:0] p = 0,
    output reg                done = 0
);
    reg [17:0] mplier = 0;
    reg [35:0] msh = 0;
    reg [35:0] acc = 0;
    reg        neg = 0;
    reg [2:0]  cnt = 0;

    wire [3:0] nib = mplier[3:0];
    wire [35:0] p0 = nib[0] ? msh : 36'd0;
    wire [35:0] p1 = nib[1] ? (msh << 1) : 36'd0;
    wire [35:0] p2 = nib[2] ? (msh << 2) : 36'd0;
    wire [35:0] p3 = nib[3] ? (msh << 3) : 36'd0;
    wire [35:0] addend = (p0 + p1) + (p2 + p3);
    wire [35:0] acc_n = acc + addend;
    wire signed [35:0] prod_s = neg ? -$signed(acc_n) : $signed(acc_n);

    wire [17:0] abs_a = a[17] ? (~a + 18'd1) : a;
    wire [17:0] abs_b = b[17] ? (~b + 18'd1) : b;

    always @(posedge clk) begin
        if (rst) begin
            busy <= 0; p <= 0; done <= 0; mplier <= 0; msh <= 0; acc <= 0; neg <= 0; cnt <= 0;
        end else begin
            done <= 1'b0;
            if (!busy) begin
                if (start) begin
                    mplier <= abs_b;
                    msh <= {18'b0, abs_a};
                    acc <= 36'd0;
                    neg <= a[17] ^ b[17];
                    cnt <= 3'd0;
                    busy <= 1'b1;
                end
            end else begin
                acc <= acc_n;
                mplier <= mplier >> 4;
                msh <= msh << 4;
                if (cnt == 3'd4) begin
                    p <= prod_s;
                    done <= 1'b1;
                    busy <= 1'b0;
                end else cnt <= cnt + 3'd1;
            end
        end
    end
endmodule
