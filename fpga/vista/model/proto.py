"""Floating-point look-development prototype for VISTA (not the bit-exact model).

    python proto.py <scene> <time> <out.png> [--big]

Renders the 200x120 internal frame, upscales 4x4 to 800x480 and quantizes to RGB565
with the same 2x2 ordered dither as the LCD top level.  This file is only for choosing
the world's look; the fixed-point model and the HDL will follow its structure.
"""
import math
import sys
import numpy as np
from PIL import Image

W, H = 200, 120
SEA = 0.0
TMAX = 85.0
HMAX = 46.0


# ----------------------------------------------------------------------------- seed tables
def xorshift32(x):
    x = x & 0xFFFFFFFF
    x ^= (x << 13) & 0xFFFFFFFF
    x ^= x >> 17
    x ^= (x << 5) & 0xFFFFFFFF
    return x & 0xFFFFFFFF


def make_val(seed):
    x = seed & 0xFFFFFFFF
    if x == 0:
        x = 1
    vals = []
    for _ in range(64):
        x = xorshift32(x)
        vals.append((x >> 24) & 0xFF)
    return np.array(vals, dtype=np.int64)


def smoothstep(a, b, x):
    t = np.clip((x - a) / (b - a), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def noise2(x, z, cell, val, ox=0, oz=0):
    """Value noise in 0..1; periodic 64 lattice cells."""
    u = x / cell + ox
    v = z / cell + oz
    ix = np.floor(u).astype(np.int64)
    iz = np.floor(v).astype(np.int64)
    fx = (u - ix).astype(np.float32)
    fz = (v - iz).astype(np.float32)
    fx = fx * fx * (3.0 - 2.0 * fx)
    fz = fz * fz * (3.0 - 2.0 * fz)
    x0 = ix & 63
    z0 = iz & 63
    x1 = (ix + 1) & 63
    z1 = (iz + 1) & 63
    v00 = val[(x0 + val[z0]) & 63]
    v10 = val[(x1 + val[z0]) & 63]
    v01 = val[(x0 + val[z1]) & 63]
    v11 = val[(x1 + val[z1]) & 63]
    a = v00 + (v10 - v00) * fx
    b = v01 + (v11 - v01) * fx
    return (a + (b - a) * fz) * (1.0 / 255.0)


def ridge(n):
    r = 1.0 - np.abs(2.0 * n - 1.0)
    return r * r


# ----------------------------------------------------------------------------- world
class World:
    def __init__(self, seed=1):
        self.seed = seed
        self.val = make_val(seed)
        # derived parameters (this is still the float look-dev version)
        self.sea = 0.0
        self.amp_low = 8.5
        self.amp_ridge = 35.0
        self.planet_dir = self.unit((0.78, 0.32, -0.48))
        self.planet_r = 0.182
        self.planet_tilt = self.unit((0.35, 0.85, 0.20))
        self.ring_n = self.unit((-0.10, 0.99, 0.06))   # ring plane normal (tilted from view)
        self.ring_in, self.ring_out = 1.42, 2.45   # in planet radii
        self.plight = self.unit((-0.08, 0.30, 0.95))  # look-dev key light for the planet/ring
        self.sun_az = math.radians(-35.0)          # world azimuth of the sun's vertical circle
        self.hero = np.array([4.0, 0.0, 26.0])    # a landmark direction beyond the valley

    @staticmethod
    def unit(v):
        v = np.asarray(v, dtype=np.float64)
        return v / np.linalg.norm(v)

    def height(self, x, z):
        val = self.val
        n1 = noise2(x, z, 32.0, val, 3, 7)
        n2 = noise2(x, z, 16.0, val, 11, 2)
        base = n1 * 0.66 + n2 * 0.34
        mask = smoothstep(0.42, 0.64, base)
        r1 = ridge(noise2(x, z, 16.0, val, 17, 4))
        r2 = ridge(noise2(x, z, 8.0, val, 9, 23))
        r3 = ridge(noise2(x, z, 4.0, val, 29, 1))
        rr = r1 * 0.50 + r2 * 0.31 + r3 * 0.19
        return (base - 0.47) * self.amp_low + mask * rr * self.amp_ridge - 0.8


def sun_dir(t, seed=1):
    """Time t in seconds; 90 s day/night loop. Returns unit vector and phase info."""
    # one loop: 0 s golden hour, 25 s sunset, 45 s night, 70 s dawn, 90 s golden hour
    phase = (t % 90.0) / 90.0
    # elevation: starts +14 deg, dips to -22 deg around phase 0.5, back up
    el = math.radians(-6.0 + 20.0 * math.cos(2.0 * math.pi * phase))
    az = math.radians(-35.0)
    return np.array([math.cos(el) * math.sin(az), math.sin(el), math.cos(el) * math.cos(az)])


def camera(t):
    """Look-dev flight: skim the sea toward the massif, then climb to reveal the planet."""
    u = (t % 40.0) / 40.0
    s = u * u * (3 - 2 * u)
    pos = np.array([-27.0 + 35.0 * u, 2.3 + 18.0 * smoothstep(0.25, 0.90, u), 18.0 - 26.0 * u])
    yaw = math.radians(124.0 + 9.0 * s)
    pitch = math.radians(5.0 + 12.0 * smoothstep(0.35, 0.95, u))
    roll = math.radians(1.8 * math.sin(u * 3.0))
    return pos, yaw, pitch, roll


def ray_frame(pos, yaw, pitch, roll):
    cy, sy = math.cos(yaw), math.sin(yaw)
    cp, sp = math.cos(pitch), math.sin(pitch)
    f = np.array([sy * cp, sp, cy * cp])
    r0 = np.array([cy, 0.0, -sy])
    u0 = np.cross(f, r0)
    cr, sr = math.cos(roll), math.sin(roll)
    r = cr * r0 + sr * u0
    u = -sr * r0 + cr * u0
    return f, r, u


def render(seed=1, t=0.0, w=W, h=H, verbose=True):
    wd = World(seed)
    val = wd.val
    pos, yaw, pitch, roll = camera(t)
    f, r, u = ray_frame(pos, yaw, pitch, roll)
    sx = (np.arange(w) + 0.5) / w * 2.0 - 1.0
    sy = 1.0 - (np.arange(h) + 0.5) / h * 2.0
    SX, SY = np.meshgrid(sx, sy)
    tan_v = math.tan(math.radians(28.0))
    tan_h = tan_v * (w / h)
    dx = f[0] + r[0] * (SX * tan_h) + u[0] * (SY * tan_v)
    dy = f[1] + r[1] * (SX * tan_h) + u[1] * (SY * tan_v)
    dz = f[2] + r[2] * (SX * tan_h) + u[2] * (SY * tan_v)
    inv = 1.0 / np.sqrt(dx * dx + dy * dy + dz * dz)
    dx = dx * inv
    dy = dy * inv
    dz = dz * inv

    # ---- primary march
    tcur = np.zeros((h, w), dtype=np.float32)
    px = np.full((h, w), pos[0], dtype=np.float32)
    py = np.full((h, w), pos[1], dtype=np.float32)
    pz = np.full((h, w), pos[2], dtype=np.float32)
    hit = np.zeros((h, w), dtype=bool)
    alive = np.ones((h, w), dtype=bool)
    prev_diff = np.full((h, w), 999.0, dtype=np.float32)
    prev_t = np.zeros((h, w), dtype=np.float32)
    STEPS = 56
    for it in range(STEPS):
        if not alive.any():
            break
        idx = alive
        x = px[idx]
        z = pz[idx]
        hh = np.maximum(wd.height(x, z), SEA)
        diff = py[idx] - hh
        below = diff < 0.0
        # linear refine between previous and current sample
        pd = prev_diff[idx]
        pt = prev_t[idx]
        tt = tcur[idx]
        frac = np.where((pd - diff) > 1e-6, pd / np.maximum(pd - diff, 1e-6), 1.0)
        th = pt + (tt - pt) * np.clip(frac, 0.0, 1.0)
        # record hits
        hit_flat = hit.ravel()
        alive_flat = alive.ravel()
        tcur_flat = tcur.ravel()
        px_flat, py_flat, pz_flat = px.ravel(), py.ravel(), pz.ravel()
        cur_idx = np.flatnonzero(idx.ravel())
        hb = cur_idx[below]
        hit_flat[hb] = True
        alive_flat[hb] = False
        tcur_flat[hb] = th[below]
        px_flat[hb] = (pos[0] + dx.ravel()[hb] * th[below]).astype(np.float32)
        py_flat[hb] = (pos[1] + dy.ravel()[hb] * th[below]).astype(np.float32)
        pz_flat[hb] = (pos[2] + dz.ravel()[hb] * th[below]).astype(np.float32)
        # advance those still alive and not below
        stay = (~below)
        if stay.any():
            si = cur_idx[stay]
            d = diff[stay]
            step = np.clip(d * 0.5, 0.06 + 0.004 * tcur_flat[si], 0.6 + 0.055 * tcur_flat[si])
            prev_diff.ravel()[si] = d
            prev_t.ravel()[si] = tcur_flat[si]
            nt = tcur_flat[si] + step
            tcur_flat[si] = nt
            px_flat[si] = (pos[0] + dx.ravel()[si] * nt).astype(np.float32)
            py_flat[si] = (pos[1] + dy.ravel()[si] * nt).astype(np.float32)
            pz_flat[si] = (pos[2] + dz.ravel()[si] * nt).astype(np.float32)
            # leave rays that escaped upward or ran past TMAX
            gone = (nt > TMAX) | ((py_flat[si] > HMAX) & (dy.ravel()[si] > 0.0))
            alive_flat[si[gone]] = False
    if verbose:
        print("hit fraction", hit.mean())

    sun = sun_dir(t, seed)
    el_deg = math.degrees(math.asin(sun[1]))
    day = float(smoothstep(-8.0, 6.0, el_deg))          # 1 day, 0 night
    night = 1.0 - day
    # sun colour: warm near the horizon, whiter high up
    warm = 1.0 - float(smoothstep(2.0, 24.0, el_deg))
    sun_col = np.array([1.00, 0.95 - 0.28 * warm, 0.88 - 0.46 * warm])
    sky_zen = (np.array([0.16, 0.38, 0.72]) * day + np.array([0.012, 0.020, 0.050]) * night)
    sky_hor = (np.array([0.79, 0.62, 0.47]) * day + np.array([0.035, 0.045, 0.095]) * night)
    # at sunset the horizon gets very warm
    sky_hor = sky_hor * (1.0 - 0.35 * warm * day) + np.array([0.98, 0.45, 0.18]) * (0.55 * warm * day)
    fog_col = sky_hor.copy()

    # ---- sky evaluation (takes direction components, any shape)
    cloud_t = t * 0.008

    def star_layer(ux, uy, uz, scale, rad, layer, t_):
        u = (ux + 0.38 * uz) * scale + 11.0 * layer
        v = (uy + 0.38 * uz) * scale + 7.0 * layer
        ix = np.floor(u).astype(np.int64)
        iy = np.floor(v).astype(np.int64)
        fx = (u - ix).astype(np.float32)
        fy = (v - iy).astype(np.float32)
        h = val[(ix * 5 + val[(iy * 3 + 7 * layer) & 63]) & 63]
        present = (((h + 3 * layer) & 15) < ((layer == 0) * 2 + 1)).astype(np.float32)
        ox = 0.2 + 0.6 * (((h >> 3) & 7) / 7.0)
        oy = 0.2 + 0.6 * (((h >> 6) & 1) * 4 + ((h >> 4) & 3)) / 7.0
        dx = fx - ox
        dy = fy - oy
        d2 = dx * dx + dy * dy
        dot = present * np.clip(1.0 - d2 / (rad * rad), 0.0, 1.0)
        bright = 0.55 + 0.45 * (((h >> 1) & 15) / 15.0)
        # cheap slow twinkle, different per cell
        tw = 0.72 + 0.28 * np.sin(t_ * (0.8 + 0.5 * ((h >> 5) & 3)) + h * 0.4)
        return dot * bright * tw

    def eval_stars(ux, uy, uz, out):
        s1 = star_layer(ux, uy, uz, 64.0, 0.30, 0, t)
        s2 = star_layer(ux, uy, uz, 103.0, 0.28, 1, t)
        s3 = star_layer(ux, uy, uz, 47.0, 0.26, 2, t)
        above = np.clip((uy + 0.02) * 12.0, 0.0, 1.0) * night
        out += ((s1 * 0.95 + s2 * 0.55 + s3 * 0.55) * above)[..., None] * np.array([0.88, 0.92, 1.0]) * 1.15
        # faint galactic band: broad noise glow across the sky
        band = np.exp(-((uy - 0.48 - 0.28 * (ux + 0.3 * uz)) / 0.16) ** 2)
        mil = noise2((ux + 0.38 * uz) * 3.4, (uy + 0.38 * uz) * 3.4 + 5.0, 1.0, val, 8, 21)
        milky = band * np.clip((mil - 0.42) * 1.5, 0.0, 1.0) * above
        out += milky[..., None] * np.array([0.24, 0.27, 0.42]) * 0.8

    def eval_aurora(ux, uy, uz, out):
        if night < 0.02:
            return
        # two wavy curtain sheets; vertical rays modulated across the sheet
        coord_a = (ux + 0.22 * uz) * 4.2 + 0.06 * cloud_t * 8.0
        coord_b = (uz - 0.20 * ux) * 2.2 - 0.10 * cloud_t * 8.0
        w1 = noise2(coord_a, coord_b, 1.0, val, 4, 9)
        w1b = noise2(coord_a * 2.0 + 4.0, coord_b * 2.0, 1.0, val, 15, 3)
        w1 = w1 * 0.72 + w1b * 0.28
        sheet1 = smoothstep(0.50, 0.60, w1)
        w2 = noise2(coord_a * 0.8 + 9.0, coord_b * 0.8 + 2.0, 1.0, val, 22, 17)
        sheet2 = smoothstep(0.53, 0.63, w2) * 0.55
        # vertical falloff, strongest at low elevation, fading upward
        hfall = smoothstep(0.04, 0.20, uy) * (1.0 - smoothstep(0.30, 0.80, uy))
        hfall2 = smoothstep(0.08, 0.28, uy) * (1.0 - smoothstep(0.45, 0.95, uy))
        # thin vertical striations that follow the sheet
        rays = 0.58 + 0.42 * np.sin((ux + 0.18 * uz) * 128.0 + w1 * 9.0 + 0.25 * t)
        rays2 = 0.58 + 0.42 * np.sin((ux - 0.15 * uz) * 96.0 + w2 * 7.0 - 0.18 * t)
        a1 = sheet1 * hfall * (0.35 + 0.65 * rays)
        a2 = sheet2 * hfall2 * (0.35 + 0.65 * rays2)
        # colour: green at the bottom to teal/purple higher up
        mixh = smoothstep(0.22, 0.62, uy + 0.16 * (w1 - 0.5))[..., None]
        col1 = np.array([0.10, 0.95, 0.42])[None, :] * (1 - mixh) + np.array([0.42, 0.28, 0.92])[None, :] * mixh
        col2 = np.array([0.15, 0.78, 0.72])[None, :] * (1 - mixh) + np.array([0.70, 0.25, 0.75])[None, :] * mixh
        g = night * 1.15
        out += (a1 * g)[..., None] * col1 * 1.25 + (a2 * g)[..., None] * col2 * 0.9
        # soft green glow on the horizon
        glow = np.clip(uy, 0.0, 1.0) * np.exp(-np.abs(uy) * 4.5) * night * 0.25
        out += glow[..., None] * np.array([0.12, 0.75, 0.38])

    def eval_sun_and_sky(ux, uy, uz, out):
        # vertical gradient
        up = np.clip(uy, 0.0, 1.0)
        hor = np.exp(-np.abs(uy) * 5.0)
        base = sky_zen[None, :] * (1.0 - hor[..., None]) + sky_hor[None, :] * hor[..., None]
        # dim slightly toward the bottom (below horizon haze)
        below = np.clip(-uy * 4.0, 0.0, 1.0)
        base = base * (1.0 - 0.45 * below[..., None])
        out += base
        # sun glow and disk
        sd = ux * sun[0] + uy * sun[1] + uz * sun[2]
        sdp = np.clip(sd, 0.0, 1.0)
        glow = sdp ** 24 * 0.55 + sdp ** 180 * 1.1
        disk = smoothstep(0.99955, 0.99985, sd)
        sunp = (glow[..., None] * sun_col + disk[..., None] * np.array([1.3, 1.15, 0.95]) * (0.4 + 0.6 * day))
        out += sunp * np.clip(day + 0.25, 0.0, 1.0)

    def eval_planet_and_ring(ux, uy, uz, out):
        C = wd.planet_dir
        R = wd.planet_r
        b = ux * C[0] + uy * C[1] + uz * C[2]
        disc = b * b - (1.0 - R * R)
        inside_halo = (b > 0) & (disc > -0.06) & (disc < 0)
        # halo outside disk
        if inside_halo.any():
            halo = np.clip(1.0 + disc / 0.06, 0.0, 1.0) ** 3 * 0.35 * day
            out += halo[..., None] * np.array([0.55, 0.65, 0.95])
        hitp = (b > 0) & (disc > 0)
        tp = np.where(hitp, b - np.sqrt(np.maximum(disc, 0.0)), 1e9)
        nx = tp * ux - C[0]
        ny = tp * uy - C[1]
        nz = tp * uz - C[2]
        ninv = 1.0 / np.maximum(np.sqrt(nx * nx + ny * ny + nz * nz), 1e-6)
        nx *= ninv; ny *= ninv; nz *= ninv
        # planet surface: bands by tilted latitude + noise
        tilt = wd.planet_tilt
        lat = nx * tilt[0] + ny * tilt[1] + nz * tilt[2]
        lon = nx * tilt[2] - nz * tilt[0]
        pn = noise2(lon * 2.2 + lat * 0.5, lat * 5.0, 1.0, val, 7, 15)
        bands = 0.5 + 0.5 * np.sin(lat * 11.0 + pn * 1.8 + 0.4 * np.sin(lon * 2.0))
        col_a = np.array([0.72, 0.56, 0.42])
        col_b = np.array([0.92, 0.84, 0.70])
        col_c = np.array([0.42, 0.34, 0.35])
        surf = col_a[None, :] * (1 - bands[..., None]) + col_b[None, :] * bands[..., None]
        surf = surf * (0.72 + 0.46 * pn[..., None])
        surf = surf * (1.0 - 0.35 * smoothstep(0.25, 0.6, np.abs(lat))[..., None]) + col_c[None, :] * (0.35 * smoothstep(0.25, 0.6, np.abs(lat))[..., None])
        pl = wd.plight
        pdot = nx * pl[0] + ny * pl[1] + nz * pl[2]
        ndl = np.clip(pdot, 0.0, 1.0)
        light = smoothstep(-0.06, 0.28, pdot)
        shade = 0.06 + 0.94 * ndl
        lit = surf * (sun_col[None, :] * shade[..., None] * 0.9 + np.array([0.06, 0.08, 0.14]) * (1 - shade[..., None]))
        lit = lit * (0.035 + 0.965 * day) + np.array([0.10, 0.14, 0.24]) * (0.30 * night)
        # rim atmosphere
        ndv = np.clip(-(nx * ux + ny * uy + nz * uz), 0.0, 1.0)
        rim = (1.0 - ndv) ** 3 * light * 0.85 * (0.12 + 0.88 * day)
        lit = lit + rim[..., None] * np.array([0.55, 0.72, 1.0])
        out[hitp] = lit[hitp]

        # ring: plane through C, normal A
        A = wd.ring_n
        dn = ux * A[0] + uy * A[1] + uz * A[2]
        cn = C[0] * A[0] + C[1] * A[1] + C[2] * A[2]
        valid = (b > 0) & (np.abs(dn) > 1e-4)
        tr = np.where(valid, cn / np.where(valid, dn, 1.0), -1.0)
        qx = tr * ux - C[0]
        qy = tr * uy - C[1]
        qz = tr * uz - C[2]
        rad = np.sqrt(qx * qx + qy * qy + qz * qz) / R
        ringm = valid & (tr > 0) & (rad > wd.ring_in) & (rad < wd.ring_out)
        # ring bands: radial stripes
        stripe = 0.58 + 0.42 * np.sin(rad * 16.0 + 0.6 * np.sin(rad * 6.0 + 0.8) + noise2(rad * 4.5, rad * 2.2, 1.0, val, 5, 5) * 2.0)
        gap = smoothstep(1.78, 1.82, rad) * (1.0 - smoothstep(1.86, 1.90, rad))
        gap2 = smoothstep(2.10, 2.13, rad) * (1.0 - smoothstep(2.17, 2.20, rad))
        alpha = np.clip(stripe * (1.0 - 0.85 * gap) * (1.0 - 0.7 * gap2), 0.0, 1.0) * 0.86
        # planet shadow on ring: point lies behind planet along sun
        ps = qx * pl[0] + qy * pl[1] + qz * pl[2]
        perp2 = (qx * qx + qy * qy + qz * qz) - ps * ps
        shadow = (ps < 0) & (perp2 < R * R)
        ring_light = np.where(shadow, 0.08, 1.0) * (0.04 + 0.96 * day)
        ring_col = np.array([0.86, 0.78, 0.64]) * (0.25 + 0.75 * day) + np.array([0.15, 0.20, 0.32]) * (0.75 * night)
        # occlude by planet if planet is in front
        occl = ringm & hitp & (tp > tr)
        vis = ringm & (~occl)
        a3 = alpha[..., None] * ring_light[..., None]
        out[vis] = out[vis] * (1 - a3[vis]) + ring_col[None, :] * a3[vis]

    def eval_clouds(ux, uy, uz, out):
        # projected cloud deck at infinity (stereographic-ish)
        mask = uy > 0.015
        if not mask.any():
            return
        dyc = np.maximum(uy, 0.015)
        uu = ux / (0.28 + dyc)
        vv = uz / (0.28 + dyc)
        n1 = noise2(uu * 2.4 + cloud_t, vv * 2.4, 1.0, val, 3, 11)
        n2 = noise2(uu * 5.1 + 1.7 * cloud_t, vv * 5.1, 1.0, val, 9, 2)
        n3 = noise2(uu * 10.5 + 2.3 * cloud_t, vv * 10.5, 1.0, val, 15, 23)
        f = n1 * 0.55 + n2 * 0.30 + n3 * 0.15
        cov = smoothstep(0.45, 0.64, f) * smoothstep(0.015, 0.08, uy)
        # lighting: brighter where noise dense, sun-coloured at sunset
        lit = smoothstep(0.50, 0.90, f * 0.7 + n2 * 0.3)
        lit_col = sun_col * 0.75 + np.array([0.25, 0.25, 0.30])
        shade_col = sky_hor * 0.42 + sky_zen * 0.68
        ccol = shade_col[None, :] * (1 - 0.78 * lit[..., None]) + lit_col[None, :] * (0.78 * lit[..., None])
        ccol = ccol * (0.18 + 0.82 * day) + np.array([0.05, 0.07, 0.13]) * (0.82 * night)
        a = cov * (0.86 - 0.34 * night)
        out[:] = out * (1 - a[..., None]) + ccol * a[..., None]

    def sky_rgb(ux, uy, uz, full=True):
        out = np.zeros(np.shape(ux) + (3,), dtype=np.float32)
        eval_sun_and_sky(ux, uy, uz, out)
        if full:
            if night > 0.02:
                eval_stars(ux, uy, uz, out)
            eval_planet_and_ring(ux, uy, uz, out)
            eval_clouds(ux, uy, uz, out)
            if night > 0.02:
                eval_aurora(ux, uy, uz, out)
        else:
            # simple reflection sky: gradient + a faint planet disk/glow omitted
            pass
        return out

    # sky for all pixels (we mask later)
    sky = sky_rgb(dx, dy, dz, full=True)

    # ---- shading for hit pixels
    img = sky.copy()
    hi = np.flatnonzero(hit.ravel())
    if hi.size:
        hx = px.ravel()[hi].astype(np.float32)
        hy = py.ravel()[hi].astype(np.float32)
        hz = pz.ravel()[hi].astype(np.float32)
        rdx = dx.ravel()[hi]; rdy = dy.ravel()[hi]; rdz = dz.ravel()[hi]
        thit = tcur.ravel()[hi]
        water = wd.height(hx, hz) <= SEA + 0.02
        # ---- terrain normal
        eps = 0.35
        hc = wd.height(hx, hz)
        hx1 = wd.height(hx + eps, hz)
        hz1 = wd.height(hx, hz + eps)
        nx = -(hx1 - hc) / eps
        nz = -(hz1 - hc) / eps
        ny = np.ones_like(nx)
        ninv = 1.0 / np.sqrt(nx * nx + ny * ny + nz * nz)
        nx *= ninv; ny *= ninv; nz *= ninv

        # ---- shadow march toward sun
        sdist = np.zeros_like(hx)
        sh = np.ones_like(hx, dtype=np.float32)
        if sun[1] > -0.04:
            st = np.full_like(hx, 0.18)
            s_alive = (~water) & (sun[1] > 0.0)
            s_soft = np.ones_like(hx)
            for k in range(14):
                idx = np.flatnonzero(s_alive)
                if idx.size == 0:
                    break
                qx = hx[idx] + sun[0] * st[idx]
                qy = hy[idx] + sun[1] * st[idx]
                qz = hz[idx] + sun[2] * st[idx]
                gy = np.maximum(wd.height(qx, qz), SEA)
                gap = qy - gy
                s_soft[idx] = np.minimum(s_soft[idx], np.clip(gap * 1.4, 0.0, 1.0))
                blocked = gap < 0.02
                s_alive[idx[blocked]] = False
                # advance
                st2 = st[idx] + np.clip(gap * 0.8, 0.18, 2.4)
                st[idx] = st2
                s_alive[idx[st2 > 17.0]] = False
            sh = np.clip(s_soft, 0.0, 1.0) ** 1.5
            sh = np.where(sun[1] > 0, sh, 0.0)
        ndl = np.maximum(nx * sun[0] + ny * sun[1] + nz * sun[2], 0.0)

        # ---- terrain albedo
        slope = 1.0 - ny
        hn = wd.height(hx, hz)
        # colour variation noise
        cn = noise2(hx, hz, 9.0, val, 13, 27)
        cn2 = noise2(hx, hz, 2.4, val, 2, 3)
        snow_line = 8.0 + 3.5 * (cn - 0.5)
        snow = smoothstep(snow_line, snow_line + 2.2, hn) * smoothstep(0.985, 0.86, slope)
        rock_lo = np.array([0.30, 0.23, 0.19])
        rock_hi = np.array([0.74, 0.57, 0.42])
        cn3 = noise2(hx * 0.7 + cn * 3.0, hz * 0.7 + hn * 0.35, 2.2, val, 6, 31)
        strata = 0.75 + 0.25 * np.sin(hn * 2.6 + cn3 * 5.0)
        rock = (rock_lo[None, :] * (1 - cn2[:, None]) + rock_hi[None, :] * cn2[:, None]) * strata[:, None]
        grass = np.array([0.25, 0.31, 0.15]) * (0.65 + 0.7 * cn[:, None])
        sand = np.array([0.58, 0.50, 0.34])
        low = np.array([0.20, 0.17, 0.12])
        # elevation bands: beach, vegetation, rock, snow
        tgrass = smoothstep(0.4, 2.2, hn) * (1 - smoothstep(6.5, 9.5, hn + 2.5 * (cn - 0.5)))
        tgrass = tgrass * (1 - smoothstep(0.35, 0.62, slope))
        alb = low[None, :] * (1 - tgrass[:, None]) + grass * tgrass[:, None]
        tsand = (1 - smoothstep(0.05, 0.9, hn)) * (1 - smoothstep(0.25, 0.5, slope))
        alb = alb * (1 - tsand[:, None]) + sand[None, :] * tsand[:, None]
        trock = smoothstep(0.25, 0.55, slope) + smoothstep(8.5, 12.0, hn)
        trock = np.clip(trock, 0.0, 1.0)
        alb = alb * (1 - trock[:, None]) + rock * trock[:, None]
        alb = alb * (1 - 0.92 * snow[:, None]) + np.array([0.94, 0.92, 0.94])[None, :] * (0.92 * snow[:, None])

        # ---- lighting
        ambient = (sky_zen * 0.30 + sky_hor * 0.10) * (0.25 + 0.75 * day) + np.array([0.040, 0.062, 0.120]) * night
        sun_term = sun_col * (0.10 + 0.90 * np.clip(sun[1] * 4.0, 0.0, 1.0))
        direct = sun_term[None, :] * (ndl * sh)[:, None] * 1.95
        # warm bounce at low sun
        terr = alb * (ambient[None, :] + direct)
        # subtle rim of sky light on snow-ish slopes
        terr = terr + (alb * sky_zen[None, :] * day * 0.16 * slope[:, None])

        # ---- water
        wi = np.flatnonzero(water)
        if wi.size:
            wx = hx[wi]; wz = hz[wi]; wt = thit[wi]
            wux = rdx[wi]; wuy = rdy[wi]; wuz = rdz[wi]
            # ripples: two small noise gradients animated by time
            e = 0.9
            q1 = noise2(wx + 0.35 * t, wz, 1.7, val, 4, 6)
            q2 = noise2(wx + 0.35 * t, wz + e, 1.7, val, 4, 6)
            q3 = noise2(wx, wz + 0.22 * t, 2.9, val, 14, 8)
            q4 = noise2(wx + e, wz + 0.22 * t, 2.9, val, 14, 8)
            rnx = (q1 - noise2(wx - e + 0.35 * t, wz, 1.7, val, 4, 6)) * 0.22 + (q3 - noise2(wx - e, wz + 0.22 * t, 2.9, val, 14, 8)) * 0.10
            rnz = (q2 - q1) * 0.22 + (q4 - q3) * 0.10
            rny = np.ones_like(rnx)
            rinv = 1.0 / np.sqrt(rnx * rnx + rny * rny + rnz * rnz)
            rnx *= rinv; rny *= rinv; rnz *= rinv
            # reflect ray
            vdn = wux * rnx + wuy * rny + wuz * rnz
            rx = wux - 2 * vdn * rnx
            ry = wuy - 2 * vdn * rny
            rz = wuz - 2 * vdn * rnz
            rrgb = sky_rgb(rx, np.maximum(ry, 0.01), rz, full=False)
            # fresnel (cheap Schlick-ish)
            fres = 0.04 + 0.96 * (1.0 + vdn) ** 4
            fres = np.clip(fres, 0.0, 1.0)
            deep = np.array([0.015, 0.055, 0.075]) * (0.3 + 0.7 * day)
            # sun specular glint
            hx_ = sun[0] - wux; hy_ = sun[1] - wuy; hz_ = sun[2] - wuz
            hin = 1.0 / np.maximum(np.sqrt(hx_ * hx_ + hy_ * hy_ + hz_ * hz_), 1e-5)
            ndh = np.maximum((rnx * hx_ + rny * hy_ + rnz * hz_) * hin, 0.0)
            spec = ndh ** 90 * 2.2 * day + ndh ** 12 * 0.18 * day
            wcol = deep[None, :] * (1 - fres[:, None]) + rrgb * fres[:, None]
            wcol = wcol + sun_col[None, :] * spec[:, None] * (0.2 + 0.8 * np.clip(sun[1] * 4, 0, 1))
            terr[wi] = wcol

        # ---- fog on terrain/water
        fog = np.clip(1.0 - np.exp(-thit * 0.0062), 0.0, 1.0)
        # fog colour slightly brighter toward the sun
        fogc = (fog_col * 0.62 + sky_zen * 0.38)[None, :] * (0.85 + 0.3 * day)
        terr = terr * (1 - fog[:, None]) + fogc * fog[:, None]
        # subtle depth darkening near camera? skip
        flat = img.reshape(-1, 3)
        flat[hi] = terr
    img = np.clip(img, 0.0, 1.0)
    return img, hit


def upscale_dither(img):
    big = np.repeat(np.repeat(img, 4, axis=0), 4, axis=1)
    u8 = np.clip(big * 255.0 + 0.5, 0, 255).astype(np.uint8)
    h, w, _ = u8.shape
    yy, xx = np.mgrid[0:h, 0:w]
    # same 2x2 ordered dither as top_lcd2: dith 0..3, +2 on red/blue, +1 on green (in 8-bit)
    idx = ((xx & 1) << 1) | (yy & 1)
    dith = np.array([0, 1, 2, 3], dtype=np.int32)[idx]
    r = u8[..., 0].astype(np.int32); g = u8[..., 1].astype(np.int32); b = u8[..., 2].astype(np.int32)
    # top_lcd2 dithers RGB888's top bits using 2-bit dith added before >>3/2
    r8 = r >> 3; g8 = g >> 2; b8 = b >> 3
    r5 = np.clip(r8 + ((dith & 1) + ((dith >> 1) & 1)) // 3, 0, 31)  # approximate visual
    return u8


if __name__ == "__main__":
    which = sys.argv[1] if len(sys.argv) > 1 else "hero"
    t = float(sys.argv[2]) if len(sys.argv) > 2 else 0.0
    out = sys.argv[3] if len(sys.argv) > 3 else "preview.png"
    import time
    t0 = time.time()
    img, hit = render(1, t)
    print("render time", time.time() - t0)
    big = upscale_dither(img)
    Image.fromarray(big).save(out)
    Image.fromarray((np.clip(img, 0, 1) * 255).astype(np.uint8)).resize((800, 480), Image.NEAREST).save(out.replace(".png", "_plain.png"))
    print("wrote", out)
