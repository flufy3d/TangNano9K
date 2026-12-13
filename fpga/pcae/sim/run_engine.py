"""Cell-exact check of src/ca_engine.v against the models (needs iverilog).

    python run_engine.py [v1] [base] [tug] [topo] [gaze] [flow] [wet]      (default: all)

v1     the four original families at 320x180 against model/ca_core.py
others genomes drawn by model/v2/world.py at 400x240 against its rule(): base = gen / cyc / bz as
       v2 draws them, wet = those swept wet, and the families tug, topo, gaze, flow
Every case runs GENS generations from a random grid and compares every cell.
"""
import os, subprocess, sys
import numpy as np

os.environ["PCAE_GRID"] = "320x180"          # ca_engine default parameters

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "model"))
sys.path.insert(0, os.path.join(HERE, "..", "model", "v2"))
import ca_core
from ca_core import FAM_GEN, FAM_CYC, FAM_ADD, FAM_BZ
import world as wv

BUILD = os.path.join(HERE, "sim_build")
IV = os.environ.get("IVERILOG", r"C:\msys64\ucrt64\bin\iverilog.exe")
VVP = os.environ.get("VVP", r"C:\msys64\ucrt64\bin\vvp.exe")
GENS = 3


def pack(P):
    """A v1 parameter set as the rule word."""
    v = P["fam"] | P["nmask"] << 3 | P["nlast"] << 11 | P["bmask"] << 17 | P["smask"] << 26
    v |= P["flag"] << 35 | P["thr"] << 36 | P["k1"] << 40 | P["k2"] << 42 | P["inc"] << 44
    return v


def build(w, h, aw):
    out = os.path.join(BUILD, f"tb_engine_{w}.vvp")
    src = [os.path.join(HERE, "..", "src", f) for f in ("ca_engine.v", "grid_ram.v")]
    subprocess.check_call([IV, "-g2005", "-DSIM_RAM", "-o", out, f"-Ptb_engine.W={w}", f"-Ptb_engine.H={h}",
                           f"-Ptb_engine.AW={aw}", os.path.join(HERE, "tb_engine.v")] + src)
    return os.path.basename(out)


def run(vvp, word, g0):
    with open(os.path.join(BUILD, "init.hex"), "w") as f:
        f.write("\n".join(f"{v:02x}" for v in g0.ravel()) + "\n")
    subprocess.check_call([VVP, vvp, f"+prm={word:x}", f"+gens={GENS}"], cwd=BUILD, stdout=subprocess.DEVNULL)
    return np.array([int(l, 16) for l in open(os.path.join(BUILD, "out.hex"))], dtype=np.int32).reshape(g0.shape)


def report(label, got, ref):
    bad = int((got != ref).sum())
    print(f"{label}: mismatches={bad}", flush=True)
    if bad:
        ys, xs = np.nonzero(got != ref)
        print("   first:", [(int(y), int(x), int(got[y, x]), int(ref[y, x])) for y, x in list(zip(ys, xs))[:6]])
    return bad == 0


def v1_cases(rng):
    vvp = build(ca_core.W, ca_core.H, 16)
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
        g0 = rng.integers(0, hi, (ca_core.H, ca_core.W)).astype(np.uint8)
        if P["fam"] == FAM_GEN:
            g0 = np.minimum(g0, P["nlast"]).astype(np.uint8)
        ref = g0
        for _ in range(GENS):
            ref = ca_core.step(ref, P)
        ok &= report(f"v1 fam={P['fam']} nlast={P['nlast']} nmask={P['nmask']:02x}", run(vvp, pack(P), g0), ref)
    return ok


def genomes(gen_fn, count, first, want=lambda G: True):
    """The first `count` genomes the generator draws from seeds first, first+1, ... that the engine
    has and that `want` accepts."""
    out, seed = [], first
    while len(out) < count:
        G = gen_fn(wv.Rng(seed))
        if wv.rule_word(G) is not None and want(G):
            out.append((seed, G))
        seed += 1
    return out


def v2_cases(rng, which):
    sets = dict(
        base=[(g, 2, lambda G: True, False) for g in (wv.g_gen_classic, wv.g_gen_wild, wv.g_cyc, wv.g_bz)],
        tug=[(wv.g_tug, 2, lambda G: G["flag"] == 0, False), (wv.g_tug, 2, lambda G: G["flag"] == 1, False),
             (wv.g_tug, 1, lambda G: G["n"] == 64, False), (wv.g_tug, 1, lambda G: G["n"] == 3, False)],
        topo=[(wv.g_topo, 2, lambda G: G["flag"] == 0, False), (wv.g_topo, 2, lambda G: G["flag"] == 1, False)],
        gaze=[(wv.g_gaze, 2, lambda G, c=c, f=f, s=s: G["core"] == c and G["fk"] == f and G["speak"] == s, False)
              for s in (0, 1) for c in ("cyc", "tug") for f in ("none", "bandx", "bandy", "quilt", "polar")],
        flow=[(wv.g_flow, 1, lambda G, n=n, f=f: G["n"] == n and G["fk"] == f, False)
              for n, f in ((16, "none"), (32, "none"), (64, "none"), (64, "bandx"), (32, "bandy"), (16, "quilt"),
                           (64, "quilt"), (64, "polar"), (32, "polar"))],
        wet=[(g, 2, lambda G: True, True) for g in (wv.g_gen_classic, wv.g_gen_wild, wv.g_bz, wv.g_cyc)],
    )
    vvp = build(wv.W, wv.H, 17)
    ok = True
    for name in which:
        for gen_fn, count, want, wet in sets[name]:
            for seed, G in genomes(gen_fn, count, 0x200, want):
                n = G["n"]
                if G["kind"] in ("gen", "topo"):        # dead, alive and a few dying cells
                    u = rng.integers(0, 8, (wv.H, wv.W))
                    g0 = np.where(u < 4, 0, np.where(u < 7, 1, rng.integers(0, n, (wv.H, wv.W))))
                else:
                    g0 = rng.integers(0, n, (wv.H, wv.W))
                g0 = g0.astype(np.int32)
                ref = g0
                for _ in range(GENS):
                    ref = wv.step_wet(ref, G) if wet else wv.step_rule(ref, G)
                word = wv.rule_word(G, wet)
                ok &= report(f"{name} {seed:#x} {G['desc']}{' wet' if wet else ''} [{word:015x}]", run(vvp, word, g0), ref)
    return ok


def main():
    os.makedirs(BUILD, exist_ok=True)
    which = sys.argv[1:] or ["v1", "base", "tug", "topo", "gaze", "flow", "wet"]
    rng = np.random.default_rng(42)
    ok = True
    if "v1" in which:
        ok &= v1_cases(rng)
    ok &= v2_cases(rng, [w for w in which if w != "v1"])
    print("PASS" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
