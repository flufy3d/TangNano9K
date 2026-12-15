// Combinational signed 10x10 -> 20 multiplier built from radix-4 partial products in
// explicit logic (no DSP inference).  Used for the colour blend factors (values in
// -255..256), one instance per shading engine.
module vista_mul10s (
    input  wire signed [9:0]  a,
    input  wire signed [9:0]  b,
    output reg  signed [19:0] p
);
    wire [9:0] aa = a[9] ? (~a + 10'd1) : a;
    wire [9:0] bb = b[9] ? (~b + 10'd1) : b;
    wire neg = a[9] ^ b[9];

    function [10:0] dig;
        input [1:0] d;
        input [9:0] x;
        reg [10:0] x3;
        begin
            x3 = {2'b0, x} + {1'b0, x, 1'b0};
            case (d)
                2'd0: dig = 11'd0;
                2'd1: dig = {1'b0, x};
                2'd2: dig = {x, 1'b0};
                default: dig = x3;
            endcase
        end
    endfunction

    wire [10:0] d0 = dig(bb[1:0], aa);
    wire [10:0] d1 = dig(bb[3:2], aa);
    wire [10:0] d2 = dig(bb[5:4], aa);
    wire [10:0] d3 = dig(bb[7:6], aa);
    wire [10:0] d4 = dig(bb[9:8], aa);
    wire [18:0] s01 = {8'b0, d0} + {6'b0, d1, 2'b0};
    wire [18:0] s23 = {4'b0, d2, 4'b0} + {2'b0, d3, 6'b0};
    wire [18:0] s4  = {d4, 8'b0};
    wire [18:0] mag = (s01 + s23) + s4;
    always @(*) begin
        if (neg) p = -$signed({1'b0, mag});
        else     p =  $signed({1'b0, mag});
    end
endmodule
