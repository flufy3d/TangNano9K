"""Bit-exact reference model of the PCAE cell datapath (numpy).

The RTL in ../src/ca_engine.v and ../src/palette.v must match this file exactly; sim/ compares them.
Grid is H x W (PCAE_GRID=WxH in the environment), 6-bit cells, mirror-reflecting edges (x=-1 == x=1).
"""
import os
import numpy as np

# grid size: 266x160 for the 5-inch LCD build (default), 320x180 for HDMI
W, H = (int(v) for v in os.environ.get("PCAE_GRID", "266x160").split("x"))

FAM_GEN, FAM_CYC, FAM_ADD, FAM_BZ = 0, 1, 2, 3

# neighbour order (bit index in nmask): NW N NE W E SW S SE
OFFS = [(-1, -1), (-1, 0), (-1, 1), (0, -1), (0, 1), (1, -1), (1, 0), (1, 1)]


def neighbours(g):
    """Return list of 8 arrays, mirror-reflected at the edges."""
    p = np.pad(g, 1, mode="reflect")
    return [p[1 + dy:1 + dy + H, 1 + dx:1 + dx + W] for dy, dx in OFFS]


def step(g, P):
    """One generation. P is a dict of rule parameters (see seedmap.py)."""
    g = g.astype(np.int32)
    nb = neighbours(g)
    mask = [(P["nmask"] >> i) & 1 for i in range(8)]
    fam = P["fam"]
    nlast = P["nlast"]                      # N-1
    succ = np.where(g == nlast, 0, g + 1) & 63

    target = succ if fam == FAM_CYC else np.ones_like(g)
    cnt = np.zeros_like(g)
    ssum = np.zeros_like(g)
    nz = np.zeros_like(g)
    ill = np.zeros_like(g)
    for i in range(8):
        if not mask[i]:
            continue
        cnt += (nb[i] == target)
        ssum += nb[i]
        nz += (nb[i] != 0)
        ill += (nb[i] == 63)

    if fam == FAM_GEN:
        B = ((P["bmask"] >> cnt) & 1).astype(bool)
        S = ((P["smask"] >> cnt) & 1).astype(bool)
        new = np.where(g == 1, np.where(S, 1, succ),
              np.where(g == 0, np.where(B, 1, 0),
                       np.where(B & bool(P["flag"]), 1, succ)))
    elif fam == FAM_CYC:
        new = np.where(cnt >= P["thr"], succ, g)
    elif fam == FAM_ADD:                     # additive mod 2^k
        new = (ssum + (g if P["flag"] else 0)) & nlast
    else:  # BZ hodgepodge, 64 states, ill = 63, division-free mean
        a = nz - ill
        healthy = (a >> P["k1"]) + (ill >> P["k2"])
        infected = np.minimum(63, ((ssum + g) >> 3) + P["inc"])
        new = np.where(g == 0, healthy, np.where(g == 63, 0, infected))
    return new.astype(np.uint8)


# ---------------------------------------------------------------- palette
def palette_lut(P, frame=0):
    """64-entry RGB table for the current parameters (uint8 [64,3])."""
    c = np.arange(64, dtype=np.int32)
    K = P["pk"]
    if P["fam"] == FAM_GEN:
        t = (~(((c - 1) & 63) * K)) & 255
    else:
        t = (c * K) & 255
    if P["pcycle"]:
        t = (t + ((frame >> P["pcycle"]) & 255)) & 255 if P["pstyle"] else t
    out = np.zeros((64, 3), dtype=np.int32)
    if P["pstyle"] == 0:                    # fire ramp
        t3 = t * 3
        v = [np.clip(t3, 0, 255), np.clip(t3 - 256, 0, 255), np.clip(t3 - 512, 0, 255)]
        perm = [(0, 1, 2), (0, 2, 1), (1, 0, 2), (2, 0, 1), (1, 2, 0), (2, 1, 0)][P["pperm"] % 6]
        for ch in range(3):
            out[:, ch] = v[perm[ch]]
    else:                                   # triangle waves
        for ch in range(3):
            u = (t * P["pfreq"][ch] + P["pphase"][ch]) & 255
            out[:, ch] = np.where(u < 128, u * 2, (255 - u) * 2)
    if P["zblack"]:
        out[0] = 0
    return out.astype(np.uint8)


def gen_hash(g):
    """The checksum pcae2_core reports for a generation: its cells in raster order through a 32-bit shift register."""
    h = 0xFFFFFFFF
    for c in g.reshape(-1).tolist():
        h = ((h << 1) & 0xFFFFFFFF) ^ (0x04C11DB7 if h >> 31 else 0) ^ c
    return h
