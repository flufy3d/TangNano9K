"""VSP microcode: land (normal, soft shadow, albedo layers, lighting, rim, fog).

emit_land transliterates the `# ---- land` branch of vista.shade_world; the soft shadow march
(vista.shadow_land) runs in the shadow unit (CREQ SHADOW, see vsp.py) beside the shading;
the comment on each block quotes the model line it implements.  Inputs are the registers loaded
by GETPIX: px = hx, py = hy (surface height at the hit, > 0), pz = hz, t = thit.  The places
that deviate from the model's structure are exact for every input (the integer identities are
re-checked at import by _check_identities):

1. Gradient.  gx = -(((hsx - hy) * 728) >> 8) is computed as (728 * hy + 255 - 728 * hsx) >> 8
   because -(v >> 8) == (255 - v) >> 8; the term 728 * hy + 255 is shared by gx and gz.

2. Dark pixels.  light_amt = (((ndl8 * sh8) >> 8) * 350) >> 8 is 0 when sun_y <= 0 (sh8 = 0)
   or ndl_q < 128 (ndl8 = 0): the shadow answer is not read and terr = clip((alb * ambient) >> 8).
   With sun_y <= 0 no march is requested and ndl_q is not computed at all (it is set to 0, which
   selects the same path).

3. Shadow march.  It is requested first thing (its 14 steps then run while the normal, the noise
   and the albedo are computed) and read just before the lighting.  With g = gap:
   * soft = min over the steps of clip((g * 358) >> 8, 0, 256) is monotonic in g, so the unit
     only tracks the smallest gap, clipped to 0..184, and the lim of that is taken here once;
     steps with g >= 184 have lim = 256 and cannot change soft.
   * clip((g * 205) >> 8, 46, 614) == (clip(g, 58, 767) * 205) >> 8  (the unit's step).
   * A blocked march (g < 5) ends with soft <= 5, and SH8[soft] = 0 for those: no direct light.

4. Albedo.  trock == 256 when slope8 >= 140 or hy >= 3072; the blend then returns the rock
   colour itself, so the ground / grass / sand layers are not computed at all.  Other skipped
   blends have factor 0: sand for hy >= 230, snow for hy <= snow_line; unit factors
   ((256 * x) >> 8 == x) are skipped for hy <= 1664 and slope8 <= 89 (grass) and slope8 <= 215
   (snow).  snow_line = 2048 + (((cn - 128) * 900) >> 8) == 1598 + ((cn * 900) >> 8).
   slope8 = clip(255 - (ny15 >> 7), 0, 255) == (32767 - ny15) >> 7 for 0 <= ny15 <= 32767.

5. Rim.  (alb * zen * rim_amt) >> 16 does not fit the 12-bit lanes: it is evaluated per channel
   with the scalar multiplier (lane -> ACC, * zen_c, * rim_amt >> 16) and added to the lane
   through ADDC with a one-lane constant.  Skipped in frames with day == 0 (rim_amt == 0).

Cost (executed instructions, `python mc_land.py`): about 75 per pixel by day and 44 at night; the
march itself costs no instructions (8.5 steps per marched pixel in the seed 1 t = 0 frame).

Registers: t0, t1 scratch; t2 728*hy+255, later ambient + direct; t3, t4 gx, gz; t5 cn;
cn2; t6 rock, then the albedo; t7 snow line; t8 ny15, then slope8; t9 ndl_q, then ndl8; t10 albedo
below the rock layer; t11 grass.  px, py, pz, t and pix are left untouched.
"""
import math
import numpy as np
import vista
from vsp import *  # noqa: F401,F403

EPS_N = vista.EPS_N          # 90


def _check_identities():
    sh8 = [(s * math.isqrt(s << 8)) >> 8 for s in range(257)]
    clip = lambda x, lo, hi: min(max(x, lo), hi)
    assert EPS_N == 90
    assert (vista.SHADOW_STEPS, SHADOW_ST0, SHADOW_ST_MAX, SHADOW_GCAP) == (14, 46, 4352, 184)
    for g in range(-40000, 40000):
        lim = clip((g * 358) >> 8, 0, 256)
        d = clip((g * 205) >> 8, 46, 614)
        assert d == (clip(g, 58, 767) * 205) >> 8                   # the unit's step
        assert (lim == 256) == (g >= SHADOW_GCAP)
        assert lim == clip((clip(g, 0, SHADOW_GCAP) * 358) >> 8, 0, 256)   # lim of the clipped gap
        if g < 5:
            assert lim <= 5 and sh8[lim] == 0                       # blocked: no direct light
        assert -(g >> 8) == (255 - g) >> 8                          # gradient sign
    for cn in range(256):
        assert 2048 + (((cn - 128) * 900) >> 8) == 1598 + ((cn * 900) >> 8)
    for ny in range(32768):
        assert min(max(255 - (ny >> 7), 0), 255) == (32767 - ny) >> 7
    # unit factors of the skipped products
    assert int(vista.sstep(1664, 1664, 2432)) == 0 and int(vista.sstep(89, 89, 158)) == 0
    assert int(vista.sstep(215, 251, 215)) == 256 and 80 + ((256 * 176) >> 8) == 256
    assert int(vista.sstep(140, 64, 140)) == 256 and int(vista.sstep(3072, 2176, 3072)) == 256
    assert int(vista.sstep(230, 13, 230)) == 256
    # rim_amt <= 40, fog index needs no clamp for thit <= TMAX
    assert (((255 * 256) >> 8) * 41) >> 8 == 40 and (vista.TMAX >> 7) <= 255


_check_identities()

GLOBALS = {
    # zenith colour as scalars for the rim term
    'ld_zr': lambda env, frame: env['zen'][0],
    'ld_zg': lambda env, frame: env['zen'][1],
    'ld_zb': lambda env, frame: env['zen'][2],
}


def emit_land(p, col):
    """col = land pixel colour (shade_world `# ---- land`, out[li]); falls through at the end."""
    g, c, cv, zero = p.g, p.c, p.cv, p.zero

    # ---- sh8 = shadow_land(wd, hx, hz, hy, env): start the march now (not if sy <= 0)  (deviation 3)
    p.BR('LE', g('sun_y'), zero, 'ld_norm')
    p.MOV(None, 'py')
    p.CREQ(C_SHADOW, 'px', 'pz')
    p.label('ld_norm')

    # ---- normal: hsx = wd.height(hx + EPS_N, hz); hsz = wd.height(hx, hz + EPS_N)
    # gx = -(((hsx - hy) * 728) >> 8); gz = -(((hsz - hy) * 728) >> 8)          (deviation 1)
    p.MOV(None, c(255))
    p.MAC('t2', 'py', c(728))                         # 728 * hy + 255, stays in ACC
    p.ADD('t0', 'px', c(EPS_N), keep=True)
    p.HEIGHT('t0', 'pz')
    p.HGET('t1', keep=True)                           # hsx
    p.MAC('t3', 't1', c(-728), sh=8, keep=True)       # gx
    p.ADD('t0', 'pz', c(EPS_N), keep=True)
    p.HEIGHT('px', 't0')
    p.HGET('t1', keep=True)                           # hsz
    p.MAC('t4', 't1', c(-728), sh=8)                  # gz
    # nx15, ny15, nz15 = norm_q15(gx, 256, gz)
    p.LDI(None, 256)
    p.CREQ(C_NORM, 't3', 't4')

    # ---- while the normaliser runs: noise, snow line, rock colour
    # cn = noise2(hx, hz, 3, val, 13, 27); cn2 = noise2(hx, hz, 1, val, 2, 3)
    p.NOISE(None, 'px', 'pz', 0)
    p.NOISE('t5', 'px', 'pz', 1)                      # cn, stays in ACC for the next three
    # snow_line = 2048 + (((cn - 128) * 900) >> 8)
    p.MADD('t7', c(1598), c(900), sh=8, keep=True)
    # phase = (((hy * 106) >> 8) + ((cn * 204) >> 8)) & 255; strata = 207 + (SIN8[phase] >> 2)
    p.MUL('t0', 'py', c(106), sh=8, keep=True)
    p.MADD('t0', 't0', c(204), sh=8)
    p.LUT('t0', 't0', T_SIN8)
    p.MADD('t0', c(207), c(64), sh=8)
    # rock = rlo + (((rhi - rlo) * cn2) >> 8); rock = (rock * strata) >> 8
    p.NGET('cn2')
    p.LERP('t6', cv(77, 59, 48), cv(189, 145, 107))
    p.VMUL('t6', 't6', 't0')

    # ---- ndl_q = (nx15 * sun[0] + ny15 * sun[1] + nz15 * sun[2]) >> 15
    p.BR('LE', g('sun_y'), zero, 'ld_nosun')          # shadow_land: if sy <= 0: return 0
    p.CQ('t0', 0)
    p.MUL(None, 't0', g('sun_x'))
    p.CQ('t8', 1, keep=True)
    p.MAC(None, 't8', g('sun_y'))
    p.CQ('t0', 2, keep=True)
    p.MAC('t9', 't0', g('sun_z'), sh=15)
    # slope8 = clip(255 - (ny15 >> 7), 0, 255)                                    (deviation 4)
    p.label('ld_slope')
    p.SUB('t8', c(32767), 't8')
    p.MUL('t8', 't8', c(256), sh=15)

    # ---- albedo.  trock = min(256, sstep(slope8, 64, 140) + sstep(hy, 2176, 3072)) == 256:
    # alb = rock whatever the layers below are                                    (deviation 4)
    p.BR('GE', 't8', c(140), 'ld_snow')
    p.BR('GE', 'py', c(3072), 'ld_snow')
    # low ground: alb = (51, 43, 31)
    p.MOV('t10', cv(51, 43, 31))
    # gfac = 166 + ((cn * 179) >> 8); grass = clip(((64, 79, 38) * gfac) >> 8, 0, 255)  (<= 106)
    p.MUL('t0', 't5', c(179), sh=8)
    p.ADD('t0', 't0', c(166))
    p.VMUL('t11', cv(64, 79, 38), 't0')
    # tgrass = (sstep(hy, 102, 563) * (256 - sstep(hy, 1664, 2432))) >> 8
    p.sstep('t0', 'py', 102, 563)
    p.BR('LE', 'py', c(1664), 'ld_g1')
    p.sstep('t1', 'py', 1664, 2432)
    p.SUB('t1', c(256), 't1')
    p.MUL('t0', 't0', 't1', sh=8)
    p.label('ld_g1')
    # tgrass = (tgrass * (256 - sstep(slope8, 89, 158))) >> 8
    p.BR('LE', 't8', c(89), 'ld_g2')
    p.sstep('t1', 't8', 89, 158)
    p.SUB('t1', c(256), 't1')
    p.MUL('t0', 't0', 't1', sh=8)
    p.label('ld_g2')
    # alb = alb + (((grass - alb) * tgrass) >> 8)            (tgrass is in ACC on every path)
    p.LERP('t10', 't10', 't11')
    # sand: tsand = ((256 - sstep(hy, 13, 230)) * (256 - sstep(slope8, 64, 128))) >> 8
    p.BR('GE', 'py', c(230), 'ld_rb')
    p.sstep('t0', 'py', 13, 230)
    p.SUB('t0', c(256), 't0')
    p.sstep('t1', 't8', 64, 128)
    p.SUB('t1', c(256), 't1')
    p.MUL(None, 't0', 't1', sh=8)
    # alb = alb + (((sand - alb) * tsand) >> 8)
    p.LERP('t10', 't10', cv(148, 128, 87))
    p.label('ld_rb')
    # trock = min(256, sstep(slope8, 64, 140) + sstep(hy, 2176, 3072))
    p.sstep('t0', 't8', 64, 140)
    p.sstep('t1', 'py', 2176, 3072)
    p.ADD(None, 't0', 't1', sat=256)
    # alb = alb + (((rock - alb) * trock) >> 8)
    p.LERP('t6', 't10', 't6')
    p.label('ld_snow')
    # sd = clip(hy - snow_line, 0, 563); sn = SST[(sd * 256) // 563]
    p.SUB('t7', 'py', 't7')
    p.BR('LE', 't7', zero, 'ld_light')
    p.sstep('t0', 't7', 0, 563)
    # snow = (sn * (80 + ((sstep(slope8, 251, 215) * 176) >> 8))) >> 8
    p.BR('LE', 't8', c(215), 'ld_sn1')
    p.sstep('t1', 't8', 215, 251)
    p.SUB('t1', c(256), 't1')
    p.MUL('t1', 't1', c(176), sh=8)
    p.ADD('t1', 't1', c(80))
    p.MUL('t0', 't0', 't1', sh=8)
    p.label('ld_sn1')
    # snow_amt = (snow * 215) >> 8; alb = alb + (((snow_col - alb) * snow_amt) >> 8)
    p.MUL(None, 't0', c(215), sh=8)
    p.LERP('t6', 't6', cv(240, 235, 240))

    # ---- lighting: light_amt == 0 without the sun or facing away from it      (deviation 2)
    p.label('ld_light')
    p.BR('GE', 't9', c(128), 'ld_shadow')             # ndl8 = clip(ndl_q >> 7, 0, 255) > 0
    p.label('ld_dark')
    # terr = (alb * (ambient + 0)) >> 8; terr = _add_col(terr, 0, 0)   (the clip to 0..255)
    p.VMULV(col, 't6', g('ambient'), sat=255)
    p.JMP('ld_rim')

    # sun_y <= 0: only ny15 is needed; ndl_q = 0 selects the dark path above
    p.label('ld_nosun')
    p.CQ('t8', 1)
    p.LDI('t9', 0)
    p.JMP('ld_slope')

    p.label('ld_shadow')
    p.MUL('t9', 't9', c(256), sh=15, sat=255)         # ndl8 = clip(ndl_q >> 7, 0, 255)
    # soft = lim of the smallest gap; sq = isqrt(soft << 8); sh8 = (soft * sq) >> 8
    p.CQ('t0', 3)                                     # the march's answer (waits for it)
    p.MUL('t0', 't0', c(358), sh=8, sat=256)
    p.LUT(None, 't0', T_SH8)
    # light_amt = ((((ndl8 * sh8) >> 8) * 350) >> 8)
    p.MADD(None, zero, 't9', sh=8)
    p.MADD(None, zero, c(350), sh=8)
    # direct = (sun_term * light_amt) >> 8; terr = (alb * (ambient + direct)) >> 8, clipped
    p.ADDC('t2', g('ambient'), g('sun_term'), sat=None)
    p.VMULV(col, 't6', 't2', sat=255)

    # ---- rim_amt = (((slope8 * day) >> 8) * 41) >> 8
    p.label('ld_rim')
    p.BR('EQ', g('day'), zero, 'ld_fog')              # rim_amt == 0 in the whole frame
    p.MUL('t0', 't8', g('day'), sh=8)
    p.MUL('t0', 't0', c(41), sh=8)
    # terr = terr + ((alb * zen * rim_amt) >> 16)                                (deviation 5)
    for lane, zen_c in ((2, 'ld_zr'), (1, 'ld_zg'), (0, 'ld_zb')):
        p.VEXT(None, 't6', lane)
        p.MADD(None, zero, g(zen_c))
        p.MADD(None, zero, 't0', sh=16)
        p.ADDC(col, col, c(256 << (12 * lane)), sat=None)

    # ---- fog: fidx = min(thit >> 7, 255); fog8 = FOG_TAB[fidx]
    p.label('ld_fog')
    p.MUL('t0', 't', c(256), sh=15, sat=255)
    p.LUT(None, 't0', T_FOG)
    # terr = terr + (((fogc - terr) * fog8) >> 8); out = clip(terr, 0, 255)
    p.LERP(col, col, g('fogc'), sat=255)


# ----------------------------------------------------------------------------- tests
FRAMES = [(1, 0), (1, 10), (1, 18), (1, 30), (1, 56), (5, 0), (5, 10), (5, 74), (2, 0), (3, 0), (7, 5), (7, 70)]
STAT_FRAMES = [(1, 0), (5, 0), (1, 30)]


class _FakeWorld:
    """A hashed height field for the directed tests of the shadow march: height = H0 - GAPS[hash].

    With hy = H0 and a sun just above the horizon (no rise of the ray) the gap of every march
    step is one of GAPS, so every branch and limit of the loop is hit thousands of times.
    """
    H0 = 3000
    # the decision points of a step (gap 5, 58, 184, 767 / 768) and their neighbours; -1 = spread
    EDGES = tuple(e + j for e in (3, 4, 5, 6, 57, 58, 59, 183, 184, 185, 766, 767, 768) for j in (-1, 0, 1))
    MIX = EDGES + (-1,) * len(EDGES)
    # steps of 614 / 412 / 413 / 80: st reaches exactly 4352 and 4353 (5 * 614 + 3 * 412 = 4352 - 46)
    LIMIT = (900,) * 10 + (515,) * 3 + (516,) * 2 + (100,)

    def __init__(self, seed, gaps):
        self.seed = seed
        self.val = vista.make_val(seed)
        self.gaps = np.array(gaps, dtype=np.int64)

    def height(self, x, z):                      # numpy int64 arrays or Python ints
        v = ((x * 73856093) ^ (z * 19349663) ^ (self.seed * 83492791)) & 0xFFFFFF
        v = ((v * 2654435761) >> 9) & 0xFFFFFF
        gap = self.gaps[v % self.gaps.size]
        return self.H0 - np.where(gap < 0, (v >> 5) % 880 - 30, gap)


def _run_hist(emu, hist, pos, t):
    """emu.run_pixel for a land pixel with a per-address execution histogram."""
    emu.next_pixel = (CLS_LAND, 0, (0, 0, 0), pos, t)
    emu.pixel_out = None
    pc = 0
    while True:
        hist[pc] += 1
        try:
            pc = emu.step(pc)
        except Halt:
            return emu.pixel_out[1:]


def _main(argv):
    import time
    import vsp_prog

    span = []

    def emit(p):
        span.append(p.here())
        emit_land(p, 'col')
        span.append(p.here())

    prog = vsp_prog.layer_prog(emit)
    lab = prog.labels
    first, last = span                                        # emit_land = [first, last)
    print(f'land microcode: {last - first} words, pool constants {prog.nconst}, globals {prog.nglob}, '
          f'registers {len(prog.regs)}')
    quick = 'quick' in argv
    frames = FRAMES[:1] if quick else FRAMES
    total_bad, total_px, warn = 0, 0, {}

    # ---- all land pixels of the reference frames
    for seed, t in frames:
        t0 = time.time()
        mf = vsp_prog.model_frame(seed, float(t))
        emu = Emu(prog, Tables(vista, seed))
        vsp_prog.fill_globals(emu, mf['env'], mf['frame'])
        idx = np.flatnonzero(mf['cls'] == CLS_LAND).tolist()
        px, py, pz = (v.tolist() for v in mf['p'])
        tt = mf['t'].tolist()
        img = mf['img'].tolist()
        bad = 0
        hist = [0] * len(prog.code)
        stats = (seed, t) in STAT_FRAMES
        for i in idx:
            if stats:
                rgb = _run_hist(emu, hist, (px[i], py[i], pz[i]), tt[i])
            else:
                rgb = vsp_prog.run_layer(emu, cls=CLS_LAND, pos=(px[i], py[i], pz[i]), t=tt[i])
            if list(rgb) != img[i]:
                bad += 1
                if bad <= 3:
                    print('   MISMATCH pix', i, 'emu', list(rgb), 'model', img[i], 'p', (px[i], py[i], pz[i]), 't', tt[i])
        total_bad += bad
        total_px += len(idx)
        for k, v in emu.warn.items():
            warn[k] = warn.get(k, 0) + v
        line = f'seed {seed} t {t}: {len(idx)} land pixels, {bad} mismatches, warnings {emu.warn}, {time.time() - t0:.0f} s'
        if stats and idx:
            n = len(idx)
            land = sum(hist[first:last])
            marched = hist[lab['ld_norm'] - 1]
            line += (f'\n   instructions per land pixel {land / n:.1f}, marches {marched} '
                     f'({100.0 * marched / n:.1f} %), read {hist[lab["ld_shadow"]]}, march steps {emu.shadow_steps}'
                     + (f' ({emu.shadow_steps / marched:.2f} per march)' if marched else ''))
        print(line, flush=True)

    # ---- synthetic hits against vista.shade_world (day, dusk, dawn; snow, sand, rock, long marches)
    n_syn = 300 if quick else 1500
    for seed, t_env, span in ((1, 0.0, 30000), (5, 12.0, 30000), (9, 16.0, 30000), (2, 18.0, 30000),
                              (3, 74.0, 30000), (11, 76.0, 125000), (4, 5.0, 125000)):
        t0 = time.time()
        rng = np.random.default_rng(1000 * seed + int(t_env))
        wd = vista.World(seed)
        env = vista.scene_env(t_env, seed)
        frame = int(round(t_env * 30.0))
        hx = rng.integers(-span, span + 1, size=6 * n_syn)
        hz = rng.integers(-span, span + 1, size=6 * n_syn)
        hy = np.maximum(wd.height(hx, hz), 0)
        keep = np.flatnonzero(hy > 0)[:n_syn]
        hx, hz, hy = hx[keep], hz[keep], hy[keep]
        th = rng.integers(0, vista.TMAX + 1, size=hx.size)
        ones = np.ones(hx.size, dtype=bool)
        dummy = np.zeros(hx.size, dtype=np.int64)
        ref = vista.shade_world(wd, ones, ~ones, th, hx, hy, hz, dummy, dummy, dummy, env, frame)
        emu = Emu(prog, Tables(vista, seed))
        vsp_prog.fill_globals(emu, env, frame)
        bad = 0
        for i in range(hx.size):
            rgb = vsp_prog.run_layer(emu, cls=CLS_LAND, pos=(int(hx[i]), int(hy[i]), int(hz[i])), t=int(th[i]))
            if list(rgb) != ref[i].tolist():
                bad += 1
                if bad <= 3:
                    print('   MISMATCH synthetic', i, 'emu', list(rgb), 'model', ref[i].tolist(),
                          'p', (int(hx[i]), int(hy[i]), int(hz[i])), 't', int(th[i]))
        total_bad += bad
        total_px += hx.size
        for k, v in emu.warn.items():
            warn[k] = warn.get(k, 0) + v
        print(f'synthetic seed {seed} env t {t_env} (sun_y {env["sun"][1]}, day {env["day"]}) +-{span}: '
              f'{hx.size} hits (hy {int(hy.min())}..{int(hy.max())}), {bad} mismatches, warnings {emu.warn}, '
              f'{time.time() - t0:.0f} s', flush=True)

    # ---- directed tests of the march: hashed height field, hy at its level (see _FakeWorld)
    n_dir = 1000 if quick else 6000
    low_sun = dict(vista.scene_env(18.0, 1), sun=(-18795, 1, 26842))       # no rise within 4352
    for seed, env, gaps, name in ((1, low_sun, _FakeWorld.MIX, 'edges'), (2, low_sun, _FakeWorld.LIMIT, 'limits'),
                                  (3, vista.scene_env(18.0, 3), _FakeWorld.MIX, 'edges'),
                                  (4, vista.scene_env(17.5, 4), _FakeWorld.LIMIT, 'limits'),
                                  (5, vista.scene_env(73.0, 5), _FakeWorld.MIX, 'edges'),
                                  (6, vista.scene_env(0.0, 6), _FakeWorld.MIX, 'edges')):
        t0 = time.time()
        rng = np.random.default_rng(7000 + seed)
        wd = _FakeWorld(seed, gaps)
        frame = 30 * seed
        hx = rng.integers(-30000, 30001, size=n_dir)
        hz = rng.integers(-30000, 30001, size=n_dir)
        hy = np.full(n_dir, wd.H0, dtype=np.int64)
        th = rng.integers(0, vista.TMAX + 1, size=n_dir)
        ones = np.ones(n_dir, dtype=bool)
        dummy = np.zeros(n_dir, dtype=np.int64)
        ref = vista.shade_world(wd, ones, ~ones, th, hx, hy, hz, dummy, dummy, dummy, env, frame)
        emu = Emu(prog, Tables(vista, seed))
        emu.tab.height = lambda x, z, wd=wd: int(wd.height(x, z))
        vsp_prog.fill_globals(emu, env, frame)
        bad = 0
        for i in range(n_dir):
            rgb = vsp_prog.run_layer(emu, cls=CLS_LAND, pos=(int(hx[i]), int(hy[i]), int(hz[i])), t=int(th[i]))
            if list(rgb) != ref[i].tolist():
                bad += 1
                if bad <= 3:
                    print('   MISMATCH directed', i, 'emu', list(rgb), 'model', ref[i].tolist(),
                          'p', (int(hx[i]), int(hy[i]), int(hz[i])), 't', int(th[i]))
        total_bad += bad
        total_px += n_dir
        for k, v in emu.warn.items():
            warn[k] = warn.get(k, 0) + v
        print(f'directed march ({name}) seed {seed} sun_y {env["sun"][1]}: {n_dir} hits, '
              f'{bad} mismatches, warnings {emu.warn}, {time.time() - t0:.0f} s', flush=True)

    print('TOTAL', total_px, 'pixels, MISMATCHES', total_bad, 'warnings', warn)
    return 1 if (total_bad or warn) else 0


if __name__ == '__main__':
    import sys
    sys.exit(_main(sys.argv[1:]))
