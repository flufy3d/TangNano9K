"""VSP microcode: hero planet - halo, shaded disc and ring (model eval_planet_ring_fixed).

emit_planet() transliterates vista.eval_planet_ring_fixed; the comment on each block quotes the
model line it implements.  Model computations that never reach `out` are left out: the surface
colour chain of the disc (nxq/nyq/nzq, lat, lon, pnx, pny, pn, s_lon, phase, band, surf, brightf,
polar, polarf) and the tr_arr/qx/qy/qz/ring_geom scatter arrays.

    python mc_planet.py [quick]      compare the emulated microcode with the model

Restructured arithmetic (every identity is asserted at import time below)
  nb      The gate dot product is accumulated with -C: t0 = nb = -(u . C) exactly, so with
          b = (u . C) >> 15 the test "b >= k" is "nb <= -(k << 15)".  The same three pool words
          -C are the MADD addends of ((t * u) >> 15) - C (ring point q and disc normal ni).
  bx      D = bx*bx - (S2 - R*R) grows with bx > 0, so the tests on D are thresholds on bx:
          D > -HALO_N <=> bx >= B_HALO,  D > 0 <=> bx >= B_HIT,  D == 0 never happens.
  halo    The halo is a function of bx and day only.  For B_HALO <= bx < B_GLOW its `amt` is
          0 or 1 for every day 0..256, which adds (c * amt) >> 8 == 0 to all three lanes
          (checked exhaustively), so D and the halo are only evaluated for bx >= B_GLOW.
  gaps    (sstep(rr, a, b) * (256 - sstep(rr, c, d))) >> 8 == sstep(rr, a, b) - sstep(rr, c, d)
          for b <= c (one of the two steps is always saturated); a gap of 0 leaves `a` as it
          is, and sstep(rr, 456, 466) == 0 implies that both gaps are 0.
  shadow  perp2 < R*R  <=>  q2 < ps*ps + R*R   (no pool word for R*R).
  scale   (rr * 1152) >> 8 == (rr * 144) >> 5 and (rr * 652) >> 8 == (rr * 163) >> 6: immediates
          and the pool word 1024 that the sky base already owns.

Ring gating (the proof behind B_GATE, DN_MIN, DN_MAX)
  Model: dn = (u . A) >> 15, trv = N // dn (N = RING_CN << 15), q = ((trv * u) >> 15) - C, and a
  ring pixel needs rin^2 < |q|^2 < rout^2.  Let v = trv * u / 2^15 - C (real).  The three floors
  move a component by less than 1, so |q| < rout gives |v| < rout + sqrt(3) < RHO = rout + 2 < |C|.
  With L = |u| this means
    (i)   |C| - RHO < trv * L / 2^15 < |C| + RHO              (triangle inequality)
    (ii)  cos(u, C) >= sqrt(1 - RHO^2 / |C|^2)                (u is parallel to C + v)
          hence  u . C >= L * sqrt(|C|^2 - RHO^2).
  Rays are normalised: LEN_LO <= L <= LEN_HI (the model's rays are 32768 +- 4; the interval used
  here is 32768 +- 512).  Then (i) bounds trv to T_LO .. T_HI, i.e. dn to DN_MIN .. DN_MAX, and
  (ii) gives b >= B_RING.  Outside these bounds the model's `rm` is false, so
    * the gate is b >= B_GATE = max(GATE + 1, B_RING): below B_RING there is no ring, and no
      halo or disc either because B_RING <= B_HALO;
    * the ring geometry is only evaluated for DN_MIN <= dn <= DN_MAX.  There the model's `valid`
      and `ok` are true and, for any input at all, trv <= N // DN_MIN <= T_HI < 2^16 fits the
      divider's 18-bit quotient and the multiplier, |q| components stay below 2^17, q2 below 2^35.
  The length assumption can be switched off with LEN_LO, LEN_HI = 0, 1 << 20: every ray that
  passes the model gate has L > GATE + 1 (u . C >= (GATE + 1) << 15 and |C| < 2^15) and
  L <= 32767 * sqrt(3); the gate then is the model's and the dn band the unconditional one.
"""
import math
import vista
from vsp import *  # noqa: F401,F403

C = vista.Hero.C                         # planet centre direction (Q1.15)
A = vista.Hero.RING_A                    # ring axis
PL = vista.Hero.PLIGHT                   # light direction on the planet
R = vista.Hero.R
KN = vista.Hero.KN
S2 = 32768 * 32768
K_D = S2 - R * R                         # D = bx * bx - K_D
GATE = int(0.80 * 32768)                 # model gate: b > GATE
HALO_N = 64424509                        # literal of the model
N_RING = vista.Hero.RING_CN << 15        # trv = N_RING // dn
RIN = (vista.Hero_RING_IN * R) // 256
ROUT = (vista.Hero_RING_OUT * R) // 256
LIGHT_LO, LIGHT_HI = int(-0.06 * R), int(0.28 * R)

# ---- thresholds on bx that replace the tests on D
B_HALO = math.isqrt(K_D - HALO_N) + 1    # smallest bx with D > -HALO_N
B_HIT = math.isqrt(K_D) + 1              # smallest bx with D > 0
assert (B_HALO - 1) ** 2 - K_D <= -HALO_N < B_HALO ** 2 - K_D
assert (B_HIT - 1) ** 2 - K_D < 0 < B_HIT ** 2 - K_D          # D is never 0


def _glow_threshold():
    """Smallest bx whose halo changes a colour lane for some day; exhaustive over bx and day."""
    import numpy as np
    bx = np.arange(B_HALO, B_HIT, dtype=np.int64)
    h = vista.sstep(bx * bx - K_D, -HALO_N, 0)
    h = (h * h) >> 8
    h = (h * h) >> 8
    day = np.arange(257, dtype=np.int64)
    amt = (((h[:, None] * day[None, :]) >> 8) * 90) >> 8
    seen = (((amt * max(140, 166, 242)) >> 8) > 0).any(axis=1)
    k = int(np.flatnonzero(seen)[0])
    assert not seen[:k].any()
    return B_HALO + k


B_GLOW = _glow_threshold()               # B_HALO <= bx < B_GLOW: _add_col(out, halo, amt) == out

# ---- ring gating (module docstring)
LEN_LO, LEN_HI = 32768 - 512, 32768 + 512                     # admissible ray lengths
_C2 = sum(c * c for c in C)
_CL = math.isqrt(_C2)                                         # _CL <= |C| < _CL + 1
_RHO = ROUT + 2                                               # > rout + sqrt(3)
_L0 = max(LEN_LO, GATE + 1)                                   # gate: u.C >= (GATE+1) << 15 and |C| < 2^15
_L1 = min(LEN_HI, math.isqrt(3 * 32767 * 32767) + 1)          # components are within +-32767
assert _C2 < S2 and _RHO < _CL and _L0 <= _L1
B_RING = math.isqrt(_L0 * _L0 * (_C2 - _RHO * _RHO)) >> 15    # (ii): ring => b >= B_RING
T_HI = ((_CL + 1 + _RHO) << 15) // _L0                        # (i):  ring => T_LO <= trv <= T_HI
T_LO = ((_CL - _RHO) << 15) // _L1
DN_MIN = N_RING // (T_HI + 1) + 1                             # trv <= T_HI  <=>  dn >= DN_MIN
DN_MAX = N_RING // T_LO                                       # trv >= T_LO  <=>  dn <= DN_MAX
B_GATE = max(GATE + 1, B_RING)
assert B_GATE <= B_HALO <= B_GLOW < B_HIT
assert T_LO > 0 and 4 < DN_MIN <= DN_MAX
assert N_RING // (DN_MIN - 1) > T_HI >= N_RING // DN_MIN      # the dn band is exactly T_LO <= trv <= T_HI
assert N_RING // (DN_MAX + 1) < T_LO <= N_RING // DN_MAX
assert T_HI < (1 << 16)                                       # dn >= DN_MIN: `ok` holds, trv fits 17 bits
_QMAX = T_HI + max(abs(c) for c in C)                         # |q component| <= trv + |C component|
assert _QMAX < (1 << 17) and 3 * _QMAX * _QMAX < (1 << 35)

# ---- ring radius rr_q8 = (qlen * 256) // R of a ring pixel (rin < qlen < rout)
RR_MIN, RR_MAX = (RIN * 256) // R, ((ROUT - 1) * 256) // R
assert RIN >= 1                                               # qlen = max(isqrt(q2), 1) = isqrt(q2)
assert 144 * 8 == 1152 and 163 * 4 == 652 and RR_MAX * 163 < (1 << 17)


def _check_gaps():
    import numpy as np
    rr = np.arange(-64, 4096)
    s1, s2 = vista.sstep(rr, 456, 466), vista.sstep(rr, 476, 486)
    s3, s4 = vista.sstep(rr, 538, 545), vista.sstep(rr, 555, 563)
    gap1 = (s1 * (256 - s2)) >> 8
    gap2 = (s3 * (256 - s4)) >> 8
    assert (gap1 == s1 - s2).all() and (gap2 == s3 - s4).all()
    assert not (gap1 | gap2)[s1 == 0].any()                   # rr <= 456: both gaps are 0


_check_gaps()


def _nb(k):
    """b >= k  <=>  nb <= _nb(k), for nb = -(u . C) and b = (u . C) >> 15."""
    return -(k << 15)


def _lf(env):
    return env['day'] + (((256 - env['day']) * 10) >> 8)


def _rcol(env, frame):
    dayf = 64 + ((env['day'] * 192) >> 8)
    nightf = (env['night'] * 192) >> 8
    return vec(*[min(max(((w * dayf) >> 8) + ((c * nightf) >> 8), 0), 255)
                 for w, c in zip((219, 199, 163), (38, 51, 82))])


GLOBALS = {
    # disc: dayf = 9 + ((day * 247) >> 8)
    'pl_dayf': lambda env, frame: 9 + ((env['day'] * 247) >> 8),
    # disc: the constant term of _add_col(lit, (26, 36, 61), (night * 77) >> 8)
    'pl_nadd': lambda env, frame: vec(*[(c * ((env['night'] * 77) >> 8)) >> 8 for c in (26, 36, 61)]),
    # disc: rim factor 30 + ((day * 198) >> 8)
    'pl_rimf': lambda env, frame: 30 + ((env['day'] * 198) >> 8),
    # ring: lf = clip(day + (((256 - day) * 10) >> 8), 0, 256), and its shadowed value clip((lf * 20) >> 8, 0, 256)
    'pl_lf': lambda env, frame: min(max(_lf(env), 0), 256),
    'pl_lfs': lambda env, frame: min(max((_lf(env) * 20) >> 8, 0), 256),
    # ring: rcol = clip(((warmc * (64 + ((day * 192) >> 8))) >> 8) + ((coolc * ((night * 192) >> 8)) >> 8), 0, 255)
    'pl_rcol': _rcol,
}


def emit_planet(p, ux, uy, uz, col):
    """col = eval_planet_ring_fixed(u, col) of the model.  Temps t0..t12; ACC is free.

    Long-lived temps: t0 = nb, t1 = bx then tp, t2 = D (t1, t2 only where bx >= B_GLOW),
    t3 = dn, t4 = trv, t5..t7 = q, t8 = q2.
    """
    g = p.g
    nb, tp, D, dn, trv, qx, qy, qz, q2 = 't0', 't1', 't2', 't3', 't4', 't5', 't6', 't7', 't8'
    # b = (ux * C[0] + uy * C[1] + uz * C[2]) >> 15; gate = b > int(0.80 * 32768)
    p.MUL(None, ux, p.c(-C[0]))
    p.MAC(None, uy, p.c(-C[1]))
    p.MAC(nb, uz, p.c(-C[2]))                      # nb = -(u . C)
    p.BR('GT', nb, p.c(_nb(B_GATE)), 'pl_done')    # b < B_GATE: no ring, halo or disc on this ray
    # hm = (bx > 0) & (D < 0) & (D > -HALO_N); hitp = (bx > 0) & (D > 0)
    p.BR('GT', nb, p.c(_nb(B_GLOW)), 'pl_ring')    # bx < B_GLOW: no disc, and the halo adds 0
    p.SUB('t1', None, nb, sh=15)                   # bx
    # D = bx * bx - (S2 - R * R)
    p.MUL(D, 't1', 't1')
    p.SUB(D, D, p.c(K_D))
    p.BR('LE', D, None, 'pl_halo')                 # D < 0: halo, D > 0: disc
    # ------------------------------------------------------------------ planet disc (hitp)
    # sq = isqrt_arr(np.maximum(D, 0)); tp = bx - sq
    p.CREQ(C_SQRT, D)
    p.CQ('t3', 0)
    p.SUB(tp, 't1', 't3')                          # ACC = tp
    # nix = ((tph * gx_[hi]) >> 15) - C[0]; niy, niz alike
    p.MADD('t5', p.c(-C[0]), ux, sh=15, keep=True)
    p.MADD('t6', p.c(-C[1]), uy, sh=15, keep=True)
    p.MADD('t7', p.c(-C[2]), uz, sh=15)
    # pdot = (nix * pl[0] + niy * pl[1] + niz * pl[2]) >> 15
    p.MUL(None, 't5', p.c(PL[0]))
    p.MAC(None, 't6', p.c(PL[1]))
    p.MAC('t8', 't7', p.c(PL[2]), sh=15)
    # ndl8 = np.clip((pdot * Hero.KN) >> 8, 0, 255)
    p.MUL('t9', 't8', p.c(KN), sh=8, sat=255)
    # shade = (ndl8 * 230) >> 8; direct = (sc[None, :] * shade[:, None]) >> 8
    p.MUL('t10', 't9', p.c(230), sh=8)
    p.VMUL('t10', g('sun_col'), 't10')
    # amb_t = ((255 - ndl8) * 255) >> 8; lit = direct + ((amb[None, :] * amb_t[:, None]) >> 8)
    p.MOV('t11', p.c(255))
    p.SUB('t9', 't11', 't9')
    p.MUL(None, 't9', p.c(255), sh=8)
    p.ADDC('t10', 't10', p.cv(15, 20, 36), sat=None)
    # dayf = 9 + ((day * 247) >> 8); lit = (lit * dayf) >> 8
    p.VMUL('t10', 't10', g('pl_dayf'))
    # nadd = (night * 77) >> 8; lit = _add_col(lit, np.array([26, 36, 61]), nadd)
    p.VADD('t10', 't10', g('pl_nadd'), sat=255)
    # lightf = sstep(pdot, int(-0.06 * R), int(0.28 * R))
    p.sstep('t8', 't8', LIGHT_LO, LIGHT_HI)
    # dotn = (nix * gx_[hi] + niy * gy_[hi] + niz * gz_[hi]) >> 15
    p.MUL(None, 't5', ux)
    p.MAC(None, 't6', uy)
    p.MAC('t9', 't7', uz, sh=15)
    # ndv8 = np.clip((-dotn * Hero.KN) >> 8, 0, 255); om = 255 - ndv8
    p.NEG('t9', 't9')
    p.MUL('t9', 't9', p.c(KN), sh=8, sat=255)
    p.SUB('t9', 't11', 't9')
    # rimc = (om * om) >> 8; rimc = (rimc * om) >> 8
    p.MUL('t12', 't9', 't9', sh=8)
    p.MUL('t12', 't12', 't9', sh=8)
    # rim_amt = (((rimc * lightf) >> 8) * (30 + ((day * 198) >> 8))) >> 8
    p.MUL('t12', 't12', 't8', sh=8)
    p.MUL(None, 't12', g('pl_rimf'), sh=8)
    # lit = _add_col(lit, np.array([140, 184, 255]), rim_amt); out[gate[hi]] = np.clip(lit, 0, 255)
    p.ADDC(col, 't10', p.cv(140, 184, 255))
    p.BR('AL', None, None, 'pl_ring')
    # ------------------------------------------------------------------ halo (hm)
    p.label('pl_halo')
    # if hm.any() and day > 0:
    p.BR('LE', g('day'), None, 'pl_ring')
    # h = sstep(D[hm], -HALO_N, 0)      (26-bit operands: SST[((D + HALO_N) * 256) // HALO_N])
    p.ADD('t3', D, p.c(HALO_N))
    p.CREQ(C_DIVG8, 't3', p.c(HALO_N))
    p.CQ('t3', 0)
    p.LUT('t3', 't3', T_SST)
    # h = (h * h) >> 8; h = (h * h) >> 8
    p.MUL('t3', 't3', 't3', sh=8)
    p.MUL('t3', 't3', 't3', sh=8)
    # amt = (((h * day) >> 8) * 90) >> 8
    p.MUL('t3', 't3', g('day'), sh=8)
    p.MUL(None, 't3', p.c(90), sh=8)
    # out[sub] = _add_col(out[sub], np.array([140, 166, 242]), amt)
    p.ADDC(col, col, p.cv(140, 166, 242))
    # ------------------------------------------------------------------ ring geometry
    p.label('pl_ring')
    # dn = (gx_ * A[0] + gy_ * A[1] + gz_ * A[2]) >> 15
    p.MUL(None, ux, p.c(A[0]))
    p.MAC(None, uy, p.c(A[1]))
    p.MAC(dn, uz, p.c(A[2]), sh=15)
    # valid = (bx > 0) & (np.abs(dn) > 4); trv = (Hero.RING_CN << 15) // dnv
    # ok = (trv > 0) & (trv < (1 << 22));  rm can only hold for DN_MIN <= dn <= DN_MAX (module docstring)
    p.BR('LT', dn, p.c(DN_MIN), 'pl_done')
    p.BR('GT', dn, p.c(DN_MAX), 'pl_done')
    p.CREQ(C_DIVG, p.c(N_RING), dn)
    p.CQ(trv, 0)                                   # ACC = trv
    # qxv = ((trv * gx_[vi]) >> 15) - C[0]; qyv, qzv alike
    p.MADD(qx, p.c(-C[0]), ux, sh=15, keep=True)
    p.MADD(qy, p.c(-C[1]), uy, sh=15, keep=True)
    p.MADD(qz, p.c(-C[2]), uz, sh=15)
    # q2 = qxv * qxv + qyv * qyv + qzv * qzv; rm = (q2 > rin * rin) & (q2 < rout * rout)
    p.MUL(None, qx, qx)
    p.MAC(None, qy, qy)
    p.MAC(q2, qz, qz)
    p.BR('LE', q2, p.c(RIN * RIN), 'pl_done')
    p.BR('GE', q2, p.c(ROUT * ROUT), 'pl_done')
    # occl = hitp[ri] & (tp[ri] < tr_arr[ri]): the ring passes behind the disc, ctx stays
    p.BR('GT', nb, p.c(_nb(B_GLOW)), 'pl_rshade')  # bx < B_GLOW: no hit (t1, t2 are stale)
    p.BR('LE', D, None, 'pl_rshade')               # halo pixel: no hit
    p.BR('LT', tp, trv, 'pl_done')
    # ------------------------------------------------------------------ ring shading
    p.label('pl_rshade')
    # qlen = np.maximum(isqrt_arr(q2), 1); rr_q8 = (qlen * 256) // R
    p.CREQ(C_SQRT, q2)
    p.CQ('t9', 0)
    p.CREQ(C_DIVG8, 't9', p.c(R))
    p.CQ('t9', 0)                                  # rr_q8 (RR_MIN..RR_MAX)
    # pnr = noise2((rr_q8 * 1152) >> 8, (rr_q8 * 563) >> 8, 0, wd.val, 5, 5)
    p.MUL('t10', 't9', p.c(144))
    p.shr('t10', 't10', 5)                         # (rr * 144) >> 5
    p.MUL('t11', 't9', p.c(563), sh=8)
    p.NOISE(None, 't10', 't11', 7)
    # s_in_sin = SIN8[(((rr_q8 * 244) >> 8) + 33) & 255]
    p.MUL('t10', 't9', p.c(244), sh=8)
    p.ADD('t10', 't10', p.c(33))
    p.LUT('t10', 't10', T_SIN8)
    # phase = ((rr_q8 * 652) >> 8) + ((s_in_sin * 49) >> 8) + ((pnr * 82) >> 8)
    p.MUL('t10', 't10', p.c(49), sh=8)
    p.MUL('t11', 't9', p.c(163))
    p.MUL('t11', 't11', p.c(1024), sh=16)          # (rr * 163) >> 6
    p.ADD('t11', 't11', 't10')
    p.NGET('t10')                                  # pnr
    p.MUL('t10', 't10', p.c(82), sh=8)
    p.ADD('t11', 't11', 't10')
    # stripe_s = SIN8[phase & 255]; stripe8 = np.clip(148 + ((stripe_s * 215) >> 8), 0, 255); a = stripe8
    p.LUT('t11', 't11', T_SIN8)
    p.MUL('t11', 't11', p.c(215), sh=8)
    p.ADD('t11', 't11', p.c(148), sat=255)
    # gap1 = (sstep(rr_q8, 456, 466) * (256 - sstep(rr_q8, 476, 486))) >> 8      (= difference of the steps)
    p.sstep('t10', 't9', 456, 466)
    p.BR('EQ', 't10', None, 'pl_nogap')            # rr_q8 <= 456: gap1 == gap2 == 0, a stays
    p.sstep('t12', 't9', 476, 486)
    p.SUB('t10', 't10', 't12')
    # a = a - ((((a * gap1) >> 8) * 218) >> 8)
    p.MUL('t10', 't11', 't10', sh=8)
    p.MUL('t10', 't10', p.c(218), sh=8)
    p.SUB('t11', 't11', 't10')
    # gap2 = (sstep(rr_q8, 538, 545) * (256 - sstep(rr_q8, 555, 563))) >> 8
    p.sstep('t10', 't9', 538, 545)
    p.BR('EQ', 't10', None, 'pl_nogap')            # gap2 == 0, a stays
    p.sstep('t12', 't9', 555, 563)
    p.SUB('t10', 't10', 't12')
    # a = a - ((((a * gap2) >> 8) * 179) >> 8)
    p.MUL('t10', 't11', 't10', sh=8)
    p.MUL('t10', 't10', p.c(179), sh=8)
    p.SUB('t11', 't11', 't10')
    p.label('pl_nogap')
    # a256 = (a * 221) >> 8
    p.MUL('t11', 't11', p.c(221), sh=8)
    # ps = (qx[ri] * pl[0] + qy[ri] * pl[1] + qz[ri] * pl[2]) >> 15
    p.MUL(None, qx, p.c(PL[0]))
    p.MAC(None, qy, p.c(PL[1]))
    p.MAC('t9', qz, p.c(PL[2]), sh=15)
    # perp2 = q2 - ps * ps; shadow = (ps < 0) & (perp2 < R * R)
    p.BR('GE', 't9', None, 'pl_lit')
    p.MUL(None, 't9', 't9')
    p.MAC('t9', p.c(R), p.c(R))                    # ps * ps + R * R
    p.BR('GE', q2, 't9', 'pl_lit')
    # lf = np.where(shadow, (lf * 20) >> 8, lf); lf = np.clip(lf, 0, 256); a_f = (a256 * lf) >> 8
    p.MUL(None, 't11', g('pl_lfs'), sh=8)
    p.BR('AL', None, None, 'pl_blend')
    p.label('pl_lit')
    p.MUL(None, 't11', g('pl_lf'), sh=8)
    p.label('pl_blend')
    # blended = ctx + (((rcol - ctx) * a_f[:, None]) >> 8); ctx = np.where(occl[:, None], ctx, blended)
    p.LERP(col, col, g('pl_rcol'))
    p.label('pl_done')


# ----------------------------------------------------------------------------- self test
if __name__ == '__main__':
    import sys
    import time
    import numpy as np
    import vsp
    import vsp_prog

    QUICK = 'quick' in sys.argv
    T_START = time.time()
    SEEDS = (1, 2, 5, 7)
    TIMES = (0, 10, 18, 22, 26, 30, 46, 56, 66, 74)
    FRAMES = ((5, 10.0), (1, 30.0), (5, 0.0))
    N_B, N_C, N_D = (700, 300, 200) if QUICK else (6000, 2500, 1500)       # per (seed, env) combination

    prog = vsp_prog.layer_prog(lambda p: emit_planet(p, 'dx', 'dy', 'dz', 'col'))
    empty = vsp_prog.layer_prog(lambda p: None)
    _e = Emu(empty, Tables(vista, 1))
    vsp_prog.run_layer(_e, d=(0, 0, 0), col=0)
    OVERHEAD = _e.count                               # GETPIX, JMP, PUT, JMP and the halting GETPIX
    print(f'layer: {len(prog.code) - len(empty.code)} words, {prog.nconst - empty.nconst} pool constants '
          f'(stand-alone), {len(GLOBALS)} globals;  thresholds: B_GATE {B_GATE} (model gate {GATE + 1}, '
          f'B_RING {B_RING}) B_HALO {B_HALO} B_GLOW {B_GLOW} B_HIT {B_HIT}  dn band {DN_MIN}..{DN_MAX} '
          f'(trv {N_RING // DN_MAX}..{N_RING // DN_MIN}, proven {T_LO}..{T_HI})')
    _mods = vsp_prog.LAYER_MODULES
    vsp_prog.LAYER_MODULES = [m for m in _mods if m.__name__ != 'mc_planet']
    _base = vsp_prog.build()
    vsp_prog.LAYER_MODULES = _mods
    _full = vsp_prog.build()
    print(f'full image: +{len(_full.code) - len(_base.code)} words, +{_full.nconst - _base.nconst} pool constants, '
          f'+{_full.nglob - _base.nglob} globals -> {len(_full.code)} words, {_full.nconst} constants, '
          f'{_full.nglob} globals, {len(_full.regs)} registers')

    # ---- model geometry replica (only to pick samples and to label paths; never used as the reference)
    def geom(U):
        ux, uy, uz = U[:, 0], U[:, 1], U[:, 2]
        b = (ux * C[0] + uy * C[1] + uz * C[2]) >> 15
        gate = b > GATE
        D = b * b - K_D
        halo = gate & (D < 0) & (D > -HALO_N)
        hit = gate & (D > 0)
        tp = b - vista.isqrt_arr(np.maximum(D, 0))
        dn = (ux * A[0] + uy * A[1] + uz * A[2]) >> 15
        ok = gate & (np.abs(dn) > 4)
        trv = np.where(ok, N_RING // np.where(dn == 0, 1, dn), 0)
        ok &= (trv > 0) & (trv < (1 << 22))
        trv = np.where(ok, trv, 0)
        qx = ((trv * ux) >> 15) - C[0]
        qy = ((trv * uy) >> 15) - C[1]
        qz = ((trv * uz) >> 15) - C[2]
        q2 = qx * qx + qy * qy + qz * qz
        ring = ok & (q2 > RIN * RIN) & (q2 < ROUT * ROUT)
        ps = (qx * PL[0] + qy * PL[1] + qz * PL[2]) >> 15
        shadow = ring & (ps < 0) & (q2 - ps * ps < R * R)
        occl = ring & hit & (tp < trv)
        band = (b >= B_GATE) & (dn >= DN_MIN) & (dn <= DN_MAX)
        return dict(b=b, gate=gate, halo=halo, hit=hit, dn=dn, ring=ring, shadow=shadow, occl=occl, band=band,
                    ps=ps, q2=q2, trv=trv, tp=tp)

    PATHS = ['not gated (b < B_GATE)', 'gated, dn outside the band', 'gated, ring radius test fails',
             'halo (bx >= B_GLOW)', 'halo, night (day == 0)', 'disc', 'ring, lit', 'ring, shadowed',
             'halo + ring', 'halo + ring, night', 'disc, ring hidden behind', 'disc + ring in front']

    def paths(U, day):
        gm = geom(U)
        glow = gm['halo'] & (gm['b'] >= B_GLOW)
        cls = np.where(gm['b'] < B_GATE, 0, np.where(gm['band'], 2, 1))
        cls = np.where(glow, 3 if day > 0 else 4, cls)
        cls = np.where(gm['hit'], 5, cls)
        cls = np.where(gm['ring'] & ~glow & ~gm['hit'], np.where(gm['shadow'], 7, 6), cls)
        cls = np.where(gm['ring'] & glow, 8 if day > 0 else 9, cls)
        cls = np.where(gm['ring'] & gm['hit'], np.where(gm['occl'], 10, 11), cls)
        return cls

    # ---- direction samplers (float vectors, then Q1.15 like the model's rays)
    Cf = np.array(C, dtype=np.float64)
    Cn = Cf / np.linalg.norm(Cf)
    An = np.array(A, dtype=np.float64)
    An /= np.linalg.norm(An)
    Pn = np.array(PL, dtype=np.float64)
    Pn /= np.linalg.norm(Pn)

    def perp_basis(n):
        a = np.cross(n, [0.0, 1.0, 0.0])
        a /= np.linalg.norm(a)
        return a, np.cross(n, a)

    c1, c2 = perp_basis(Cn)                           # across the planet direction
    a1, a2 = perp_basis(An)                           # the ring plane
    m1 = Pn - (Pn @ An) * An                          # ring plane axis along the light, and across it
    kap = np.linalg.norm(m1)
    m1 /= kap
    m2 = np.cross(An, m1)

    def to_q15(v, rng):
        """Float directions -> Q1.15: an integer vector of ray-generator size, floor-normalised (vista.norm_q15)."""
        m = rng.uniform(16384.0, 24000.0, len(v))[:, None]
        w = np.rint(v / np.linalg.norm(v, axis=1)[:, None] * m).astype(np.int64)
        return np.stack(vista.norm_q15(w[:, 0], w[:, 1], w[:, 2]), axis=1)

    def cone(rng, n, c_lo, c_hi):
        ct = rng.uniform(c_lo, c_hi, n)
        st = np.sqrt(np.maximum(1.0 - ct * ct, 0.0))
        ph = rng.uniform(0.0, 2.0 * np.pi, n)
        return ct[:, None] * Cn + st[:, None] * (np.cos(ph)[:, None] * c1 + np.sin(ph)[:, None] * c2)

    def at_b(rng, n, b0, k=6):                        # rays with b within about +-k of b0
        return cone(rng, n, (b0 - k) / 32768.0, min((b0 + k) / 32768.0, 1.0))

    def ring_pts(rng, n, r_lo, r_hi):                 # points of the ring plane at radius r_lo..r_hi
        r = rng.uniform(r_lo, r_hi, n)
        ph = rng.uniform(0.0, 2.0 * np.pi, n)
        return Cf + r[:, None] * (np.cos(ph)[:, None] * a1 + np.sin(ph)[:, None] * a2)

    def ring_rr(rng, n, rr_lo, rr_hi):                # ... at rr_q8 = rr_lo..rr_hi
        return ring_pts(rng, n, rr_lo * R / 256.0, rr_hi * R / 256.0)

    def shadow_pts(rng, n, edge):                     # the planet's shadow on the ring plane / its border
        x = -rng.uniform(5800.0, ROUT * 1.02, n)
        ymax = np.sqrt(np.maximum(R * R - (1.0 - kap * kap) * x * x, 0.0))
        sgn = rng.choice([-1.0, 1.0], n)
        y = sgn * ymax + rng.uniform(-25.0, 25.0, n) if edge else rng.uniform(-1.0, 1.0, n) * ymax
        return Cf + x[:, None] * m1 + y[:, None] * m2

    def ps_zero_pts(rng, n):                          # ring points with ps around 0
        x = rng.uniform(-4.0, 4.0, n)
        y = rng.choice([-1.0, 1.0], n) * rng.uniform(RIN - 40.0, ROUT + 40.0, n)
        return Cf + x[:, None] * m1 + y[:, None] * m2

    def dn_edge(rng, n, dn0):                         # rays with dn within about +-6 of dn0, inside the gate cone
        ct = rng.uniform((dn0 - 6) / 32768.0, (dn0 + 6) / 32768.0, 12 * n)
        st = np.sqrt(1.0 - ct * ct)
        ph = rng.uniform(0.0, 2.0 * np.pi, 12 * n)
        v = ct[:, None] * An + st[:, None] * (np.cos(ph)[:, None] * a1 + np.sin(ph)[:, None] * a2)
        v = v[v @ Cn > 0.79]
        return v[:n]

    def sphere(rng, n):
        v = rng.normal(size=(n, 3))
        return v / np.linalg.norm(v, axis=1)[:, None]

    def dense(rng, n):
        """Category (b): the cone around Hero.C, weighted towards every decision boundary of the layer."""
        k = max(n // 100, 1)
        parts = [
            cone(rng, 22 * k, 0.775, 1.0),                                   # whole cone, past the model gate
            cone(rng, 8 * k, B_HIT / 32768.0, 1.0),                          # disc
            cone(rng, 6 * k, B_HALO / 32768.0, B_HIT / 32768.0),             # halo
            at_b(rng, 5 * k, B_HIT), at_b(rng, 2 * k, B_HALO), at_b(rng, 2 * k, B_GLOW),   # limb, halo edges
            at_b(rng, 2 * k, B_GATE), at_b(rng, 1 * k, GATE + 1),            # the two gates
            ring_pts(rng, 16 * k, 0.9 * RIN, 1.08 * ROUT),                   # ring plane
            ring_pts(rng, 4 * k, RIN - 8, RIN + 8), ring_pts(rng, 4 * k, ROUT - 8, ROUT + 8),   # ring edges
            ring_rr(rng, 5 * k, 452, 490), ring_rr(rng, 5 * k, 534, 567),    # the two gaps
            shadow_pts(rng, 6 * k, True), shadow_pts(rng, 4 * k, False), ps_zero_pts(rng, 2 * k),
            dn_edge(rng, 2 * k, DN_MIN), dn_edge(rng, 2 * k, DN_MAX),        # dn band edges
        ]
        U = to_q15(np.concatenate(parts), rng)
        # the ring where it crosses the limb and the disc (in front of the planet and behind it)
        extra = to_q15(np.concatenate([at_b(rng, 40 * k, B_HIT, 3), cone(rng, 30 * k, B_HIT / 32768.0, 1.0)]), rng)
        return np.concatenate([U, extra[geom(extra)['ring']][:2 * k]])

    def halo_sweep(rng, per=3):
        """`per` rays for every bx from below the halo to inside the disc (the halo depends on bx and day only)."""
        U = to_q15(cone(rng, 400000, (B_HALO - 8) / 32768.0, (B_HIT + 8) / 32768.0), rng)
        b = geom(U)['b']
        order = np.argsort(b, kind='stable')
        b, U = b[order], U[order]
        first = np.searchsorted(b, np.arange(B_HALO - 4, B_HIT + 5))
        idx = np.concatenate([first + j for j in range(per)])
        idx = idx[idx < len(b)]
        return U[idx]

    def ring_sweep(rng, per=12):
        """`per` ring rays for every rr_q8 (the stripes and gaps depend on rr_q8 and the seed only)."""
        U = to_q15(ring_rr(rng, 300000, RR_MIN - 1, RR_MAX + 2), rng)
        gm = geom(U)
        U = U[gm['ring']]
        rr = (vista.isqrt_arr(gm['q2'][gm['ring']]) * 256) // R
        order = np.argsort(rr, kind='stable')
        rr, U = rr[order], U[order]
        first = np.searchsorted(rr, np.arange(RR_MIN, RR_MAX + 1))
        idx = np.concatenate([first + j for j in range(per)])
        return U[idx[idx < len(rr)]]

    def off_length(rng, n):
        """Category (d): dense directions scaled by 32760/32768 .. 32775/32768 (plus the proof's limits)."""
        U = dense(rng, n)[:n]
        kk = rng.integers(32760, 32776, len(U))
        ext = rng.random(len(U)) < 0.15
        kk = np.where(ext, rng.integers(LEN_LO + 8, LEN_HI - 7, len(U)), kk)
        return np.clip((U * kk[:, None] + 16384) >> 15, -32767, 32767)

    # ---- emulator runs
    TEMPS = [prog.regs[f't{i}'] for i in range(20) if f't{i}' in prog.regs]
    assert set(prog.regs) <= {'pix', 'dx', 'dy', 'dz', 'px', 'pz', 'py', 't', 'cls', 'col'} | \
        {f't{i}' for i in range(20)}
    written = {ins['d'] for ins in prog.code[3:3 + len(prog.code) - len(empty.code)] if ins['d'] != D_NONE}
    assert written <= set(TEMPS) | {prog.regs['col']}, 'the layer writes only t0..t19 and col'
    print(f'registers: {sorted(n for n in prog.regs if n[0] == "t" and n != "t")} + col; pool words of the layer: '
          f'{sorted(set(prog.const_idx) - set(empty.const_idx))}')
    stats = {}
    warn = {}
    totals = {}
    examples = []
    seen_bx = {}                                      # day -> halo bx values that were run
    seen_rr = {}                                      # seed -> rr_q8 values of shaded ring pixels

    def run_batch(emu, U, cols, rng, scramble):
        out = np.empty_like(cols)
        cnt = np.empty(len(U), dtype=np.int64)
        ul, cl = U.tolist(), cols.tolist()
        junk = rng.integers(-(1 << 35), 1 << 35, (len(U), len(TEMPS) + 1)).tolist() if scramble else None
        for i in range(len(ul)):
            if scramble:                              # stale temps / ACC / unit results must not matter
                jk = junk[i]
                for j, reg in enumerate(TEMPS):
                    emu.priv[reg] = jk[j]
                emu.acc = jk[-1]
                emu.nres = jk[0] & 255
                emu.cres = [jk[1], jk[2], jk[3]]
            c0 = emu.count
            r, gg, bb = cl[i]
            out[i] = vsp_prog.run_layer(emu, d=tuple(ul[i]), col=vsp.vec(r, gg, bb))
            cnt[i] = emu.count - c0 - OVERHEAD
        return out, cnt

    def check(cat, emu, U, env, wd, rng, scramble=True):
        cols = rng.integers(0, 256, (len(U), 3))
        ref = vista.eval_planet_ring_fixed(U[:, 0].copy(), U[:, 1].copy(), U[:, 2].copy(), cols.copy(), env, wd)
        out, cnt = run_batch(emu, U, cols, rng, scramble)
        bad = np.flatnonzero((out != ref).any(axis=1))
        tot = totals.setdefault(cat, [0, 0, 0])
        tot[0] += len(U)
        tot[1] += len(bad)
        tot[2] += int((ref != cols).any(axis=1).sum())
        for i in bad[:3]:
            examples.append((cat, U[i].tolist(), cols[i].tolist(), out[i].tolist(), ref[i].tolist()))
        gm = geom(U)
        seen_bx.setdefault(env['day'], set()).update(gm['b'][gm['halo']].tolist())
        shaded = gm['ring'] & ~gm['occl']
        seen_rr.setdefault(wd.seed, set()).update(((vista.isqrt_arr(gm['q2'][shaded]) * 256) // R).tolist())
        cls = paths(U, env['day'])
        for c in np.unique(cls):
            v = cnt[cls == c]
            s = stats.setdefault(int(c), [0, 0, 1 << 30, 0])
            s[0] += len(v)
            s[1] += int(v.sum())
            s[2] = min(s[2], int(v.min()))
            s[3] = max(s[3], int(v.max()))
        for k, v in emu.warn.items():
            warn[k] = warn.get(k, 0) + v
        emu.warn.clear()
        return len(bad)

    rng = np.random.default_rng(20260116)

    # (a) every sky pixel of real frames with the planet in view
    for seed, t_sec in FRAMES:
        mf = vsp_prog.model_frame(seed, t_sec)
        sky = mf['cls'] == CLS_SKY
        U = np.stack([v[sky] for v in mf['d']], axis=1)
        if QUICK:
            U = U[::6]
        combos = [(seed, t_sec)] if QUICK else [(seed, t_sec), (2, 18.0), (7, 74.0), (1, 22.0)]
        for sd, tt in combos:
            env = mf['env'] if (sd, tt) == (seed, t_sec) else vista.scene_env(tt, sd)
            emu = Emu(prog, Tables(vista, sd))
            vsp_prog.fill_globals(emu, env, int(round(tt * 30.0)))
            n = check('a: sky pixels of real frames', emu, U, env, vista.World(sd), rng, scramble=False)
            gm = geom(U)
            print(f'  frame seed {seed} t {t_sec} as seed {sd} env t {tt}: {len(U)} sky px, gated {int(gm["gate"].sum())} '
                  f'(b >= B_GATE {int((gm["b"] >= B_GATE).sum())}), in dn band {int(gm["band"].sum())}, halo '
                  f'{int(gm["halo"].sum())}, disc {int(gm["hit"].sum())}, ring {int(gm["ring"].sum())}, '
                  f'mismatches {n}, {emu.count / len(U) - OVERHEAD:.1f} instr/px')

    # (b) dense cone, (c) whole sphere, (d) off-length rays, for every seed x env
    for seed in SEEDS:
        wd = vista.World(seed)
        tab = Tables(vista, seed)
        for t_sec in TIMES:
            env = vista.scene_env(t_sec, seed)
            emu = Emu(prog, tab)
            vsp_prog.fill_globals(emu, env, int(round(t_sec * 30.0)))
            nb_ = check('b: dense cone around Hero.C', emu, dense(rng, N_B), env, wd, rng)
            nc_ = check('c: whole sphere', emu, to_q15(sphere(rng, N_C), rng), env, wd, rng)
            nd_ = check('d: off-length rays', emu, off_length(rng, N_D), env, wd, rng)
            ns_ = check('b2: every halo bx / every ring rr_q8', emu,
                        np.concatenate([halo_sweep(rng, 1 if QUICK else 3), ring_sweep(rng, 2 if QUICK else 12)]),
                        env, wd, rng)
            print(f'  seed {seed} env t {t_sec:2d} (day {env["day"]:3d}): mismatches b {nb_} c {nc_} d {nd_} '
                  f'sweeps {ns_}   [{time.time() - T_START:.0f}s]', flush=True)
    n_bx, n_rr = B_HIT - B_HALO, RR_MAX - RR_MIN + 1
    print(f'  coverage: halo bx values run per day value (of {n_bx}): '
          f'{ {d: len(v) for d, v in sorted(seen_bx.items())} };  rr_q8 values shaded per seed (of {n_rr}): '
          f'{ {sd: len(v) for sd, v in sorted(seen_rr.items())} }')
    assert all(len(v) == n_bx for v in seen_bx.values()) and all(len(v) == n_rr for v in seen_rr.values())

    # (e) the early-outs against the model geometry alone (no emulator): ring => b >= B_GATE and dn in the band
    n_e = 200000 if QUICK else 1500000
    pools = [ring_pts(rng, n_e, ROUT - 60, ROUT + 4), ring_pts(rng, n_e, RIN - 4, ROUT + 4), cone(rng, n_e, 0.775, 1.0)]
    n_ring = n_bad = 0
    ext = [1 << 30, 1 << 30, 0, 1 << 30, 0]
    for scale in (None, LEN_LO + 4, LEN_LO + 100, 32700, 32760, 32775, 32830, LEN_HI - 100, LEN_HI - 4):
        for pool in pools:
            U = to_q15(pool, rng)
            if scale is not None:
                U = np.clip((U * scale + 16384) >> 15, -32767, 32767)
            l2 = (U * U).sum(axis=1)
            U = U[(l2 >= LEN_LO * LEN_LO) & (l2 <= LEN_HI * LEN_HI)]
            gm = geom(U)
            rg = gm['ring']
            n_ring += int(rg.sum())
            n_bad += int((rg & ~gm['band']).sum())
            if rg.any():
                ext = [min(ext[0], int(gm['b'][rg].min())), min(ext[1], int(gm['dn'][rg].min())),
                       max(ext[2], int(gm['dn'][rg].max())), min(ext[3], int(gm['trv'][rg].min())),
                       max(ext[4], int(gm['trv'][rg].max()))]
    totals['e: early-outs vs model geometry (numpy only)'] = [n_ring, n_bad, n_ring]
    print(f'  early-outs: {n_ring} model ring rays with length {LEN_LO}..{LEN_HI}: {n_bad} outside the gate/band; '
          f'extremes b >= {ext[0]} (B_GATE {B_GATE}), dn {ext[1]}..{ext[2]} (band {DN_MIN}..{DN_MAX}), '
          f'trv {ext[3]}..{ext[4]}')

    # (f) the complete sky program on day frames (sky base + planet + clouds == sky_full when night <= 4)
    if not QUICK:
        for seed, t_sec in ((5, 10.0), (5, 0.0), (1, 0.0)):
            n, emu = vsp_prog.compare(seed, t_sec, classes=(CLS_SKY,), prog=_full, verbose=False)
            tot = totals.setdefault('f: full sky program, day frames', [0, 0, 0])
            tot[0] += emu.per_class[CLS_SKY][0]
            tot[1] += n
            for k, v in emu.warn.items():
                warn[k] = warn.get(k, 0) + v

    print('\ninstructions executed by the layer (without GETPIX/JMP/PUT/JMP)')
    for c in sorted(stats):
        s = stats[c]
        print(f'  {PATHS[c]:32s} {s[0]:8d} px   min {s[2]:3d}  mean {s[1] / s[0]:6.1f}  max {s[3]:3d}')
    print('\nmismatches per category (pixels, mismatches, pixels the model changed)')
    total = 0
    for cat in sorted(totals):
        n, bad, changed = totals[cat]
        total += bad
        print(f'  {cat:46s} {n:8d} {bad:6d} {changed:8d}')
    for ex in examples[:12]:
        print('   mismatch', ex)
    print(f'TOTAL MISMATCHES {total}   emu.warn {warn}   [{time.time() - T_START:.0f}s]')
    sys.exit(0 if total == 0 and not warn else 1)
