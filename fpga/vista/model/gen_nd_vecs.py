"""Test vectors for src/vsp_nd.v (ray generator + normalise / square root / divide unit).

  sim/nd_rays.mem   24000 lines {dx[15:0], dy[15:0], dz[15:0]}: vista.ray_dirs of two poses
  sim/nd_req.mem    coprocessor requests {kind[3:0], a[35:0], b[35:0], y[17:0], q0, q1, q2 (18 each)}
  sim/nd_meta.vh    camera bases and counts
"""
import math, os, random, sys
HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
import numpy as np
import vista, vista_fixed
from vsp import C_NORM, C_SQRT, C_DIV3, C_DIVG, C_DIVG8, DIV3_K

M18, M36 = (1 << 18) - 1, (1 << 36) - 1


def expect(kind, a, b, y):
    if kind == C_NORM:
        ln = max(math.isqrt(a * a + y * y + b * b), 1)
        return [max(-32767, min(32767, (c * 32768) // ln)) for c in (a, y, b)]
    if kind == C_SQRT:
        return [math.isqrt(max(a, 0)), 0, 0]
    if kind == C_DIV3:
        return [(a * c) // b for c in DIV3_K]
    n = a * 256 if kind == C_DIVG8 else a
    return [n // b, 0, 0]


def requests(rng):
    out = []
    add = lambda k, a, b, y=0: out.append((k, a, b, y, expect(k, a, b, y)))
    # NORM
    for v in [(0, 0, 0), (1, 0, 0), (0, 1, 0), (0, 0, -1), (131071, 131071, 131071), (-131071, -131071, -131071),
              (131071, 0, 0), (0, -131071, 0), (3, 4, 0), (-3, 256, 7), (1, 1, 1), (-1, -1, -1), (32767, 1, -32767)]:
        add(C_NORM, v[0], v[2], v[1])
    for i in range(3000):
        if i % 3 == 0:
            v = [rng.randint(-64, 64), 256, rng.randint(-64, 64)]
        elif i % 3 == 1:
            v = [rng.randint(-131071, 131071) for _ in range(3)]
        else:
            s = rng.choice([4, 40, 400, 4000, 40000])
            v = [rng.randint(-s, s) for _ in range(3)]
        add(C_NORM, v[0], v[2], v[1])
    # SQRT
    # (the answer is an 18-bit signed number: radicands below 2^34)
    for a in [0, 1, 2, 3, 4, 15, 16, 17, (1 << 34) - 1, 131071 ** 2, 131071 ** 2 - 1, 131070 ** 2, -1, -12345]:
        add(C_SQRT, a, 0)
    for i in range(3000):
        r = rng.randint(0, 131071)
        add(C_SQRT, min(max(r * r + rng.choice([-1, 0, 1, rng.randint(0, 2 * r)]), 0), (1 << 34) - 1), 0)
    # DIV3
    for i in range(3000):
        n = rng.randint(-32767, 32767) if i % 4 else rng.choice([-32767, 32767, 0, 1, -1])
        den = rng.randint(9176, 41944) if i % 5 else rng.choice([9176, 41944, 9178])
        add(C_DIV3, n, den)
    for i in range(500):
        den = rng.randint(1, 262143)
        lim = min(131071, ((1 << 17) * den) // 2688 - 1)
        add(C_DIV3, rng.randint(-lim, lim) if lim > 0 else 0, den)
    # DIVG / DIVG8
    for kind in (C_DIVG, C_DIVG8):
        for i in range(3000):
            den = rng.randint(1, (1 << 27) - 1) if i % 3 else rng.randint(1, 70000)
            qmax = (1 << 17) - 1
            q = rng.randint(-qmax, qmax)
            r = rng.choice([0, 0, den - 1, rng.randint(0, den - 1)])
            n = q * den + r
            sc = 256 if kind == C_DIVG8 else 1
            a = n // sc if kind == C_DIVG8 else n
            if abs(a * sc) >= (1 << 35) or abs((a * sc) // den) > qmax:
                a = rng.randint(-1000, 1000)
            add(kind, a, den)
    rng.shuffle(out)
    return out


def main():
    rng = random.Random(0x4E44)
    sim = os.path.join(ROOT, 'sim')
    poses = [vista_fixed.pose_for_frame(vista.World(1), 0), vista_fixed.pose_for_frame(vista.World(5), 2000)]
    meta = []
    rays = []
    for i, pose in enumerate(poses):
        f, r, u = vista.basis_from_pose(pose['yaw'] & 65535, pose['pitch'] & 65535, pose['roll'] & 65535)
        for name, v in (('F', f), ('R', r), ('U', u)):
            for c, comp in zip('XYZ', v):
                meta.append(f"localparam signed [15:0] B{i}_{name}{c} = {'-' if comp < 0 else ''}16'sd{abs(int(comp))};")
        dx, dy, dz = vista.ray_dirs(pose)
        for a, b, c in zip(dx.tolist(), dy.tolist(), dz.tolist()):
            rays.append(f'{((a & 0xFFFF) << 32) | ((b & 0xFFFF) << 16) | (c & 0xFFFF):012X}')
    with open(os.path.join(sim, 'nd_rays.mem'), 'w', newline='\n') as fh:
        fh.write('\n'.join(rays) + '\n')
    reqs = requests(rng)
    with open(os.path.join(sim, 'nd_req.mem'), 'w', newline='\n') as fh:
        for k, a, b, y, q in reqs:
            w = k
            w = (w << 36) | (a & M36)
            w = (w << 36) | (b & M36)
            for v in (y, q[0], q[1], q[2]):
                assert -(1 << 17) <= v < (1 << 17), (k, a, b, y, q)
                w = (w << 18) | (v & M18)
            fh.write(f'{w:037X}\n')
    meta.append(f'localparam integer NREQ = {len(reqs)};')
    with open(os.path.join(sim, 'nd_meta.vh'), 'w', newline='\n') as fh:
        fh.write('\n'.join(meta) + '\n')
    print('rays', len(rays), 'requests', len(reqs))


if __name__ == '__main__':
    main()
