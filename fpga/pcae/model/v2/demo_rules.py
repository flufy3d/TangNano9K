"""Picks the discrete rules that the lcd2 build shows on seeds 1, 5, 9, ... and writes them out:

    python demo_rules.py            -> demo_table.py  and  ../../src/demo_rules.v
    python demo_rules.py again      -> ../../src/demo_rules.v from the demo_table.py there is

The engine has rule families that no seed reaches yet (the seed map in seed_ctrl.v is still the v1
one). Until the v2 seed map is in hardware, top_lcd2 gives every seed that is 1 above a
multiple of 4 a rule from a table of 32: seed[6:2] is the table index, and the seed still decides the palette and the symmetry of the soup,
as with a rule sent over the serial port; the soup covers the whole grid (bit 62 of the rule word),
since many v1 layouts are a small patch in the middle. This script fills that table.

Each entry is the first genome of its kind, from a starting genome seed on, that is neither flat nor
noise (world.verdict, after world.AUDITION generations) on the soups of the first TESTS seeds that
use the entry. The kinds are spread over the table so that neighbouring seeds differ.
"""
import os, sys
from multiprocessing import Pool

os.environ["PCAE_GRID"] = "400x240"
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, ".."))
sys.path.insert(0, HERE)
import numpy as np
from seedmap import derive, soup_grid, override
import world as wv

SLOTS = 32
TESTS = 4

# kind -> (generator name, wet, filter)
KINDS = {
    "tug":       ("g_tug", False, lambda G: True),
    "listen":    ("g_gaze", False, lambda G: not G["speak"] and G["fk"] != "polar"),
    "speak":     ("g_gaze", False, lambda G: G["speak"] and G["fk"] != "polar"),
    "polar":     ("g_gaze", False, lambda G: G["fk"] == "polar"),
    "flow":      ("g_flow", False, lambda G: G["fk"] == "none"),
    "flowfield": ("g_flow", False, lambda G: G["fk"] != "none"),
    "topo":      ("g_topo", False, lambda G: True),
    "wetgen":    ("g_gen_wild", True, lambda G: True),
    "wetbz":     ("g_bz", True, lambda G: True),
}
ORDER = ["tug", "listen", "flow", "topo", "speak", "wetgen", "tug", "polar",
         "flowfield", "topo", "speak", "wetbz", "tug", "listen", "flow", "topo"] * 2
FIRST = 0x300               # genome seeds: slot i looks from FIRST + 256 * i on


def genome(gen, gseed):
    return getattr(wv, gen)(wv.Rng(gseed))


def soup(seed, G):
    """The soup the board lays for `seed` under the table's rule."""
    P, s = derive(seed)
    return soup_grid(override(P, G["kind"] in ("gen", "topo"), G["nlast"], True), s)[0].astype(np.int32)


def audition(seed, G, wet):
    g = soup(seed, G)
    h_mid = 0
    for t in range(1, wv.AUDITION + 1):
        g = wv.step_wet(g, G) if wet else wv.step_rule(g, G)
        if t == wv.AUDITION // 2:
            h_mid = wv.entropy(g)[0]
    return wv.verdict(h_mid, *wv.entropy(g))


def fill(slot):
    gen, wet, want = KINDS[ORDER[slot]]
    gseed = FIRST + 256 * slot
    tried = 0
    while True:
        G = genome(gen, gseed)
        if want(G) and wv.rule_word(G, wet) is not None:
            tried += 1
            if all(audition(4 * slot + 1 + 4 * SLOTS * j, G, wet) == "ok" for j in range(TESTS)):
                print(f"slot {slot} found after {tried}", file=sys.stderr, flush=True)
                return slot, gen, gseed, wet, wv.rule_word(G, wet, True), G["desc"], tried
        gseed += 1


def write_verilog(table):
    with open(os.path.join(HERE, "..", "..", "src", "demo_rules.v"), "w", newline="\n") as f:
        f.write("// Written by model/v2/demo_rules.py: the rule words of seeds 1, 5, 9, ... in the lcd2 build.\n")
        f.write("module demo_rules (\n    input  wire [4:0]  i,           // seed[6:2]\n"
                "    output reg  [62:0] rule\n);\n    always @* case (i)\n")
        for slot, (gen, gseed, wet, word) in enumerate(table):
            desc = genome(gen, gseed)["desc"] + (" wet" if wet else "")
            f.write(f"        5'd{slot}: rule = 63'h{word:016x};    // {desc}\n")
        f.write("    endcase\nendmodule\n")


def main():
    if sys.argv[1:] == ["again"]:
        from demo_table import DEMO
        for gen, gseed, wet, word in DEMO:
            assert wv.rule_word(genome(gen, gseed), wet, True) == word, "demo_table.py does not match world.py"
        return write_verilog(DEMO)
    with Pool(max(1, (os.cpu_count() or 2) - 1)) as pool:
        rows = sorted(pool.imap_unordered(fill, range(SLOTS)))
    with open(os.path.join(HERE, "demo_table.py"), "w", newline="\n") as f:
        f.write('"""Written by demo_rules.py: the rules of seeds 1, 5, 9, ... in the lcd2 build.\n'
                'DEMO[seed[6:2]] = (generator in world.py, genome seed, wet, rule word)."""\n')
        f.write("DEMO = [\n")
        for slot, gen, gseed, wet, word, desc, tried in rows:
            f.write(f'    ("{gen}", {gseed:#x}, {wet}, {word:#018x}),    # {slot:2d} {desc}{" wet" if wet else ""}\n')
        f.write("]\n")
    write_verilog([r[1:5] for r in rows])
    for slot, gen, gseed, wet, word, desc, tried in rows:
        print(f"{slot:2d} {ORDER[slot]:9s} {gseed:#x} {desc}{' wet' if wet else ''}  [{word:016x}]  candidates tried {tried}")


if __name__ == "__main__":
    main()
