"""VSP microcode: stars (model eval_stars_fixed with the night gate of sky_full).

Per layer only the two table lookups that give h1 run for most pixels: a cell holds a star
when (h1 & 15) < thr, and only then are h2, the star's position and the twinkle evaluated.
The weighted star strengths are summed in t9; when it stays 0 (no star under this pixel) the
colour is unchanged, exactly as in the model where amt is then 0.
"""
import vista
from vsp import *  # noqa: F401,F403

LAYERS = ((64, 0, 80, 2, 242), (103, 1, 72, 1, 140), (47, 2, 68, 1, 140))   # scale, layer, radf, thr, weight
UY_MIN = -645          # above = clip((uy + 655) * 3 >> 5, 0, 256) is 0 for uy <= UY_MIN
assert all((((uy + 655) * 3) >> 5) <= 0 for uy in range(-32768, UY_MIN + 1)) and (((UY_MIN + 1 + 655) * 3) >> 5) == 1


def _recip96(r2):
    """(m, j) with (d2 * 96) // r2 == ((d2 * m) >> 15) >> j for 0 <= d2 < r2 (exhaustive)."""
    for j in range(0, 13):
        m = -(-(96 << (15 + j)) // r2)
        if m < (1 << 17) and all((((d * m) >> 15) >> j) == (d * 96) // r2 for d in range(r2)):
            return m, j
    raise RuntimeError('no reciprocal')


GLOBALS = {
    # sky_full: stars and aurora only when night > 4
    'night_on': lambda env, frame: 1 if env['night'] > 4 else 0,
}


def emit_stars(p, ux, uy, uz, col):
    g, c = p.g, p.c
    p.BR('EQ', g('night_on'), c(0), 'st_done')
    p.BR('LE', uy, c(UY_MIN), 'st_done')              # above == 0: amt == 0
    # lin_u = ux + ((uz * 12452) >> 15); lin_v = uy + ((uz * 12452) >> 15)
    p.MUL('t0', uz, c(12452), sh=15)
    p.ADD('t1', ux, 't0')                             # lin_u
    p.ADD('t2', uy, 't0')                             # lin_v
    p.MOV('t9', c(0))                                 # sum of (s_k * weight_k) >> 8
    for scale, layer, radf, thr, weight in LAYERS:
        L = f'st{layer}_'
        r2 = radf * radf
        # ix = u_q8 >> 8 = ((lin_u * scale) >> 15) + 11 * layer, iy likewise with 7 * layer;
        # the layer offsets are folded into the index constants below
        p.MUL('t3', 't1', c(scale), sh=15)            # ix - 11 * layer
        p.MUL('t4', 't2', c(scale), sh=15)            # iy - 7 * layer
        # h1 = val[(ix * 7 + val[(iy * 5 + 11 * layer) & 63] + 17 * layer) & 63]
        p.MUL('t5', 't4', c(5))
        if layer:
            p.ADD('t5', 't5', c(7 * layer * 5 + 11 * layer))
        p.NOISE(None, None, 't5', NZ_VAL)
        p.NGET(None)                                  # ACC = val[...]
        p.MAC('t5', 't3', c(7))
        if layer:
            p.ADD('t5', 't5', c(11 * layer * 7 + 17 * layer))
        p.NOISE(None, None, 't5', NZ_VAL)
        p.NGET('t6')                                  # h1
        # present = (h1 & 15) < thr
        p.AND('t7', 't6', c(15))
        p.BR('GE', 't7', c(thr), L + 'no')
        # h2 = val[(ix * 3 + val[(iy * 9 + 5 * layer) & 63] + 29 + layer) & 63]
        p.MUL('t5', 't4', c(9))
        if layer:
            p.ADD('t5', 't5', c(7 * layer * 9 + 5 * layer))
        p.NOISE(None, None, 't5', NZ_VAL)
        p.NGET(None)
        p.MAC('t5', 't3', c(3))
        p.ADD('t5', 't5', c(29 + layer + 11 * layer * 3))
        p.NOISE(None, None, 't5', NZ_VAL)
        p.NGET('t7')                                  # h2
        # fx = u_q8 & 255, fy = v_q8 & 255 with u_q8 = (lin_u * scale) >> 7 (+ a multiple of 256)
        p.MUL('t3', 't1', c(2 * scale), sh=8)
        p.AND('t3', 't3', c(255))
        p.MUL('t4', 't2', c(2 * scale), sh=8)
        p.AND('t4', 't4', c(255))
        # ox = 76 + ((h2 & 7) << 4); oy = 76 + (((h2 >> 3) & 7) << 4); dx = fx - ox; dy = fy - oy
        p.AND('t5', 't7', c(7))
        p.MUL('t5', 't5', c(16))
        p.ADD('t5', 't5', c(76))
        p.SUB('t3', 't3', 't5')
        p.shr('t5', 't7', 3)
        p.AND('t5', 't5', c(7))
        p.MUL('t5', 't5', c(16))
        p.ADD('t5', 't5', c(76))
        p.SUB('t4', 't4', 't5')
        # d2 = dx * dx + dy * dy; inside = d2 < r2
        p.MUL(None, 't3', 't3')
        p.MAC('t3', 't4', 't4')
        p.BR('GE', 't3', c(r2), L + 'no')
        # strength = 255 - ((d2 * 96) // r2)
        m, j = _recip96(r2)
        p.MUL('t3', 't3', c(m), sh=15)
        if j:
            p.shr('t3', 't3', j)
        p.SUB('t3', c(255), 't3')
        # br = 120 + ((h1 >> 4) * 9)
        p.shr('t4', 't6', 4)
        p.MUL('t4', 't4', c(9))
        p.ADD('t4', 't4', c(120))
        # ph = (frame * (1 + (h1 & 3)) + h1 * 7) & 63
        p.AND('t5', 't6', c(3))
        p.ADD('t5', 't5', c(1))
        p.MUL(None, 't5', g('frame'))
        p.MAC('t5', 't6', c(7))
        p.AND('t5', 't5', c(63))
        # tri = ph * 8 if ph < 32 else (63 - ph) * 8;  twf = 176 + (tri >> 2) = 176 + 2 * (ph or 63 - ph)
        p.BR('LT', 't5', c(32), L + 'tw')
        p.SUB('t5', c(63), 't5')
        p.label(L + 'tw')
        p.ADD('t5', 't5', 't5')
        p.ADD('t5', 't5', c(176))
        # inten = (((strength * br) >> 8) * twf) >> 8, clipped to 0..255
        p.MUL('t3', 't3', 't4', sh=8)
        p.MUL('t3', 't3', 't5', sh=8, sat=255)
        # strength sum: + (s_k * weight_k) >> 8
        p.MUL('t3', 't3', c(weight), sh=8)
        p.ADD('t9', 't9', 't3')
        p.label(L + 'no')
    p.BR('EQ', 't9', c(0), 'st_done')
    # above = clip((uy + 655) * 3 >> 5, 0, 256); fac = (above * night) >> 8
    p.ADD('t0', uy, c(655))
    p.MUL('t0', 't0', c(3 * 1024), sh=15, sat=256)
    p.MUL('t0', 't0', g('night'), sh=8)
    # strength = clip(sum, 0, 255); amt = (strength * fac) >> 8; out = _add_col(out, (224,235,255), (amt * 290) >> 8)
    p.MIN('t9', 't9', c(255))
    p.MUL('t0', 't9', 't0', sh=8)
    p.MUL(None, 't0', c(290), sh=8)
    p.ADDC(col, col, p.cv(224, 235, 255))
    p.label('st_done')


if __name__ == '__main__':
    import sys, time
    import numpy as np
    import vsp_prog
    prog = vsp_prog.layer_prog(lambda p: emit_stars(p, 'dx', 'dy', 'dz', 'col'))
    rng = np.random.default_rng(7)
    t0 = time.time()
    bad = n = worst = 0
    instr = 0
    for seed in (1, 2, 5, 7):
        emu = Emu(prog, Tables(vista, seed))
        val = vista.make_val(seed)
        for t, frame in ((0, 0), (18, 540), (22, 660), (26, 780), (30, 900), (30, 931), (46, 1380), (56, 1680),
                         (66, 1980), (74, 2220), (46, 9999)):
            env = vista.scene_env(float(t))
            vsp_prog.fill_globals(emu, env, frame)
            v = rng.normal(size=(1500, 3)); v /= np.linalg.norm(v, axis=1)[:, None]
            u = np.clip(np.round(v * 32768), -32767, 32767).astype(np.int64)
            u[::7, 1] = rng.integers(-700, -600, size=u[::7].shape[0])          # around the uy gate
            cin = rng.integers(0, 256, size=(len(u), 3))
            ref = cin.copy()
            if env['night'] > 4:
                ref = vista.eval_stars_fixed(u[:, 0], u[:, 1], u[:, 2], ref.copy(), env, frame, val)
            ref = np.clip(ref, 0, 255)
            for i in range(len(u)):
                before = emu.count
                r = vsp_prog.run_layer(emu, d=tuple(int(x) for x in u[i]), col=vec(*[int(x) for x in cin[i]]))
                k = emu.count - before
                instr += k; worst = max(worst, k); n += 1
                if list(r) != ref[i].tolist():
                    bad += 1
                    if bad <= 5:
                        print('mismatch seed', seed, 't', t, 'frame', frame, u[i], cin[i], r, ref[i])
    print(f'stars: {n} pixels, mismatches {bad}, {instr / n:.1f} instr/pixel (worst {worst}), warnings {emu.warn}, '
          f'{time.time() - t0:.0f}s')
