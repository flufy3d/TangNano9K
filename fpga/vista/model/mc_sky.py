"""VSP microcode: sky base (gradient, sun glow/disk) and clouds.

Every emitter transliterates the matching function of model/vista.py; the comment on each
block quotes the model line it implements.  Per-frame values come from the globals in GLOBALS
(name -> function(env, frame) returning the integer the model would use).
"""
import vista
from vsp import *  # noqa: F401,F403


def _pow_threshold(n):
    """Smallest p (0..32767) whose (_pow_q15(p, n) >> 7) is non-zero; checked monotonic."""
    import numpy as np
    p = np.arange(32768, dtype=np.int64)
    v = vista._pow_q15(p, n) >> 7
    nz = np.flatnonzero(v > 0)
    t = int(nz[0])
    assert (v[:t] == 0).all() and (v[t:] > 0).all()
    return t


T24 = _pow_threshold(24)
T180 = _pow_threshold(180)
assert T24 < T180 < 32753


def _vec3(c):
    return vec(int(c[0]), int(c[1]), int(c[2]))


def _cl_lit(env, frame):
    return _vec3([min(max(((c * 192) >> 8) + k, 0), 255) for c, k in zip(env['sun_col'], (64, 64, 77))])


def _cl_shade(env, frame):
    return _vec3([(h * 108 + z * 174) >> 8 for h, z in zip(env['hor'], env['zen'])])


def _cl_nadd(env, frame):
    amt = (env['night'] * 210) >> 8
    return _vec3([(c * amt) >> 8 for c in (13, 18, 33)])


def _sunclip(env):
    return min(max(env['sun'][1] >> 5, 0), 256)


def _ambient(env):
    daymix = 64 + ((env['day'] * 192) >> 8)
    return _vec3([((((z * 77) >> 8) + ((h * 26) >> 8)) * daymix >> 8) + ((k * env['night']) >> 8)
                  for z, h, k in zip(env['zen'], env['hor'], (26, 42, 80))])


GLOBALS = {
    'sun_x': lambda env, frame: env['sun'][0],
    'sun_y': lambda env, frame: env['sun'][1],
    'sun_z': lambda env, frame: env['sun'][2],
    'day': lambda env, frame: env['day'],
    'night': lambda env, frame: env['night'],
    'sun_col': lambda env, frame: _vec3(env['sun_col']),
    'zen': lambda env, frame: _vec3(env['zen']),
    'hor': lambda env, frame: _vec3(env['hor']),
    # sky_base
    'sunfac': lambda env, frame: min(env['day'] + ((env['night'] * 64) >> 8), 256),
    'diskday': lambda env, frame: 102 + ((env['day'] * 154) >> 8),
    # clouds
    'cl_c1': lambda env, frame: (frame * 7 >> 4) & 16383,
    'cl_c2': lambda env, frame: (frame * 11 >> 4) & 16383,
    'cl_c3': lambda env, frame: (frame * 15 >> 4) & 16383,
    'cl_lit': _cl_lit,
    'cl_shade': _cl_shade,
    'cl_dayfac': lambda env, frame: 46 + ((env['day'] * 210) >> 8),
    'cl_nadd': _cl_nadd,
    'cl_afac': lambda env, frame: 220 - ((env['night'] * 87) >> 8),
    # per-frame terrain / water lighting (model shade_world)
    'frame': lambda env, frame: frame,
    'sunclip': lambda env, frame: _sunclip(env),
    'ambient': lambda env, frame: _ambient(env),
    'sun_term': lambda env, frame: _vec3([(c * (26 + ((_sunclip(env) * 230) >> 8))) >> 8 for c in env['sun_col']]),
    'fogc': lambda env, frame: _vec3([(c * (218 + ((env['day'] * 77) >> 8))) >> 8 for c in env['fog']]),
    'deep_col': lambda env, frame: _vec3([(c * (77 + ((env['day'] * 179) >> 8))) >> 8 for c in (4, 14, 19)]),
}


def emit_sky_base(p, ux, uy, uz, col, tag):
    """col = sky_base(u) of the model.  Temps t0..t9.  `tag` makes the labels unique."""
    g = p.g
    L = lambda s: f'{tag}_{s}'
    # idx_h = min(|uy| >> 7, 255); hf = HOR_TAB[idx_h]
    p.ABS('t0', uy)
    p.shr('t0', 't0', 7)
    p.LUT('t0', 't0', T_HOR)
    # base = zen + (((hor - zen) * hf) >> 8)
    p.LERP(col, g('zen'), g('hor'))
    # below = clip((-uy * 4) >> 7, 0, 256); dark = 256 - ((below * 115) >> 8); base = (base * dark) >> 8
    p.BR('GE', uy, p.c(0), L('nodark'))
    p.NEG('t0', uy)
    p.MUL('t0', 't0', p.c(1024), sh=15, sat=256)
    p.MUL('t0', 't0', p.c(115), sh=8)
    p.SUB('t0', p.c(256), 't0')
    p.VMUL(col, col, 't0')
    p.label(L('nodark'))
    # sd = (ux * sx + uy * sy + uz * sz) >> 15
    p.MUL(None, ux, g('sun_x'))
    p.MAC(None, uy, g('sun_y'))
    p.MAC('t1', uz, g('sun_z'), sh=15)
    # glow / disk are zero unless sd >= T24 (p24 >> 7 == 0 below it, and p180 <= p24)
    p.BR('LT', 't1', p.c(T24), L('done'))
    p.MIN('t2', 't1', p.c(32767))                 # p = clip(sd, 0, 32767)
    p.MUL('t3', 't2', 't2', sh=15)                # p^2
    p.MUL('t3', 't3', 't3', sh=15)                # p^4
    p.MUL('t4', 't3', 't3', sh=15)                # p^8
    p.MUL('t5', 't4', 't4', sh=15)                # p^16
    p.MUL('t6', 't4', 't5', sh=15)                # p^24
    p.shr('t6', 't6', 7)
    p.MUL('t6', 't6', p.c(141), sh=8)             # (p24 * 141) >> 8
    p.BR('LT', 't1', p.c(T180), L('glow'))
    p.MUL('t7', 't5', 't5', sh=15)                # p^32
    p.MUL('t8', 't7', 't7', sh=15)                # p^64
    p.MUL('t8', 't8', 't8', sh=15)                # p^128
    p.MUL('t9', 't3', 't5', sh=15)                # p^4 * p^16
    p.MUL('t9', 't9', 't7', sh=15)                # * p^32
    p.MUL('t9', 't9', 't8', sh=15)                # * p^128 = p^180
    p.shr('t9', 't9', 7)
    p.MUL('t9', 't9', p.c(282), sh=8)
    p.ADD('t6', 't6', 't9', sat=255)              # glow
    p.label(L('glow'))
    # base = _add_col(base, sc, (glow * sunfac) >> 8)
    p.MUL(None, 't6', g('sunfac'), sh=8)
    p.ADDC(col, col, g('sun_col'))
    # disk = sstep(sd, 32753, 32763); base = _add_col(base, (255,230,200), (disk * disk_day) >> 8)
    p.BR('LE', 't1', p.c(32753), L('done'))
    p.sstep('t0', 't1', 32753, 32763)
    p.MUL(None, 't0', g('diskday'), sh=8)
    p.ADDC(col, col, p.cv(255, 230, 200))
    p.label(L('done'))


def emit_cloud_req(p, ux, uy):
    """Clouds, first thing of a sky pixel with uy > 492: start the three x projections.

    They are divided while emit_sky_base runs (temps t0..t9, no CREQ); the divisor stays in t13.
    """
    p.BR('LE', uy, p.c(492), 'cl_req_done')
    # d14 = 4588 + (max(uy, 0) >> 1); den = 2 * d14
    p.AND('t13', uy, p.c(-2))
    p.ADD('t13', 't13', p.c(9176))
    # x1,x2,x3 = (ux * (614,1306,2688)) // den
    p.CREQ(C_DIV3, ux, 't13')
    p.label('cl_req_done')


def emit_cloud_pre(p, uy, uz):
    """Cloud noise for a sky pixel with uy > 492: leaves f in 'cf' and n2 in 'cn2'.

    Behind emit_cloud_req and emit_sky_base, before the layers that issue CREQs of their own;
    the blend itself is emit_cloud_blend.
    """
    g = p.g
    p.BR('LE', uy, p.c(492), 'cl_pre_done')
    p.CQ(None, 0)
    p.MADD('t11', g('cl_c1'), p.c(1))                # x1 + c1   (acc = q0)
    p.CQ(None, 1)
    p.MADD('t12', g('cl_c2'), p.c(1))
    p.CQ(None, 2)
    p.MADD('t10', g('cl_c3'), p.c(1))
    # y1,y2,y3 = (uz * (614,1306,2688)) // den
    p.CREQ(C_DIV3, uz, 't13')
    p.CQ('t14', 0)
    p.CQ('t15', 1)
    p.CQ('t13', 2)
    # n1 = noise2(x1 + c1, y1, 0, val, 3, 11) ...
    p.NOISE(None, 't11', 't14', 4)
    p.NOISE('t11', 't12', 't15', 5)                  # t11 = n1
    p.NOISE('t12', 't10', 't13', 6)                  # t12 = n2
    p.NGET('t13')                                    # t13 = n3
    # f = (n1 * 141 + n2 * 77 + n3 * 38) >> 8
    p.MUL(None, 't11', p.c(141))
    p.MAC(None, 't12', p.c(77))
    p.MAC('cf', 't13', p.c(38), sh=8)
    p.MOV('cn2', 't12')
    p.label('cl_pre_done')


def emit_cloud_blend(p, uy, col):
    """out = clouds over out (model eval_clouds_fixed) using 'cf' / 'cn2' from emit_cloud_pre."""
    g = p.g
    p.BR('LE', uy, p.c(492), 'cl_done')
    # cov = (sstep(f, 115, 163) * sstep(uy, 492, 2621)) >> 8;  cov == 0 leaves out unchanged
    p.BR('LE', 'cf', p.c(115), 'cl_done')
    p.sstep('t10', 'cf', 115, 163)
    p.sstep('t11', uy, 492, 2621)
    p.MUL('t10', 't10', 't11', sh=8)
    # fmix = (f * 179 + n2 * 77) >> 8; lit = sstep(fmix, 128, 230); lf = (lit * 200) >> 8
    p.MUL(None, 'cf', p.c(179))
    p.MAC('t11', 'cn2', p.c(77), sh=8)
    p.sstep('t11', 't11', 128, 230)
    p.MUL(None, 't11', p.c(200), sh=8)
    # ccol = shadecol + (((litcol - shadecol) * lf) >> 8); ccol = (ccol * dayfac) >> 8
    p.LERP('t12', g('cl_shade'), g('cl_lit'))
    p.VMUL('t12', 't12', g('cl_dayfac'))
    # ccol = _add_col(ccol, (13,18,33), (night * 210) >> 8)
    p.VADD('t12', 't12', g('cl_nadd'), sat=255)
    # a = (cov * afac) >> 8; out = out + (((ccol - out) * a) >> 8)
    p.MUL(None, 't10', g('cl_afac'), sh=8)
    p.LERP(col, col, 't12')
    p.label('cl_done')
