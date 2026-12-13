"""pcae2_core (grid in the PSRAM) against the model (needs iverilog):

    python run_core2.py [full] [rule=<family>:<genome seed>[:wet][:full]] [seed ...]

By default a 200x120 world on a small raster, which takes a few minutes per seed; "full" runs the
real 400x240 world on the real 800x480 raster, which takes the better part of an hour.

Checks, cell for cell and pixel for pixel: the initial soup, the grid after GENS generations and
the video frame showing that generation. The PSRAM is two behavioural HyperRAM dies behind the
real controller and the vendor's I/O register models.

With rule= the worlds take their rule from a genome of model/v2/world.py (family gen, cyc, bz, tug,
topo, gaze or flow; the first genome from that seed on that the engine has), given to the core as
its rule override; the soup layout and the palette stay those of the seed (":full": the soup
covers the whole grid).
"""
import os, re, subprocess, sys

FULL = "full" in sys.argv[1:]
RULE = next((a[5:] for a in sys.argv[1:] if a.startswith("rule=")), None)
if FULL:
    T = dict(W=400, H=240, H_ACT=800, H_FP=210, H_SYNC=20, H_BP=26, V_ACT=480, V_FP=22, V_SYNC=10, V_BP=13)
else:
    T = dict(W=200, H=120, H_ACT=400, H_FP=16, H_SYNC=8, H_BP=16, V_ACT=240, V_FP=4, V_SYNC=2, V_BP=4)
W, H, S, HA, VA = T["W"], T["H"], 2, T["H_ACT"], T["V_ACT"]
os.environ["PCAE_GRID"] = f"{W}x{H}"

import numpy as np
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "model"))
from ca_core import step, palette_lut, gen_hash
from seedmap import derive, soup_grid, override
sys.path.insert(0, os.path.join(HERE, "..", "model", "v2"))
import world as wv

G = WORD = None
WET = FULL = False
if RULE:
    wv.set_size(W, H)
    fam, gseed, *opts = RULE.split(":")
    WET, FULL = "wet" in opts, "full" in opts
    gseed = int(gseed, 0)
    while True:
        G = dict(gen=wv.g_gen_wild, cyc=wv.g_cyc, bz=wv.g_bz, tug=wv.g_tug, topo=wv.g_topo, gaze=wv.g_gaze,
                 flow=wv.g_flow)[fam](wv.Rng(gseed))
        WORD = wv.rule_word(G, WET, FULL)
        if WORD is not None:
            break
        gseed += 1
    print(f"rule {G['desc']}{' wet' if WET else ''} (genome seed {gseed:#x}) = {WORD:016x}")

IV = os.environ.get("IVERILOG", r"C:\msys64\ucrt64\bin\iverilog.exe")
VVP = os.environ.get("VVP", r"C:\msys64\ucrt64\bin\vvp.exe")
PRIM = os.environ.get("GOWIN_PRIM", r"D:\Tools\Gowin\Gowin_V1.9.12.04_x64\IDE\simlib\gw1n\prim_sim.v")
SRC = ["pcae2_core.v", "row_xfer.v", "psram.v", "seed_ctrl.v", "ca_engine.v", "grid_ram.v", "palette.v"]
GENS = 2


def check(seed):
    build = os.path.join(HERE, "sim_build", f"core2{'f' if FULL else ''}_{seed:x}" + (f"_{WORD:x}" if RULE else ""))
    os.makedirs(build, exist_ok=True)
    out = os.path.join(build, "tb_core2.vvp")
    subprocess.check_call([IV, "-g2005", "-s", "tb_core2", "-o", out, f"-Ptb_core2.SEED={seed}", f"-Ptb_core2.GENS={GENS}"]
                          + ([f"-Ptb_core2.OVR=1", f"-Ptb_core2.RULE=64'h{WORD:x}"] if RULE else [])
                          + [f"-Ptb_core2.{k}={v}" for k, v in T.items()] + [
                           os.path.join(HERE, "tb_core2.v"), os.path.join(HERE, "hyperram_model.v")]
                          + [os.path.join(HERE, "..", "src", f) for f in SRC] + [PRIM])
    log = subprocess.run([VVP, out], cwd=build, capture_output=True, text=True).stdout
    grid = lambda name: np.array([int(l, 16) for l in open(os.path.join(build, name))], dtype=np.uint8).reshape(H, W)
    P, soup = derive(seed)
    if RULE:                                # the soup and the palette scale follow the rule's states
        P = override(P, G["kind"] in ("gen", "topo"), G["nlast"], FULL)
    g, _ = soup_grid(P, soup)
    res = {"soup": int((grid("soup.hex") != g).sum())}
    want = []
    for _ in range(GENS):
        if RULE:
            g = (wv.step_wet if WET else wv.step_rule)(g.astype(np.int32), G)
        else:
            g = step(g, P)
        want.append(gen_hash(g))
    got_h = {int(n): int(h, 16) for n, h in re.findall(r"hash (\d+) ([0-9a-f]{8})", log)}
    res["hash"] = sum(got_h.get(i + 1) != h for i, h in enumerate(want))
    res["grid"] = int((grid("grid.hex") != g).sum())
    frame_no = int(re.search(r"frame counter (\d+)", log).group(1))
    fb = np.array([int(l, 16) for l in open(os.path.join(build, "frame.hex"))], dtype=np.uint32).reshape(VA, HA)
    got = np.stack([(fb >> 16) & 255, (fb >> 8) & 255, fb & 255], -1).astype(np.int32)
    osd = np.zeros((VA, HA), bool); osd[24:80, 24:288] = True          # seed read-out area
    best = None
    for fr in (frame_no - 1, frame_no, frame_no + 1):                  # palette-cycle phase of that frame
        if RULE:                            # flow: the colours turn back by inc per generation
            shown = (g - G["inc"] * GENS) & G["nlast"] if G["kind"] == "flow" else g
            cells = palette_lut(dict(P, zblack=0), fr)[shown]
            if P["zblack"]:
                cells = np.where((g == 0)[..., None], 0, cells)
        else:
            cells = palette_lut(P, fr)[g]
        ref = np.repeat(np.repeat(cells, S, 0), S, 1).astype(np.int32)
        if P["grid"]:
            yy, xx = np.mgrid[0:VA, 0:HA]
            ref = np.where(((yy % S == S - 1) | (xx % S == S - 1))[..., None], ref >> 1, ref)
        bad = int(((got != ref).any(-1) & ~osd).sum())
        best = bad if best is None else min(best, bad)
    res["frame"] = best
    print(f"seed {seed:#x} fam{P['fam']} {P['name']} sym{P['sym']} pal{P['pstyle']} cyc{P['pcycle']} "
          f"grid{P['grid']}: mismatches {res}", flush=True)
    return all(v == 0 for v in res.values())


if __name__ == "__main__":
    seeds = [int(a, 0) for a in sys.argv[1:] if a != "full" and not a.startswith("rule=")] or [0, 5, 4, 0x12]
    ok = all([check(s) for s in seeds])
    print("PASS" if ok else "FAIL")
    sys.exit(0 if ok else 1)
