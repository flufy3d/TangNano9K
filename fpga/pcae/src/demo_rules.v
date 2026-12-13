// Written by model/v2/demo_rules.py: the rule words of seeds 1, 5, 9, ... in the lcd2 build.
module demo_rules (
    input  wire [4:0]  i,           // seed[6:2]
    output reg  [62:0] rule
);
    always @* case (i)
        5'd0: rule = 63'h4000000d82ac5ffc;    // tug12 F156 K160 p1 mff
        5'd1: rule = 63'h43940014c32c5ce4;    // listen-tug12 m4e a5>>0 quilt
        5'd2: rule = 63'h404410000001f80a;    // flow64 a1>>2 +1 none
        5'd3: rule = 63'h40000007f8489ffd;    // topo B024 S1fe n20
        5'd4: rule = 63'h6034001810bc201c;    // speak-tug5 m03 a5>>1 none
        5'd5: rule = 63'h48000000c4107ad0;    // genW wet
        5'd6: rule = 63'h4000000aa33c7bf4;    // tug16 F19e K0a8 p1 m7e
        5'd7: rule = 63'h5000001020441049;    // listen-cyc3 m03 a0>>0 polar
        5'd8: rule = 63'h500410000000f882;    // flow32 a1>>0 +1 polar
        5'd9: rule = 63'h40000001dc583ffd;    // topo B02c S077 n8
        5'd10: rule = 63'h62940018a32c3b4c;    // speak-tug8 m0f a5>>0 bandx
        5'd11: rule = 63'h4801a2000001fffb;    // bz wet
        5'd12: rule = 63'h40000007f0fcbffc;    // tug24 F07e K1fc p0 mff
        5'd13: rule = 63'h40040025590418a9;    // listen-cyc4 m43 a1>>0 none
        5'd14: rule = 63'h4024000000007822;    // flow16 a1>>1 +0 none
        5'd15: rule = 63'h400000059e589ffd;    // topo B12c S167 n20
        5'd16: rule = 63'h4000000cbb488ad4;    // tug18 F1a4 K12e p1 m5a
        5'd17: rule = 63'h401c0012f384181c;    // listen-tug4 m03 a7>>0 none
        5'd18: rule = 63'h402410000001f822;    // flow64 a1>>1 +1 none
        5'd19: rule = 63'h400000029608bffd;    // topo B104 S0a5 n24
        5'd20: rule = 63'h603c0014b1b81041;    // speak-cyc3 m01 a7>>1 none
        5'd21: rule = 63'h48000000844d7f50;    // genW wet
        5'd22: rule = 63'h400000096ad853f4;    // tug11 F16c K05a p1 m7e
        5'd23: rule = 63'h7024001882201481;    // speak-cyc3 m03 a1>>1 polar
        5'd24: rule = 63'h502400000001fa02;    // flow64 a1>>1 +0 polar
        5'd25: rule = 63'h400000076d297ffd;    // topo B094 S1db n48
        5'd26: rule = 63'h6134001021383059;    // speak-cyc7 me0 a5>>1 bandy
        5'd27: rule = 63'h4801c6000001fbf3;    // bz wet
        5'd28: rule = 63'h4000000872a04ffc;    // tug10 F150 K01c p1 mff
        5'd29: rule = 63'h402c001a017c6729;    // listen-cyc13 m5d a3>>1 none
        5'd30: rule = 63'h400c00000000f902;    // flow32 a3>>0 +0 none
        5'd31: rule = 63'h40000001b8ccbffd;    // topo B066 S06e n24
    endcase
endmodule
