"""VISTA fixed-point reference renderer.

This is the bit-exact model of the RTL renderer's arithmetic: integer only, explicit
shifts, 8-bit colour channels.  Output is an internal 200x120 RGB888 frame (the LCD top
level dithers it to RGB565 and upscales 4x4 to 800x480).  Step 1 of the plan uses it to
produce the seed gallery and an operation budget; the RTL follows the same pipeline.

Formats
-------
world / height / distance : signed Q8.8   (1.0 = 256)
direction / vectors       : signed Q1.15  (1.0 = 32768, kept in -32767..32767)
angles                    : 1/65536 turn   (0 == east on the x/z plane for yaw)
colour                    : 0..255 per channel, blend factors 0..256
"""
import math
import numpy as np

# ----------------------------------------------------------------------------- constants
W_DEF, H_DEF = 200, 120
SEA = 0
TMAX = 85 * 256
HMAX = 46 * 256
STEPS = 56
SHADOW_STEPS = 14
STATS = None          # optional dict for operation counters (budget.py)
EPS_N = 90                     # 0.35 world units in Q8.8
S = 32768

# tables ---------------------------------------------------------------------
def _make_tables():
    sst = np.zeros(257, dtype=np.int64)
    for k in range(257):
        u = k / 256.0
        sst[k] = int(round(256.0 * u * u * (3.0 - 2.0 * u)))
    sin8 = np.array([int(round(127.0 * math.sin(2 * math.pi * i / 256.0))) for i in range(256)], dtype=np.int64)
    sin1024 = np.array([int(round(32767.0 * math.sin(2 * math.pi * i / 1024.0))) for i in range(1024)], dtype=np.int64)
    hor = np.array([int(round(255.0 * math.exp(-5.0 * i / 256.0))) for i in range(256)], dtype=np.int64)
    fog = np.array([int(round(255.0 * (1.0 - math.exp(-0.0062 * (i / 2.0))))) for i in range(256)], dtype=np.int64)
    return sst, sin8, sin1024, hor, fog

SST, SIN8, SIN1024, HOR_TAB, FOG_TAB = _make_tables()

# camera projection tables (half vertical FOV 28 degrees, 5:3 screen)
TAN_V = int(round(math.tan(math.radians(28.0)) * 32768.0))          # 17426
TAN_H = int(round(math.tan(math.radians(28.0)) * (5.0 / 3.0) * 32768.0))  # 29043


def make_screen_tables(w, h):
    sx = np.array([int(math.floor(((2 * x + 1 - w) * 32767.0 / w) + 0.5)) for x in range(w)], dtype=np.int64)
    sy = np.array([int(math.floor(((h - 2 * y - 1) * 32767.0 / h) + 0.5)) for y in range(h)], dtype=np.int64)
    return np.clip(sx, -32767, 32767), np.clip(sy, -32767, 32767)


# ----------------------------------------------------------------------------- helpers
def clamp(x, lo, hi):
    if lo is not None:
        x = np.maximum(x, lo)
    if hi is not None:
        x = np.minimum(x, hi)
    return x


def sstep(x, lo, hi):
    """Smoothstep on integer values of any scale; returns 0..256."""
    if hi == lo:
        return np.where(x >= lo, 256, 0).astype(np.int64)
    if lo > hi:
        return 256 - sstep(x, hi, lo)
    d = np.minimum(np.maximum(x - lo, 0), hi - lo)
    t = (d * 256) // (hi - lo)
    return SST[t]


def blend(dst, src, a):
    """8-bit colour blend with factor 0..256 (dst/src are ...x3)."""
    return dst + (((src - dst) * a[..., None]) >> 8)


def cmul(a, b):
    return (a * b) >> 8


def make_val(seed):
    x = seed & 0xFFFFFFFF
    if x == 0:
        x = 1
    vals = []
    for _ in range(64):
        x ^= (x << 13) & 0xFFFFFFFF
        x ^= x >> 17
        x ^= (x << 5) & 0xFFFFFFFF
        x &= 0xFFFFFFFF
        vals.append((x >> 24) & 0xFF)
    return np.array(vals, dtype=np.int64)


def isqrt_arr(n):
    n = np.maximum(n, 0).astype(np.int64)
    r = np.floor(np.sqrt(n.astype(np.float64))).astype(np.int64)
    r = np.where((r + 1) * (r + 1) <= n, r + 1, r)
    r = np.where(r * r > n, r - 1, r)
    return r


def norm_q15(a, b, c):
    """Normalise an arbitrary integer vector to Q1.15 (floor division)."""
    l2 = a * a + b * b + c * c
    ln = isqrt_arr(l2)
    ln = np.maximum(ln, 1)
    qa = clamp((a * 32768) // ln, -32767, 32767)
    qb = clamp((b * 32768) // ln, -32767, 32767)
    qc = clamp((c * 32768) // ln, -32767, 32767)
    return qa, qb, qc


def mul_q15(a, b):
    return (a * b) >> 15


def sin_turn(ang):
    """sin of an angle in 1/65536 turn, Q1.15, linearly interpolated 1024 table."""
    ang = np.asarray(ang, dtype=np.int64) & 65535
    idx = (ang >> 6) & 1023
    fr = ang & 63
    s0 = SIN1024[idx]
    s1 = SIN1024[(idx + 1) & 1023]
    return s0 + (((s1 - s0) * fr) >> 6)


def cos_turn(ang):
    return sin_turn(ang + 16384)


def angle_to_turn(radians):
    return int(round(radians / (2.0 * math.pi) * 65536.0)) & 65535


# ----------------------------------------------------------------------------- noise
def noise2(x, z, k, val, ox, oz):
    """Value noise 0..255 on Q8.8 coordinates x, z.  Cell size 2^k world units."""
    u = (x >> k) + (ox << 8)
    v = (z >> k) + (oz << 8)
    ix = u >> 8
    iz = v >> 8
    fx = u & 255
    fz = v & 255
    wx = SST[fx] >> 0         # SST[0..255] is the 0..256 smooth table; use 8-bit weight
    wx = np.minimum(wx, 255)
    wz = np.minimum(SST[fz], 255)
    iz0 = iz & 63
    iz1 = (iz + 1) & 63
    ix0 = ix & 63
    ix1 = (ix + 1) & 63
    tz0 = val[iz0]
    tz1 = val[iz1]
    h00 = val[(ix0 + tz0) & 63]
    h10 = val[(ix1 + tz0) & 63]
    h01 = val[(ix0 + tz1) & 63]
    h11 = val[(ix1 + tz1) & 63]
    a = h00 + (((h10 - h00) * wx) >> 8)
    b = h01 + (((h11 - h01) * wx) >> 8)
    return a + (((b - a) * wz) >> 8)


# ----------------------------------------------------------------------------- terrain
class World:
    """All constants describing the look-dev world (seed 1)."""

    def __init__(self, seed=1):
        self.seed = seed
        self.val = make_val(seed)
        # camera / sky quantised parameters are prepared per frame by scene_setup()

    def height(self, x, z):
        val = self.val
        n1 = noise2(x, z, 5, val, 3, 7)          # cell 32
        n2 = noise2(x, z, 4, val, 11, 2)         # cell 16
        base = (n1 * 169 + n2 * 87) >> 8
        mask = sstep(base, 107, 163)
        r1 = self._ridge(noise2(x, z, 4, val, 17, 4))
        r2 = self._ridge(noise2(x, z, 3, val, 9, 23))
        r3 = self._ridge(noise2(x, z, 2, val, 29, 1))
        rr = (r1 * 128 + r2 * 79 + r3 * 49) >> 8
        # QQ: terrain height in Q8.8
        h = ((base - 120) * 17) >> 1
        h = h + (((mask * rr) >> 8) * 35)
        return h - 205

    @staticmethod
    def _ridge(n):
        # (255 - |2n-255|)^2 / 256   (0..254)
        m = 255 - np.abs(2 * n - 255)
        return (m * m) >> 8


# ----------------------------------------------------------------------------- frame setup
def scene_env(t_sec, seed=1):
    """Float-side tuning of the sun / sky colours, quantised to integer registers."""
    # Sun elevation: golden hour -> night -> dawn, 90 s loop
    phase = (t_sec % 90.0) / 90.0
    el = math.radians(-6.0 + 20.0 * math.cos(2.0 * math.pi * phase))
    az = math.radians(-35.0)
    sun = np.array([math.cos(el) * math.sin(az), math.sin(el), math.cos(el) * math.cos(az)])
    el_deg = math.degrees(el)
    dayf = float(np.clip((el_deg + 8.0) / 14.0, 0.0, 1.0))
    dayf = dayf * dayf * (3 - 2 * dayf)
    night = 1.0 - dayf
    warmf = 1.0 - float(np.clip((el_deg - 2.0) / 22.0, 0.0, 1.0))
    warmf = warmf * warmf * (3 - 2 * warmf)
    day = int(round(dayf * 256))
    night_i = 256 - day
    warm = int(round(warmf * 256))
    sun_col = np.array([1.00, 0.95 - 0.28 * warmf, 0.88 - 0.46 * warmf], dtype=np.float64)
    zen = np.array([0.16, 0.38, 0.72]) * dayf + np.array([0.012, 0.020, 0.050]) * night
    hor = np.array([0.79, 0.62, 0.47]) * dayf + np.array([0.035, 0.045, 0.095]) * night
    hor = hor * (1.0 - 0.35 * warmf * dayf) + np.array([0.98, 0.45, 0.18]) * (0.55 * warmf * dayf)
    fogc = (hor * 0.62 + zen * 0.38) * (0.85 + 0.3 * dayf)
    env = dict(
        sun=tuple(int(round(c * 32768.0)) for c in sun),
        sun_q8=tuple(int(np.clip(np.floor(c * 32768.0 + 0.5), -32768, 32767)) for c in np.array(sun) * 32768.0),
        day=day, night=night_i, warm=warm,
        sun_col=tuple(int(np.clip(round(c * 255.0), 0, 255)) for c in sun_col),
        zen=tuple(int(np.clip(round(c * 255.0), 0, 255)) for c in zen),
        hor=tuple(int(np.clip(round(c * 255.0), 0, 255)) for c in hor),
        fog=tuple(int(np.clip(round(c * 255.0), 0, 255)) for c in fogc),
    )
    return env


def basis_from_pose(yaw, pitch, roll):
    """yaw/pitch/roll in 1/65536 turn -> Q1.15 forward/right/up vectors."""
    cy, sy = int(cos_turn(yaw)), int(sin_turn(yaw))
    cp, sp = int(cos_turn(pitch)), int(sin_turn(pitch))
    cr, sr = int(cos_turn(roll)), int(sin_turn(roll))
    f = np.array([(sy * cp) >> 15, sp, (cy * cp) >> 15], dtype=np.int64)
    r0 = np.array([cy, 0, -sy], dtype=np.int64)
    u0 = np.array([(-sp * sy) >> 15, (cp * (cy * cy + sy * sy)) >> 30, (-sp * cy) >> 15], dtype=np.int64)
    def nz(v):
        l2 = int(v[0] * v[0] + v[1] * v[1] + v[2] * v[2])
        ln = math.isqrt(max(l2, 1))
        return np.array([int(max(-32767, min(32767, (int(c) * 32768) // ln))) for c in v], dtype=np.int64)
    f = nz(f)
    r0 = nz(r0)
    # keep up0 orthogonal to f: cross(f, r0)
    u0 = np.array([
        (f[1] * r0[2] - f[2] * r0[1]) >> 15,
        (f[2] * r0[0] - f[0] * r0[2]) >> 15,
        (f[0] * r0[1] - f[1] * r0[0]) >> 15,
    ], dtype=np.int64)
    u0 = nz(u0)
    r = ((cr * r0) >> 15) + ((sr * u0) >> 15)
    u = ((-sr * r0) >> 15) + ((cr * u0) >> 15)
    r = nz(r)
    u = nz(u)
    return f, r, u


def ray_dirs(pose, w=W_DEF, h=H_DEF):
    """Per-pixel unit ray directions Q1.15, shape (h*w, 3)."""
    cam = pose["pos_q88"]
    yaw = pose["yaw"] & 65535
    pitch = pose["pitch"] & 65535
    roll = pose.get("roll", 0) & 65535
    f, r, u = basis_from_pose(yaw, pitch, roll)
    sx, sy = make_screen_tables(w, h)
    ax = (sx * TAN_H) >> 15
    ay = (sy * TAN_V) >> 15
    SX, SY = np.meshgrid(ax, ay)
    AX = SX.ravel()
    AY = SY.ravel()
    # unnormalised dir in Q2.14: (f<<15 + r*ax + u*ay) >> 16
    dx14 = ((f[0] << 15) + r[0] * AX + u[0] * AY) >> 16
    dy14 = ((f[1] << 15) + r[1] * AX + u[1] * AY) >> 16
    dz14 = ((f[2] << 15) + r[2] * AX + u[2] * AY) >> 16
    n2 = dx14 * dx14 + dy14 * dy14 + dz14 * dz14
    ln = np.maximum(isqrt_arr(n2), 1)
    dx = clamp((dx14 * 32768) // ln, -32767, 32767)
    dy = clamp((dy14 * 32768) // ln, -32767, 32767)
    dz = clamp((dz14 * 32768) // ln, -32767, 32767)
    return dx, dy, dz


# ----------------------------------------------------------------------------- primary march
def march_primary(wd, cam, dx, dy, dz, steps=STEPS):
    """Height-field ray march.  Returns hit mask, t (Q8.8), surface y (Q8.8), water mask."""
    val = wd.val
    camx, camy, camz = cam
    n = dx.size
    t = np.zeros(n, dtype=np.int64)
    px = np.full(n, camx, dtype=np.int64)
    py = np.full(n, camy, dtype=np.int64)
    pz = np.full(n, camz, dtype=np.int64)
    hit = np.zeros(n, dtype=bool)
    alive = np.ones(n, dtype=bool)
    hy = np.zeros(n, dtype=np.int64)
    water = np.zeros(n, dtype=bool)
    for it in range(steps):
        idx = np.flatnonzero(alive)
        if idx.size == 0:
            break
        if STATS is not None:
            STATS['prim_evals'] = STATS.get('prim_evals', 0) + int(idx.size)
            STATS['prim_iters'] = STATS.get('prim_iters', 0) + 1
        h = wd.height(px[idx], pz[idx])
        hh = np.maximum(h, SEA)
        diff = py[idx] - hh
        below = diff <= 0
        if below.any():
            bi = idx[below]
            hit[bi] = True
            alive[bi] = False
            hy[bi] = hh[below]
            water[bi] = h[below] <= SEA
        stay = ~below
        if stay.any():
            si = idx[stay]
            d = diff[stay]
            ti = t[si]
            step_low = 12 + (ti >> 8)
            step_high = 154 + ((ti * 14) >> 8)
            st = np.clip(d >> 1, step_low, step_high)
            nt = ti + st
            t[si] = nt
            px[si] = camx + ((dx[si] * nt) >> 15)
            py[si] = camy + ((dy[si] * nt) >> 15)
            pz[si] = camz + ((dz[si] * nt) >> 15)
            gone = (nt > TMAX) | ((py[si] > HMAX) & (dy[si] > 0))
            alive[si[gone]] = False
    return hit, t, px, py, pz, hy, water


if __name__ == "__main__":
    # quick smoke test: march and count hits for the hero pose
    import sys, os
    sys.path.insert(0, os.path.dirname(__file__))
    import proto
    t = float(sys.argv[1]) if len(sys.argv) > 1 else 0.0
    pos, yaw, pitch, roll = proto.camera(t)
    pose = dict(pos_q88=tuple(int(round(v * 256)) for v in pos),
                yaw=angle_to_turn(yaw), pitch=angle_to_turn(pitch), roll=angle_to_turn(roll))
    wd = World(1)
    dx, dy, dz = ray_dirs(pose)
    hit, tt, px, py, pz, hy, water = march_primary(wd, pose["pos_q88"], dx, dy, dz)
    print("hit frac", hit.mean(), "water of hits", water.sum() / max(hit.sum(), 1), "max t", tt[hit].max() / 256 if hit.any() else 0)


# ============================================================================ sky (fixed)
def _q15(v):
    return int(np.clip(round(v * 32768.0), -32768, 32767))


def _unit_q15(v):
    v = np.asarray(v, dtype=np.float64)
    v = v / np.linalg.norm(v)
    return tuple(_q15(c) for c in v)


def _unit_q8(v):
    v = np.asarray(v, dtype=np.float64)
    v = v / np.linalg.norm(v)
    return tuple(int(round(c * 256.0)) for c in v)


def _add_col(dst, col, amt):
    amt = np.asarray(amt, dtype=np.int64)
    add = (np.asarray(col, dtype=np.int64)[None, :] * amt[..., None]) >> 8
    return np.clip(dst + add, 0, 255)


def _pow_q15(x, n):
    acc = None
    base = x
    while n:
        if n & 1:
            acc = base if acc is None else (acc * base) >> 15
        n >>= 1
        if n:
            base = (base * base) >> 15
    return acc if acc is not None else np.full_like(x, 32767)


class Hero:
    C = _unit_q15((0.78, 0.32, -0.48))
    R = int(round(0.182 * 32768.0))                     # 5963
    TILT = _unit_q8((0.35, 0.85, 0.20))
    RING_A = _unit_q15((-0.10, 0.99, 0.06))
    PLIGHT = _unit_q15((-0.08, 0.30, 0.95))
    RING_CN = int((C[0] * RING_A[0] + C[1] * RING_A[1] + C[2] * RING_A[2]) >> 15)
    KN = int(round(256.0 * 256.0 / R))


def anim_state(frame):
    return dict(
        c1=(frame * 7 >> 4) & 16383,
        c2=(frame * 11 >> 4) & 16383,
        c3=(frame * 15 >> 4) & 16383,
        aur=(frame * 11 >> 5) & 255,
        wav=(frame * 2) & 16383,
    )


def sky_base(ux, uy, uz, env):
    zen = np.array(env["zen"], dtype=np.int64)
    hor = np.array(env["hor"], dtype=np.int64)
    sc = np.array(env["sun_col"], dtype=np.int64)
    sx, sy, sz = env["sun"]
    idx_h = np.minimum(np.abs(uy) >> 7, 255)
    hf = HOR_TAB[idx_h]
    base = zen[None, :] + (((hor - zen)[None, :] * hf[:, None]) >> 8)
    below = np.clip((-uy * 4) >> 7, 0, 256)
    dark = 256 - ((below * 115) >> 8)
    base = (base * dark[:, None]) >> 8
    sd = (ux * sx + uy * sy + uz * sz) >> 15
    p = np.clip(sd, 0, 32767)
    p24 = _pow_q15(p, 24) >> 7
    p180 = _pow_q15(p, 180) >> 7
    glow = np.clip(((p24 * 141) >> 8) + ((p180 * 282) >> 8), 0, 255)
    disk = sstep(sd, int(0.99955 * 32768), int(0.99985 * 32768))
    dayf = env["day"]
    sunfac = np.minimum(dayf + ((env["night"] * 64) >> 8), 256)
    base = _add_col(base, sc, (glow * sunfac) >> 8)
    disk_base = np.array([255, 230, 200], dtype=np.int64)
    disk_day = 102 + ((dayf * 154) >> 8)
    base = _add_col(base, disk_base, (disk * disk_day) >> 8)
    return base


def star_layer(ux, uy, uz, val, scale, layer, frame, radf):
    lin_u = ux + ((uz * 12452) >> 15)
    lin_v = uy + ((uz * 12452) >> 15)
    u_q8 = ((lin_u * scale) >> 7) + ((11 * layer) << 8)
    v_q8 = ((lin_v * scale) >> 7) + ((7 * layer) << 8)
    ix = u_q8 >> 8
    iy = v_q8 >> 8
    fx = u_q8 & 255
    fy = v_q8 & 255
    h1 = val[((ix * 7 + val[(iy * 5 + 11 * layer) & 63] + 17 * layer) & 63)]
    h2 = val[((ix * 3 + val[(iy * 9 + 5 * layer) & 63] + 29 + layer) & 63)]
    thr = 2 if layer == 0 else 1
    present = (h1 & 15) < thr
    ox = 76 + ((h2 & 7) << 4)
    oy = 76 + (((h2 >> 3) & 7) << 4)
    dx = fx - ox
    dy = fy - oy
    d2 = dx * dx + dy * dy
    r2 = radf * radf
    inside = present & (d2 < r2)
    strength = np.where(inside, 255 - ((d2 * 96) // r2), 0)
    br = 120 + ((h1 >> 4) * 9)
    ph = (frame * (1 + (h1 & 3)) + h1 * 7) & 63
    tri = np.where(ph < 32, ph * 8, (63 - ph) * 8)
    twf = 176 + (tri >> 2)
    inten = ((np.clip(strength, 0, 255) * br) >> 8) * twf >> 8
    return np.where(inside, np.clip(inten, 0, 255), 0)


def eval_stars_fixed(ux, uy, uz, out, env, frame, val):
    if env["night"] < 4:
        return out
    s1 = star_layer(ux, uy, uz, val, 64, 0, frame, 80)
    s2 = star_layer(ux, uy, uz, val, 103, 1, frame, 72)
    s3 = star_layer(ux, uy, uz, val, 47, 2, frame, 68)
    above = np.clip((uy + 655) * 3 >> 5, 0, 256)
    fac = (above * env["night"]) >> 8
    strength = np.clip((s1 * 242 >> 8) + (s2 * 140 >> 8) + (s3 * 140 >> 8), 0, 255)
    amt = (strength * fac) >> 8
    return _add_col(out, np.array([224, 235, 255]), (amt * 290) >> 8)


def eval_clouds_fixed(ux, uy, uz, out, env, frame, val):
    mask = uy > 492
    if not mask.any():
        return out
    mi = np.flatnonzero(mask)
    ux_, uy_, uz_ = ux[mi], uy[mi], uz[mi]
    d14 = 4588 + (np.maximum(uy_, 0) >> 1)
    an = anim_state(frame)
    den = 2 * d14
    x1 = (ux_ * 614) // den
    y1 = (uz_ * 614) // den
    x2 = (ux_ * 1306) // den
    y2 = (uz_ * 1306) // den
    x3 = (ux_ * 2688) // den
    y3 = (uz_ * 2688) // den
    n1 = noise2(x1 + an["c1"], y1, 0, val, 3, 11)
    n2 = noise2(x2 + an["c2"], y2, 0, val, 9, 2)
    n3 = noise2(x3 + an["c3"], y3, 0, val, 15, 23)
    f = (n1 * 141 + n2 * 77 + n3 * 38) >> 8
    cov = (sstep(f, 115, 163) * sstep(uy_, 492, 2621)) >> 8
    fmix = (f * 179 + n2 * 77) >> 8
    lit = sstep(fmix, 128, 230)
    sc = np.array(env["sun_col"], dtype=np.int64)
    litcol = np.clip(((sc * 192) >> 8) + np.array([64, 64, 77], dtype=np.int64), 0, 255)
    hor = np.array(env["hor"], dtype=np.int64)
    zen = np.array(env["zen"], dtype=np.int64)
    shadecol = (hor * 108 + zen * 174) >> 8
    lf = (lit * 200) >> 8
    ccol = shadecol[None, :] + (((litcol[None, :] - shadecol[None, :]) * lf[:, None]) >> 8)
    day = env["day"]; night = env["night"]
    dayfac = 46 + ((day * 210) >> 8)
    ccol = (ccol * dayfac) >> 8
    ccol = _add_col(ccol, np.array([13, 18, 33]), (night * 210) >> 8)
    afac = 220 - ((night * 87) >> 8)
    a = (cov * afac) >> 8
    out[mi] = out[mi] + (((ccol - out[mi]) * a[:, None]) >> 8)
    return out
Hero_RING_IN = int(1.42 * 256)
Hero_RING_OUT = int(2.45 * 256)


def eval_planet_ring_fixed(ux, uy, uz, out, env, wd):
    C = Hero.C
    R = Hero.R
    S2 = 32768 * 32768
    b = (ux * C[0] + uy * C[1] + uz * C[2]) >> 15
    gate = np.flatnonzero(b > int(0.80 * 32768))
    if gate.size == 0:
        return out
    bx = b[gate]
    gx_, gy_, gz_ = ux[gate], uy[gate], uz[gate]
    D = bx * bx - (S2 - R * R)
    day = env["day"]; night = env["night"]
    HALO_N = 64424509
    hm = (bx > 0) & (D < 0) & (D > -HALO_N)
    if hm.any() and day > 0:
        h = sstep(D[hm], -HALO_N, 0)
        h = (h * h) >> 8
        h = (h * h) >> 8
        amt = (((h * day) >> 8) * 90) >> 8
        sub = gate[hm]
        out[sub] = _add_col(out[sub], np.array([140, 166, 242]), amt)
    hitp = (bx > 0) & (D > 0)
    sq = isqrt_arr(np.maximum(D, 0))
    tp = bx - sq
    tr_arr = np.zeros(gate.size, dtype=np.int64)
    qx = np.zeros(gate.size, dtype=np.int64)
    qy = np.zeros(gate.size, dtype=np.int64)
    qz = np.zeros(gate.size, dtype=np.int64)
    ring_geom = np.zeros(gate.size, dtype=bool)
    A = Hero.RING_A
    dn = (gx_ * A[0] + gy_ * A[1] + gz_ * A[2]) >> 15
    valid = (bx > 0) & (np.abs(dn) > 4)
    vi = np.flatnonzero(valid)
    if vi.size:
        dnv = dn[vi]
        trv = (Hero.RING_CN << 15) // dnv
        ok = (trv > 0) & (trv < (1 << 22))
        vi = vi[ok]
        trv = trv[ok]
        qxv = ((trv * gx_[vi]) >> 15) - C[0]
        qyv = ((trv * gy_[vi]) >> 15) - C[1]
        qzv = ((trv * gz_[vi]) >> 15) - C[2]
        q2 = qxv * qxv + qyv * qyv + qzv * qzv
        rin = (Hero_RING_IN * R) // 256
        rout = (Hero_RING_OUT * R) // 256
        rm = (q2 > rin * rin) & (q2 < rout * rout)
        vi = vi[rm]
        tr_arr[vi] = trv[rm]
        qx[vi] = qxv[rm]
        qy[vi] = qyv[rm]
        qz[vi] = qzv[rm]
        ring_geom[vi] = True
    hi = np.flatnonzero(hitp)
    if hi.size:
        tph = tp[hi]
        nix = ((tph * gx_[hi]) >> 15) - C[0]
        niy = ((tph * gy_[hi]) >> 15) - C[1]
        niz = ((tph * gz_[hi]) >> 15) - C[2]
        nxq = (nix * Hero.KN) >> 8
        nyq = (niy * Hero.KN) >> 8
        nzq = (niz * Hero.KN) >> 8
        T = Hero.TILT
        lat = (nxq * T[0] + nyq * T[1] + nzq * T[2]) >> 8
        lon = (nxq * T[2] - nzq * T[0]) >> 8
        pnx = ((lon * 563) >> 8) + ((lat * 128) >> 8)
        pny = (lat * 1280) >> 8
        pn = noise2(pnx, pny, 0, wd.val, 7, 15)
        s_lon = SIN8[((lon * 82) >> 8) & 255]
        phase = ((lat * 448) >> 8) + ((pn * 73) >> 8) + ((s_lon * 33) >> 8)
        band = np.clip(128 + SIN8[phase & 255], 0, 255)
        col_a = np.array([184, 143, 107], dtype=np.int64)
        col_b = np.array([235, 214, 179], dtype=np.int64)
        col_c = np.array([107, 87, 89], dtype=np.int64)
        surf = col_a[None, :] + (((col_b - col_a)[None, :] * band[:, None]) >> 8)
        brightf = 184 + ((pn * 118) >> 8)
        surf = (surf * brightf[:, None]) >> 8
        polar = sstep(np.abs(lat), 64, 154)
        polarf = (polar * 90) >> 8
        surf = surf + (((col_c[None, :] - surf) * polarf[:, None]) >> 8)
        pl = Hero.PLIGHT
        pdot = (nix * pl[0] + niy * pl[1] + niz * pl[2]) >> 15
        ndl8 = np.clip((pdot * Hero.KN) >> 8, 0, 255)
        lightf = sstep(pdot, int(-0.06 * R), int(0.28 * R))
        sc = np.array(env["sun_col"], dtype=np.int64)
        shade = (ndl8 * 230) >> 8
        direct = (sc[None, :] * shade[:, None]) >> 8
        amb = np.array([15, 20, 36], dtype=np.int64)
        amb_t = ((255 - ndl8) * 255) >> 8
        lit = direct + ((amb[None, :] * amb_t[:, None]) >> 8)
        dayf = 9 + ((day * 247) >> 8)
        lit = (lit * dayf) >> 8
        nadd = (night * 77) >> 8
        lit = _add_col(lit, np.array([26, 36, 61]), nadd)
        dotn = (nix * gx_[hi] + niy * gy_[hi] + niz * gz_[hi]) >> 15
        ndv8 = np.clip((-dotn * Hero.KN) >> 8, 0, 255)
        om = 255 - ndv8
        rimc = (om * om) >> 8
        rimc = (rimc * om) >> 8
        rim_amt = (((rimc * lightf) >> 8) * (30 + ((day * 198) >> 8))) >> 8
        lit = _add_col(lit, np.array([140, 184, 255]), rim_amt)
        out[gate[hi]] = np.clip(lit, 0, 255)
    ri = np.flatnonzero(ring_geom)
    if ri.size:
        q2 = qx[ri] * qx[ri] + qy[ri] * qy[ri] + qz[ri] * qz[ri]
        qlen = np.maximum(isqrt_arr(q2), 1)
        rr_q8 = (qlen * 256) // R
        pnr = noise2((rr_q8 * 1152) >> 8, (rr_q8 * 563) >> 8, 0, wd.val, 5, 5)
        s_in_sin = SIN8[(((rr_q8 * 244) >> 8) + 33) & 255]
        phase = ((rr_q8 * 652) >> 8) + ((s_in_sin * 49) >> 8) + ((pnr * 82) >> 8)
        stripe_s = SIN8[phase & 255]
        stripe8 = np.clip(148 + ((stripe_s * 215) >> 8), 0, 255)
        gap1 = (sstep(rr_q8, 456, 466) * (256 - sstep(rr_q8, 476, 486))) >> 8
        gap2 = (sstep(rr_q8, 538, 545) * (256 - sstep(rr_q8, 555, 563))) >> 8
        a = stripe8
        a = a - ((((a * gap1) >> 8) * 218) >> 8)
        a = a - ((((a * gap2) >> 8) * 179) >> 8)
        a256 = (a * 221) >> 8
        pl = Hero.PLIGHT
        ps = (qx[ri] * pl[0] + qy[ri] * pl[1] + qz[ri] * pl[2]) >> 15
        perp2 = q2 - ps * ps
        shadow = (ps < 0) & (perp2 < R * R)
        lf = day + (((256 - day) * 10) >> 8)
        lf = np.where(shadow, (lf * 20) >> 8, lf)
        lf = np.clip(lf, 0, 256)
        warmc = np.array([219, 199, 163], dtype=np.int64)
        coolc = np.array([38, 51, 82], dtype=np.int64)
        dayf = 64 + ((day * 192) >> 8)
        rcol = ((warmc[None, :] * dayf) >> 8) + ((coolc[None, :] * ((night * 192) >> 8)) >> 8)
        rcol = np.clip(rcol, 0, 255)
        a_f = (a256 * lf) >> 8
        occl = hitp[ri] & (tp[ri] < tr_arr[ri])
        ctx = out[gate[ri]]
        blended = ctx + (((rcol - ctx) * a_f[:, None]) >> 8)
        ctx = np.where(occl[:, None], ctx, blended)
        out[gate[ri]] = ctx
    return out


def eval_aurora_fixed(ux, uy, uz, out, env, frame, val):
    night = env["night"]
    if night < 4:
        return out
    an = anim_state(frame)
    ca = ((ux + ((uz * 7209) >> 15)) * 1536) >> 15
    cb = ((uz - ((ux * 6554) >> 15)) * 768) >> 15
    ca = ca + ((frame * 3 >> 2) & 16383)
    cb = cb - ((frame * 5 >> 2) & 16383)
    w1 = noise2(ca, cb, 0, val, 4, 9)
    w1b = noise2(ca << 1, cb << 1, 0, val, 19, 3)
    w1 = (w1 * 184 + w1b * 72) >> 8
    sheet1 = sstep(w1, 128, 154)
    ca2 = ((ca * 205) >> 8) + (9 << 8)
    cb2 = ((cb * 205) >> 8) + (2 << 8)
    w2 = noise2(ca2, cb2, 0, val, 22, 17)
    sheet2 = (sstep(w2, 135, 161) * 141) >> 8
    hfall = (sstep(uy, 1311, 6554) * (256 - sstep(uy, 9830, 26214))) >> 8
    hfall2 = (sstep(uy, 2621, 9175) * (256 - sstep(uy, 14746, 31130))) >> 8
    lin_r = ux + ((uz * 5898) >> 15)
    ph1 = ((lin_r * 5215) >> 15) + ((w1 * 367) >> 8) + an["aur"]
    rays = SIN8[ph1 & 255]
    rays8 = np.clip(148 + ((rays * 215) >> 8), 0, 255)
    rfac = 90 + ((rays8 * 166) >> 8)
    lin_r2 = ux - ((uz * 4915) >> 15)
    ph2 = ((lin_r2 * 3911) >> 15) + ((w2 * 285) >> 8) - an["aur"]
    rays2 = SIN8[ph2 & 255]
    rays8_2 = np.clip(148 + ((rays2 * 215) >> 8), 0, 255)
    rfac2 = 90 + ((rays8_2 * 166) >> 8)
    a1 = (((sheet1 * hfall) >> 8) * rfac) >> 8
    a2 = (((sheet2 * hfall2) >> 8) * rfac2) >> 8
    mixarg = uy + ((w1 - 128) * 20)
    mixh = sstep(mixarg, 7209, 20316)
    c1a = np.array([26, 242, 107], dtype=np.int64)
    c1b = np.array([107, 71, 235], dtype=np.int64)
    col1 = c1a[None, :] + (((c1b - c1a)[None, :] * mixh[:, None]) >> 8)
    c2a = np.array([38, 199, 184], dtype=np.int64)
    c2b = np.array([178, 64, 191], dtype=np.int64)
    col2 = c2a[None, :] + (((c2b - c2a)[None, :] * mixh[:, None]) >> 8)
    gfac = np.minimum((night * 294) >> 8, 256)
    amt1 = (a1 * gfac) >> 8
    amt2 = (a2 * gfac) >> 8
    out = _add_col(out, col1, (amt1 * 320) >> 8)
    out = _add_col(out, col2, (amt2 * 230) >> 8)
    idx = np.minimum(np.maximum(uy, 0) >> 7, 255)
    tglow = (idx * HOR_TAB[idx]) >> 8
    amt_g = (tglow * night) >> 10
    out = _add_col(out, np.array([31, 191, 97]), amt_g)
    return out


def sky_full(ux, uy, uz, env, frame, wd):
    out = sky_base(ux, uy, uz, env)
    if env["night"] > 4:
        out = eval_stars_fixed(ux, uy, uz, out, env, frame, wd.val)
    out = eval_planet_ring_fixed(ux, uy, uz, out, env, wd)
    out = eval_clouds_fixed(ux, uy, uz, out, env, frame, wd.val)
    if env["night"] > 4:
        out = eval_aurora_fixed(ux, uy, uz, out, env, frame, wd.val)
    return np.clip(out, 0, 255)


# ============================================================================ shading
def shadow_land(wd, hx, hz, hy, env):
    """Soft height-field shadow toward the sun for land hits (arrays of any shape)."""
    sx, sy, sz = env["sun"]
    n = hx.shape[0]
    soft = np.full(n, 256, dtype=np.int64)
    if sy <= 0:
        return np.zeros(n, dtype=np.int64)
    st = np.full(n, 46, dtype=np.int64)
    alive = np.ones(n, dtype=bool)
    for _ in range(SHADOW_STEPS):
        idx = np.flatnonzero(alive)
        if idx.size == 0:
            break
        if STATS is not None:
            STATS['shadow_evals'] = STATS.get('shadow_evals', 0) + int(idx.size)
        qx = hx[idx] + ((sx * st[idx]) >> 15)
        qy = hy[idx] + ((sy * st[idx]) >> 15)
        qz = hz[idx] + ((sz * st[idx]) >> 15)
        gy = np.maximum(wd.height(qx, qz), 0)
        gap = qy - gy
        lim = np.clip((gap * 358) >> 8, 0, 256)
        soft[idx] = np.minimum(soft[idx], lim)
        blocked = gap < 5
        alive[idx[blocked]] = False
        st2 = st[idx] + np.clip((gap * 205) >> 8, 46, 614)
        st[idx] = st2
        alive[idx[st2 > 4352]] = False
    sq = isqrt_arr(soft << 8)
    return (soft * sq) >> 8


def shade_world(wd, hit, water, t, px, py, pz, dx, dy, dz, env, frame):
    """Terrain and water colours with fog; returns full (N,3) colour array."""
    N = dx.shape[0]
    val = wd.val
    day = env["day"]
    night = env["night"]
    zen = np.array(env["zen"], dtype=np.int64)
    hor = np.array(env["hor"], dtype=np.int64)
    sc = np.array(env["sun_col"], dtype=np.int64)
    out = np.zeros((N, 3), dtype=np.int64)

    # ---- per-frame ambient / sun / fog / deep water colours
    amb_base = ((zen * 77) >> 8) + ((hor * 26) >> 8)
    daymix = 64 + ((day * 192) >> 8)
    ambient = ((amb_base * daymix) >> 8) + ((np.array([26, 42, 80]) * night) >> 8)
    sunclip = int(np.clip(env["sun"][1] >> 5, 0, 256))
    sun_fac = 26 + ((sunclip * 230) >> 8)
    sun_term = (sc * sun_fac) >> 8
    fog_fac = 218 + ((day * 77) >> 8)
    fogc = (np.array(env["fog"], dtype=np.int64) * fog_fac) >> 8
    deep_fac = 77 + ((day * 179) >> 8)
    deep_col = (np.array([4, 14, 19], dtype=np.int64) * deep_fac) >> 8

    # ---- land
    li = np.flatnonzero(hit & ~water)
    if li.size:
        hx = px[li]; hz = pz[li]; hy = py[li]; thit = t[li]
        rdx = dx[li]; rdy = dy[li]; rdz = dz[li]
        hsx = wd.height(hx + EPS_N, hz)
        hsz = wd.height(hx, hz + EPS_N)
        gx = -(((hsx - hy) * 728) >> 8)          # * (1/0.35) in Q8.8
        gz = -(((hsz - hy) * 728) >> 8)
        nx15, ny15, nz15 = norm_q15(gx, np.full_like(gx, 256), gz)
        ndl_q = (nx15 * env["sun"][0] + ny15 * env["sun"][1] + nz15 * env["sun"][2]) >> 15
        ndl8 = np.clip(ndl_q >> 7, 0, 255)
        sh8 = shadow_land(wd, hx, hz, hy, env)
        slope8 = np.clip(255 - (ny15 >> 7), 0, 255)
        cn = noise2(hx, hz, 3, val, 13, 27)
        cn2 = noise2(hx, hz, 1, val, 2, 3)
        # low ground
        alb = np.tile(np.array([51, 43, 31], dtype=np.int64), (li.size, 1))
        tgrass = (sstep(hy, 102, 563) * (256 - sstep(hy, 1664, 2432))) >> 8
        tgrass = (tgrass * (256 - sstep(slope8, 89, 158))) >> 8
        gfac = 166 + ((cn * 179) >> 8)
        grass = np.clip((np.array([64, 79, 38], dtype=np.int64)[None, :] * gfac[:, None]) >> 8, 0, 255)
        alb = alb + (((grass - alb) * tgrass[:, None]) >> 8)
        # sand near the shore
        tsand = ((256 - sstep(hy, 13, 230)) * (256 - sstep(slope8, 64, 128))) >> 8
        sand = np.array([148, 128, 87], dtype=np.int64)[None, :]
        alb = alb + (((sand - alb) * tsand[:, None]) >> 8)
        # rock with strata
        rlo = np.array([77, 59, 48], dtype=np.int64)
        rhi = np.array([189, 145, 107], dtype=np.int64)
        rock = rlo[None, :] + (((rhi - rlo)[None, :] * cn2[:, None]) >> 8)
        phase = (((hy * 106) >> 8) + ((cn * 204) >> 8)) & 255
        strata = 207 + (SIN8[phase] >> 2)
        rock = (rock * strata[:, None]) >> 8
        trock = np.minimum(256, sstep(slope8, 64, 140) + sstep(hy, 2176, 3072))
        alb = alb + (((rock - alb) * trock[:, None]) >> 8)
        # snow caps
        snow_line = 2048 + (((cn - 128) * 900) >> 8)
        sd = np.clip(hy - snow_line, 0, 563)
        sn = SST[(sd * 256) // 563]
        snow = (sn * (80 + ((sstep(slope8, 251, 215) * 176) >> 8))) >> 8
        snow_amt = (snow * 215) >> 8
        snow_col = np.array([240, 235, 240], dtype=np.int64)[None, :]
        alb = alb + (((snow_col - alb) * snow_amt[:, None]) >> 8)
        # lighting
        light_amt = ((((ndl8 * sh8) >> 8) * 350) >> 8)
        direct = (sun_term[None, :] * light_amt[:, None]) >> 8
        terr = (alb * (ambient[None, :] + direct)) >> 8
        rim_amt = (((slope8 * day) >> 8) * 41) >> 8
        terr = _add_col(terr, np.array([0, 0, 0]), 0)  # keep shape simple
        terr = terr + ((alb * zen[None, :] * rim_amt[:, None]) >> 16)
        # fog
        fidx = np.minimum(thit >> 7, 255)
        fog8 = FOG_TAB[fidx]
        terr = terr + (((fogc[None, :] - terr) * fog8[:, None]) >> 8)
        out[li] = np.clip(terr, 0, 255)

    # ---- water
    wi = np.flatnonzero(hit & water)
    if wi.size:
        wx = px[wi]; wz = pz[wi]; thit = t[wi]
        wux = dx[wi]; wuy = dy[wi]; wuz = dz[wi]
        wxo = (frame * 3) & 16383
        wzo = (frame * 2) & 16383
        a1 = noise2(wx + wxo, wz, 1, val, 4, 6)
        a2 = noise2(wx + wxo, wz + 230, 1, val, 4, 6)
        b1 = noise2(wx, wz + wzo, 1, val, 14, 8)
        b2 = noise2(wx + 230, wz + wzo, 1, val, 14, 8)
        rnx = ((a2 - a1) * 64) >> 8
        rnz = ((b2 - b1) * 64) >> 8
        nrx, nry, nrz = norm_q15(rnx, np.full_like(rnx, 256), rnz)
        # reflection direction r = d - 2 (d.n) n
        ddn = (wux * nrx + wuy * nry + wuz * nrz) >> 15
        rx = np.clip(wux - (((ddn * nrx) << 1) >> 15), -32767, 32767)
        ry = np.clip(wuy - (((ddn * nry) << 1) >> 15), -32767, 32767)
        rz = np.clip(wuz - (((ddn * nrz) << 1) >> 15), -32767, 32767)
        ry_c = np.clip(ry, 328, 32767)
        rcol = sky_base(rx, ry_c, rz, env)
        # fresnel
        tt = np.clip(32768 + ddn, 0, 32768)
        t2 = (tt * tt) >> 15
        t4 = (t2 * t2) >> 15
        fres8 = np.clip(10 + ((t4 * 246) >> 15), 0, 256)
        wcol = deep_col[None, :] + (((rcol - deep_col[None, :]) * fres8[:, None]) >> 8)
        # sun specular
        hxq = env["sun"][0] - wux
        hyq = env["sun"][1] - wuy
        hzq = env["sun"][2] - wuz
        hnx, hny, hnz = norm_q15(hxq, hyq, hzq)
        ndh = np.clip((nrx * hnx + nry * hny + nrz * hnz) >> 15, 0, 32767)
        p12 = _pow_q15(ndh, 12) >> 7
        p90 = _pow_q15(ndh, 90) >> 7
        sunspec = 51 + ((sunclip * 205) >> 8)
        spec_amt = (((p90 * 563) >> 8) + ((p12 * 46) >> 8))
        spec_amt = (((spec_amt * day) >> 8) * sunspec) >> 8
        wcol = _add_col(wcol, sc, spec_amt)
        # fog
        fidx = np.minimum(thit >> 7, 255)
        fog8 = FOG_TAB[fidx]
        wcol = wcol + (((fogc[None, :] - wcol) * fog8[:, None]) >> 8)
        out[wi] = np.clip(wcol, 0, 255)
    return out


# ============================================================================ frame
def pose_for_shot(wd, t_sec):
    """Quantised camera pose; lifts the camera above terrain with a clearance of 3 units."""
    import proto
    pos, yaw, pitch, roll = proto.camera(t_sec)
    x = int(round(float(pos[0]) * 256.0))
    z = int(round(float(pos[2]) * 256.0))
    y = int(round(float(pos[1]) * 256.0))
    h = int(wd.height(np.array([x]), np.array([z]))[0])
    y = max(y, h + 3 * 256, 460)
    return dict(pos_q88=(x, y, z), yaw=angle_to_turn(yaw),
                pitch=angle_to_turn(pitch), roll=angle_to_turn(roll))


def render_frame(seed=1, t_sec=0.0, pose=None, width=W_DEF, height=H_DEF,
                 verbose=False, steps=STEPS):
    wd = World(seed)
    if pose is None:
        pose = pose_for_shot(wd, t_sec)
    frame = int(round(t_sec * 30.0))
    env = scene_env(t_sec, seed)
    dx, dy, dz = ray_dirs(pose, width, height)
    cam = pose["pos_q88"]
    hit, t, px, py, pz, hy, water = march_primary(wd, cam, dx, dy, dz, steps=steps)
    py = py.copy()
    py[hit] = hy[hit]
    img = np.zeros((dx.size, 3), dtype=np.int64)
    si = np.flatnonzero(~hit)
    if si.size:
        img[si] = sky_full(dx[si], dy[si], dz[si], env, frame, wd)
    if hit.any():
        res = shade_world(wd, hit, water, t, px, py, pz, dx, dy, dz, env, frame)
        idx = np.flatnonzero(hit)
        img[idx] = res[idx]
    if STATS is not None:
        STATS['pixels'] = int(dx.size)
        STATS['sky_px'] = int((~hit).sum())
        STATS['land_px'] = int((hit & ~water).sum())
        STATS['water_px'] = int((hit & water).sum())
    img = np.clip(img, 0, 255).astype(np.uint8).reshape(height, width, 3)
    if verbose:
        print(f"hit {hit.mean():.3f} water {water.sum()/max(hit.sum(),1):.3f}")
    return img, dict(hit=hit, water=water, env=env)


def save_preview(img, path, scale=4):
    from PIL import Image
    big = np.repeat(np.repeat(img, scale, axis=0), scale, axis=1)
    Image.fromarray(big).save(path)


def frame_hash(img):
    """Simple 32-bit rolling hash of the internal RGB888 frame (acc = acc*33 + byte + 1)."""
    acc = 0
    words = np.ascontiguousarray(img).reshape(-1).astype(np.int64)
    for v in words.tolist():
        acc = (acc * 33 + int(v) + 1) & 0xFFFFFFFF
    return acc


if __name__ == "__main__":
    import sys, time
    t = float(sys.argv[1]) if len(sys.argv) > 1 else 0.0
    out = sys.argv[2] if len(sys.argv) > 2 else "fixed.png"
    t0 = time.time()
    img, info = render_frame(1, t, verbose=True)
    print("time", round(time.time() - t0, 2), "hash", f"{frame_hash(img):08X}",
          "day", info["env"]["day"], "night", info["env"]["night"])
    save_preview(img, out)
    print("wrote", out)
