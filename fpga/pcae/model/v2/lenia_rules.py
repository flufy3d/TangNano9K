"""Picks the Lenia rules that the lcd2 build shows and writes them out:

    python lenia_rules.py            -> lenia_table.py  and  ../../src/lenia_rules.v
    python lenia_rules.py again      -> ../../src/lenia_rules.v from the lenia_table.py there is

Until the v2 seed map is in hardware, top_lcd2 gives every seed that is 3 above a multiple of 4 a
Lenia world (HwLenia in world.py) with a rule from a table of 32: seed[6:2] is the table index, and
the seed decides where things start and the palette. This script fills that table.

Even entries are worlds of gliders ("orbs") and odd entries worlds grown from noise, drawn as
world.g_lenia draws them. An entry is the first such draw, from a starting genome seed on, whose
world is not flat after world.AUDITION_C["lenia"] generations (the model's test for continuous
worlds) on the first TESTS seeds that use the entry.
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
FIRST = 0x7000              # genome seeds: slot i looks from FIRST + 256 * i on


def genome(slot, gseed):
    """(kernel, mu, isig, dt, init, count) as lenia_word takes them."""
    r = wv.Rng(gseed)
    if slot % 2 == 0:
        mu = r.rng(134, 160)
        return (wv.LENIA_KERNELS.index((13, [4])), mu, 262144 // (246 + (mu - 154) * 2), 26, 1,
                r.below(len(wv.ORB_DENS)))
    mu = r.rng(113, 369)
    kern = wv.LENIA_KERNELS.index((r.pick([11, 13, 13]), r.pick(wv.LENIA_BETAS)))
    sig = (mu * r.rng(20, 51)) >> 4
    return kern, mu, 262144 // sig, r.pick([26, 26, 51]), 0, r.below(len(wv.NOISE_DENS))


def audition(seed, w):
    world = wv.HwLenia(*derive(seed), w)
    for _ in range(wv.AUDITION_C["lenia"]):
        world.step()
    return "flat" if wv.entropy(world.tone() >> 2)[0] < wv.H_PURE * wv.N else "ok"


def fill(slot):
    gseed = FIRST + 256 * slot
    tried = 0
    while True:
        g = genome(slot, gseed)
        tried += 1
        if all(audition(3 + 4 * slot + 4 * SLOTS * j, wv.lenia_word(*g)) == "ok" for j in range(TESTS)):
            print(f"slot {slot} found after {tried}", file=sys.stderr, flush=True)
            return slot, gseed, g, tried
        gseed += 1


def write_verilog(table):
    with open(os.path.join(HERE, "..", "..", "src", "lenia_rules.v"), "w", newline="\n") as f:
        f.write("// The Lenia rules of the lcd2 build, one for each value of seed[6:2] (see top_lcd2).\n"
                "// Rule words as world.lenia_word() packs them. Written by model/v2/lenia_rules.py: do not edit.\n"
                "module lenia_rules (\n    input  wire [4:0]  i,\n    output reg  [37:0] rule\n);\n"
                "    always @* case (i)\n")
        for i, (gseed, kern, mu, isig, dt, init, count, w) in enumerate(table):
            R, b = wv.LENIA_KERNELS[kern]
            f.write(f"        5'd{i}:{' ' if i < 10 else ''} rule = 38'h{w:010x};   // "
                    + (f"orbs, density {count}" if init else f"noise, density {count}, R {R} rings {b}")
                    + f", mu {mu / 1024:.3f} sigma {16 / isig:.4f} dt {dt / 255:.2f}\n")
        f.write("    endcase\nendmodule\n")


if __name__ == "__main__":
    if sys.argv[1:] == ["again"]:
        from lenia_table import LENIA
        for gseed, *g, w in LENIA:
            assert wv.lenia_word(*g) == w
        write_verilog(LENIA)
        sys.exit()
    with Pool(min(6, os.cpu_count())) as pool:
        res = sorted(pool.map(fill, range(SLOTS), chunksize=1))
    table = [(gseed, *g, wv.lenia_word(*g)) for _, gseed, g, _ in res]
    with open(os.path.join(HERE, "lenia_table.py"), "w", newline="\n") as f:
        f.write('"""The Lenia rules of the lcd2 build, by seed[6:2]. Written by lenia_rules.py: do not edit.\n'
                '(genome seed, kernel, mu, isig, dt, init, count, rule word) as world.lenia_word() takes them."""\nLENIA = [\n')
        for row in table:
            f.write("    (0x%x, %d, %d, %d, %d, %d, %d, 0x%010x),\n" % row)
        f.write("]\n")
    write_verilog(table)
    print("tried per slot:", [t for *_, t in res])
