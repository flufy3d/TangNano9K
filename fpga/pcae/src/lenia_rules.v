// The Lenia rules of the lcd2 build, one for each value of seed[6:2] (see top_lcd2).
// Rule words as world.lenia_word() packs them. Written by model/v2/lenia_rules.py: do not edit.
module lenia_rules (
    input  wire [4:0]  i,
    output reg  [37:0] rule
);
    always @* case (i)
        5'd0:  rule = 38'h05da97a45f;   // orbs, density 0, mu 0.136 sigma 0.0132 dt 0.10
        5'd1:  rule = 38'h011a572467;   // noise, density 0, R 11 rings [4, 4], mu 0.137 sigma 0.0230 dt 0.10
        5'd2:  rule = 38'h25da9f0437;   // orbs, density 4, mu 0.131 sigma 0.0126 dt 0.10
        5'd3:  rule = 38'h115a22c96f;   // noise, density 2, R 11 rings [4, 2, 2], mu 0.294 sigma 0.0576 dt 0.10
        5'd4:  rule = 38'h05da90e487;   // orbs, density 0, mu 0.141 sigma 0.0138 dt 0.10
        5'd5:  rule = 38'h1a5a23ea67;   // noise, density 3, R 13 rings [4, 2], mu 0.324 sigma 0.0557 dt 0.10
        5'd6:  rule = 38'h05da9f0437;   // orbs, density 0, mu 0.131 sigma 0.0126 dt 0.10
        5'd7:  rule = 38'h1a73460907;   // noise, density 3, R 13 rings [4, 2], mu 0.281 sigma 0.0286 dt 0.20
        5'd8:  rule = 38'h0dda92447f;   // orbs, density 1, mu 0.140 sigma 0.0137 dt 0.10
        5'd9:  rule = 38'h12da58c54f;   // noise, density 2, R 13 rings [4, 4], mu 0.165 sigma 0.0225 dt 0.10
        5'd10: rule = 38'h15da964467;   // orbs, density 2, mu 0.137 sigma 0.0133 dt 0.10
        5'd11: rule = 38'h101a29287f;   // noise, density 2, R 11 rings [4], mu 0.265 sigma 0.0486 dt 0.10
        5'd12: rule = 38'h15da9f0437;   // orbs, density 2, mu 0.131 sigma 0.0126 dt 0.10
        5'd13: rule = 38'h00333da5ef;   // noise, density 0, R 11 rings [4], mu 0.185 sigma 0.0325 dt 0.20
        5'd14: rule = 38'h0dda8644cf;   // orbs, density 1, mu 0.149 sigma 0.0149 dt 0.10
        5'd15: rule = 38'h19b35a850f;   // noise, density 3, R 11 rings [1, 3, 4], mu 0.157 sigma 0.0221 dt 0.20
        5'd16: rule = 38'h25da97a45f;   // orbs, density 4, mu 0.136 sigma 0.0132 dt 0.10
        5'd17: rule = 38'h109a41464f;   // noise, density 2, R 11 rings [4, 2], mu 0.196 sigma 0.0307 dt 0.10
        5'd18: rule = 38'h25da8644cf;   // orbs, density 4, mu 0.149 sigma 0.0149 dt 0.10
        5'd19: rule = 38'h1b1a4e845f;   // noise, density 3, R 13 rings [4, 2, 2], mu 0.136 sigma 0.0255 dt 0.10
        5'd20: rule = 38'h15da9a844f;   // orbs, density 2, mu 0.134 sigma 0.0129 dt 0.10
        5'd21: rule = 38'h195a7f8627;   // noise, density 3, R 11 rings [4, 2, 2], mu 0.191 sigma 0.0157 dt 0.10
        5'd22: rule = 38'h15da8ac4af;   // orbs, density 2, mu 0.146 sigma 0.0144 dt 0.10
        5'd23: rule = 38'h1a5a35c61f;   // noise, density 3, R 13 rings [4, 2], mu 0.190 sigma 0.0372 dt 0.10
        5'd24: rule = 38'h05da8884bf;   // orbs, density 0, mu 0.147 sigma 0.0147 dt 0.10
        5'd25: rule = 38'h1ada63e6df;   // noise, density 3, R 13 rings [4, 4], mu 0.214 sigma 0.0200 dt 0.10
        5'd26: rule = 38'h25da8884bf;   // orbs, density 4, mu 0.147 sigma 0.0147 dt 0.10
        5'd27: rule = 38'h01da7223cf;   // noise, density 0, R 13 rings [4], mu 0.118 sigma 0.0175 dt 0.10
        5'd28: rule = 38'h1dda8644cf;   // orbs, density 3, mu 0.149 sigma 0.0149 dt 0.10
        5'd29: rule = 38'h129a3ec5f7;   // noise, density 2, R 13 rings [2, 4], mu 0.186 sigma 0.0319 dt 0.10
        5'd30: rule = 38'h1dda92447f;   // orbs, density 3, mu 0.140 sigma 0.0137 dt 0.10
        5'd31: rule = 38'h19da6f641f;   // noise, density 3, R 13 rings [4], mu 0.128 sigma 0.0180 dt 0.10
    endcase
endmodule
