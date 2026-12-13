"""Seed -> world. Bit-exact model of src/seed_ctrl.v (hash, parameter decode, soup generator).

Everything about a world follows from one 32-bit seed, so stepping the seed
back and forth reproduces worlds without storing any history.
"""
import numpy as np
from ca_core import W, H, FAM_GEN, FAM_CYC, FAM_ADD, FAM_BZ

M32 = 0xFFFFFFFF
POLY = 0x80200003            # x^32 + x^22 + x^2 + x + 1, Galois, right shift
GOLD = 0x9E3779B9
STEPS = 16                   # LFSR steps per cell position

MOORE, VN, DIAG, HEX = 0xFF, 0x5A, 0xA5, 0x7E


def lfsr_fwd(s):
    return (s >> 1) ^ (POLY if s & 1 else 0)


def lfsr_back(s):
    return (((s ^ POLY) << 1) | 1) & M32 if s & 0x80000000 else (s << 1) & M32


def mix_round(s):
    rot = ((s << 7) | (s >> 25)) & M32
    s = (s + (rot ^ GOLD)) & M32
    for _ in range(32):
        s = lfsr_fwd(s)
    return s


def bits(v, hi, lo):
    return (v >> lo) & ((1 << (hi - lo + 1)) - 1)


def _m(digits):
    return sum(1 << int(c) for c in digits)


# (name, B, S, states, blob_ok, trail)   -- must match gen_rom in seed_ctrl.v
GEN_RULES = [
    ("BriansBrain", "2", "", 3, 0, 0), ("StarWars", "2", "345", 4, 1, 0),
    ("BelZhab", "23", "23", 8, 1, 0), ("Bloomerang", "34678", "234", 24, 1, 0),
    ("Bombers", "24", "345", 25, 0, 0), ("Brain6", "246", "6", 3, 0, 0),
    ("Cooties", "2", "23", 8, 1, 0), ("EbbFlow", "36", "012478", 18, 1, 0),
    ("EbbFlowII", "37", "012468", 18, 1, 0), ("Faders", "2", "2", 25, 0, 0),
    ("Fireworks", "13", "2", 21, 1, 0), ("FlamingStarbows", "23", "347", 8, 1, 0),
    ("Glissergy", "245678", "035678", 5, 1, 0), ("MeteorGuns", "3", "01245678", 8, 1, 0),
    ("PrairieOnFire", "34", "345", 6, 0, 0), ("RainZha", "23", "2", 8, 0, 0),
    ("Rake", "2678", "3467", 6, 1, 0), ("SoftFreeze", "38", "13458", 6, 1, 0),
    ("Spirals", "234", "2", 5, 1, 0), ("Sticks", "2", "3456", 6, 0, 0),
    ("ThrillGrill", "34", "1234", 48, 1, 0), ("TransersII", "26", "0345", 6, 1, 0),
    ("Wanderers", "34678", "345", 5, 0, 0), ("Worms", "2356", "3467", 6, 1, 0),
    ("Xtasy", "2356", "1456", 16, 1, 0), ("LivingOnTheEdge", "3", "345", 6, 0, 0),
    ("Life", "3", "23", 2, 0, 1), ("DryLife", "37", "23", 2, 0, 1),
    ("TwoByTwo", "36", "125", 2, 0, 1), ("Amoeba", "357", "1358", 2, 0, 1),
    ("LowDeath", "368", "238", 2, 0, 1), ("Lava", "45678", "12345", 8, 0, 0),
]

# (states, threshold, neighbourhood)     -- must match cyc_rom in seed_ctrl.v
CYC_RULES = [
    (14, 1, VN), (10, 1, VN), (8, 1, VN), (12, 1, VN),
    (16, 1, MOORE), (20, 1, MOORE), (24, 1, MOORE), (5, 2, MOORE),
    (6, 2, MOORE), (3, 3, MOORE), (4, 3, MOORE), (7, 2, MOORE),
    (16, 1, HEX), (10, 1, HEX), (4, 2, HEX), (5, 2, HEX),
]


def derive(seed):
    """Return (P, soup_state). P holds every register value the hardware uses."""
    s = seed & M32
    for _ in range(4):
        s = mix_round(s)
    h0 = s
    s = mix_round(s)
    h1 = s
    s = mix_round(s)
    soup = s | 1

    famsel = bits(h0, 2, 0)
    fam = [FAM_GEN, FAM_GEN, FAM_GEN, FAM_CYC, FAM_CYC, FAM_BZ, FAM_BZ, FAM_ADD][famsel]
    symsel = bits(h0, 9, 8)
    sym = [0, 1, 0, 3][symsel]              # bit0: mirror X, bit1: mirror Y
    P = dict(seed=seed, fam=fam, nmask=MOORE, nlast=63, bmask=0, smask=0, flag=0, thr=1,
             k1=0, k2=0, inc=0, sym=sym, region=0, hw=0, hh=0, dens=256, name="")

    if fam == FAM_GEN:
        name, b, sv, n, blob_ok, trail = GEN_RULES[bits(h0, 7, 3)]
        P.update(name=name, bmask=_m(b), smask=_m(sv), flag=trail,
                 nlast=[7, 15, 31, 63][bits(h0, 14, 13)] if trail else n - 1)
        if blob_ok and bits(h0, 12, 12):
            P.update(region=1, hw=12, hh=12, dens=128, sym=3)
        else:
            P.update(dens=[48, 64, 80, 96][bits(h0, 11, 10)])
        P.update(spd=2 + bits(h0, 15, 15), pstyle=bits(h0, 17, 17), zblack=1)
    elif fam == FAM_CYC:
        n, thr, nm = CYC_RULES[bits(h0, 6, 3)]
        P.update(name=f"cyc{n}/{thr}", nlast=n - 1, thr=thr, nmask=nm,
                 spd=2 + bits(h0, 15, 15), pstyle=int(bits(h0, 18, 17) != 0), zblack=0)
    elif fam == FAM_BZ:
        k1 = bits(h0, 27, 26); k2 = bits(h0, 29, 28)
        P.update(name="bz", k1=1 if k1 == 3 else k1, k2=1 if k2 == 3 else k2,
                 inc=3 + bits(h1, 27, 24) + 4 * bits(h1, 28, 28),
                 dens=256 if bits(h0, 10, 10) else 64,
                 spd=1 + bits(h0, 15, 15), pstyle=bits(h0, 17, 17), zblack=0)
    else:
        P.update(name="add", nlast=[1, 3, 7, 3][bits(h1, 30, 29)],
                 nmask=[MOORE, VN, DIAG, MOORE][bits(h0, 4, 3)], flag=bits(h1, 31, 31),
                 region=1, hw=2 + bits(h0, 6, 5), hh=1 + bits(h0, 8, 7), sym=3,
                 spd=4, pstyle=1, zblack=1)

    P["dens_gen"] = [48, 64, 80, 96][bits(h0, 11, 10)]
    P["dens_gs"] = 4 << bits(h0, 11, 10)              # Gray-Scott: blocks seeded, of 256
    P["h0"], P["h1"] = h0, h1

    # palette
    num, den = (255, max(1, P["nlast"])) if fam == FAM_GEN else (256, P["nlast"] + 1)
    P["pk"] = num // den
    P["pperm"] = bits(h0, 21, 19)
    P["pcycle"] = [0, 0, 2, 1][bits(h0, 23, 22)]      # 0 = static, else frame >> n
    P["grid"] = int(bits(h0, 25, 24) == 3)
    pr = bits(h1, 5, 0) << 2
    pg = (pr + 64 + bits(h1, 11, 6)) & 255
    pb = (pg + 64 + bits(h1, 17, 12)) & 255
    P["pphase"] = (pr, pg, pb)
    P["pfreq"] = tuple(2 if bits(h1, 19 + 2 * i, 18 + 2 * i) == 3 else 1 for i in range(3))
    return P, soup


def override(P, two, nlast, full=False):
    """P as seed_ctrl makes it under an overriding rule word (ovr): the soup values and the palette
    scale follow the rule's states (`two`: cells are dead or alive, as in Generations; else nlast + 1
    states), and with `full` (bit 62 of the word) the soup covers the whole grid."""
    Q = dict(P, fam=FAM_GEN if two else FAM_CYC, nlast=nlast,
             pk=255 // max(1, nlast) if two else 256 // (nlast + 1))
    if full:
        Q.update(region=0, dens=P["dens_gen"] if two else 256)
    return Q


def soup_grid(P, soup):
    """Initial grid. The cell at folded source index k takes its value from the
    LFSR state 16*k steps after `soup`; mirrored cells reuse the source index
    (the hardware walks the LFSR backwards to get there).
    Returns (grid, lfsr_state_after) so a re-soup can chain from it."""
    states = np.empty(W * H, dtype=np.uint32)
    s = soup
    for k in range(W * H):
        states[k] = s
        for _ in range(STEPS):
            s = lfsr_fwd(s)
    ys, xs = np.mgrid[0:H, 0:W]
    xf = np.where(xs < W // 2, xs, W - 1 - xs)
    yf = np.where(ys < H // 2, ys, H - 1 - ys)
    sx = xf if P["sym"] & 1 else xs
    sy = yf if P["sym"] & 2 else ys
    idx = sy * W + sx
    st = states[idx]
    r8 = (st >> 24) & 0xFF
    r6 = (st >> 16) & 0x3F
    val = np.ones_like(r6) if P["fam"] == FAM_GEN else r6 % (P["nlast"] + 1)
    on = r8 < P["dens"]
    if P["region"]:
        on &= (xf >= W // 2 - P["hw"]) & (yf >= H // 2 - P["hh"])
    g = np.where(on, val, 0).astype(np.uint8)
    last = int(states[idx[H - 1, W - 1]])
    return g, last


def resoup_state(last):
    return mix_round(last) | 1
