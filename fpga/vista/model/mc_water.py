"""VSP microcode: water (ripple normal, reflected sky, fresnel, sun specular, fog).

emit_water transliterates the `# ---- water` branch of vista.shade_world; the comment on each
block quotes the model line it implements.  Three places deviate from the model's structure;
each is exact for every admissible input (the bounds are re-derived and asserted at import):

1. Reflection clamps.  ry is clamped by the `sat` field (ry_c is at least 328 anyway).  The
   clip(-32767, 32767) of rx / rz and the lower limit 328 of ry_c are skipped when ry >= RY_FAST:
   the unclamped rx, rz are then within +-32767 (see _ripple_bounds).  Otherwise the full clamps
   run (about 5 % of the pixels).

2. Specular early-outs.  spec_amt is 0 when ndh < T_SPEC (exhaustive, _spec_thresholds), and
   p90 >> 7 is 0 when ndh < T90.  Neither the half vector nor ndh is computed at all when the
   sun dot `sd` of the reflected ray (computed by the inlined sky_base anyway) is below the
   per-frame global wt_sdthr, because of the Phong / Blinn relation
        r.s >= 2 (n.h)^2 - 1      (r, s, n unit vectors, h the bisector of -d and s)
   which, with every rounding error of the model bounded, gives  ndh >= T_SPEC  =>  sd >= wt_sdthr
   (see _ripple_bounds).  wt_sdthr is +SD_BIG in frames whose spec_amt is 0 for every pixel
   (day == 0 ...), so the same branch is the per-frame specular flag.

3. Fresnel.  tt = clip(32768 + ddn, 0, 32768) is computed as 32768 - clip(-ddn, 0, 32767); this
   differs only for ddn <= -32768 (1 instead of 0), where t2 = (tt * tt) >> 15 is 0 either way.

Admissible inputs for 1 and 2: the ray direction is a unit vector (| |d| - 32768 | <= D_TOL, the
ray generator stays within 4) with dy <= 0, the sun vector is a unit vector (within S_TOL).

Registers: t0..t8 scratch, t10..t12 ripple normal, t13 ddn, t14..t16 reflected ray, 't' becomes
thit >> 7; px, pz, dx, dy, dz, pix are left untouched.
"""
import math
import numpy as np
import vista
import mc_sky
from vsp import *  # noqa: F401,F403

D_TOL = 32            # admitted | |d| - 32768 | of the ray direction
S_TOL = 8             # admitted | |s| - 32768 | of the sun vector
RY_FAST = 2560        # ry >= RY_FAST: the clamps of rx, rz and the 328 limit of ry_c cannot act
SD_KY = 21504         # wt_sdthr = (min(sun_y, 0) * SD_KY) >> 15 in frames that can have a specular
SUN_Y_MIN = -8192     # ... which is valid for sun_y >= SUN_Y_MIN (scene_env: day > 0 only above -4562)
SD_BIG = 65536        # |sd| < SD_BIG always


def _spec_thresholds():
    """(T_SPEC, T90, RAW_MAX), exhaustive over ndh = 0..32767.

    raw = ((p90 * 563) >> 8) + ((p12 * 46) >> 8) is 0 below T_SPEC, p90 is 0 below T90.
    """
    x = np.arange(32768, dtype=np.int64)
    p12 = vista._pow_q15(x, 12) >> 7
    p90 = vista._pow_q15(x, 90) >> 7
    raw = ((p90 * 563) >> 8) + ((p12 * 46) >> 8)
    t = int(np.flatnonzero(raw > 0)[0])
    t90 = int(np.flatnonzero(p90 > 0)[0])
    assert (raw[:t] == 0).all() and (p90[:t90] == 0).all() and t < t90
    return t, t90, int(raw.max())


T_SPEC, T90, RAW_MAX = _spec_thresholds()


def _ripple_bounds(d_tol=D_TOL, s_tol=S_TOL, eta=0.125):
    """Bounds behind deviations 1 and 2, over all 128 x 128 ripple normals.

    Returns (y0, thr0, ky): RY_FAST must exceed y0, the constant part of wt_sdthr (0) must not
    exceed thr0 and SD_KY / 32768 must be at least ky.

    Notation, everything divided by 32768: D ray, S sun, N = norm_q15(rnx, 256, rnz) with
    nu = |N| (not exactly 1: the normaliser floors its length), c = D.N.  The model computes
        R = D - 2 c N + E,   |E_i| <= (2 |N_i| + 1) / 32768     (the two floors),
    R0 = D - 2 c N has |R0|^2 = |D|^2 + 4 c^2 (nu^2 - 1) and R0.N = -c (2 nu^2 - 1).

    Clamps.  Assume |rx| >= 32768.  Then X = |R0_x| >= 1 - e_x, and with rho^2 = R0_y^2 + R0_z^2,
    a = |N_x|, b = |(N_y, N_z)|, k = 4 (nu^2 - 1) / (2 nu^2 - 1)^2 (0 if nu <= 1):
        X^2 + rho^2 <= |D|^2 + k (X a + rho b)^2 .
    The left minus the right side grows with X, so the inequality holds for X = 1 - e_x and
    bounds rho (a quadratic); ry >= RY_FAST gives rho >= RY_FAST / 32768 - e_y, a contradiction
    when RY_FAST exceeds y0.  The same holds for rz with x and z exchanged.

    Specular.  Assume ndh >= T_SPEC.  The normaliser gives h = hq * 32768 / ln - e with
    hq = s - d, ln = isqrt(|hq|^2) > |hq| - 1, |e_i| <= 1, hence
        N.Hq >= tau (|Hq| - 1/32768),   tau = (T_SPEC - sqrt(3) nu) / 32768,   Hq = S - D.
    Case |Hq| >= eta: the angle between N and Hq is at most acos(tau / nu (1 - 1 / (32768 eta))),
    Hq deviates from the bisector of -D and S by at most atan(2 kappa / sqrt(eta^2 - 4 kappa^2)),
    kappa = (| |S| - |D| |) / 2, so the Phong relation bounds r.s from below by P0 for the unit
    vectors, and R.S >= |D||S| P0 - 2 |D||S| |nu^2 - 1| - |E||S|.
    Case |Hq| < eta (looking into the sun's direction): D.S >= (|D|^2 + |S|^2 - eta^2) / 2 and
    |N.S| <= q (uses S_y < eta as D_y <= 0, and S_y >= SUN_Y_MIN), so
    R0.S = D.S - 2 (N.S - N.Hq)(N.S) >= D.S - 2 (q^2 + nu eta q).
    The clamps of R change R.S by at most o (the largest overshoot of a component above 32767)
    plus (328 / 32768 - R_y) max(-S_y, 0); R_y >= -2 N_y |D| |(N_x, N_z)| - e_y because D_y <= 0.
    The latter term is what SD_KY covers; sd >= 32768 R.S - 1.
    """
    u = 1.0 / 32768
    dd, ds = d_tol * u, s_tol * u
    r = np.arange(-64, 64, dtype=np.int64)         # rnx, rnz = (difference of two bytes) >> 2
    rx, rz = (v.ravel() for v in np.meshgrid(r, r, indexing='ij'))
    nx, ny, nz = (v * u for v in vista.norm_q15(rx, np.full_like(rx, 256), rz))
    nu2 = nx * nx + ny * ny + nz * nz
    # ---- clamps
    k = np.where(nu2 > 1, 4 * (nu2 - 1) / (2 * nu2 - 1) ** 2, 0.0)
    y0 = 0.0
    for a, b in ((np.abs(nx), np.hypot(ny, nz)), (np.abs(nz), np.hypot(ny, nx))):
        xm = 1 - (2 * a + 1) * u
        qa, qb, qc = 1 - k * b * b, k * a * b * xm, (1 + dd) ** 2 - xm * xm * (1 - k * a * a)
        assert (qa > 0).all() and (xm * (1 - k * a * a) > k * a * b * 1.1).all()
        rho = (qb + np.sqrt(qb * qb + qa * qc)) / qa
        y0 = max(y0, float((rho + (2 * ny + 1) * u).max()) * 32768)
    # ---- specular
    numax, numin = math.sqrt(nu2.max()), math.sqrt(nu2.min())
    e_len = math.sqrt(3) * 3 * u                                    # |E|
    over = (1 + dd) * math.sqrt(1 + 4 * numax ** 2 * (numax ** 2 - 1)) + e_len - 1 + u
    tau = (T_SPEC - math.sqrt(3) * numax) * u
    kap = (dd + ds) / 2
    x0 = math.cos(math.acos(tau / numax * (1 - u / eta)) + math.atan(2 * kap / math.sqrt(eta * eta - 4 * kap * kap)))
    p0 = 2 * x0 * x0 - 1
    scale = (1 - dd) * (1 - ds) if p0 >= 0 else (1 + dd) * (1 + ds)
    case1 = scale * p0 - 2 * (1 + dd) * (1 + ds) * max(numax ** 2 - 1, 1 - numin ** 2)
    q = float(ny.max()) * max(-SUN_Y_MIN * u, eta) + float(np.hypot(nx, nz).max()) * (1 + ds)
    case2 = ((1 - dd) ** 2 + (1 - ds) ** 2 - eta * eta) / 2 - 2 * (q * q + numax * eta * q)
    thr0 = 32768 * (min(case1, case2) - (e_len + over) * (1 + ds)) - 1
    ky = 328 * u + float((2 * ny * np.hypot(nx, nz)).max()) * (1 + dd) + 3 * u
    return y0, thr0, ky


_Y0, _THR0, _KY = _ripple_bounds()
assert RY_FAST > _Y0 + 64 and _THR0 > 64 and SD_KY > _KY * 32768 + 64, (_Y0, _THR0, _KY)


def _sunspec(env):
    return 51 + ((mc_sky._sunclip(env) * 205) >> 8)


def _sdthr(env, frame):
    sun_y = env['sun'][1]
    if (((RAW_MAX * env['day']) >> 8) * _sunspec(env)) >> 8 == 0:
        return SD_BIG                 # spec_amt is 0 for every pixel of the frame
    if sun_y < SUN_Y_MIN:
        return -SD_BIG                # (no scene_env frame) the bound does not hold: no early-out
    return (min(sun_y, 0) * SD_KY) >> 15


GLOBALS = {
    'wt_xo': lambda env, frame: (frame * 3) & 16383,
    'wt_zo': lambda env, frame: (frame * 2) & 16383,
    'wt_sunspec': lambda env, frame: _sunspec(env),
    'wt_sdthr': _sdthr,
}


def _sky_sd_reg(p, start, uz):
    """Register in which the sky_base code inlined from `start` leaves sd (None if not found)."""
    reg, where = None, None
    for pc in range(start, len(p.code)):
        ins = p.code[pc]
        if (ins['op'] == 'MAC' and ins['m'] == SHC[15] and ins['d'] < 32 and
                ins['a'] == p.r(uz) and ins['b'] == (0x100 | p.glob_idx['sun_z'])):
            reg, where = ins['d'], pc
        elif reg is not None and ins['op'] not in NO_RESULT and ins['d'] == reg:
            return None                                             # overwritten later
    if reg is None or any(p.labels[i['target']] > where for i in p.code[start:where] if i['op'] in ('BR', 'JMP')):
        return None                                                 # missing, or a path around it
    return reg


def _emit_fresnel(p, col):
    """wcol = deep_col + (((rcol - deep_col) * fres8) >> 8); ddn in t13, rcol in col."""
    # tt = clip(32768 + ddn, 0, 32768)   (deviation 3)
    p.NEG('t0', 't13', sat=32767)
    p.SUB('t0', p.c(32768), 't0')
    # t2 = (tt * tt) >> 15; t4 = (t2 * t2) >> 15
    p.MUL('t0', 't0', 't0', sh=15)
    p.MUL('t0', 't0', 't0', sh=15)
    # fres8 = clip(10 + ((t4 * 246) >> 15), 0, 256)   (t4 <= 32768: 10..256 without the clip)
    p.MADD(None, p.c(10), p.c(246), sh=15)
    p.LERP(col, p.g('deep_col'), col)


def _emit_specular(p, col, ndh):
    """wcol = _add_col(wcol, sc, spec_amt) from ndh; ends with a jump to wt_fog.  Temps t4..t8."""
    g = p.g
    # p12 = _pow_q15(ndh, 12) >> 7; spec_amt is 0 below T_SPEC
    p.BR('LT', ndh, p.c(T_SPEC), 'wt_fog')
    p.MUL('t4', ndh, ndh, sh=15)                  # ndh^2
    p.MUL('t5', 't4', 't4', sh=15)                # ^4
    p.MUL('t6', 't5', 't5', sh=15)                # ^8
    p.MUL('t7', 't5', 't6', sh=15)                # ^4 * ^8
    p.ADD('t7', 't7', 't7', sh=8)                 # >> 7
    p.MUL('t7', 't7', p.c(46), sh=8)              # (p12 * 46) >> 8
    # p90 = _pow_q15(ndh, 90) >> 7 is 0 below T90
    p.BR('LT', ndh, p.c(T90), 'wt_sp12')
    p.MUL('t8', 't4', 't6', sh=15)                # ^2 * ^8
    p.MUL('t6', 't6', 't6', sh=15)                # ^16
    p.MUL('t8', 't8', 't6', sh=15)                # * ^16
    p.MUL('t6', 't6', 't6', sh=15)                # ^32
    p.MUL('t6', 't6', 't6', sh=15)                # ^64
    p.MUL('t8', 't8', 't6', sh=15)                # * ^64
    p.ADD(None, 't8', 't8', sh=8)                 # >> 7
    # spec_amt = ((p90 * 563) >> 8) + ((p12 * 46) >> 8)
    p.MADD('t7', 't7', p.c(563), sh=8)
    p.label('wt_sp12')
    # spec_amt = (((spec_amt * day) >> 8) * sunspec) >> 8; wcol = _add_col(wcol, sc, spec_amt)
    p.MUL('t7', 't7', g('day'), sh=8)
    p.MUL(None, 't7', g('wt_sunspec'), sh=8)
    p.ADDC(col, col, g('sun_col'))
    p.JMP('wt_fog')


def emit_water(p, col):
    """col = water colour of the model (0..255 per lane) for the hit in px, pz, t, dx, dy, dz."""
    g = p.g
    # a1 = noise2(wx + wxo, wz, 1, val, 4, 6); a2 = noise2(wx + wxo, wz + 230, 1, val, 4, 6)
    p.ADD('t0', 'px', g('wt_xo'))
    p.NOISE(None, 't0', 'pz', 2)
    p.ADD('t1', 'pz', p.c(230))
    p.NOISE('t2', 't0', 't1', 2)                  # t2 = a1
    # b1 = noise2(wx, wz + wzo, 1, val, 14, 8); b2 = noise2(wx + 230, wz + wzo, 1, val, 14, 8)
    p.ADD('t1', 'pz', g('wt_zo'))
    p.NOISE('t3', 'px', 't1', 3)                  # t3 = a2
    p.ADD('t0', 'px', p.c(230))
    p.NOISE('t4', 't0', 't1', 3)                  # t4 = b1
    p.NGET('t5')                                  # t5 = b2
    # rnx = ((a2 - a1) * 64) >> 8; rnz = ((b2 - b1) * 64) >> 8
    p.SUB('t2', 't3', 't2')
    p.MUL('t2', 't2', p.c(64), sh=8)
    p.SUB('t4', 't5', 't4')
    p.MUL('t4', 't4', p.c(64), sh=8)
    # nrx, nry, nrz = norm_q15(rnx, 256, rnz)
    p.MOV(None, p.c(256))
    p.CREQ(C_NORM, 't2', 't4')
    # fidx = min(thit >> 7, 255)   (thit <= 21760; runs while the normaliser works)
    p.ADD('t', 't', 't', sh=8)
    p.CQ('t10', 0)
    p.CQ('t11', 1)
    p.CQ('t12', 2)
    # ddn = (wux * nrx + wuy * nry + wuz * nrz) >> 15
    p.MUL(None, 'dx', 't10')
    p.MAC(None, 'dy', 't11')
    p.MAC('t13', 'dz', 't12', sh=15)
    # rx = wux - (((ddn * nrx) << 1) >> 15) ...   (((ddn * n) << 1) >> 15 == ((2 * ddn) * n) >> 15)
    p.ADD('t0', 't13', 't13')
    p.MUL('t1', 't0', 't11', sh=15)
    p.SUB('t15', 'dy', 't1', sat=32767)           # ry, already limited to 0..32767
    p.MUL('t1', 't0', 't10', sh=15)
    p.SUB('t14', 'dx', 't1')                      # rx
    p.MUL('t1', 't0', 't12', sh=15)
    p.SUB('t16', 'dz', 't1')                      # rz
    p.BR('GE', 't15', p.c(RY_FAST), 'wt_sky')     # deviation 1
    # ry_c = clip(ry, 328, 32767); rx, rz = clip(.., -32767, 32767) = sat(x) - sat(-x)
    p.MAX('t15', 't15', p.c(328))
    for reg in ('t14', 't16'):
        p.NEG('t1', reg, sat=32767)
        p.MOV(reg, reg, sat=32767)
        p.SUB(reg, reg, 't1')
    p.JMP('wt_sky')

    # ---- sun specular (out of line; entered from the branch behind sky_base)
    p.label('wt_spec')
    # hxq, hyq, hzq = sun - wu; hnx, hny, hnz = norm_q15(hxq, hyq, hzq)
    p.SUB('t1', g('sun_x'), 'dx')
    p.SUB('t2', g('sun_z'), 'dz')
    p.SUB(None, g('sun_y'), 'dy')
    p.CREQ(C_NORM, 't1', 't2')
    _emit_fresnel(p, col)                         # while the normaliser works
    p.CQ('t0', 0)
    p.CQ('t1', 1)
    p.CQ('t2', 2)
    # ndh = clip((nrx * hnx + nry * hny + nrz * hnz) >> 15, 0, 32767)
    p.MUL(None, 't10', 't0')
    p.MAC(None, 't11', 't1')
    p.MAC('t3', 't12', 't2', sh=15, sat=32767)
    _emit_specular(p, col, 't3')

    # ---- rcol = sky_base(rx, ry_c, rz, env)
    p.label('wt_sky')
    start = p.here()
    mc_sky.emit_sky_base(p, 't14', 't15', 't16', col, 'wsb')
    sd = _sky_sd_reg(p, start, 't16')
    if sd is None:                                # sky_base no longer leaves sd behind: compute it
        sd = 't0'
        p.MUL(None, 't14', g('sun_x'))
        p.MAC(None, 't15', g('sun_y'))
        p.MAC(sd, 't16', g('sun_z'), sh=15)
    p.BR('GE', sd, g('wt_sdthr'), 'wt_spec')      # deviation 2: below it spec_amt is 0
    _emit_fresnel(p, col)
    p.label('wt_fog')
    # fog8 = FOG_TAB[fidx]; wcol = wcol + (((fogc - wcol) * fog8) >> 8); out = clip(wcol, 0, 255)
    p.LUT(None, 't', T_FOG)
    p.LERP(col, col, g('fogc'), sat=255)
