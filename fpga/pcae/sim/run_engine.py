"""Cell-exact check of src/ca_engine.v against model/ca_core.py (needs iverilog)."""
import os, subprocess, sys
import numpy as np

os.environ["PCAE_GRID"] = "320x180"          # ca_engine default parameters

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "model"))
from ca_core import *

BUILD = os.path.join(HERE, "sim_build")
IV = os.environ.get("IVERILOG", r"C:\msys64\ucrt64\bin\iverilog.exe")
VVP = os.environ.get("VVP", r"C:\msys64\ucrt64\bin\vvp.exe")


def pack(P):
    v = P["fam"] | P["nmask"] << 2 | P["nlast"] << 10 | P["bmask"] << 16 | P["smask"] << 25
    v |= P["flag"] << 34 | P["thr"] << 35 | P["k1"] << 39 | P["k2"] << 41 | P["inc"] << 43
    return v


def main():
    os.makedirs(BUILD, exist_ok=True)
    src = [os.path.join(HERE, "..", "src", f) for f in ("ca_engine.v", "grid_ram.v")]
    subprocess.check_call([IV, "-g2005", "-DSIM_RAM", "-o", os.path.join(BUILD, "tb_engine.vvp"),
                           os.path.join(HERE, "tb_engine.v")] + src)
    rng = np.random.default_rng(42)
    Z = dict(nmask=0xFF, nlast=63, bmask=0, smask=0, flag=0, thr=1, k1=0, k2=0, inc=0)
    cases = [
        dict(Z, fam=FAM_GEN, nlast=1, bmask=0b1000, smask=0b1100),
        dict(Z, fam=FAM_GEN, nlast=19, bmask=0b1000, smask=0b1100, flag=1),
        dict(Z, fam=FAM_GEN, nlast=3, bmask=0b100, smask=0b111000),
        dict(Z, fam=FAM_CYC, nlast=13, thr=1, nmask=0x5A),
        dict(Z, fam=FAM_CYC, nlast=4, thr=2, nmask=0x37),
        dict(Z, fam=FAM_ADD, nlast=7, flag=1, nmask=0xA5),
        dict(Z, fam=FAM_BZ, k1=1, k2=1, inc=12),
        dict(Z, fam=FAM_BZ, k1=0, k2=2, inc=40),
    ]
    ok = True
    for P in cases:
        hi = P["nlast"] + 1 if P["fam"] in (FAM_CYC, FAM_ADD) else (3 if P["fam"] == FAM_GEN else 64)
        g0 = rng.integers(0, hi, (H, W)).astype(np.uint8)
        if P["fam"] == FAM_GEN:
            g0 = np.minimum(g0, P["nlast"]).astype(np.uint8)
        with open(os.path.join(BUILD, "init.hex"), "w") as f:
            f.write("\n".join(f"{v:02x}" for v in g0.ravel()) + "\n")
        gens = 3
        subprocess.check_call([VVP, "tb_engine.vvp", f"+prm={pack(P):x}", f"+gens={gens}"],
                              cwd=BUILD, stdout=subprocess.DEVNULL)
        got = np.array([int(l, 16) for l in open(os.path.join(BUILD, "out.hex"))], dtype=np.uint8).reshape(H, W)
        ref = g0
        for _ in range(gens):
            ref = step(ref, P)
        bad = int((got != ref).sum())
        ok &= bad == 0
        print(f"fam={P['fam']} nlast={P['nlast']} nmask={P['nmask']:02x}: mismatches={bad}")
        if bad:
            ys, xs = np.nonzero(got != ref)
            print("   first:", [(int(y), int(x), int(got[y, x]), int(ref[y, x])) for y, x in list(zip(ys, xs))[:6]])
    print("PASS" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
