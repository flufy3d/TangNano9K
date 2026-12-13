"""Picks the Gray-Scott rules that the lcd2 build shows and writes them out:

    python gs_rules.py            -> gs_table.py  and  ../../src/gs_rules.v
    python gs_rules.py again      -> ../../src/gs_rules.v from the gs_table.py there is

Until the v2 seed map is in hardware, top_lcd2 gives every seed that is 2 above a multiple of 4 a
Gray-Scott world (HwGs in world.py) with a rule from a table of 32: seed[6:2] is the table index,
and the seed decides where the world starts growing, its symmetry and its palette. This script
fills that table.

Entry i starts from point i (mod 17) of world.GS_TABLE and draws the rest as world.g_gs does: a
small shift of F and K, sometimes a gradient, sometimes a drift. It is the first such draw, from a
starting genome seed on, whose world is not flat after world.AUDITION_C["gs"] generations (the
model's test for continuous worlds) on the first TESTS seeds that use the entry.
"""
import os, sys
from multiprocessing import Pool

os.environ["PCAE_GRID"] = "400x240"
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, ".."))
sys.path.insert(0, HERE)
from seedmap import derive
import world as wv

SLOTS = 32
TESTS = 4
FIRST = 0x6000              # genome seeds: slot i looks from FIRST + 64 * i on
SUB = 5                     # steps per generation


def genome(slot, gseed):
    r = wv.Rng(gseed)
    F, K = wv.GS_TABLE[slot % len(wv.GS_TABLE)]
    return dict(F=F + r.rng(-98, 98), K=K + r.rng(-52, 52), grad=r.pick([0, 0, 0, 1, 2]),
                wind=r.pick([0, 0, 0, 0, 1, 2]))


def word(G):
    return wv.gs_word(G["F"], G["K"], G["wind"], G["grad"], SUB)


def audition(seed, w):
    world = wv.HwGs(*derive(seed), w)
    for _ in range(wv.AUDITION_C["gs"]):
        world.step()
    return "flat" if wv.entropy(world.tone() >> 2)[0] < wv.H_PURE * wv.N else "ok"


def fill(slot):
    gseed = FIRST + 64 * slot
    tried = 0
    while True:
        G = genome(slot, gseed)
        tried += 1
        if all(audition(2 + 4 * slot + 4 * SLOTS * j, word(G)) == "ok" for j in range(TESTS)):
            print(f"slot {slot} found after {tried}", file=sys.stderr, flush=True)
            return slot, gseed, G, tried
        gseed += 1


def write_verilog(table):
    with open(os.path.join(HERE, "..", "..", "src", "gs_rules.v"), "w", newline="\n") as f:
        f.write("// The Gray-Scott rules of the lcd2 build, one for each value of seed[6:2] (see top_lcd2).\n"
                "// Rule words as world.gs_word() packs them. Written by model/v2/gs_rules.py: do not edit.\n"
                "module gs_rules (\n    input  wire [4:0]  i,\n    output reg  [43:0] rule\n);\n"
                "    always @* case (i)\n")
        for i, (gseed, F, K, wind, grad, w) in enumerate(table):
            f.write(f"        5'd{i}:{' ' if i < 10 else ''} rule = 44'h{w:011x};   // F {F / 65536:.4f} k {K / 65536:.4f}"
                    + (f" wind {wind}" if wind else "") + (f" grad {grad}" if grad else "") + "\n")
        f.write("    endcase\nendmodule\n")


if __name__ == "__main__":
    if sys.argv[1:] == ["again"]:
        from gs_table import GS
        for gseed, F, K, wind, grad, w in GS:
            assert wv.gs_word(F, K, wind, grad, SUB) == w
        write_verilog(GS)
        sys.exit()
    with Pool(min(6, os.cpu_count())) as pool:
        res = sorted(pool.map(fill, range(SLOTS), chunksize=1))
    table = [(gseed, G["F"], G["K"], G["wind"], G["grad"], word(G)) for _, gseed, G, _ in res]
    with open(os.path.join(HERE, "gs_table.py"), "w", newline="\n") as f:
        f.write('"""The Gray-Scott rules of the lcd2 build, by seed[6:2]. Written by gs_rules.py: do not edit.\n'
                '(genome seed, F, K, wind, grad, rule word); F and K are scaled by 65536."""\nGS = [\n')
        for row in table:
            f.write("    (0x%x, %d, %d, %d, %d, 0x%011x),\n" % row)
        f.write("]\n")
    write_verilog(table)
    print("tried per slot:", [t for *_, t in res])
