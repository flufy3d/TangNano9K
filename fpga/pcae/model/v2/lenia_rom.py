"""Writes ../../src/lenia_rom.v: the tables of the Lenia engine and of its soup, from world.py.

    python lenia_rom.py

    lenia_kern  the kernels of world.LENIA_KERNELS: one word per kernel and row distance i from the
                centre (0..13), with the 14 weights K[13 + i][13 + j], j = 0..13, 4 bits each from bit 0;
                and each kernel's scale inv = (1024 << 26) // (255 * sum of its weights)
    lenia_bell  world.BELL, the bell curve of the growth function, 256 signed bytes
    lenia_orb   world.ORB, the glider the orb worlds start from, 20 x 20 bytes, row by row
"""
import os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, ".."))
sys.path.insert(0, HERE)
import world as wv

out = ["// Tables of the Lenia engine (lenia_engine.v) and of its soup (seed_ctrl.v).",
       "// Written by model/v2/lenia_rom.py from model/v2/world.py: do not edit.", ""]

out += ["// {kernel, row distance from the centre} -> 14 weights of 4 bits, column distance 0 in bits 3..0;",
        "// kernel -> its scale. Both one clock after the address.",
        "module lenia_kern (", "    input  wire        clk,", "    input  wire [3:0]  kern,", "    input  wire [3:0]  i,",
        "    output reg  [55:0] w /* synthesis syn_romstyle = \"block_rom\" */,", "    output reg  [17:0] inv", ");",
        "    always @(posedge clk) case ({kern, i})"]
invs = []
for n, (R, b) in enumerate(wv.LENIA_KERNELS):
    K = wv.lenia_kernel(R, b)
    assert (K == K[::-1]).all() and (K == K[:, ::-1]).all()
    inv = (1024 << 26) // (255 * int(K.sum()))
    assert inv < 1 << 18 and 255 * int(K.sum()) < 1 << 20
    invs.append(inv)
    for i in range(14):
        word = sum(int(K[13 + i][13 + j]) << (4 * j) for j in range(14))
        out.append(f"        8'h{n:x}{i:x}: w <= 56'h{word:014x};")
out += ["        default: w <= 56'h0;", "    endcase", "    always @(posedge clk) case (kern)"]
for n, inv in enumerate(invs):
    out.append(f"        4'd{n}: inv <= 18'd{inv};")
out += ["        default: inv <= 18'd0;", "    endcase", "endmodule", ""]

out += ["module lenia_bell (", "    input  wire       clk,", "    input  wire [7:0] a,",
        "    output reg  signed [7:0] q /* synthesis syn_romstyle = \"block_rom\" */", ");",
        "    always @(posedge clk) case (a)"]
for i, v in enumerate(wv.BELL.tolist()):
    assert -128 <= v < 128
    out.append(f"        8'd{i}: q <= {'-' if v < 0 else ''}8'sd{abs(v)};")
out += ["    endcase", "endmodule", ""]

out += ["module lenia_orb (", "    input  wire       clk,", "    input  wire [8:0] a,          // 20 * row + column",
        "    output reg  [7:0] q /* synthesis syn_romstyle = \"block_rom\" */", ");",
        "    always @(posedge clk) case (a)"]
for i, v in enumerate(wv.ORB.reshape(-1).tolist()):
    if v:
        out.append(f"        9'd{i}: q <= 8'd{v};")
out += ["        default: q <= 8'd0;", "    endcase", "endmodule", ""]

with open(os.path.join(HERE, "..", "..", "src", "lenia_rom.v"), "w", newline="\n") as f:
    f.write("\n".join(out))
print("kernels", len(invs), "inv", invs)
