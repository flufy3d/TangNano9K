"""VSP microcode: aurora (model eval_aurora_fixed with the night gate of sky_full).

The three colour additions of the model (two curtains and the green horizon glow) are
_add_col calls with non-negative amounts, so they commute and a term whose amount is 0 can
be skipped: curtain 1 needs hfall > 0 (1311 < uy < 26214) and sheet1 > 0 (w1 > 128),
curtain 2 needs hfall2 > 0 (2621 < uy < 31130) and sheet2 > 0 (w2 > 135), the glow needs
uy >= 128.
"""
import vista
import mc_stars
from vsp import *  # noqa: F401,F403

# the smoothsteps are 0 at and below their lower edge and non-zero right above it
assert vista.sstep(vista.np.array([128, 129]), 128, 154).tolist()[0] == 0 and int(vista.sstep(vista.np.array([129]), 128, 154)[0]) > 0
assert int(vista.sstep(vista.np.array([135]), 135, 161)[0]) == 0 and int(vista.sstep(vista.np.array([136]), 135, 161)[0]) > 0

GLOBALS = {
    'night_on': mc_stars.GLOBALS['night_on'],
    'au_ca': lambda env, frame: (frame * 3 >> 2) & 16383,
    'au_cb': lambda env, frame: (frame * 5 >> 2) & 16383,
    'au_aur': lambda env, frame: (frame * 11 >> 5) & 255,
    'au_gfac': lambda env, frame: min((env['night'] * 294) >> 8, 256),
}


def _rfac(p, d):
    """d = 90 + ((clip(148 + ((SIN8[d & 255] * 215) >> 8), 0, 255) * 166) >> 8)"""
    c = p.c
    p.LUT(d, d, T_SIN8)
    p.MUL(d, d, c(215), sh=8)
    p.ADD(d, d, c(148), sat=255)
    p.MUL(d, d, c(166), sh=8)
    p.ADD(d, d, c(90))


def emit_aurora(p, ux, uy, uz, col):
    g, c = p.g, p.c
    p.BR('EQ', g('night_on'), c(0), 'au_done')
    p.BR('LE', uy, c(1311), 'au_glow')                # hfall = hfall2 = 0
    p.BR('GE', uy, c(31130), 'au_glow')
    # ca = ((ux + ((uz * 7209) >> 15)) * 1536) >> 15 + ((frame * 3 >> 2) & 16383)
    p.MUL('t0', uz, c(7209), sh=15)
    p.ADD('t0', ux, 't0')
    p.MUL('t0', 't0', c(1536), sh=15)
    p.ADD('t0', 't0', g('au_ca'))
    # cb = ((uz - ((ux * 6554) >> 15)) * 768) >> 15 - ((frame * 5 >> 2) & 16383)
    p.MUL('t1', ux, c(6554), sh=15)
    p.SUB('t1', uz, 't1')
    p.MUL('t1', 't1', c(768), sh=15)
    p.SUB('t1', 't1', g('au_cb'))
    # w1 = noise2(ca, cb, 0, val, 4, 9); w1b = noise2(ca << 1, cb << 1, 0, val, 19, 3)
    p.NOISE(None, 't0', 't1', 8)
    p.ADD('t2', 't0', 't0')
    p.ADD('t3', 't1', 't1')
    p.NOISE('t4', 't2', 't3', 9)                      # t4 = w1 (raw)
    # w2 = noise2(((ca * 205) >> 8) + (9 << 8), ((cb * 205) >> 8) + (2 << 8), 0, val, 22, 17)
    p.MUL('t2', 't0', c(205), sh=8)
    p.ADD('t2', 't2', c(9 << 8))
    p.MUL('t3', 't1', c(205), sh=8)
    p.ADD('t3', 't3', c(2 << 8))
    p.NOISE('t5', 't2', 't3', 10)                     # t5 = w1b
    # w1 = (w1 * 184 + w1b * 72) >> 8
    p.MUL(None, 't4', c(184))
    p.MAC('t4', 't5', c(72), sh=8)
    p.NGET('t5')                                      # w2
    # is any curtain visible here?
    p.BR('GE', uy, c(26214), 'au_c2')
    p.BR('GT', 't4', c(128), 'au_mix')
    p.label('au_c2')
    p.BR('LE', uy, c(2621), 'au_glow')
    p.BR('LE', 't5', c(135), 'au_glow')
    p.label('au_mix')
    # mixh = sstep(uy + ((w1 - 128) * 20), 7209, 20316)
    p.SUB('t6', 't4', c(128))
    p.MUL('t6', 't6', c(20))
    p.ADD('t6', 't6', uy)
    p.sstep('t6', 't6', 7209, 20316)
    # ---- curtain 1: a1 = (((sheet1 * hfall) >> 8) * rfac) >> 8
    p.BR('GE', uy, c(26214), 'au_l2')
    p.BR('LE', 't4', c(128), 'au_l2')
    # hfall = (sstep(uy, 1311, 6554) * (256 - sstep(uy, 9830, 26214))) >> 8
    p.sstep('t8', uy, 1311, 6554)
    p.sstep('t9', uy, 9830, 26214)
    p.SUB('t9', c(256), 't9')
    p.MUL('t8', 't8', 't9', sh=8)
    p.sstep('t7', 't4', 128, 154)                     # sheet1
    p.MUL('t7', 't7', 't8', sh=8)
    # ph1 = ((lin_r * 5215) >> 15) + ((w1 * 367) >> 8) + aur, lin_r = ux + ((uz * 5898) >> 15)
    p.MUL('t8', uz, c(5898), sh=15)
    p.ADD('t8', 't8', ux)
    p.MUL('t8', 't8', c(5215), sh=15)
    p.MUL('t9', 't4', c(367), sh=8)
    p.ADD('t8', 't8', 't9')
    p.ADD('t8', 't8', g('au_aur'))
    _rfac(p, 't8')
    p.MUL('t7', 't7', 't8', sh=8)                     # a1
    # out = _add_col(out, c1a + (((c1b - c1a) * mixh) >> 8), (((a1 * gfac) >> 8) * 320) >> 8)
    p.MUL('t7', 't7', g('au_gfac'), sh=8)
    p.MOV(None, 't6')
    p.LERP('t8', p.cv(26, 242, 107), p.cv(107, 71, 235))
    p.MUL(None, 't7', c(320), sh=8)
    p.ADDC(col, col, 't8')
    # ---- curtain 2: a2 = (((sheet2 * hfall2) >> 8) * rfac2) >> 8
    p.label('au_l2')
    p.BR('LE', uy, c(2621), 'au_glow')
    p.BR('LE', 't5', c(135), 'au_glow')
    # hfall2 = (sstep(uy, 2621, 9175) * (256 - sstep(uy, 14746, 31130))) >> 8
    p.sstep('t8', uy, 2621, 9175)
    p.sstep('t9', uy, 14746, 31130)
    p.SUB('t9', c(256), 't9')
    p.MUL('t8', 't8', 't9', sh=8)
    # sheet2 = (sstep(w2, 135, 161) * 141) >> 8
    p.sstep('t7', 't5', 135, 161)
    p.MUL('t7', 't7', c(141), sh=8)
    p.MUL('t7', 't7', 't8', sh=8)
    # ph2 = ((lin_r2 * 3911) >> 15) + ((w2 * 285) >> 8) - aur, lin_r2 = ux - ((uz * 4915) >> 15)
    p.MUL('t8', uz, c(4915), sh=15)
    p.SUB('t8', ux, 't8')
    p.MUL('t8', 't8', c(3911), sh=15)
    p.MUL('t9', 't5', c(285), sh=8)
    p.ADD('t8', 't8', 't9')
    p.SUB('t8', 't8', g('au_aur'))
    _rfac(p, 't8')
    p.MUL('t7', 't7', 't8', sh=8)                     # a2
    p.MUL('t7', 't7', g('au_gfac'), sh=8)
    p.MOV(None, 't6')
    p.LERP('t8', p.cv(38, 199, 184), p.cv(178, 64, 191))
    p.MUL(None, 't7', c(230), sh=8)
    p.ADDC(col, col, 't8')
    # ---- horizon glow: idx = min(max(uy, 0) >> 7, 255); amt = (((idx * HOR[idx]) >> 8) * night) >> 10
    p.label('au_glow')
    p.BR('LT', uy, c(128), 'au_done')
    p.shr('t0', uy, 7)
    p.LUT('t1', 't0', T_HOR)
    p.MUL('t0', 't0', 't1', sh=8)
    p.MUL('t0', 't0', g('night'), sh=8)
    p.shr(None, 't0', 2)
    p.ADDC(col, col, p.cv(31, 191, 97))
    p.label('au_done')


if __name__ == '__main__':
    import time
    import numpy as np
    import vsp_prog
    prog = vsp_prog.layer_prog(lambda p: emit_aurora(p, 'dx', 'dy', 'dz', 'col'))
    rng = np.random.default_rng(11)
    t0 = time.time()
    bad = n = worst = instr = 0
    for seed in (1, 2, 5, 7):
        emu = Emu(prog, Tables(vista, seed))
        val = vista.make_val(seed)
        for t, frame in ((0, 0), (18, 540), (22, 660), (26, 780), (30, 900), (30, 931), (46, 1380), (56, 1680),
                         (66, 1980), (74, 2220), (46, 10799)):
            env = vista.scene_env(float(t))
            vsp_prog.fill_globals(emu, env, frame)
            v = rng.normal(size=(2000, 3)); v[:, 1] = np.abs(v[:, 1]) * rng.choice([0.2, 1.0, 3.0], size=2000)
            v /= np.linalg.norm(v, axis=1)[:, None]
            u = np.clip(np.round(v * 32768), -32767, 32767).astype(np.int64)
            edges = [1310, 1311, 1312, 2621, 2622, 26213, 26214, 31129, 31130, 127, 128, 6554, 9830, 14746, 9175, 0, -5]
            u[:len(edges) * 8, 1] = np.repeat(edges, 8)
            cin = rng.integers(0, 256, size=(len(u), 3))
            ref = cin.copy()
            if env['night'] > 4:
                ref = vista.eval_aurora_fixed(u[:, 0], u[:, 1], u[:, 2], ref.copy(), env, frame, val)
            ref = np.clip(ref, 0, 255).reshape(-1, 3)     # (the model returns a leading axis of 1)
            for i in range(len(u)):
                before = emu.count
                r = vsp_prog.run_layer(emu, d=tuple(int(x) for x in u[i]), col=vec(*[int(x) for x in cin[i]]))
                k = emu.count - before
                instr += k; worst = max(worst, k); n += 1
                if list(r) != ref[i].tolist():
                    bad += 1
                    if bad <= 5:
                        print('mismatch seed', seed, 't', t, 'frame', frame, u[i], cin[i], r, ref[i])
    print(f'aurora: {n} pixels, mismatches {bad}, {instr / n:.1f} instr/pixel (worst {worst}), warnings {emu.warn}, '
          f'{time.time() - t0:.0f}s')
