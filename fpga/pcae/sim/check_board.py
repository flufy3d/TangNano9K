"""The lcd2 build running on the board against the model, generation by generation.

    python check_board.py [-p COM5] [-t seconds] [-n count]
                          [--rule family:seed[:wet][:full] | --world seed | --gs F,K[,wind[,grad[,passes]]]
                           | --lenia kernel,mu,isig,dt,init,count] [--keep] [--plain]

The board sends "seed generation checksum" over its USB serial port after every generation and
takes '+' as a press of the next-seed button. For each of `count` seeds this presses next, listens
for `seconds`, then runs the model for that seed and compares every checksum that arrived. A
generation is computed from what the previous one left in the PSRAM, so a run of matching
checksums means the memory, the engine and the model agree on every cell so far.

--rule sends the board a rule from model/v2/world.py first (family gen, cyc, bz, tug, topo, gaze or
flow; the first genome from that genome seed on that the engine has; ":wet" sweeps it wet, ":full"
lays the soup over the whole grid whatever the seed's layout). --world
sends the rule of that v2 world instead. The board then gives every seed that rule in place of the
seed's own, keeping the seed's soup layout and palette, and the model here does the same. At the
end the board goes back to the seeds' own rules unless --keep is given.

--gs sends a Gray-Scott rule (world.gs_word): every seed is then a Gray-Scott world (world.HwGs).

--lenia sends a Lenia rule (world.lenia_word): every seed is then a Lenia world (world.HwLenia).

Without a rule sent, three seeds in four take their rule from the board's tables, by seed[6:2]:
seeds 1, 5, 9, ... a discrete rule (model/v2/demo_table.py), seeds 2, 6, 10, ... a Gray-Scott world
(model/v2/gs_table.py), seeds 3, 7, 11, ... a Lenia world (model/v2/lenia_table.py).
--plain is for a build without those tables (top_lcd2 with DEMO = 0).
"""
import argparse, os, re, subprocess, sys

os.environ["PCAE_GRID"] = "400x240"
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "model"))
from ca_core import step, gen_hash
from seedmap import derive, soup_grid, override
sys.path.insert(0, os.path.join(HERE, "..", "model", "v2"))
import numpy as np
import world as wv

ap = argparse.ArgumentParser()
ap.add_argument("-p", "--port", default="COM5")
ap.add_argument("-t", "--seconds", type=float, default=3)
ap.add_argument("-n", "--count", type=int, default=4)
ap.add_argument("--rule")
ap.add_argument("--world")
ap.add_argument("--gs")
ap.add_argument("--lenia")
ap.add_argument("--keep", action="store_true")
ap.add_argument("--plain", action="store_true")
a = ap.parse_args()

G, WET, FULL, WORD = None, False, False, None
if a.rule:
    fam, gseed, *opts = a.rule.split(":")
    WET, FULL, gseed = "wet" in opts, "full" in opts, int(gseed, 0)
    while True:
        G = dict(gen=wv.g_gen_wild, cyc=wv.g_cyc, bz=wv.g_bz, tug=wv.g_tug, topo=wv.g_topo, gaze=wv.g_gaze,
                 flow=wv.g_flow)[fam](wv.Rng(gseed))
        WORD = wv.rule_word(G, WET, FULL)
        if WORD is not None:
            break
        gseed += 1
elif a.world:
    w = wv.make_world(int(a.world, 0))
    G, WET = w.G, w.wet
    WORD = wv.rule_word(G, WET)
    if WORD is None or w.G2 is not None:
        sys.exit(f"world {a.world} ({w.describe()}) has no single rule the engine can run")
if G:
    print(f"rule {G['desc']}{' wet' if WET else ''} = {WORD:016X}", flush=True)
GSW = None                          # the word of a continuous world sent to the board
if a.gs:
    GSW = WORD = wv.gs_word(*[int(v, 0) for v in a.gs.split(",")])
    print(f"Gray-Scott {a.gs} = {WORD:016X}", flush=True)
if a.lenia:
    GSW = WORD = wv.lenia_word(*[int(v, 0) for v in a.lenia.split(",")])
    print(f"Lenia {a.lenia} = {WORD:016X}", flush=True)


def listen(send):
    out = subprocess.run(["powershell", "-NoProfile", "-File", os.path.join(HERE, "read_uart.ps1"), "-Port", a.port,
                          "-Seconds", str(a.seconds), "-Send", send], capture_output=True, text=True).stdout
    got = {}
    for s, g, h in re.findall(r"^([0-9A-F]{8}) ([0-9A-F]{4}) ([0-9A-F]{8})\s*$", out, re.M):
        got.setdefault(int(s, 16), {})[int(g, 16)] = int(h, 16)
    return got


ok = True
for i in range(a.count):
    got = listen(f"{WORD:016X}R" if WORD is not None and i == 0 else "+")
    if not got:
        print("nothing received"); ok = False; continue
    seed = max(got, key=lambda s: len(got[s]))          # the seed that was running while we listened
    gens = got[seed]
    P, soup = derive(seed)
    gsw = GSW
    if WORD is None and seed & 3 == 2 and not a.plain:  # the board's Gray-Scott table
        from gs_table import GS
        gsw = GS[(seed >> 2) & 31][-1]
    if WORD is None and seed & 3 == 3 and not a.plain:  # the board's Lenia table
        from lenia_table import LENIA
        gsw = LENIA[(seed >> 2) & 31][-1]
    if gsw is not None:
        w = wv.HwGs(P, soup, gsw) if gsw & 7 == wv.GS_FAM else wv.HwLenia(P, soup, gsw)
        bad, first_bad = 0, None
        for n in range(1, max(gens) + 1):
            w.step()
            if n in gens and gens[n] != gen_hash(w.words()):
                bad += 1
                first_bad = first_bad or n
        what = (f"Gray-Scott F {w.F0} K {w.K0} wind {w.wind} grad {w.grad}" if gsw & 7 == wv.GS_FAM else
                f"Lenia kernel {w.kern_i} mu {w.mu} isig {w.isig} dt {w.dt} {'orbs' if w.init else 'noise'} {w.count}")
        print(f"seed {seed:#x} {what}: {len(gens)} generations "
              f"checked ({min(gens)}..{max(gens)}), {bad} wrong" + (f", first at {first_bad}" if bad else ""), flush=True)
        ok = ok and bad == 0
        continue
    Gs, wet, full = G, WET, FULL
    if not Gs and seed & 3 == 1 and not a.plain:        # the board's table of discrete rules
        from demo_table import DEMO
        gen, gseed, wet, word = DEMO[(seed >> 2) & 31]
        Gs, full = getattr(wv, gen)(wv.Rng(gseed)), bool(word >> 62 & 1)
        assert wv.rule_word(Gs, wet, full) == word, "demo_table.py does not match world.py"
    if Gs:                                              # the soup follows the rule's states
        P = dict(override(P, Gs["kind"] in ("gen", "topo"), Gs["nlast"], full),
                 name=f"{P['name']} soup" + ("" if G else f", {Gs['desc']}{' wet' if wet else ''}"))
    g, _ = soup_grid(P, soup)
    bad, first_bad = 0, None
    for n in range(1, max(gens) + 1):
        if Gs:
            g = (wv.step_wet if wet else wv.step_rule)(g.astype(np.int32), Gs)
        else:
            g = step(g, P)
        if n in gens and gens[n] != gen_hash(g):
            bad += 1
            first_bad = first_bad or n
    print(f"seed {seed:#x} fam{P['fam']} {P['name']}: {len(gens)} generations checked "
          f"({min(gens)}..{max(gens)}), {bad} wrong" + (f", first at {first_bad}" if bad else ""), flush=True)
    ok = ok and bad == 0
if WORD is not None and not a.keep:
    subprocess.run(["powershell", "-NoProfile", "-File", os.path.join(HERE, "read_uart.ps1"), "-Port", a.port,
                    "-Seconds", "0.2", "-Send", "X"], capture_output=True)
print("PASS" if ok else "FAIL")
sys.exit(0 if ok else 1)
