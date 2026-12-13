"""PCAE v2 world model (draft specification -- there is no v2 RTL yet).

One 32-bit seed picks independent axes: rule family, rule genome, neighbourhood, initial layout,
symmetry, a second rule (zones / alternation), sparse mutation and palette. Everything is integer
arithmetic drawn from one 32-bit LFSR, so hardware can reproduce it bit for bit.

Grid: 400 x 240 cells (the 800x480 LCD at 2x).

Discrete families (6-bit cells, 3x3 window, mirror edges):
    gen   Generations / Life-like: classic table, mutants of it, or random B/S masks
    cyc   cyclic                    bz    hodgepodge excitable medium
    addm  additive mod m            tot   k-colour totalistic lookup
    tot2  3-colour outer totalistic pile  sandpile (absorbing edges)
    turm  turmites ("ants")         1d    one-dimensional rule scrolled into a space-time picture
    marg  2x2 block (Margolus) particle rules with fading trails
    tug   cyclic states pulled forward by neighbours one ahead and back by neighbours one behind
    gaze  the cell's own state turns its neighbourhood mask (listen) or its broadcast (speak)
    flow  the cell copies the one neighbour its own value points at, plus a constant
    topo  birth / survival indexed by the shape of the live neighbours (number of arcs), not their count
    wet   (a flag on gen and bz) the row above is already the next generation
Continuous families ("small life"):
    gs    Gray-Scott reaction-diffusion, two 16-bit chemicals, 3x3 window, four multiplies per cell
    lenia Lenia, 8-bit cells, 27x27 kernel of 4-bit weights, growth from a lookup table, wrapping edges

A candidate world is auditioned and dropped only if it is meaningless: zero entropy (one flat
colour) or dense noise (neighbouring cells share no information). Then the next genome of the same
family is tried. Discrete worlds are judged after AUDITION generations; continuous worlds only for
flatness, after AUDITION_C generations.
"""
import os
import sys
import numpy as np
from numpy.fft import rfft2, irfft2

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from seedmap import GEN_RULES, CYC_RULES, _m, lfsr_fwd, mix_round, M32, GOLD   # noqa: E402

W, H = 400, 240
N = W * H
YS, XS = np.mgrid[0:H, 0:W]
MOORE, VN, DIAG, HEX = 0xFF, 0x5A, 0xA5, 0x7E
OFFS = [(-1, -1), (-1, 0), (-1, 1), (0, -1), (0, 1), (1, -1), (1, 0), (1, 1)]   # nmask bit order
RING = [1, 2, 4, 7, 6, 5, 3, 0]                 # clockwise position p (N NE E SE S SW W NW) -> nmask bit
N_CHOICES = [2, 3, 4, 5, 6, 8, 10, 12, 16, 20, 24, 32, 48, 64]
TRAILS = [7, 15, 31, 63]
AUDITION = 256
AUDITION_C = {"gs": 200, "lenia": 120}
MAX_ATTEMPTS = 32


def set_size(w, h):
    """Another grid size, for simulations of a smaller world. Call it before drawing a genome."""
    global W, H, N, YS, XS, _PAR, _PAIR_L, _PAIR_U
    W, H, N = w, h, w * h
    YS, XS = np.mgrid[0:H, 0:W]
    _PAR = (XS + YS) & 1
    _PAIR_L = (_PAR == 0) & (XS >= 1)
    _PAIR_U = (_PAR == 1) & (YS >= 1)


# ------------------------------------------------------------------ random numbers
class Rng:
    """All draws come from the v1 mixing round (32 LFSR steps and one add per draw)."""

    def __init__(self, seed, attempt=0):
        s = seed & M32
        for _ in range(4):
            s = mix_round(s)
        self.s = mix_round((s + attempt * GOLD) & M32)

    def u32(self):
        self.s = mix_round(self.s)
        return self.s

    def bits(self, n):
        return self.u32() >> (32 - n)

    def below(self, n):                         # 0 .. n-1, multiply-shift instead of modulo
        return (self.bits(16) * n) >> 16

    def rng(self, lo, hi):                      # lo .. hi inclusive
        return lo + self.below(hi - lo + 1)

    def pick(self, seq):
        return seq[self.below(len(seq))]

    def chance(self, p256):
        return self.bits(8) < p256


def _jump_tables(steps):
    """LFSR stepping is linear, so `steps` steps are four byte-indexed table lookups."""
    tabs = []
    for byte in range(4):
        t = []
        for v in range(256):
            s = v << (8 * byte)
            for _ in range(steps):
                s = lfsr_fwd(s)
            t.append(s)
        tabs.append(t)
    return tabs


_J16 = _jump_tables(16)


def cell_field(start):
    """Per-cell random word: cell k gets the LFSR state 16*k steps after `start` (as in v1)."""
    t0, t1, t2, t3 = _J16
    out = [0] * N
    s = start | 1
    for k in range(N):
        out[k] = s
        s = t0[s & 255] ^ t1[(s >> 8) & 255] ^ t2[(s >> 16) & 255] ^ t3[s >> 24]
    return np.array(out, dtype=np.uint32).reshape(H, W)


def popc(m):
    return bin(m).count("1")


def pick_mask(r, minpop, p_plain):
    """Neighbourhood: usually a symmetric classic, sometimes any lopsided subset."""
    if r.chance(p_plain):
        return r.pick([MOORE, MOORE, MOORE, VN, HEX, DIAG])
    while True:
        m = r.bits(8)
        if popc(m) >= minpop:
            return m


# ------------------------------------------------------------------ rule genomes
def g_gen_classic(r):
    name, b, sv, n, _, trail = r.pick(GEN_RULES)
    nl = r.pick(TRAILS) if trail else n - 1
    return dict(kind="gen", bmask=_m(b), smask=_m(sv), nlast=nl, flag=trail, nmask=MOORE, n=nl + 1, desc=name)


def g_gen_mutant(r):
    G = g_gen_classic(r)
    for _ in range(r.pick([1, 1, 2, 2, 3])):
        bit = 1 + r.below(17)                   # B1..B8, S0..S8; never B0
        if bit < 9:
            G["bmask"] ^= 1 << bit
        else:
            G["smask"] ^= 1 << (bit - 9)
    if r.bits(1):
        n = r.pick(N_CHOICES)
        if n == 2:
            G.update(nlast=r.pick(TRAILS), flag=1)
        else:
            G.update(nlast=n - 1)
        G["n"] = G["nlast"] + 1
    if r.chance(64):
        G["nmask"] = pick_mask(r, 4, 102)
    G["desc"] = "~" + G["desc"]
    return G


def g_gen_wild(r):
    pb, ps = r.rng(31, 115), r.rng(26, 154)
    b = sum(1 << i for i in range(1, 9) if r.chance(pb))
    s = sum(1 << i for i in range(9) if r.chance(ps))
    n = r.pick(N_CHOICES)
    trail = int(n == 2 or r.chance(38))
    nl = r.pick(TRAILS) if n == 2 else n - 1
    return dict(kind="gen", bmask=b or 4, smask=s, nlast=nl, flag=trail, nmask=pick_mask(r, 4, 192),
                n=nl + 1, desc="genW")


def g_cyc(r):
    if r.chance(90):
        n, thr, nm = r.pick(CYC_RULES)
    else:
        n, thr = r.rng(3, 28), r.pick([1, 1, 2, 2, 3, 4])
        nm = pick_mask(r, thr + 2, 141)
    return dict(kind="cyc", nlast=n - 1, thr=thr, nmask=nm, n=n, desc=f"cyc{n}/{thr}")


def g_bz(r):
    return dict(kind="bz", k1=r.pick([0, 1, 1, 2]), k2=r.pick([0, 1, 1, 2]), inc=r.rng(3, 30),
                nmask=pick_mask(r, 5, 192), nlast=63, n=64, desc="bz")


def g_addm(r):
    m = r.pick([2, 2, 3, 4, 5, 6, 7, 8, 16])
    return dict(kind="addm", m=m, nmask=pick_mask(r, 2, 128), self=r.bits(1), n=m, desc=f"add%{m}")


def g_tot(r):
    k = r.pick([2, 3, 3, 4, 4, 5])
    lam = r.rng(38, 154)
    nm = pick_mask(r, 4, 179)
    T = np.array([[1 + r.below(k - 1) if r.chance(lam) else 0 for _ in range(8 * (k - 1) + 1)]
                  for _ in range(k)], dtype=np.uint8)
    T[0, 0] = 0
    return dict(kind="tot", k=k, T=T, nmask=nm, n=k, desc=f"tot{k}")


def g_tot2(r):
    lam = [r.rng(20, 102), r.rng(51, 205), r.rng(51, 205)]
    T = np.zeros((3, 9, 9), dtype=np.uint8)
    for c in range(3):
        for a in range(9):
            for b in range(9 - a):
                T[c, a, b] = 1 + r.bits(1) if r.chance(lam[c]) else 0
    T[0, 0, 0] = 0
    return dict(kind="tot2", T=T, nmask=MOORE, n=3, desc="tot2")


def g_pile(r):
    nm = r.pick([VN, VN, MOORE, HEX, DIAG]) if r.chance(154) else pick_mask(r, 3, 0)
    return dict(kind="pile", nmask=nm, thr=popc(nm), n=popc(nm) + 2, desc=f"pile{popc(nm)}")


def g_turm(r):
    kc, ks = r.pick([2, 2, 3, 4]), r.pick([1, 2, 2, 3])
    tbl = np.array([[(r.below(kc), r.pick([0, 1, 1, 3, 3, 2]), r.below(ks)) for _ in range(kc)]
                    for _ in range(ks)], dtype=np.int64)          # [state][colour] -> colour, turn, state
    return dict(kind="turm", kc=kc, ks=ks, tbl=tbl, ants=r.pick([2, 4, 8, 12, 20, 40, 80, 150, 300]),
                n=kc + 1, desc=f"ant{kc}x{ks}")


def g_1d(r):
    k = r.pick([2, 2, 3, 3, 4])
    lam = r.rng(77, 192)
    if r.bits(1):                               # totalistic over left + centre + right
        t1 = [1 + r.below(k - 1) if r.chance(lam) else 0 for _ in range(3 * (k - 1) + 1)]
        T = np.array([[[t1[a + b + c] for c in range(k)] for b in range(k)] for a in range(k)], dtype=np.uint8)
    else:
        T = np.array([[[1 + r.below(k - 1) if r.chance(lam) else 0 for _ in range(k)]
                       for _ in range(k)] for _ in range(k)], dtype=np.uint8)
    T[0, 0, 0] = 0
    return dict(kind="1d", k=k, T=T, dir=r.pick("UUDLR"), start=r.pick(["one", "one", "soup", "few"]),
                n=k, desc=f"1d{k}")


MARG_KNOWN = [
    ("BBM", [0, 8, 4, 3, 2, 5, 9, 7, 1, 6, 10, 11, 12, 13, 14, 15]),
    ("Bounce", [0, 8, 4, 3, 2, 5, 9, 14, 1, 6, 10, 13, 12, 11, 7, 15]),
    ("HPP", [0, 8, 4, 12, 2, 10, 9, 14, 1, 6, 5, 13, 3, 11, 7, 15]),
    ("Rot", [0, 2, 8, 12, 1, 10, 9, 11, 4, 6, 5, 14, 3, 7, 13, 15]),
    ("RotII", [0, 2, 8, 12, 1, 10, 9, 13, 4, 6, 5, 7, 3, 14, 11, 15]),
    ("Sand", [0, 4, 8, 12, 4, 12, 12, 13, 8, 12, 12, 14, 12, 13, 14, 15]),
    ("String", [0, 1, 2, 12, 4, 10, 9, 7, 8, 6, 5, 11, 3, 13, 14, 15]),
    ("SwapDiag", [0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15]),
]


def g_marg(r):
    u = r.bits(8)
    if u < 90:
        name, R = r.pick(MARG_KNOWN)
        R = list(R)
    elif u < 205:                               # any particle-conserving permutation
        name, R = "margC", list(range(16))
        for cls in ([1, 2, 4, 8], [3, 5, 6, 9, 10, 12], [7, 11, 13, 14]):
            sh = cls[:]
            for i in range(len(sh) - 1, 0, -1):
                j = r.below(i + 1)
                sh[i], sh[j] = sh[j], sh[i]
            for a, b in zip(cls, sh):
                R[a] = b
    else:
        name = "margW"
        R = [0] + [r.bits(4) for _ in range(14)] + [15 if r.bits(2) else r.bits(4)]
    nl = r.pick([1, 7, 15, 31, 63])
    return dict(kind="marg", R=np.array(R, dtype=np.uint8), nlast=nl, n=nl + 1, desc=name)


def ring_mask(base):
    """A mask given clockwise from north, in nmask bit order."""
    return sum(((base >> p) & 1) << RING[p] for p in range(8))


def tug_masks(r):
    pf, pk = r.rng(60, 200), r.rng(20, 160)
    f = sum(1 << i for i in range(1, 9) if r.chance(pf)) or 2
    k = sum(1 << i for i in range(1, 9) if r.chance(pk))
    return f, k, r.bits(1)


def g_tug(r):
    """bmask: the counts of neighbours one state ahead that pull the cell forward; smask: the counts
    of neighbours one state behind that pull it back; flag: the backward pull wins a tie."""
    n = r.rng(3, 28) if r.bits(1) else r.pick([8, 12, 16, 24, 32, 48, 64])
    f, k, pri = tug_masks(r)
    nm = pick_mask(r, 3, 160)
    return dict(kind="tug", nlast=n - 1, bmask=f, smask=k, flag=pri, nmask=nm, n=n,
                desc=f"tug{n} F{f:03x} K{k:03x} p{pri} m{nm:02x}")


def pick_arc(r):
    if r.bits(8) < 200:
        return (1 << r.pick([1, 1, 2, 2, 3, 3, 3, 4, 5])) - 1
    while True:
        m = r.bits(8)
        if 2 <= popc(m) <= 6:
            return m


def pick_field(r, need):
    """A fixed direction offset per position: (kind, shift, constant)."""
    fk = r.pick(["none"] * 6 + ["polar", "polar", "bandx", "bandy", "quilt"])
    if need and fk == "none":
        fk = "polar"
    return fk, r.pick([3, 4, 5]), r.bits(3)


def octant():
    """Clockwise position of the direction pointing away from the screen centre."""
    dx, dy = 2 * XS - (W - 1), 2 * YS - (H - 1)
    ax, ay = abs(dx), abs(dy)
    return np.where(ay > 2 * ax, np.where(dy < 0, 0, 4),
                    np.where(ax > 2 * ay, np.where(dx > 0, 2, 6),
                             np.where(dy < 0, np.where(dx > 0, 1, 7), np.where(dx > 0, 3, 5))))


def field(fk, sh, fo):
    f = {"none": 0 * XS, "polar": octant(), "bandx": XS >> sh, "bandy": YS >> sh,
         "quilt": (XS >> sh) + (YS >> sh)}[fk]
    return (f + fo) & 7


def g_gaze(r):
    """nmask is the mask for a cell heading north; it turns clockwise with the heading."""
    core = r.pick(["cyc", "cyc", "tug"])
    speak = r.bits(1)
    base = pick_arc(r)
    pb = popc(base)
    ga = r.pick([1, 1, 1, 3, 5, 7, 0])
    gs = r.pick([0, 0, 0, 1, 1, 2])
    fk, sh, fo = pick_field(r, ga == 0)
    n = r.rng(3, 3 * pb + 3)
    thr = 1 if pb < 3 else r.pick([1, 1, 1, 2])
    f, k, pri = tug_masks(r)
    return dict(kind="gaze", core=core, speak=speak, base=base, nmask=ring_mask(base), ga=ga, gs=gs,
                fk=fk, sh=sh, fo=fo, fld=field(fk, sh, fo), nlast=n - 1, thr=thr, bmask=f, smask=k,
                flag=pri, n=n, desc=f"{'speak' if speak else 'listen'}-{core}{n} m{base:02x} a{ga}>>{gs} {fk}")


def g_flow(r):
    n = r.pick([16, 32, 32, 64, 64, 64])
    ga = r.pick([1, 1, 1, 3, 5, 7])
    gs = r.pick([0, 1, 1, 2, 2, 3])
    fk, sh, fo = pick_field(r, False)
    inc = r.pick([1, 1, 1, 1, 3, 5, 0, n // 2 + 1])
    return dict(kind="flow", ga=ga, gs=gs, fk=fk, sh=sh, fo=fo, fld=field(fk, sh, fo), inc=inc,
                nlast=n - 1, n=n, desc=f"flow{n} a{ga}>>{gs} +{inc} {fk}")


def g_topo(r):
    """Generations, with bmask / smask indexed by the shape class of the live neighbours."""
    n = r.pick(N_CHOICES)
    trail = int(n == 2 or r.chance(38))
    nl = r.pick(TRAILS) if n == 2 else n - 1
    b = sum(1 << i for i in range(1, 9) if r.chance(56))
    if r.chance(200):
        b |= 1 << 2                             # touching one body: the growth class
    if r.chance(100):
        b |= 1 << 3
    b = b or 4
    ps = r.pick([90, 150, 210])
    sv = sum(1 << i for i in range(9) if r.chance(ps))
    return dict(kind="topo", bmask=b, smask=sv, nlast=nl, flag=trail, nmask=MOORE, n=nl + 1,
                desc=f"topo B{b:03x} S{sv:03x} n{nl + 1}{'t' if trail else ''}")


# (F, k) * 65536 for Gray-Scott: places on the map with different behaviour, all alive in the model
GS_TABLE = [(1180, 3342), (1442, 3342), (1704, 3408), (1966, 3604), (2228, 3670), (2405, 4253),
            (1966, 4063), (1638, 3932), (2556, 3801), (3801, 4260), (3015, 4129), (4063, 3991),
            (5112, 3998), (2753, 3867), (3277, 4129), (1311, 3604), (1704, 3867)]


def g_gs(r):
    F, K = r.pick(GS_TABLE)
    return dict(kind="gs", F=F + r.rng(-98, 98), K=K + r.rng(-52, 52), grad=r.pick([0, 0, 0, 1, 2]),
                wind=r.pick([0, 0, 0, 0, 1, 2]), sub=5, n=64, desc="gs")


LENIA_BETAS = [[4], [4], [4, 2], [2, 4], [4, 4], [4, 2, 2], [1, 3, 4]]       # ring heights in quarters


def g_lenia(r):
    if r.chance(102):                           # gliders, seeded into the band where they survive
        mu = r.rng(134, 160)                    # mu * 1024; the glider dies from 163 up
        return dict(kind="lenia", R=13, betas=[4], mu=mu, sig=246 + (mu - 154) * 2, dt=26,
                    init="orb", count=r.pick([1, 3, 8, 20, 40]), n=64, desc="lenia-orb")
    mu = r.rng(113, 369)
    return dict(kind="lenia", R=r.pick([11, 13, 13]), betas=r.pick(LENIA_BETAS), mu=mu,
                sig=(mu * r.rng(20, 51)) >> 4, dt=r.pick([26, 26, 51]),      # sig = sigma * 16384
                init="noise", count=r.pick([4, 10, 25, 50]), n=64, desc="lenia")


FAMILIES = [(10, g_gen_classic), (14, g_gen_mutant), (8, g_gen_wild), (9, g_cyc), (5, g_bz), (6, g_addm),
            (12, g_tot), (8, g_tot2), (5, g_pile), (8, g_turm), (7, g_1d), (8, g_marg),
            (10, g_tug), (10, g_gaze), (8, g_flow), (8, g_topo),
            (26, g_gs), (20, g_lenia)]
SOUPY = ("gen", "cyc", "bz", "tot", "tot2")
SINGLE = ("tug", "gaze", "flow", "topo")         # one rule, no second rule and no mutation
WET_P = 26                                        # of 256: gen and bz worlds swept wet
SECOND = [g_gen_classic, g_gen_mutant, g_gen_wild, g_cyc, g_bz, g_tot, g_tot2]
CONTINUOUS = ("gs", "lenia")


def pick_family(r):
    u = r.below(sum(w for w, _ in FAMILIES))
    for w, f in FAMILIES:
        if u < w:
            return f
        u -= w


# ------------------------------------------------------------------ initial layout
SYMS = [0] * 11 + [1, 1, 3, 3, 2, 4, 4]         # bit0 mirror x, bit1 mirror y, 4 = rotate 180


def fold(sym):
    """Source coordinates of every cell under the symmetry."""
    if sym == 4:
        k = YS * W + XS
        k = np.where(k < N // 2, k, N - 1 - k)
        return k // W, k % W
    fx = np.where(XS < W // 2, XS, W - 1 - XS) if sym & 1 else XS
    fy = np.where(YS < H // 2, YS, H - 1 - YS) if sym & 2 else YS
    return fy, fx


def layout_mask(r, kind, y, x, r8, small=False):
    """Which cells are seeded. y, x are (folded) coordinates, r8 the cell's random byte."""
    full = [77, 128, 256]
    if kind == "soup":
        return r8 < r.pick([20, 48, 64, 80, 96, 128, 256])
    if kind == "blob":
        hw, hh = r.rng(2, 60), r.rng(2, 45)
        return (abs(x - W // 2) < hw) & (abs(y - H // 2) < hh) & (r8 < r.pick(full))
    if kind == "blobs":
        on = np.zeros((H, W), bool)
        for _ in range(r.pick([1, 3, 8, 20, 60] if small else [1, 2, 3, 5, 9])):
            cx, cy = r.below(W), r.below(H)
            rad = r.rng(3, 7) if small else r.rng(2, 33)
            on |= (x - cx) ** 2 + (y - cy) ** 2 < rad * rad
        return on & (r8 < r.pick(full))
    if kind == "grad":
        t = (x * 164) >> 8 if r.bits(1) else (y * 273) >> 8          # 0..255 across the screen
        if r.bits(1):
            t = 255 - t
        return r8 < (((t * t) >> 8) * r.pick(full)) >> 8
    if kind == "half":
        side = (x < r.rng(W // 4, 3 * W // 4)) if r.bits(1) else (y < r.rng(H // 4, 3 * H // 4))
        return side & (r8 < r.pick([51, 102, 256]))
    if kind == "dots":
        on = np.zeros((H, W), bool)
        for _ in range(r.pick([1, 1, 2, 3, 5, 12, 40])):
            on |= (x == r.below(W)) & (y == r.below(H))
        return on
    if kind == "ring":
        cx, cy = r.rng(W // 4, 3 * W // 4), r.rng(H // 4, 3 * H // 4)
        rad, wd = r.rng(15, 105), r.rng(1, 9)
        d2 = (x - cx) ** 2 + (y - cy) ** 2
        return (d2 < (rad + wd) ** 2) & (d2 >= max(0, rad - wd) ** 2) & (r8 < r.pick([128, 256]))
    if kind == "band":
        if r.bits(1):
            return (abs(y - r.below(H)) < r.rng(1, 30)) & (r8 < r.pick([102, 256]))
        return (abs(x - r.below(W)) < r.rng(1, 30)) & (r8 < r.pick([102, 256]))
    if kind == "line":
        if r.bits(1):
            return (y == r.below(H)) & (abs(x - r.below(W)) < r.rng(2, 90))
        return (x == r.below(W)) & (abs(y - r.below(H)) < r.rng(2, 60))
    raise ValueError(kind)


LAYOUTS = ["soup"] * 6 + ["blob"] * 2 + ["blobs"] * 3 + ["grad"] * 2 + ["half"] * 2 + ["dots", "ring", "band"]
LAYOUTS_WAVE = ["soup"] * 5 + ["blobs", "grad", "half", "ring", "band"]
LAYOUTS_ADD = ["dots", "dots", "dots", "ring", "line"]
LAYOUTS_PILE = ["blob", "blobs", "blobs", "ring", "band"]
LAYOUTS_MARG = ["soup", "soup", "blob", "blobs", "blobs", "half", "ring", "band", "grad"]
LAYOUTS_GS = ["blobs"] * 5 + ["ring", "band", "half"]
LAYOUTS_FLOW = ["soup"] * 6 + ["blobs", "grad", "half", "band"]

ORB = np.array([  # a Lenia glider, 20 x 20, 8-bit
    [0, 0, 0, 0, 0, 0, 26, 36, 26, 0, 0, 8, 8, 0, 0, 77, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 20, 61, 77, 77, 46, 36, 38, 41, 38, 23, 51, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 38, 87, 112, 117, 97, 46, 36, 28, 33, 48, 46, 115, 0, 0, 0],
    [0, 0, 0, 0, 15, 33, 99, 128, 128, 94, 15, 0, 0, 0, 5, 41, 173, 0, 0, 0],
    [0, 0, 0, 28, 43, 43, 84, 102, 97, 71, 36, 0, 0, 0, 0, 0, 46, 107, 0, 0],
    [0, 0, 23, 46, 33, 15, 20, 66, 82, 82, 69, 0, 0, 0, 0, 0, 0, 209, 0, 0],
    [69, 0, 41, 31, 0, 0, 0, 64, 97, 112, 115, 87, 0, 0, 0, 0, 0, 56, 43, 0],
    [0, 18, 51, 5, 0, 0, 0, 79, 122, 145, 153, 145, 0, 0, 0, 0, 0, 0, 125, 0],
    [0, 150, 48, 0, 0, 0, 0, 51, 145, 176, 194, 194, 125, 0, 0, 0, 0, 0, 92, 0],
    [0, 148, 48, 0, 0, 0, 0, 0, 171, 212, 230, 235, 222, 31, 0, 0, 0, 0, 56, 18],
    [0, 0, 117, 0, 0, 0, 0, 0, 179, 237, 255, 255, 255, 156, 0, 0, 0, 0, 46, 28],
    [0, 0, 209, 0, 0, 0, 0, 0, 120, 255, 255, 250, 255, 245, 69, 0, 0, 0, 48, 26],
    [0, 0, 117, 0, 0, 0, 0, 0, 64, 255, 255, 214, 235, 247, 138, 36, 10, 26, 54, 13],
    [0, 0, 0, 102, 0, 0, 0, 0, 23, 204, 255, 209, 204, 217, 161, 79, 46, 48, 51, 3],
    [0, 0, 0, 92, 26, 0, 0, 0, 13, 138, 219, 201, 189, 184, 153, 99, 71, 61, 33, 0],
    [0, 0, 0, 3, 77, 18, 0, 0, 20, 92, 163, 179, 163, 153, 130, 99, 74, 48, 10, 0],
    [0, 0, 0, 0, 26, 61, 36, 26, 38, 74, 115, 135, 133, 117, 102, 79, 54, 20, 0, 0],
    [0, 0, 0, 0, 0, 20, 54, 54, 56, 74, 92, 99, 94, 84, 66, 46, 23, 0, 0, 0],
    [0, 0, 0, 0, 0, 0, 8, 33, 48, 56, 61, 61, 59, 46, 33, 13, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0, 0, 0, 5, 15, 20, 23, 18, 13, 3, 0, 0, 0, 0, 0]], dtype=np.int64)


# ------------------------------------------------------------------ neighbourhood helpers
def nbrs(g, absorb=False):
    p = np.pad(g, 1, mode="constant" if absorb else "reflect")
    return [p[1 + dy:1 + dy + H, 1 + dx:1 + dx + W] for dy, dx in OFFS]


def masked(g, nmask, absorb=False):
    nb = nbrs(g, absorb)
    return [nb[i] for i in range(8) if (nmask >> i) & 1]


def heading(c, G, fld):
    """Where a cell faces, clockwise from north: a few bits of its own state plus the position's offset."""
    return ((((c >> G["gs"]) & 7) * G["ga"]) + fld) & 7


def rule(c, nb, G, fld=0):
    """New value of the cells c from their eight neighbours nb (a list in nmask bit order).
    Arrays of any one shape; fld is the direction offset of the same cells (gaze, flow)."""
    k = G["kind"]
    if k in ("gen", "cyc", "bz"):
        m = [nb[i] for i in range(8) if (G["nmask"] >> i) & 1]
        if k == "gen":
            succ = np.where(c >= G["nlast"], 0, c + 1)
            cnt = sum((a == 1).astype(np.int32) for a in m)
            B = ((G["bmask"] >> cnt) & 1).astype(bool)
            S = ((G["smask"] >> cnt) & 1).astype(bool)
            return np.where(c == 1, np.where(S, 1, succ),
                            np.where(c == 0, np.where(B, 1, 0), np.where(B & bool(G["flag"]), 1, succ)))
        if k == "cyc":
            succ = np.where(c >= G["nlast"], 0, c + 1)
            cnt = sum((a == succ).astype(np.int32) for a in m)
            return np.where(cnt >= G["thr"], succ, c)
        ssum = sum(m)
        nz = sum((a != 0).astype(np.int32) for a in m)
        ill = sum((a == 63).astype(np.int32) for a in m)
        healthy = ((nz - ill) >> G["k1"]) + (ill >> G["k2"])
        infected = np.minimum(63, ((ssum + c) >> 3) + G["inc"])
        return np.where(c == 0, healthy, np.where(c == 63, 0, infected))

    rn = [nb[i] for i in RING]                  # clockwise from north
    if k == "flow":
        return (np.choose(heading(c, G, fld), rn) + G["inc"]) & G["nlast"]
    succ = np.where(c >= G["nlast"], 0, c + 1)
    if k == "topo":
        a = [(x == 1).astype(np.int32) for x in rn]
        cnt = sum(a)
        runs = sum(a[p] ^ a[(p + 1) & 7] for p in range(8)) >> 1
        idx = np.where(runs == 4, 8, 2 * runs + (cnt >= 4))
        B = ((G["bmask"] >> idx) & 1).astype(bool)
        S = ((G["smask"] >> idx) & 1).astype(bool)
        return np.where(c == 1, np.where(S, 1, succ),
                        np.where(c == 0, np.where(B, 1, 0), np.where(B & bool(G["flag"]), 1, succ)))
    if k == "tug":
        vis = [(G["nmask"] >> RING[p]) & 1 for p in range(8)]
    elif G["speak"]:                            # neighbour p counts if it is sending this way; the
        vis = [(G["base"] >> ((p + 4 - heading(rn[p], G, fld)) & 7)) & 1 for p in range(8)]   # offset is the centre's
    else:                                       # the centre looks where it is heading
        h = heading(c, G, fld)
        vis = [(G["base"] >> ((p - h) & 7)) & 1 for p in range(8)]
    f = sum(v * (a == succ) for a, v in zip(rn, vis))
    if k == "gaze" and G["core"] == "cyc":
        return np.where(f >= G["thr"], succ, c)
    pred = np.where(c == 0, G["nlast"], c - 1)
    b = sum(v * (a == pred) for a, v in zip(rn, vis))
    F = ((G["bmask"] >> f) & 1).astype(bool)
    K = ((G["smask"] >> b) & 1).astype(bool)
    if G["flag"]:
        return np.where(K, pred, np.where(F, succ, c))
    return np.where(F, succ, np.where(K, pred, c))


def step_rule(g, G):
    """One generation of a 3x3 rule. g: int32 grid of 6-bit values."""
    k = G["kind"]
    if k == "tot":
        c = np.minimum(g, G["k"] - 1)
        return G["T"][c, sum(masked(c, G["nmask"]))].astype(np.int32)
    if k == "tot2":
        c = np.minimum(g, 2)
        nb = masked(c, MOORE)
        n1 = sum((a == 1).astype(np.int32) for a in nb)
        n2 = sum((a == 2).astype(np.int32) for a in nb)
        return G["T"][c, n1, n2].astype(np.int32)
    return rule(g, nbrs(g), G, G.get("fld", 0)).astype(np.int32)


FAM_CODE = dict(gen=0, cyc=1, bz=3, tug=4, topo=5)


def rotl8(m, k):
    return ((m << k) | (m >> (8 - k))) & 255 if k else m


def rule_word(G, wet=False, full=False):
    """The genome as the 64-bit rule word of the hardware engine (ca_engine's rule inputs, packed as
    seed_ctrl's ovr_rule), or None where the engine has no such rule. Bit 62 (full) is for seed_ctrl:
    the soup covers the whole grid, whatever layout the seed has.

    fam 3 | nmask 8 | nlast 6 | bmask 9 | smask 9 | flag 1 | thr 4 | k1 2 | k2 2 | inc 6 |
    ga 3 | gs 2 | fx 1 | fy 1 | fsh 2 | wet 1 | fp 1 | speak 1          (from bit 0 up)

    The engine turns nmask clockwise by ((cell >> gs) & 7) * ga + (fx: x >> fsh+3) + (fy: y >> fsh+3),
    or with fp by that state term + the direction away from the centre of the grid (the polar field).
    With speak the state term is each neighbour's instead of the cell's own (see rule()).
    A genome's constant offset fo is not a hardware field: the mask goes in already turned by it.
    gaze is the cyclic or the tug family with that turning; flow is the additive family (fam 2) with
    a single mask bit, so that the neighbour sum is the neighbour pointed at, plus inc."""
    k = G["kind"]
    f = dict(fam=FAM_CODE.get(k, 0), nmask=G.get("nmask", 0), nlast=G["nlast"], bmask=G.get("bmask", 0),
             smask=G.get("smask", 0), flag=G.get("flag", 0), thr=G.get("thr", 0), k1=G.get("k1", 0),
             k2=G.get("k2", 0), inc=G.get("inc", 0), ga=0, gs=0, fx=0, fy=0, fsh=0, wet=int(wet), fp=0, speak=0)
    if k in ("gaze", "flow"):
        base = G["base"] if k == "gaze" else 1
        f.update(nmask=ring_mask(rotl8(base, G["fo"])), ga=G["ga"], gs=G["gs"],
                 fx=int(G["fk"] in ("bandx", "quilt")), fy=int(G["fk"] in ("bandy", "quilt")),
                 fsh=G["sh"] - 3 if G["fk"] in ("bandx", "bandy", "quilt") else 0, fp=int(G["fk"] == "polar"),
                 speak=G.get("speak", 0))
        f["fam"] = 2 if k == "flow" else (1 if G["core"] == "cyc" else 4)
    elif k not in FAM_CODE:
        return None
    w, pos = 0, 0
    for name, bits in (("fam", 3), ("nmask", 8), ("nlast", 6), ("bmask", 9), ("smask", 9), ("flag", 1),
                       ("thr", 4), ("k1", 2), ("k2", 2), ("inc", 6), ("ga", 3), ("gs", 2), ("fx", 1),
                       ("fy", 1), ("fsh", 2), ("wet", 1), ("fp", 1), ("speak", 1)):
        assert 0 <= f[name] < (1 << bits), (name, f[name])
        w |= f[name] << pos
        pos += bits
    return w | int(full) << 62


def _sides(a):
    p = np.pad(a, 1, mode="reflect")
    return p[:-2], p[2:]


def step_wet(g, G):
    """One generation swept top to bottom with the row above already new. Mirror edges: above the
    first row lies the old second row, below the last row the new one before it."""
    new = np.empty_like(g)
    for y in range(H):
        top = new[y - 1] if y > 0 else g[1]
        bot = g[y + 1] if y < H - 1 else new[H - 2]
        (tl, tr), (ml, mr), (bl, br) = _sides(top), _sides(g[y]), _sides(bot)
        new[y] = rule(g[y], [tl, top, tr, ml, mr, bl, bot, br], G)
    return new


# ------------------------------------------------------------------ continuous rules
GS_ONE = 65535


def gs_step(u, v, F, FK, wind):
    """Gray-Scott, integers only. u, v: 0..65535. F and FK = F + k are scaled by 65536.
    Diffusion is a weighted 3x3 mean (12/64 sides, 4/64 corners); u diffuses fully, v by half."""
    n, s, w, e, nw, ne, sw, se = (lambda b: (b[1], b[6], b[3], b[4], b[0], b[2], b[5], b[7]))(nbrs(u))
    avg_u = (12 * (n + s + w + e) + 4 * (nw + ne + sw + se)) >> 6
    n, s, w, e, nw, ne, sw, se = (lambda b: (b[1], b[6], b[3], b[4], b[0], b[2], b[5], b[7]))(nbrs(v))
    avg_v = (12 * (n + s) + (12 + wind) * w + (12 - wind) * e + 4 * (nw + ne + sw + se)) >> 6
    uvv = (((u * v) >> 16) * v) >> 16
    u2 = avg_u - uvv + ((F * (GS_ONE - u)) >> 16)
    v2 = v + ((avg_v - v) >> 1) + uvv - ((FK * v) >> 16)
    return np.clip(u2, 0, GS_ONE), np.clip(v2, 0, GS_ONE)


GS_FAM = 6                  # the family code of Gray-Scott in the hardware's rule word


def gs_word(F, K, wind=0, grad=0, sub=5):
    """A Gray-Scott rule as the rule word of pcae2_core (seed_ctrl's ovr_rule). The family code is 6
    and the fields of the discrete rules carry, from bit 0 up:
    fam 3 | F 14 (nmask, nlast) | K 14 (bmask, smask[4:0]) | - 5 | passes per generation 4 (thr) |
    wind 2 (k1) | grad 2 (k2)."""
    assert 0 < F < 1 << 14 and 0 < K < 1 << 14 and wind in (0, 1, 2) and grad in (0, 1, 2) and 1 <= sub <= 15
    return GS_FAM | F << 3 | K << 17 | sub << 36 | wind << 40 | grad << 42


class HwGs:
    """The Gray-Scott world pcae2_core builds from a v1 seed and such a rule word.
    P, soup = seedmap.derive(seed). The seed gives the layout and the palette, the word the chemistry.

    The start is all u = 1, v = 0 except for blocks of 8 x 8 cells with u = 1/2 and v between 1/4 and
    1/2. Block (bx, by) takes its random bits from the soup LFSR 16 * (64 * by + bx) steps on (the
    place cell 64 * by + bx has in a v1 soup); P["dens_gs"] of 256 blocks are seeded, and a symmetric
    seed folds the cell coordinates before they are cut into blocks. A cell is the 32-bit word
    u << 16 | v. One generation is `sub` steps of gs_step()."""

    def __init__(self, P, soup, word):
        self.P = P
        self.F0, self.K0 = word >> 3 & 0x3FFF, word >> 17 & 0x3FFF
        self.sub, self.wind, self.grad = word >> 36 & 15, word >> 40 & 3, word >> 42 & 3
        nblk = 64 * ((H - 1) // 8 + 1)
        states = np.empty(nblk, dtype=np.uint32)
        s = soup
        for k in range(nblk):
            states[k] = s
            for _ in range(16):
                s = lfsr_fwd(s)
        xf = np.where(XS < W // 2, XS, W - 1 - XS)
        yf = np.where(YS < H // 2, YS, H - 1 - YS)
        sx = xf if P["sym"] & 1 else XS
        sy = yf if P["sym"] & 2 else YS
        st = states[(sy >> 3) * 64 + (sx >> 3)].astype(np.int64)
        on = (st >> 24) < P["dens_gs"]
        self.u = np.where(on, 32768, GS_ONE).astype(np.int64)
        self.v = np.where(on, 16384 + (((st >> 16) & 31) << 9), 0).astype(np.int64)
        F = np.full((H, W), self.F0, np.int64)
        K = np.full((H, W), self.K0, np.int64)
        if self.grad == 1:
            F = F + (XS - W // 2) * 2
        elif self.grad == 2:
            F = F + (((XS - W // 2) * 13) >> 2)
            K = K + (((YS - H // 2) * 13) >> 3)
        assert F.min() > 0 and (F + K).max() < 1 << 15
        self.F, self.FK = F, F + K

    def step(self):
        for _ in range(self.sub):
            self.u, self.v = gs_step(self.u, self.v, self.F, self.FK, self.wind)

    def words(self):
        return (self.u << 16) | self.v

    def tone(self):
        return np.minimum(255, (self.v * 3) >> 8)

    def image(self):
        """RGB as the hardware shows it: the tone through the seed's palette (never cycling), fading
        to black below a tone of 32."""
        P, t = self.P, self.tone()
        rgb = palette_rgb(dict(pstyle=P["pstyle"], pperm=P["pperm"] % 6, pfreq=P["pfreq"], pphase=P["pphase"]), t)
        return np.where((t < 32)[..., None], (rgb * t[..., None]) >> 5, rgb).astype(np.uint8)


LENIA_RMAX = 13
BELL = np.array([round(127 * (2 * np.exp(-((i / 64.0) ** 2) / 2) - 1)) for i in range(256)], dtype=np.int64)


def lenia_kernel(R, betas):
    """27 x 27 integer weights 0..15: concentric rings, each a bell across its width."""
    y, x = np.mgrid[-LENIA_RMAX:LENIA_RMAX + 1, -LENIA_RMAX:LENIA_RMAX + 1]
    d = np.hypot(x, y) / R * len(betas)
    idx = np.minimum(d.astype(int), len(betas) - 1)
    k = (d < len(betas)) * (np.array(betas)[idx] / 4.0) * np.exp(-(((d % 1) - 0.5) / 0.15) ** 2 / 2)
    return np.round(k / k.max() * 15).astype(np.int64)


def lenia_growth(mu, sig, dt):
    """1024-entry table: change of an 8-bit cell when its neighbourhood level is idx/1024.
    mu is scaled by 1024, sig by 16384, dt by 255."""
    return lenia_growth_i(mu, 262144 // sig, dt)


def lenia_growth_i(mu, isig, dt):
    """The same table from 1 / sigma, as the hardware is given it: isig = 262144 // sig."""
    z = np.minimum((np.abs(np.arange(1024) - mu) * isig) >> 8, 255)
    return (BELL[z] * dt + 64) >> 7


# ------------------------------------------------------------------ Lenia as lcd2 runs it
LENIA_FAM = 7               # the family code of Lenia in the hardware's rule word
LENIA_KERNELS = [(R, b) for R in (11, 13) for b in LENIA_BETAS]     # the hardware's kernel table
LENIA_TILE = 40             # orbs start one to a tile of this size
ORB_DENS = [0, 9, 30, 81, 166]      # tiles of 256 with an orb, besides the one that always has one
NOISE_DENS = [3, 7, 17, 34]         # blocks of 16 x 16 cells of 256 filled with noise, besides the one


def lenia_word(kern, mu, isig, dt, init, count):
    """A Lenia rule as the rule word of pcae2_core (seed_ctrl's ovr_rule). The family code is 7, then
    from bit 3 up: mu 10 (scaled by 1024) | isig 11 (262144 // sigma, sigma scaled by 16384) |
    dt 6 (scaled by 255) | kernel 4 (index into LENIA_KERNELS) | init 1 (1: orbs, 0: noise) |
    count 3 (index into ORB_DENS or NOISE_DENS)."""
    assert 0 <= mu < 1024 and 0 < isig < 2048 and 0 < dt < 64 and 0 <= kern < len(LENIA_KERNELS)
    assert init in (0, 1) and 0 <= count < len(ORB_DENS if init else NOISE_DENS)
    return LENIA_FAM | mu << 3 | isig << 13 | dt << 24 | kern << 30 | init << 34 | count << 35


class HwLenia:
    """The Lenia world pcae2_core builds from a v1 seed and such a rule word.
    P, soup = seedmap.derive(seed). The word gives the rule and how the world starts, the seed where
    things start and the palette. A cell is 0..255; the grid wraps around at all four edges.

    Orbs (init 1): the grid is cut into tiles of 40 x 40 cells. Tile (tx, ty) takes its random bits
    from the soup LFSR 16 * (16 * ty + tx) steps on: it holds an orb if bits 31..24 are below the
    density, or if it is the tile (h0[14:12], h0[16:15]); the orb's corner is at (bits 20..16,
    bits 15..11) in the tile, each less 11 if above 20; bits 10..8 turn it as World does.
    Noise (init 0): blocks of 16 x 16 cells, block (bx, by) from the LFSR 16 * (32 * by + bx) steps on,
    filled if bits 31..24 are below the density or if it is block (h0[15:12], h0[18:16]). A filled cell
    is the top byte of a second LFSR that starts at h1 | 1 and moves 8 steps per cell of the grid."""

    def __init__(self, P, soup, word):
        self.P = P
        self.mu, self.isig, self.dt = word >> 3 & 1023, word >> 13 & 2047, word >> 24 & 63
        self.kern_i, self.init, self.count = word >> 30 & 15, word >> 34 & 1, word >> 35 & 7
        R, betas = LENIA_KERNELS[self.kern_i]
        self.kern = lenia_kernel(R, betas)
        self.lut = lenia_growth_i(self.mu, self.isig, self.dt)
        self.inv = (1024 << 26) // (255 * int(self.kern.sum()))
        pad = np.zeros((H + 2 * LENIA_RMAX, W + 2 * LENIA_RMAX))
        pad[:2 * LENIA_RMAX + 1, :2 * LENIA_RMAX + 1] = self.kern[::-1, ::-1]
        self.kf = rfft2(pad)
        h0, h1 = P["h0"], P["h1"]
        states = np.empty(512, dtype=np.int64)
        s = soup
        for k in range(512):
            states[k] = s
            for _ in range(16):
                s = lfsr_fwd(s)
        if self.init:
            T = LENIA_TILE
            tx, ty, px, py = XS // T, YS // T, XS % T, YS % T
            st = states[ty * 16 + tx]
            on = ((st >> 24) < ORB_DENS[self.count]) | ((tx == (h0 >> 12 & 7)) & (ty == (h0 >> 15 & 3)))
            ox, oy, o = st >> 16 & 31, st >> 11 & 31, st >> 8 & 7
            lx, ly = px - np.where(ox > 20, ox - 11, ox), py - np.where(oy > 20, oy - 11, oy)
            inside = (lx >= 0) & (lx < 20) & (ly >= 0) & (ly < 20)
            lx, ly = np.where(o & 4, 19 - lx, lx), np.where(o & 2, 19 - ly, ly)
            ry, rx = np.where(o & 1, lx, ly), np.where(o & 1, ly, lx)
            a = np.where(on & inside, ORB[np.clip(ry, 0, 19), np.clip(rx, 0, 19)], 0)
        else:
            bx, by = XS >> 4, YS >> 4
            st = states[by * 32 + bx]
            on = ((st >> 24) < NOISE_DENS[self.count]) | ((bx == (h0 >> 12 & 15)) & (by == (h0 >> 16 & 7)))
            noise = np.empty(N, dtype=np.int64)
            n = h1 | 1
            for i in range(N):
                noise[i] = n >> 24
                for _ in range(8):
                    n = lfsr_fwd(n)
            a = np.where(on, noise.reshape(H, W), 0)
        self.a = a.astype(np.int64)

    def step(self):
        p = np.pad(self.a, LENIA_RMAX, mode="wrap").astype(np.float64)
        full = irfft2(rfft2(p) * self.kf, s=p.shape)
        U = np.rint(full[2 * LENIA_RMAX:2 * LENIA_RMAX + H, 2 * LENIA_RMAX:2 * LENIA_RMAX + W]).astype(np.int64)
        self.a = np.clip(self.a + self.lut[np.minimum((U * self.inv) >> 26, 1023)], 0, 255)

    def words(self):
        return self.a

    def tone(self):
        return self.a

    def image(self):
        P, t = self.P, self.tone()
        rgb = palette_rgb(dict(pstyle=P["pstyle"], pperm=P["pperm"] % 6, pfreq=P["pfreq"], pphase=P["pphase"]), t)
        return np.where((t < 32)[..., None], (rgb * t[..., None]) >> 5, rgb).astype(np.uint8)


# ------------------------------------------------------------------ entropy
_LOGTAB = np.array([round(4096 * np.log2(1 + m / 1024.0)) for m in range(1024)], dtype=np.int64)


def log_q12(c):
    """4096 * log2(c) from a leading-one position and a 1024-entry table; 0 for c <= 1."""
    c = np.asarray(c, dtype=np.int64)
    safe = np.maximum(c, 1)
    e = np.frexp(safe.astype(np.float64))[1] - 1
    m = ((safe << 10) >> e) & 1023
    return np.where(c > 1, e * 4096 + _LOGTAB[m], 0)


_PAR = (XS + YS) & 1
_PAIR_L = (_PAR == 0) & (XS >= 1)               # these cells are paired with their left neighbour
_PAIR_U = (_PAR == 1) & (YS >= 1)               # these with the cell above


def entropy(g):
    """(H_total, I_total, pairs): N * entropy of the cell states and pairs * mutual information
    between a cell and one neighbour (left or up, alternating like a checkerboard), in bits * 4096."""
    g = g.astype(np.int64)
    hist = np.bincount(g.ravel(), minlength=64)
    h = N * int(log_q12(N)) - int((hist * log_q12(hist)).sum())
    a = np.concatenate([g[_PAIR_L], g[_PAIR_U]])
    b = np.concatenate([g[:, :-1][_PAIR_L[:, 1:]], g[:-1][_PAIR_U[1:]]])
    j = np.bincount(a * 64 + b, minlength=4096).reshape(64, 64)
    ra, cb, npair = j.sum(1), j.sum(0), int(j.sum())
    mi = (int((j * log_q12(j)).sum()) - int((ra * log_q12(ra)).sum()) - int((cb * log_q12(cb)).sum())
          + npair * int(log_q12(npair)))
    return h, mi, npair


H_PURE = 41                 # 0.01 bit per cell: one flat colour
H_DENSE = 3072              # 0.75 bit per cell: noise only counts when it fills the screen
I_SHIFT = 5                 # noise: mutual information below 1/32 of the entropy


def verdict(h_mid, h, mi, npair):
    if h < H_PURE * N and not h * 10 > h_mid * 13:
        return "flat"
    if h >= H_DENSE * N and (mi * N) << I_SHIFT < h * npair:
        return "noise"
    return "ok"


# ------------------------------------------------------------------ palette
def make_palette(r, n, inverse):
    pr = r.bits(6) << 2
    pg = (pr + 64 + r.bits(6)) & 255
    pb = (pg + 64 + r.bits(6)) & 255
    num, den = (255, max(1, n - 1)) if inverse else (256, n)
    return dict(inverse=inverse, pk=num // den, pstyle=r.bits(1), pperm=r.below(6), pphase=(pr, pg, pb),
                pfreq=tuple(2 if r.bits(2) == 3 else 1 for _ in range(3)))


def palette_rgb(P, t):
    """t: uint8 tone -> RGB (the v1 fire ramp or triangle waves)."""
    t = t.astype(np.int32)
    if P["pstyle"] == 0:
        v = [np.clip(t * 3, 0, 255), np.clip(t * 3 - 256, 0, 255), np.clip(t * 3 - 512, 0, 255)]
        perm = [(0, 1, 2), (0, 2, 1), (1, 0, 2), (2, 0, 1), (1, 2, 0), (2, 1, 0)][P["pperm"]]
        ch = [v[perm[i]] for i in range(3)]
    else:
        ch = []
        for i in range(3):
            u = (t * P["pfreq"][i] + P["pphase"][i]) & 255
            ch.append(np.where(u < 128, u * 2, (255 - u) * 2))
    return np.stack(ch, axis=-1)


# ------------------------------------------------------------------ world
class World:
    """One candidate world: World(seed, attempt). Use make_world(seed) for the auditioned result."""

    def __init__(self, seed, attempt=0, fam=None):
        fam = fam or pick_family(Rng(seed))     # the family belongs to the seed, not to the attempt
        r = Rng(seed, attempt)
        r.u32()                                 # skip the draw the family used
        self.r, self.seed, self.attempt = r, seed, attempt
        G = self.G = fam(r)
        k = self.kind = G["kind"]
        self.t = 0
        self.zone = self.alt = self.G2 = None
        self.hits = 0                           # mutated cells: per generation, or one per 8 generations (-1)
        self.wet = False
        self.sym = r.pick(SYMS)
        self.flaw = False
        self.layout = "-"
        rnd = cell_field(r.u32())
        fy, fx = fold(self.sym)
        rf = rnd[fy, fx]                        # symmetric worlds read the field through the fold
        r8, r6 = (rf >> 24).astype(np.int32), ((rf >> 16) & 63).astype(np.int32)

        if k in SOUPY:
            self.layout = r.pick(LAYOUTS_WAVE if k in ("cyc", "bz") else LAYOUTS)
            on = layout_mask(r, self.layout, fy, fx, r8)
            val = 1 if k == "gen" else (r6 * G["n"]) >> 6
            self.g = np.where(on, val, 0).astype(np.int32)
            u = r.bits(8)
            if u < 41:                          # a second rule: side by side, or taking turns
                self.G2 = r.pick(SECOND)(r)
                if u < 28:
                    self.zone = self.make_zone(r)
                else:
                    self.alt = r.pick([(0, 1), (0, 0, 1), (0, 0, 0, 1), (0, 1, 1)])
                G["desc"] += ("|" if self.zone is not None else "/") + self.G2["desc"]
            if r.chance(26):
                self.hits = r.pick([-1, 1, 4])
            self.wet = k in ("gen", "bz") and self.G2 is None and r.chance(WET_P)
        elif k in SINGLE:
            self.layout = r.pick(LAYOUTS if k == "topo" else LAYOUTS_FLOW if k == "flow" else LAYOUTS_WAVE)
            on = layout_mask(r, self.layout, fy, fx, r8)
            self.g = np.where(on, 1 if k == "topo" else (r6 * G["n"]) >> 6, 0).astype(np.int32)
        elif k == "addm":
            self.layout = r.pick(LAYOUTS_ADD)
            on = layout_mask(r, self.layout, fy, fx, r8)
            self.g = np.where(on, 1 + ((r6 * (G["m"] - 1)) >> 6), 0).astype(np.int32)
        elif k == "pile":
            self.layout = r.pick(LAYOUTS_PILE)
            on = layout_mask(r, self.layout, fy, fx, r8 * 0)
            bg = (r6 * G["thr"]) >> 6 if r.chance(102) else 0
            self.g = np.where(on, 63, bg).astype(np.int32)
            self.drip = [(r.below(H), r.below(W)) for _ in range(r.pick([0, 0, 1, 2, 4]))]
        elif k == "turm":
            self.col = ((r6 * G["kc"]) >> 6).astype(np.int64) if r.chance(31) else np.zeros((H, W), np.int64)
            na = G["ants"]
            if r.bits(1):                       # a colony: all ants start inside one box
                cy, cx, sp = r.below(H), r.below(W), r.rng(2, 30)
                ay = np.array([min(H - 1, max(0, cy + r.rng(-sp, sp))) for _ in range(na)])
                ax = np.array([min(W - 1, max(0, cx + r.rng(-sp, sp))) for _ in range(na)])
            else:
                ay = np.array([r.below(H) for _ in range(na)])
                ax = np.array([r.below(W) for _ in range(na)])
            ad = np.array([r.bits(2) for _ in range(na)])
            _, first = np.unique(ay * W + ax, return_index=True)
            self.ay, self.ax, self.ad = ay[first], ax[first], ad[first]
            self.ast = np.zeros(len(first), np.int64)
            self.g = self.turm_grid()
        elif k == "1d":
            vert = G["dir"] in "UD"
            n = W if vert else H
            row = np.zeros(n, np.int64)
            if G["start"] == "one":
                row[r.rng(n // 4, 3 * n // 4)] = 1 + r.below(G["k"] - 1)
            elif G["start"] == "few":
                for _ in range(r.rng(2, 6)):
                    row[r.below(n)] = 1 + r.below(G["k"] - 1)
            else:
                row = ((r6.ravel()[:n] * G["k"]) >> 6).astype(np.int64)
            self.row = row
            self.g = np.zeros((H, W), np.int32)
        elif k == "marg":
            self.layout = r.pick(LAYOUTS_MARG)
            self.b = layout_mask(r, self.layout, fy, fx, r8).astype(np.int32)
            self.g = self.b.copy()
        elif k == "gs":
            self.layout = r.pick(LAYOUTS_GS)
            on = layout_mask(r, self.layout, fy, fx, r8 * 0, small=True)
            self.u = np.where(on, 32768, GS_ONE).astype(np.int64)
            self.v = np.where(on, 16384 + (r8 << 4), 0).astype(np.int64)
            F = np.full((H, W), G["F"], np.int64)
            K = np.full((H, W), G["K"], np.int64)
            if G["grad"] == 1:                  # climate: the feed rate drifts across the screen
                F = F + (XS - W // 2) * 2
            elif G["grad"] == 2:
                F = F + (((XS - W // 2) * 13) >> 2)
                K = K + (((YS - H // 2) * 13) >> 3)
            self.F, self.FK = F, F + K
        elif k == "lenia":
            self.kern = lenia_kernel(G["R"], G["betas"])
            self.lut = lenia_growth(G["mu"], G["sig"], G["dt"])
            self.inv = (1024 << 26) // (255 * int(self.kern.sum()))
            pad = np.zeros((H + 2 * LENIA_RMAX, W + 2 * LENIA_RMAX))
            pad[:2 * LENIA_RMAX + 1, :2 * LENIA_RMAX + 1] = self.kern[::-1, ::-1]
            self.kf = rfft2(pad)                # the model convolves by FFT; results are exact integers
            a = np.zeros((H, W), np.int64)
            if G["init"] == "orb":
                for _ in range(G["count"]):
                    p, o = ORB, r.bits(3)
                    if o & 1:
                        p = p.T
                    if o & 2:
                        p = p[::-1]
                    if o & 4:
                        p = p[:, ::-1]
                    y, x = r.below(H - 20), r.below(W - 20)
                    a[y:y + 20, x:x + 20] = np.maximum(a[y:y + 20, x:x + 20], p)
            else:
                on = np.zeros((H, W), bool)
                for _ in range(G["count"]):
                    cx, cy, rad = r.below(W), r.below(H), r.rng(8, 21)
                    on |= (fx - cx) ** 2 + (fy - cy) ** 2 < rad * rad
                a = np.where(on, r8, 0).astype(np.int64)
            self.a = a

        if self.sym and k in SOUPY + SINGLE + ("addm", "pile") and r.chance(77):     # one flaw in a symmetric world
            y, x = r.rng(2, H - 4), r.rng(2, W - 4)
            self.g[y:y + 2, x:x + 2] = ((rnd[y:y + 2, x:x + 2] >> 16) & 63).astype(np.int32) * G["n"] >> 6
            self.flaw = True

        inverse = k in ("gen", "marg", "topo")
        self.pal = make_palette(r, G["n"], inverse)
        self.zblack = int(inverse or k in CONTINUOUS
                          or (k in ("tot", "tot2", "addm", "pile", "turm", "1d") and r.chance(179)))

    @staticmethod
    def make_zone(r):
        kind = r.pick(["v", "h", "diag", "circle", "stripes", "blocks"])
        if kind == "v":
            return XS < r.rng(120, 280)
        if kind == "h":
            return YS < r.rng(72, 168)
        if kind == "diag":
            return (XS * H + (YS if r.bits(1) else H - YS) * W) < W * H
        if kind == "circle":
            cx, cy, rad = r.below(W), r.below(H), r.rng(45, 135)
            return (XS - cx) ** 2 + (YS - cy) ** 2 < rad * rad
        if kind == "stripes":
            sh = r.pick([4, 5, 6])
            return (((XS if r.bits(1) else YS) >> sh) & 1) == 0
        sh = r.pick([5, 6])
        return (((XS >> sh) + (YS >> sh)) & 1) == 0

    # ---- stepping
    def turm_grid(self):
        g = self.col.astype(np.int32)
        g[self.ay, self.ax] = self.G["kc"]
        return g

    def turm_move(self):
        """Every ant recolours its cell, turns, steps. An ant that would leave the grid turns back and
        stays. Ants meeting in one cell merge; the one that stayed wins, then arrivals heading N, E, S, W."""
        ay, ax = self.ay, self.ax
        ent = self.G["tbl"][self.ast, self.col[ay, ax]]
        self.col[ay, ax] = ent[:, 0]
        ad = (self.ad + ent[:, 1]) & 3
        ny, nx = ay + np.array([-1, 0, 1, 0])[ad], ax + np.array([0, 1, 0, -1])[ad]
        out = (ny < 0) | (ny >= H) | (nx < 0) | (nx >= W)
        ad = np.where(out, (ad + 2) & 3, ad)
        ny, nx = np.where(out, ay, ny), np.where(out, ax, nx)
        key = ny * W + nx
        order = np.lexsort((np.where(out, 0, 1 + ad), key))
        ks = key[order]
        first = order[np.r_[True, ks[1:] != ks[:-1]]]
        self.ay, self.ax, self.ad, self.ast = ny[first], nx[first], ad[first], ent[first, 2]

    def step(self):
        G, k, r = self.G, self.kind, self.r
        self.t += 1
        if k in SOUPY:
            if self.zone is not None:
                self.g = np.where(self.zone, step_rule(self.g, G), step_rule(self.g, self.G2))
            elif self.alt is not None:
                self.g = step_rule(self.g, self.G2 if self.alt[self.t % len(self.alt)] else G)
            elif self.wet:
                self.g = step_wet(self.g, G)
            else:
                self.g = step_rule(self.g, G)
            if self.hits > 0 or (self.hits < 0 and self.t % 8 == 0):
                for _ in range(abs(self.hits)):
                    y, x = r.below(H), r.below(W)
                    self.g[y, x] = 1 if k == "gen" else r.below(G["n"])
        elif k in SINGLE:
            self.g = step_rule(self.g, G)
        elif k == "addm":
            s = self.g * G["self"]
            for a in masked(self.g, G["nmask"]):
                s = s + a
            self.g = s % G["m"]
        elif k == "pile":
            g = self.g.copy()
            for (y, x) in self.drip:
                g[y, x] = min(63, g[y, x] + 4)
            over = (g >= G["thr"]).astype(np.int32)
            self.g = np.minimum(63, g - G["thr"] * over + sum(masked(over, G["nmask"], absorb=True)))
        elif k == "turm":
            for _ in range(4):
                self.turm_move()
            self.g = self.turm_grid()
        elif k == "1d":
            p = np.pad(self.row, 1, mode="reflect")
            new = G["T"][p[:-2], p[1:-1], p[2:]].astype(np.int64)
            g, d = self.g.copy(), G["dir"]
            if d == "U":
                g[:-1] = g[1:]; g[-1] = new
            elif d == "D":
                g[1:] = g[:-1]; g[0] = new
            elif d == "L":
                g[:, :-1] = g[:, 1:]; g[:, -1] = new
            else:
                g[:, 1:] = g[:, :-1]; g[:, 0] = new
            self.row, self.g = new, g
        elif k == "marg":
            o = self.t & 1                      # the 2x2 partition alternates between two offsets
            nb_ = self.b.copy()
            blk = nb_[o:H - o, o:W - o]
            nv = G["R"][blk[0::2, 0::2] | (blk[0::2, 1::2] << 1) | (blk[1::2, 0::2] << 2) | (blk[1::2, 1::2] << 3)]
            nv = nv.astype(np.int32)
            blk[0::2, 0::2] = nv & 1
            blk[0::2, 1::2] = (nv >> 1) & 1
            blk[1::2, 0::2] = (nv >> 2) & 1
            blk[1::2, 1::2] = (nv >> 3) & 1
            self.b = nb_
            fade = np.where((self.g == 0) | (self.g >= G["nlast"]), 0, self.g + 1)
            self.g = np.where(nb_ == 1, 1, fade)
        elif k == "gs":
            for _ in range(G["sub"]):
                self.u, self.v = gs_step(self.u, self.v, self.F, self.FK, G["wind"])
        elif k == "lenia":
            p = np.pad(self.a, LENIA_RMAX, mode="wrap").astype(np.float64)
            full = irfft2(rfft2(p) * self.kf, s=p.shape)
            U = np.rint(full[2 * LENIA_RMAX:2 * LENIA_RMAX + H, 2 * LENIA_RMAX:2 * LENIA_RMAX + W]).astype(np.int64)
            self.a = np.clip(self.a + self.lut[np.minimum((U * self.inv) >> 26, 1023)], 0, 255)

    # ---- output
    def tone(self):
        """uint8 tone per cell, the palette's input."""
        if self.kind == "gs":
            return np.minimum(255, (self.v * 3) >> 8)
        if self.kind == "lenia":
            return self.a
        c, K = self.g, self.pal["pk"]
        if self.kind == "flow":                 # shown in the frame that turns with the constant, so a
            c = (c - self.G["inc"] * self.t) & self.G["nlast"]     # parcel keeps its colour as it travels
        return (~(((c - 1) & 63) * K)) & 255 if self.pal["inverse"] else (c * K) & 255

    def image(self):
        t = self.tone()
        rgb = palette_rgb(self.pal, t)
        if self.kind in CONTINUOUS:
            rgb = (rgb * np.minimum(t, 32)[..., None]) >> 5          # fade to black at low levels
        elif self.zblack:
            rgb = np.where((self.g == 0)[..., None], 0, rgb)
        return rgb.astype(np.uint8)

    def describe(self):
        G = self.G
        tags = [G["desc"]]
        if self.kind == "gs":
            tags.append("F%.4f k%.4f" % (G["F"] / 65536, G["K"] / 65536) + (" grad%d" % G["grad"] if G["grad"] else "")
                        + (" wind%d" % G["wind"] if G["wind"] else ""))
        if self.kind == "lenia":
            tags.append("R%d mu%.3f s%.4f x%d" % (G["R"], G["mu"] / 1024, G["sig"] / 16384, G["count"]))
        if self.layout != "-":
            tags.append(self.layout)
        if self.sym:
            tags.append("sym:" + {1: "x", 2: "y", 3: "xy", 4: "rot"}[self.sym] + ("*" if self.flaw else ""))
        if self.hits:
            tags.append("mut%d" % self.hits)
        if self.wet:
            tags.append("wet")
        return " ".join(tags)


def make_world(seed, log=None):
    """The world a seed finally shows: candidates are auditioned until one is neither flat nor noise,
    then that candidate starts again from its first generation."""
    for attempt in range(MAX_ATTEMPTS):
        w = World(seed, attempt)
        if attempt == MAX_ATTEMPTS - 1:
            return w
        if w.kind in CONTINUOUS:
            for _ in range(AUDITION_C[w.kind]):
                w.step()
            v = "flat" if entropy(w.tone() >> 2)[0] < H_PURE * N else "ok"
        else:
            h_mid = 0
            for t in range(1, AUDITION + 1):
                w.step()
                if t == AUDITION // 2:
                    h_mid = entropy(w.g)[0]
            v = verdict(h_mid, *entropy(w.g))
        if v == "ok":
            return World(seed, attempt)
        if log is not None:
            log.append((w.kind, v))
