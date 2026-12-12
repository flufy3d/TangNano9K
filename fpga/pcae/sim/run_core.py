"""pcae_core against the model: python run_core.py [lcd|hdmi] [seed ...]  (needs iverilog).

Checks, cell for cell and pixel for pixel: the initial soup, the grid after
GENS generations, the video frame showing that generation, and a re-soup.
"""
import os, re, subprocess, sys

TARGETS = {
    "lcd":  dict(W=266, H=160, SCALE=3, X_OFF=1, H_ACT=800, H_FP=210, H_SYNC=20, H_BP=26,
                 V_ACT=480, V_FP=22, V_SYNC=10, V_BP=13),
    "hdmi": dict(W=320, H=180, SCALE=4, X_OFF=0, H_ACT=1280, H_FP=110, H_SYNC=40, H_BP=220,
                 V_ACT=720, V_FP=5, V_SYNC=5, V_BP=20),
}
args = sys.argv[1:]
target = args.pop(0) if args and args[0] in TARGETS else "lcd"
T = TARGETS[target]
os.environ["PCAE_GRID"] = f"{T['W']}x{T['H']}"

import numpy as np
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "model"))
from ca_core import step, palette_lut, W, H
from seedmap import derive, soup_grid, resoup_state

BUILD = os.path.join(HERE, "sim_build", target)
IV = os.environ.get("IVERILOG", r"C:\msys64\ucrt64\bin\iverilog.exe")
VVP = os.environ.get("VVP", r"C:\msys64\ucrt64\bin\vvp.exe")
SRC = ["pcae_core.v", "seed_ctrl.v", "ca_engine.v", "grid_ram.v", "palette.v"]
GENS = 2


def grid(name):
    return np.array([int(l, 16) for l in open(os.path.join(BUILD, name))], dtype=np.uint8).reshape(H, W)


def check(seed):
    os.makedirs(BUILD, exist_ok=True)
    out = os.path.join(BUILD, "tb_core.vvp")
    defs = [f"-Ptb_core.{k}={v}" for k, v in T.items()] + [f"-Ptb_core.SEED={seed}", f"-Ptb_core.GENS={GENS}"]
    subprocess.check_call([IV, "-g2005", "-DSIM_RAM", "-o", out] + defs + [os.path.join(HERE, "tb_core.v")]
                          + [os.path.join(HERE, "..", "src", f) for f in SRC])
    log = subprocess.run([VVP, out], cwd=BUILD, capture_output=True, text=True).stdout
    P, soup = derive(seed)
    g0, last = soup_grid(P, soup)
    res = {"soup": int((grid("soup.hex") != g0).sum())}
    g = g0
    for _ in range(GENS):
        g = step(g, P)
    res["grid"] = int((grid("grid.hex") != g).sum())
    frame_no = int(re.search(r"frame counter (\d+)", log).group(1))
    VA, HA, S, X0 = T["V_ACT"], T["H_ACT"], T["SCALE"], T["X_OFF"]
    fb = np.array([int(l, 16) for l in open(os.path.join(BUILD, "frame.hex"))], dtype=np.uint32).reshape(VA, HA)
    got = np.stack([(fb >> 16) & 255, (fb >> 8) & 255, fb & 255], -1).astype(np.int32)
    osd = np.zeros((VA, HA), bool); osd[24:80, 24:288] = True          # seed read-out area
    best = None
    for fr in (frame_no - 1, frame_no, frame_no + 1):                  # palette-cycle phase of that frame
        cells = np.repeat(np.repeat(palette_lut(P, fr)[g], S, 0), S, 1).astype(np.int32)
        if P["grid"]:
            yy, xx = np.mgrid[0:H * S, 0:W * S]
            cells = np.where(((yy % S == S - 1) | (xx % S == S - 1))[..., None], cells >> 1, cells)
        ref = np.zeros((VA, HA, 3), np.int32)
        ref[:, X0:X0 + W * S] = cells
        bad = int(((got != ref).any(-1) & ~osd).sum())
        best = bad if best is None else min(best, bad)
    res["frame"] = best
    g2, _ = soup_grid(P, resoup_state(last))
    res["resoup"] = int((grid("resoup.hex") != g2).sum())
    print(f"{target} seed {seed:#x} fam{P['fam']} {P['name']} sym{P['sym']} pal{P['pstyle']} cyc{P['pcycle']} "
          f"grid{P['grid']}: mismatches {res}", flush=True)
    return all(v == 0 for v in res.values())


if __name__ == "__main__":
    seeds = [int(a, 0) for a in args] or [0, 5, 4, 0x12]
    ok = all([check(s) for s in seeds])
    print("PASS" if ok else "FAIL")
    sys.exit(0 if ok else 1)
