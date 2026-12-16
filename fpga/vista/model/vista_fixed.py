"""VISTA per-frame controller in integer arithmetic: camera flight and sun / sky colours.

The look-dev versions (proto.camera, vista.scene_env) use Python floats.  This module is their
fixed-point counterpart and the reference for the frame setup microprogram of the shading
processor (model/mc_setup.py): every expression below is one or two processor instructions
(18x18 multiply with a shift of 8 / 15 / 16, add, clamp, the quarter-sine table).

    frame       animation time in 1/30 s, 0 .. LOOP-1 (LOOP = 10800: the 40 s camera loop and the
                90 s day loop close together after 6 minutes)
    pose_fixed  camera position Q8.8 (before the terrain clearance) and yaw / pitch / roll
    env_fixed   the same dictionary as vista.scene_env: sun, day, night, colours

Each output carries a constant offset chosen so that frame 0 reproduces exactly what the float
versions give for t = 0 (offsets are at most a few units); the hero frame of seed 1 therefore
keeps its hash.
"""
import math
import numpy as np
import vista

LOOP = 10800
CAM_PERIOD = 1200          # 40 s
DAY_PERIOD = 2700          # 90 s
SAZ = int(round(math.sin(math.radians(-35.0)) * 32768.0))      # -18795
CAZ = int(round(math.cos(math.radians(-35.0)) * 32768.0))      # 26842

# the quarter-wave table reproduces the whole SIN1024 table of the model
_Q = [int(vista.SIN1024[i]) for i in range(257)]
for _i in range(1024):
    _q, _k = _i >> 8, _i & 255
    _v = _Q[_k] if _q == 0 else _Q[256 - _k] if _q == 1 else -_Q[_k] if _q == 2 else -_Q[256 - _k]
    assert _v == int(vista.SIN1024[_i]), _i


def qsin_full(idx):
    """SIN1024[idx & 1023] from the quarter table (what the microcode does)."""
    idx &= 1023
    q, k = idx >> 8, idx & 255
    if q & 1:
        k = 256 - k
    v = _Q[k]
    return -v if q & 2 else v


def sin_turn(ang):
    """vista.sin_turn for one integer angle (1/65536 turn)."""
    ang &= 65535
    idx, fr = ang >> 6, ang & 63
    s0 = qsin_full(idx)
    s1 = qsin_full(idx + 1)
    return s0 + (((s1 - s0) * fr) >> 6)


def cos_turn(ang):
    return sin_turn(ang + 16384)


def sat(x, hi):
    return 0 if x < 0 else (hi if x > hi else x)


def sm15(t):
    """Smoothstep 3t^2 - 2t^3 of a Q15 value 0..32767 -> 0..32768."""
    t2 = (t * t) >> 15
    t3 = (t2 * t) >> 15
    return t2 * 3 - t3 * 2


def ramp15(x, lo, k):
    """clip((x - lo) * k / 32768, 0, 32767): a linear ramp as a Q15 value."""
    return sat(((x - lo) * k) >> 15, 32767)


# ----------------------------------------------------------------------------- camera
YAW0 = vista.angle_to_turn(math.radians(124.0))      # 22574
PITCH0 = vista.angle_to_turn(math.radians(5.0))      # 910
K_U = 13981            # u15 = (f * K_U) >> 9 = f / 1200 in Q15
K_PX, K_PZ, K_PY = 35 * 256, -26 * 256, 18 * 256
K_YAW, K_PITCH, K_ROLL = 1638, 2185, 328             # 9, 12 and 1.8 degrees in 1/65536 turn
K_RAMP_Y = 50412       # 1 / 0.65 in Q15   (smoothstep(0.25, 0.90, u))
K_RAMP_P = 54613       # 1 / 0.60 in Q15   (smoothstep(0.35, 0.95, u))
U_Y0, U_P0 = 8192, 11469                             # 0.25 and 0.35 in Q15
K_ROLL_ANG = 31291     # 3 rad per loop in 1/65536 turn: 3 / (2 pi) * 65536


def pose_raw(frame):
    f = frame % CAM_PERIOD
    u = (f * K_U) >> 9                               # 0 .. 32740
    s = sm15(u)
    x = -27 * 256 + ((K_PX * u) >> 15)
    z = 18 * 256 + ((K_PZ * u) >> 15)
    y = ((K_PY * sm15(ramp15(u, U_Y0, K_RAMP_Y))) >> 15)
    yaw = (K_YAW * s) >> 15
    pitch = (K_PITCH * sm15(ramp15(u, U_P0, K_RAMP_P))) >> 15
    roll = (K_ROLL * sin_turn((u * K_ROLL_ANG) >> 15)) >> 15
    return x, y, z, yaw, pitch, roll


def pose_fixed(frame):
    """Camera pose of a frame; 'y' is the height before the terrain clearance."""
    x, y, z, yaw, pitch, roll = pose_raw(frame)
    return dict(x=x, y=y + POS_Y0, z=z, yaw=yaw + YAW0, pitch=pitch + PITCH0, roll=roll)


def pose_for_frame(wd, frame):
    """The pose dictionary of vista.ray_dirs / march_primary, lifted clear of the terrain."""
    p = pose_fixed(frame)
    h = int(wd.height(np.array([p['x']]), np.array([p['z']]))[0])
    y = max(p['y'], h + 3 * 256)
    return dict(pos_q88=(p['x'], y, p['z']), yaw=p['yaw'], pitch=p['pitch'], roll=p['roll'])


# ----------------------------------------------------------------------------- sun and sky
K_PHASE = 6214         # day angle = (f * K_PHASE) >> 8  (65536 / 2700 = 24.27)
EL_MID, EL_AMP = -1092, 3641                         # -6 and 20 degrees in 1/65536 turn
DAY_LO, K_DAY = -1456, 3291                          # (el + 8 deg) / 14 deg as Q15: * K_DAY >> 8
WARM_LO, K_WARM = 364, 2094                          # (el - 2 deg) / 22 deg as Q15: * K_WARM >> 8
# colours in Q2 (value * 4): a 12-bit vector lane then holds them with room for the warm
# horizon, which exceeds 255 before the final clamp
ZD2, ZN2 = (163, 388, 734), (12, 20, 51)             # zenith day / night
HD2, HN2 = (806, 632, 479), (36, 46, 97)             # horizon day / night
HW2 = (1000, 459, 184)                               # warm horizon tint
SC_G0, SC_GK = 31072, 9139                           # sun colour green: (G0 - ((GK * warm15) >> 15)) >> 7
SC_B0, SC_BK = 28787, 15014


def _lerp3(a, b, w):
    return tuple(x + (((y - x) * w) >> 8) for x, y in zip(a, b))


def _round2(v):
    return tuple((x + 2) >> 2 for x in v)


def env_raw(frame):
    f = frame % DAY_PERIOD
    c = cos_turn((f * K_PHASE) >> 8)
    el = EL_MID + ((EL_AMP * c) >> 15)                # elevation, 1/65536 turn
    sy = sin_turn(el)
    ce = cos_turn(el)
    sun = ((ce * SAZ) >> 15, sy, (ce * CAZ) >> 15)
    dayf = sm15(sat(((el - DAY_LO) * K_DAY) >> 8, 32767))
    warmf = 32768 - sm15(sat(((el - WARM_LO) * K_WARM) >> 8, 32767))
    day = (dayf + 64) >> 7                            # 0..256
    warm = (warmf + 64) >> 7
    sun_col = (255, (SC_G0 - ((SC_GK * warmf) >> 15)) >> 7, (SC_B0 - ((SC_BK * warmf) >> 15)) >> 7)
    zen3 = _lerp3(ZN2, ZD2, day)
    hor3 = _lerp3(HN2, HD2, day)
    wd = (warm * day) >> 8
    a, b = (wd * 90) >> 8, (wd * 141) >> 8
    hor3 = tuple(h - ((h * a) >> 8) + ((w * b) >> 8) for h, w in zip(hor3, HW2))
    fac = 218 + ((day * 77) >> 8)
    fog3 = tuple(((((h * 159) >> 8) + ((z * 97) >> 8)) * fac) >> 8 for h, z in zip(hor3, zen3))
    return dict(sun=sun, day=day, warm=warm, sun_col=sun_col,
                zen=_round2(zen3), hor=_round2(hor3), fog=_round2(fog3))


def env_fixed(frame):
    """The env dictionary of vista.scene_env for an integer frame number."""
    r = env_raw(frame)
    col = lambda name: tuple(sat(v + o, 255) for v, o in zip(r[name], CAL[name]))
    return dict(
        sun=tuple(v + o for v, o in zip(r['sun'], CAL['sun'])),
        day=r['day'], night=256 - r['day'], warm=r['warm'],
        sun_col=col('sun_col'), zen=col('zen'), hor=col('hor'), fog=col('fog'),
    )


# ----------------------------------------------------------------------------- frame-0 offsets
def _calibrate():
    import proto
    pos, yaw, pitch, roll = proto.camera(0.0)
    x, y, z, yw, pt, rl = pose_raw(0)
    assert (x, z) == (int(round(float(pos[0]) * 256.0)), int(round(float(pos[2]) * 256.0)))
    assert yw == 0 and pt == 0 and rl == 0 and vista.angle_to_turn(roll) == 0
    assert YAW0 == vista.angle_to_turn(yaw) and PITCH0 == vista.angle_to_turn(pitch)
    y0 = int(round(float(pos[1]) * 256.0)) - y
    ref = vista.scene_env(0.0)
    raw = env_raw(0)
    assert raw['day'] == ref['day'] and raw['warm'] == ref['warm']
    cal = {k: tuple(a - b for a, b in zip(ref[k], raw[k])) for k in ('sun', 'sun_col', 'zen', 'hor', 'fog')}
    assert all(abs(o) <= 4 for v in cal.values() for o in v), cal
    return y0, cal


POS_Y0, CAL = _calibrate()


def check():
    """Ranges the microcode and the shading layers rely on, over the whole loop."""
    worst = 0
    for frame in range(LOOP):
        e = env_fixed(frame)
        ln = math.sqrt(sum(c * c for c in e['sun']))
        worst = max(worst, abs(ln - 32768))
        assert 0 <= e['day'] <= 256 and e['night'] == 256 - e['day'] and 0 <= e['warm'] <= 256
        assert all(0 <= c <= 255 for k in ('sun_col', 'zen', 'hor', 'fog') for c in e[k])
        p = pose_fixed(frame)
        assert 0 <= p['roll'] < 400 and 20000 < p['yaw'] < 25000 and 800 < p['pitch'] < 3200
    assert worst <= 6, worst
    return worst


def render_frame(seed, frame):
    """Reference image of a frame with the fixed-point controller (model/vista.py shading)."""
    wd = vista.World(seed)
    pose = pose_for_frame(wd, frame)
    env = env_fixed(frame)
    dx, dy, dz = vista.ray_dirs(pose)
    cam = pose['pos_q88']
    hit, t, px, py, pz, hy, water = vista.march_primary(wd, cam, dx, dy, dz)
    py = py.copy()
    py[hit] = hy[hit]
    img = np.zeros((dx.size, 3), dtype=np.int64)
    si = np.flatnonzero(~hit)
    if si.size:
        img[si] = vista.sky_full(dx[si], dy[si], dz[si], env, frame, wd)
    if hit.any():
        res = vista.shade_world(wd, hit, water, t, px, py, pz, dx, dy, dz, env, frame)
        idx = np.flatnonzero(hit)
        img[idx] = res[idx]
    return np.clip(img, 0, 255).astype(np.uint8).reshape(vista.H_DEF, vista.W_DEF, 3)


if __name__ == '__main__':
    import sys
    print('POS_Y0', POS_Y0, 'CAL', CAL, 'sun length error', check())
    e0, r0 = env_fixed(0), vista.scene_env(0.0)
    assert all(e0[k] == r0[k] for k in e0), (e0, r0)
    wd = vista.World(1)
    assert pose_for_frame(wd, 0) == vista.pose_for_shot(wd, 0.0)
    worst = {}
    for frame in range(0, LOOP, 7):
        t = frame / 30.0
        e, r = env_fixed(frame), vista.scene_env(t)
        for k in ('day', 'warm'):
            worst[k] = max(worst.get(k, 0), abs(e[k] - r[k]))
        for k in ('sun', 'sun_col', 'zen', 'hor', 'fog'):
            worst[k] = max(worst.get(k, 0), max(abs(a - b) for a, b in zip(e[k], r[k])))
        p = pose_for_frame(wd, frame)
        q = vista.pose_for_shot(wd, t)
        for i, k in enumerate('xyz'):
            worst['pos' + k] = max(worst.get('pos' + k, 0), abs(p['pos_q88'][i] - q['pos_q88'][i]))
        for k in ('yaw', 'pitch', 'roll'):
            worst[k] = max(worst.get(k, 0), abs(p[k] - q[k]))
    print('largest difference to the float versions over the loop:', worst)
    if len(sys.argv) > 2:
        img = render_frame(int(sys.argv[1]), int(sys.argv[2]))
        print('hash %08X' % vista.frame_hash(img))
