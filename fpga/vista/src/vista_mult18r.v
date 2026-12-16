// Signed 18x18 multiplier with a registered product (one clock), as an explicit Gowin
// MULT18X18 so that no operand register or SIA/SIB cascade is inferred.
module vista_mult18r (
    input  wire               clk,
    input  wire signed [17:0] a,
    input  wire signed [17:0] b,
    output wire signed [35:0] p
);
    wire [17:0] soa, sob;
    MULT18X18 #(
        .AREG(1'b0), .BREG(1'b0), .OUT_REG(1'b1), .PIPE_REG(1'b0),
        .ASIGN_REG(1'b0), .BSIGN_REG(1'b0), .SOA_REG(1'b0), .MULT_RESET_MODE("SYNC")
    ) u_m (
        .DOUT(p), .SOA(soa), .SOB(sob), .A(a), .B(b), .SIA(18'd0), .SIB(18'd0),
        .ASEL(1'b0), .BSEL(1'b0), .ASIGN(1'b1), .BSIGN(1'b1), .CLK(clk), .CE(1'b1), .RESET(1'b0)
    );
endmodule
