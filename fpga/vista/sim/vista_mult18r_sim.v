// Behavioural simulation model of src/vista_mult18r.v (registered signed 18x18 product).
module vista_mult18r (
    input  wire               clk,
    input  wire signed [17:0] a,
    input  wire signed [17:0] b,
    output reg  signed [35:0] p = 0
);
    always @(posedge clk) p <= a * b;
endmodule
