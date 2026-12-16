"""VSP microcode: the per-frame setup program (thread 0).

It transliterates model/vista_fixed.py (camera flight, sun and sky colours of a frame) and
vista.basis_from_pose, sends the camera position and basis to the ray generator / march
(OUT ports) and computes every per-frame global of the shading layers: for each name in
vsp_prog.all_globals() there is an emitter in GLOBAL_EMITTERS that must reproduce the layer's
Python formula exactly.  `python mc_setup.py` checks all of that over the whole 6-minute loop.

The setup runs while no pixel is in flight, so all 32 private registers of thread 0 are free.
Constants are loaded with LDI (they would otherwise fill the shared constant pool).
"""
import vista
import vista_fixed as vf
from vsp import *  # noqa: F401,F403

# register roles (all private registers are scratch during the setup)
S0, S1, S2, S3, S4, S5, S6 = 't0', 't1', 't2', 't3', 't4', 't5', 't6'     # sine macro
K0, K1 = 't18', 't19'                                                      # constants
FRAME = 't7'


class Setup:
    def __init__(self, p):
        self.p = p
        self.n = 0

    def tag(self):
        self.n += 1
        return f'su{self.n}'

    def k(self, value, reg=K0):
        """Operand for a constant: an immediate where the value allows, else LDI into `reg`."""
        if 32 <= value <= 255:
            return self.p.c(value)
        self.p.LDI(reg, value)
        return reg

    # ---- arithmetic helpers (a constant as B operand)
    def mulc(self, d, a, c, sh=0, sat=None):
        self.p.MUL(d, a, self.k(c), sh=sh, sat=sat)

    def addc(self, d, a, c, sat=None):
        self.p.ADD(d, a, self.k(c), sat=sat)

    def rsubc(self, d, c, b, sat=None):
        """d = c - b"""
        self.p.LDI(K0, c)
        self.p.SUB(d, K0, b, sat=sat)

    def muladd(self, d, a, c, add, sh):
        """d = add + ((a * c) >> sh)"""
        self.mulc(d, a, c, sh=sh)
        self.addc(d, d, add)

    def divmod_const(self, r, x, d):
        """r = x mod d for 0 <= x < 65536 (two multiplies by a verified reciprocal); uses K0, K1."""
        for j in range(8, 16):
            m = -(-(1 << (15 + j)) // d)
            if m < (1 << 17) and all(((x_ * m) >> (15 + j)) == x_ // d for x_ in range(65536)):
                break
        else:
            raise RuntimeError('no reciprocal for %d' % d)
        p = self.p
        self.mulc(K1, x, m, sh=15)
        p.shr(K1, K1, j)
        self.mulc(K1, K1, d)
        p.SUB(r, x, K1)

    def sm15(self, d, t, ta):
        """d = vista_fixed.sm15(t) = 3 t^2 - 2 t^3 (Q15); temps ta, K0."""
        p = self.p
        p.MUL(ta, t, t, sh=15)
        p.MUL(d, ta, t, sh=15)
        self.mulc(d, d, -2)                 # leaves -2 t3 in ACC
        self.p.LDI(K0, 3, keep=True)
        p.MAC(d, ta, K0)

    def quarter(self, d, idx):
        """d = SIN1024[idx & 1023] from the quarter table; temps S5, S6."""
        p = self.p
        t = self.tag()
        p.AND(S5, idx, p.c(255))
        self.p.LDI(K0, 256)
        p.AND(S6, idx, K0)
        p.BR('EQ', S6, p.c(0), t + 'e')
        p.SUB(S5, K0, S5)                   # second / fourth quarter: mirrored
        p.label(t + 'e')
        p.LUT(d, S5, T_QSIN)
        self.p.LDI(K0, 512)
        p.AND(S6, idx, K0)
        p.BR('EQ', S6, p.c(0), t + 'p')
        p.NEG(d, d)
        p.label(t + 'p')

    def sin_turn(self, d, ang):
        """d = vista.sin_turn(ang); temps S0..S6, K0."""
        p = self.p
        self.p.LDI(K0, 65535)
        p.AND(S0, ang, K0)
        p.shr(S1, S0, 6)                    # table index 0..1023
        p.AND(S2, S0, p.c(63))              # fraction
        self.quarter(S3, S1)
        self.addc(S1, S1, 1)
        self.quarter(S4, S1)
        p.SUB(S4, S4, S3)
        p.MUL(S4, S4, S2)
        p.shr(S4, S4, 6)
        p.ADD(d, S3, S4)

    def cos_turn(self, d, ang, tmp):
        self.addc(tmp, ang, 16384)
        self.sin_turn(d, tmp)

    def norm(self, x, y, z, qx, qy, qz):
        """(qx, qy, qz) = nz(x, y, z) of basis_from_pose (= norm_q15)."""
        p = self.p
        p.MOV(None, y)
        p.CREQ(C_NORM, x, z)
        p.CQ(qx, 0)
        p.CQ(qy, 1)
        p.CQ(qz, 2)

    def vround2(self, d, v, cal):
        """d = clamp(((v + 2) >> 2) + cal, 0, 255) per lane (v in Q2)."""
        p = self.p
        p.VADD(v, v, p.cv(2, 2, 2))
        if any(cal):
            p.VMUL(v, v, p.c(64))
            p.VADD(d, v, p.cv(*cal), sat=255)
        else:
            p.VMUL(d, v, p.c(64), sat=255)


# ----------------------------------------------------------------------------- per-global emitters
def _scalar_affine(name, src, mul, add, sh=8):
    """global = add + ((src * mul) >> sh)"""
    def emit(s):
        s.mulc(K1, s.p.g(src), mul, sh=sh)
        s.addc(s.p.g(name), K1, add)
    return emit


def _vec_scale(name, col, amount):
    """global = (col * amount) >> 8 per lane, amount = register/global name or callable"""
    def emit(s):
        a = amount(s) if callable(amount) else s.p.g(amount)
        s.p.VMUL(s.p.g(name), s.p.cv(*col), a)
    return emit


def _g_frame(s):
    s.p.MOV(s.p.g('frame'), FRAME)


def _anim(name, mul):
    """global = (frame * mul >> 4) & 16383   (mul * 2048 fits the multiplier)"""
    def emit(s):
        s.mulc(K1, FRAME, mul * 2048, sh=15)
        s.p.LDI(K0, 16383)
        s.p.AND(s.p.g(name), K1, K0)
    return emit


def _g_sunclip(s):          # clip(sun_y >> 5, 0, 256)
    s.mulc(s.p.g('sunclip'), s.p.g('sun_y'), 1024, sh=15, sat=256)


def _g_sunfac(s):           # min(day + ((night * 64) >> 8), 256)
    s.mulc(K1, s.p.g('night'), 64, sh=8)
    s.p.ADD(s.p.g('sunfac'), K1, s.p.g('day'), sat=256)


def _g_ambient(s):          # ((((z*77)>>8) + ((h*26)>>8)) * daymix >> 8) + ((k * night) >> 8)
    p = s.p
    p.VMUL('t8', p.g('zen'), p.c(77))
    p.VMUL('t9', p.g('hor'), s.k(26))
    p.VADD('t8', 't8', 't9')
    s.mulc(K1, p.g('day'), 192, sh=8)
    s.addc(K1, K1, 64)
    p.VMUL('t8', 't8', K1)
    p.VMUL('t9', p.cv(26, 42, 80), p.g('night'))
    p.VADD(p.g('ambient'), 't8', 't9')


def _g_sun_term(s):         # (sc * (26 + ((sunclip * 230) >> 8))) >> 8
    p = s.p
    s.mulc(K1, p.g('sunclip'), 230, sh=8)
    s.addc(K1, K1, 26)
    p.VMUL(p.g('sun_term'), p.g('sun_col'), K1)


def _g_deep(s):             # ((4,14,19) * (77 + ((day * 179) >> 8))) >> 8
    p = s.p
    s.mulc(K1, p.g('day'), 179, sh=8)
    s.addc(K1, K1, 77)
    p.VMUL(p.g('deep_col'), p.cv(4, 14, 19), K1)


def _g_cl_lit(s):           # clip(((sc * 192) >> 8) + (64,64,77), 0, 255)
    p = s.p
    p.VMUL('t8', p.g('sun_col'), p.c(192))
    p.VADD(p.g('cl_lit'), 't8', p.cv(64, 64, 77), sat=255)


def _g_cl_shade(s):         # (hor * 108 + zen * 174) >> 8 per channel (one shift: scalar code)
    p = s.p
    p.MOV('t8', p.c(0))
    for lane in range(3):
        p.VEXT('t9', p.g('hor'), lane)
        p.VEXT('t10', p.g('zen'), lane)
        p.MUL(None, 't9', p.c(108))
        p.MAC('t9', 't10', p.c(174), sh=8)
        p.VINS('t8', 't8', 't9', lane)
    p.MOV(p.g('cl_shade'), 't8')


def _g_cl_nadd(s):          # ((13,18,33) * ((night * 210) >> 8)) >> 8
    s.mulc(K1, s.p.g('night'), 210, sh=8)
    s.p.VMUL(s.p.g('cl_nadd'), s.p.cv(13, 18, 33), K1)


def _g_cl_afac(s):          # 220 - ((night * 87) >> 8)
    s.mulc(K1, s.p.g('night'), 87, sh=8)
    s.rsubc(s.p.g('cl_afac'), 220, K1)


def _g_pl_nadd(s):          # ((26,36,61) * ((night * 77) >> 8)) >> 8
    s.mulc(K1, s.p.g('night'), 77, sh=8)
    s.p.VMUL(s.p.g('pl_nadd'), s.p.cv(26, 36, 61), K1)


def _g_pl_lf(s):            # clip(day + ((night * 10) >> 8), 0, 256)
    s.mulc(K1, s.p.g('night'), 10, sh=8)
    s.p.ADD(s.p.g('pl_lf'), K1, s.p.g('day'), sat=256)


def _g_pl_lfs(s):           # clip((lf * 20) >> 8, 0, 256)   (lf <= 256, so the clipped lf is lf)
    s.mulc(s.p.g('pl_lfs'), s.p.g('pl_lf'), 20, sh=8, sat=256)


def _g_pl_rcol(s):          # clip(((warmc * (64 + ((day*192)>>8))) >> 8) + ((coolc * ((night*192)>>8)) >> 8))
    p = s.p
    s.mulc(K1, p.g('day'), 192, sh=8)
    s.addc(K1, K1, 64)
    p.VMUL('t8', p.cv(219, 199, 163), K1)
    s.mulc(K1, p.g('night'), 192, sh=8)
    p.VMUL('t9', p.cv(38, 51, 82), K1)
    p.VADD(p.g('pl_rcol'), 't8', 't9', sat=255)


def _g_wt_xo(s):            # (frame * 3) & 16383
    s.mulc(K1, FRAME, 3)
    s.p.LDI(K0, 16383)
    s.p.AND(s.p.g('wt_xo'), K1, K0)


def _g_wt_zo(s):            # (frame * 2) & 16383
    s.p.ADD(K1, FRAME, FRAME)
    s.p.LDI(K0, 16383)
    s.p.AND(s.p.g('wt_zo'), K1, K0)


def _g_wt_sdthr(s):
    import mc_water as w
    p = s.p
    # spec_amt is 0 for every pixel when (((RAW_MAX * day) >> 8) * sunspec) >> 8 == 0
    s.mulc(K1, p.g('day'), w.RAW_MAX, sh=8)
    p.MUL(K1, K1, p.g('wt_sunspec'), sh=8)
    p.LDI('t8', w.SD_BIG)
    p.BR('EQ', K1, p.c(0), 'su_sd')
    p.LDI('t8', -w.SD_BIG)
    p.LDI(K0, w.SUN_Y_MIN)
    p.BR('LT', p.g('sun_y'), K0, 'su_sd')
    p.MIN('t8', p.g('sun_y'), p.c(0))
    s.mulc('t8', 't8', w.SD_KY, sh=15)
    p.label('su_sd')
    p.MOV(p.g('wt_sdthr'), 't8')


def _g_night_on(s):         # 1 if night > 4 else 0
    s.addc(K1, s.p.g('night'), -4, sat=255)
    s.p.LDI(K0, 1)
    s.p.MIN(s.p.g('night_on'), K1, K0)


def _g_anim2(s, name, mul, mask):
    """global = ((frame * mul) >> 15) & mask"""
    s.mulc(K1, FRAME, mul, sh=15)
    if 32 <= mask <= 255:
        s.p.AND(s.p.g(name), K1, s.p.c(mask))
    else:
        s.p.LDI(K0, mask)
        s.p.AND(s.p.g(name), K1, K0)


# globals computed by the common part of the setup (sun, day/night, colours)
BASE_GLOBALS = ('sun_x', 'sun_y', 'sun_z', 'day', 'night', 'sun_col', 'zen', 'hor', 'fogc')

# order matters where one global uses another (sunclip before sun_term / wt_sunspec ...)
GLOBAL_EMITTERS = {
    'frame': _g_frame,
    'sunclip': _g_sunclip,
    'sunfac': _g_sunfac,
    'diskday': _scalar_affine('diskday', 'day', 154, 102),
    'cl_c1': _anim('cl_c1', 7),
    'cl_c2': _anim('cl_c2', 11),
    'cl_c3': _anim('cl_c3', 15),
    'cl_lit': _g_cl_lit,
    'cl_shade': _g_cl_shade,
    'cl_dayfac': _scalar_affine('cl_dayfac', 'day', 210, 46),
    'cl_nadd': _g_cl_nadd,
    'cl_afac': _g_cl_afac,
    'ambient': _g_ambient,
    'sun_term': _g_sun_term,
    'deep_col': _g_deep,
    'pl_dayf': _scalar_affine('pl_dayf', 'day', 247, 9),
    'pl_nadd': _g_pl_nadd,
    'pl_rimf': _scalar_affine('pl_rimf', 'day', 198, 30),
    'pl_lf': _g_pl_lf,
    'pl_lfs': _g_pl_lfs,
    'pl_rcol': _g_pl_rcol,
    'wt_xo': _g_wt_xo,
    'wt_zo': _g_wt_zo,
    'wt_sunspec': _scalar_affine('wt_sunspec', 'sunclip', 205, 51),
    'wt_sdthr': _g_wt_sdthr,
    'night_on': lambda s: _g_night_on(s),
    'au_ca': lambda s: _g_anim2(s, 'au_ca', 3 * 8192, 16383),
    'au_cb': lambda s: _g_anim2(s, 'au_cb', 5 * 8192, 16383),
    'au_aur': lambda s: _g_anim2(s, 'au_aur', 11 * 1024, 255),
    'au_gfac': lambda s: s.mulc(s.p.g('au_gfac'), s.p.g('night'), 294, sh=8, sat=256),
    'ld_zr': lambda s: s.p.VEXT(s.p.g('ld_zr'), s.p.g('zen'), 2),
    'ld_zg': lambda s: s.p.VEXT(s.p.g('ld_zg'), s.p.g('zen'), 1),
    'ld_zb': lambda s: s.p.VEXT(s.p.g('ld_zb'), s.p.g('zen'), 0),
}


def emit_setup(p, names):
    """The setup program; `names` = all global names of the image (vsp_prog.all_globals())."""
    s = Setup(p)
    g = p.g
    p.IN(FRAME, I_FRAME)
    # ------------------------------------------------------------------ camera (vista_fixed.pose_raw)
    s.divmod_const('t8', FRAME, vf.CAM_PERIOD)
    s.mulc('t9', 't8', vf.K_U, sh=8)
    p.shr('t9', 't9', 1)                              # u (Q15)
    s.sm15('t10', 't9', 't11')                        # s
    s.muladd('px', 't9', vf.K_PX, -27 * 256, 15)      # x
    p.OUT(P_CAMX, 'px')
    s.muladd('pz', 't9', vf.K_PZ, 18 * 256, 15)       # z
    p.OUT(P_CAMZ, 'pz')
    p.HEIGHT('px', 'pz')                              # terrain under the camera
    p.HGET('t13')
    s.addc('t12', 't9', -vf.U_Y0)
    s.mulc('t12', 't12', vf.K_RAMP_Y, sh=15, sat=32767)
    s.sm15('t14', 't12', 't11')
    s.muladd('t14', 't14', vf.K_PY, vf.POS_Y0, 15)    # y
    s.addc('t13', 't13', 3 * 256)                     # clearance: max(y, h + 3)
    p.MAX('t14', 't14', 't13')
    p.OUT(P_CAMY, 't14')
    s.muladd('dx', 't10', vf.K_YAW, vf.YAW0, 15)      # yaw
    s.addc('t12', 't9', -vf.U_P0)
    s.mulc('t12', 't12', vf.K_RAMP_P, sh=15, sat=32767)
    s.sm15('t14', 't12', 't11')
    s.muladd('dy', 't14', vf.K_PITCH, vf.PITCH0, 15)  # pitch
    s.mulc('t12', 't9', vf.K_ROLL_ANG, sh=15)
    s.sin_turn('t14', 't12')
    s.mulc('dz', 't14', vf.K_ROLL, sh=15)             # roll
    # ------------------------------------------------------------------ basis (vista.basis_from_pose)
    s.sin_turn('cls', 'dx')                           # sy
    s.cos_turn('col', 'dx', 't12')                    # cy
    s.sin_turn('cf', 'dy')                            # sp
    s.cos_turn('cn2', 'dy', 't12')                    # cp
    s.sin_turn('py', 'dz')                            # sr
    s.cos_turn('t', 'dz', 't12')                      # cr
    # f = nz((sy*cp)>>15, sp, (cy*cp)>>15)
    p.MUL('t11', 'cls', 'cn2', sh=15)
    p.MUL('t12', 'col', 'cn2', sh=15)
    s.norm('t11', 'cf', 't12', 't13', 't14', 't15')
    p.OUT(P_FX, 't13'); p.OUT(P_FY, 't14'); p.OUT(P_FZ, 't15')
    # r0 = nz(cy, 0, -sy)
    p.NEG('t11', 'cls')
    s.norm('col', p.c(0), 't11', 't16', 't17', 't8')
    # u0 = nz(cross(f, r0) >> 15)
    p.MUL('t11', 't14', 't8'); p.MUL('t12', 't15', 't17'); p.SUB('dx', 't11', 't12', sh=15)
    p.MUL('t11', 't15', 't16'); p.MUL('t12', 't13', 't8'); p.SUB('dy', 't11', 't12', sh=15)
    p.MUL('t11', 't13', 't17'); p.MUL('t12', 't14', 't16'); p.SUB('dz', 't11', 't12', sh=15)
    s.norm('dx', 'dy', 'dz', 'dx', 'dy', 'dz')
    # r = nz(((cr*r0)>>15) + ((sr*u0)>>15));  u = nz(((-sr*r0)>>15) + ((cr*u0)>>15))
    p.NEG('cls', 'py')                                # -sr
    for port, ca, cb in ((P_RX, 't', 'py'), (P_UX, 'cls', 't')):
        for dst, r0c, u0c in (('t9', 't16', 'dx'), ('t10', 't17', 'dy'), ('t13', 't8', 'dz')):
            p.MUL('t11', ca, r0c, sh=15)
            p.MUL('t12', cb, u0c, sh=15)
            p.ADD(dst, 't11', 't12')
        s.norm('t9', 't10', 't13', 't9', 't10', 't13')
        p.OUT(port, 't9'); p.OUT(port + 1, 't10'); p.OUT(port + 2, 't13')
    # ------------------------------------------------------------------ sun (vista_fixed.env_raw)
    s.divmod_const('t8', FRAME, vf.DAY_PERIOD)
    s.mulc('t9', 't8', vf.K_PHASE, sh=8)
    s.cos_turn('t10', 't9', 't12')
    s.muladd('dx', 't10', vf.EL_AMP, vf.EL_MID, 15)   # elevation
    s.sin_turn('t12', 'dx')
    s.addc(g('sun_y'), 't12', vf.CAL['sun'][1])
    s.cos_turn('t13', 'dx', 't12')
    s.muladd(g('sun_x'), 't13', vf.SAZ, vf.CAL['sun'][0], 15)
    s.muladd(g('sun_z'), 't13', vf.CAZ, vf.CAL['sun'][2], 15)
    p.OUT(P_SUNX, g('sun_x')); p.OUT(P_SUNY, g('sun_y')); p.OUT(P_SUNZ, g('sun_z'))   # shadow unit
    # day / night
    s.addc('t12', 'dx', -vf.DAY_LO)
    s.mulc('t12', 't12', vf.K_DAY, sh=8, sat=32767)
    s.sm15('t14', 't12', 't11')
    s.addc('t14', 't14', 64)
    p.shr(g('day'), 't14', 7)
    s.rsubc(g('night'), 256, g('day'))
    # warmth
    s.addc('t12', 'dx', -vf.WARM_LO)
    s.mulc('t12', 't12', vf.K_WARM, sh=8, sat=32767)
    s.sm15('t14', 't12', 't11')
    s.rsubc('dy', 32768, 't14')                       # warmf (Q15)
    s.addc('t14', 'dy', 64)
    p.shr('dz', 't14', 7)                             # warm 0..256
    # sun colour
    s.mulc('t11', 'dy', vf.SC_GK, sh=15)
    s.rsubc('t11', vf.SC_G0, 't11')
    p.shr('t11', 't11', 7)
    s.mulc('t12', 'dy', vf.SC_BK, sh=15)
    s.rsubc('t12', vf.SC_B0, 't12')
    p.shr('t12', 't12', 7)
    p.MOV('t13', p.cv(255, 0, 0))
    p.VINS('t13', 't13', 't11', 1)
    p.VINS('t13', 't13', 't12', 0)
    if any(vf.CAL['sun_col']):
        p.VADD(g('sun_col'), 't13', p.cv(*vf.CAL['sun_col']), sat=255)
    else:
        p.MOV(g('sun_col'), 't13')
    # zenith / horizon / fog in Q2
    p.MOV(None, g('day'))
    p.LERP('t11', p.cv(*vf.ZN2), p.cv(*vf.ZD2), keep=True)        # zenith, Q2
    p.LERP('t12', p.cv(*vf.HN2), p.cv(*vf.HD2), keep=True)        # horizon, Q2
    p.MUL('t13', 'dz', g('day'), sh=8)                # wd = (warm * day) >> 8
    s.mulc('t14', 't13', 90, sh=8)
    s.mulc('t15', 't13', 141, sh=8)
    p.VMUL('t16', 't12', 't14')
    p.VSUB('t12', 't12', 't16')
    p.VMUL('t16', p.cv(*vf.HW2), 't15')
    p.VADD('t12', 't12', 't16')
    s.mulc('t13', g('day'), 77, sh=8)
    s.addc('t13', 't13', 218)                         # fac = 218 + ((day * 77) >> 8)
    p.VMUL('t16', 't12', p.c(159))
    p.VMUL('t17', 't11', p.c(97))
    p.VADD('t16', 't16', 't17')
    p.VMUL('t16', 't16', 't13')                       # fog, Q2
    s.vround2(g('zen'), 't11', vf.CAL['zen'])
    s.vround2(g('hor'), 't12', vf.CAL['hor'])
    s.vround2('t16', 't16', vf.CAL['fog'])            # env fog colour
    # fogc = (fog * (218 + ((day * 77) >> 8))) >> 8
    p.VMUL(g('fogc'), 't16', 't13')
    # ------------------------------------------------------------------ the layers' globals
    done = set(BASE_GLOBALS)
    for name, emit in GLOBAL_EMITTERS.items():
        if name in names:
            emit(s)
            done.add(name)
    missing = [n for n in names if n not in done]
    if missing:
        import sys
        print('warning: no setup emitter for globals:', ', '.join(missing), file=sys.stderr)


# ----------------------------------------------------------------------------- self test
if __name__ == '__main__':
    import sys
    import time
    import numpy as np
    import vsp_prog
    prog = vsp_prog.build()
    names = vsp_prog.all_globals()
    t0 = time.time()
    step = int(sys.argv[1]) if len(sys.argv) > 1 else 1
    bad = 0
    total = 0
    for seed in (1, 5):
        wd = vista.World(seed)
        emu = Emu(prog, Tables(vista, seed))
        for frame in range(0, vf.LOOP, step if seed == 1 else 37 * step):
            emu.outp = {}
            before = emu.count
            emu.run_setup(frame, seed)
            total = max(total, emu.count - before)
            env = vf.env_fixed(frame)
            pose = vf.pose_for_frame(wd, frame)
            f, r, u = vista.basis_from_pose(pose['yaw'] & 65535, pose['pitch'] & 65535, pose['roll'] & 65535)
            exp = dict(zip((P_CAMX, P_CAMY, P_CAMZ), pose['pos_q88']))
            for base, v in ((P_FX, f), (P_RX, r), (P_UX, u)):
                for i in range(3):
                    exp[base + i] = int(v[i])
            for port, v in zip((P_SUNX, P_SUNY, P_SUNZ), env['sun']):
                exp[port] = int(v)
            for port, v in exp.items():
                if emu.outp.get(port) != v:
                    bad += 1
                    if bad <= 10:
                        print('frame', frame, 'seed', seed, 'port', port, 'got', emu.outp.get(port), 'expected', v)
            if P_START not in emu.outp:
                bad += 1
            for name, fn in names.items():
                got = emu.shared[prog.glob_idx[name]]
                want = s36(int(fn(env, frame)))
                if got != want:
                    bad += 1
                    if bad <= 10:
                        print('frame', frame, 'global', name, 'got', got, 'expected', want,
                              lanes(got), lanes(want))
    print(f'setup: {len(names)} globals, worst {total} instructions per frame, mismatches {bad}, '
          f'warnings {emu.warn}, {time.time() - t0:.0f}s')
