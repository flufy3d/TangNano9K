// The Gray-Scott rules of the lcd2 build, one for each value of seed[6:2] (see top_lcd2).
// Rule words as world.gs_word() packs them. Written by model/v2/gs_rules.py: do not edit.
module gs_rules (
    input  wire [4:0]  i,
    output reg  [43:0] rule
);
    always @* case (i)
        5'd0:  rule = 44'h2501a0426be;   // F 0.0189 k 0.0508 wind 2
        5'd1:  rule = 44'h05019f42fee;   // F 0.0234 k 0.0507
        5'd2:  rule = 44'h0501ad0375e;   // F 0.0270 k 0.0524
        5'd3:  rule = 44'h1501c1c3c9e;   // F 0.0296 k 0.0549 wind 1
        5'd4:  rule = 44'h1501c5e45ce;   // F 0.0341 k 0.0554 wind 1
        5'd5:  rule = 44'h050211c4d76;   // F 0.0378 k 0.0647
        5'd6:  rule = 44'h4501fc43f8e;   // F 0.0310 k 0.0620 grad 1
        5'd7:  rule = 44'h0501ee2349e;   // F 0.0257 k 0.0603
        5'd8:  rule = 44'h4501dc24f6e;   // F 0.0388 k 0.0581 grad 1
        5'd9:  rule = 44'h85020f07606;   // F 0.0576 k 0.0643 grad 2
        5'd10: rule = 44'h1502032609e;   // F 0.0472 k 0.0629 wind 1
        5'd11: rule = 44'h4501f1c7bee;   // F 0.0605 k 0.0608 grad 1
        5'd12: rule = 44'h0501f3ea28e;   // F 0.0794 k 0.0610
        5'd13: rule = 44'h6501e1255e6;   // F 0.0419 k 0.0587 wind 2 grad 1
        5'd14: rule = 44'h0502064666e;   // F 0.0500 k 0.0633
        5'd15: rule = 44'h4501c4e297e;   // F 0.0202 k 0.0553 grad 1
        5'd16: rule = 44'h6501e36348e;   // F 0.0257 k 0.0590 wind 2 grad 1
        5'd17: rule = 44'h15019f625f6;   // F 0.0185 k 0.0507 wind 1
        5'd18: rule = 44'h25019ee2d5e;   // F 0.0221 k 0.0506 wind 2
        5'd19: rule = 44'h8501a44350e;   // F 0.0259 k 0.0513 grad 2
        5'd20: rule = 44'h0501bc63a7e;   // F 0.0285 k 0.0542
        5'd21: rule = 44'h8501c5446e6;   // F 0.0346 k 0.0553 grad 2
        5'd22: rule = 44'h85021664a46;   // F 0.0363 k 0.0652 grad 2
        5'd23: rule = 44'h1501ffc3d5e;   // F 0.0300 k 0.0625 wind 1
        5'd24: rule = 44'h4501f16311e;   // F 0.0240 k 0.0607 grad 1
        5'd25: rule = 44'h0501df4522e;   // F 0.0401 k 0.0585
        5'd26: rule = 44'h45020e078d6;   // F 0.0590 k 0.0642 grad 1
        5'd27: rule = 44'h0502030611e;   // F 0.0474 k 0.0629
        5'd28: rule = 44'h2501f4e7d16;   // F 0.0611 k 0.0611 wind 2
        5'd29: rule = 44'h4501ee0a19e;   // F 0.0789 k 0.0603 grad 1
        5'd30: rule = 44'h0501e92565e;   // F 0.0422 k 0.0597
        5'd31: rule = 44'h550204a673e;   // F 0.0504 k 0.0631 wind 1 grad 1
    endcase
endmodule
