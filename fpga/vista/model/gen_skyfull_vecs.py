"""Generate full-sky (sky_full) test vectors for Step 3d.

Four environment configurations sampled from the reference model (seed 1):
  cfg 0: t=0 s  (day=256, night=0)    frame 0     planet/ring + clouds
  cfg 1: t=30 s (day=0,   night=256)  frame 900/931  stars + planet/ring + clouds + aurora
  cfg 2: t=18 s (day=160, night=96)   frame 540   stars + planet/ring + clouds + aurora
  cfg 3: t=74 s (day=221, night=35)   frame 2220  faint stars + aurora, no planet/clouds? (all layers)
Writes sim/skyfull_meta.vh and sim/skyfull_vecs.mem (96-bit records):
  {2'b0, cfg[1:0], frame[15:0], ux[15:0], uy[15:0], uz[15:0], rgb[23:0]}
at bit positions [95:94]=cfg, [93:78]=frame, [77:62]=ux, [61:46]=uy, [45:30]=uz,
[29:6]=rgb.
"""
import os, random, sys
HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
import numpy as np, vista

CFGS = [
    (0.0, 0),
    (30.0, 900),
    (18.0, 540),
    (74.0, 2220),
]

def s16(v):
    v = int(v) & 0xFFFF
    return v if v < 32768 else v - 65536

def main():
    # collect directions from the actual sky pixels of each frame (using the model),
    # plus random normalized directions and edge cases.
    rng = random.Random(0x3D5EED)
    cfgs_env = [vista.scene_env(t, 1) for t, _ in CFGS]
    frames = [f for _, f in CFGS]

    # precompute full sky images to pick actual sky directions and expected colours
    sky_dirs = []
    for ci, (t, frame) in enumerate(CFGS):
        wd = vista.World(1)
        pose = vista.pose_for_shot(wd, t)
        dx, dy, dz = vista.ray_dirs(pose)
        cam = pose['pos_q88']
        hit, tt, px, py, pz, hy, water = vista.march_primary(wd, cam, dx, dy, dz)
        idx = np.flatnonzero(~hit)
        sky_dirs.append((dx, dy, dz, idx))

    records = []
    # cfg 0: sample every 3rd sky pixel + random
    for ci, (t, frame) in enumerate(CFGS):
        env = cfgs_env[ci]
        dx, dy, dz, idx = sky_dirs[ci]
        step = 3 if ci == 0 else (7 if ci == 1 else 9)
        pick = idx[::step]
        ux = dx[pick]; uy = dy[pick]; uz = dz[pick]
        # split cfg1 across two frame phases to exercise twinkle/aurora/cloud phases
        if ci == 1:
            for fno, sel in ((frame, slice(0, len(pick)//2)), (frame + 31, slice(len(pick)//2, None))):
                fx, fy, fz = ux[sel], uy[sel], uz[sel]
                out = vista.sky_full(fx, fy, fz, env, fno, vista.World(1))
                out = np.clip(out, 0, 255).astype(np.int64).reshape(-1, 3)
                for j in range(len(fx)):
                    records.append((ci, fno, int(fx[j]), int(fy[j]), int(fz[j]),
                                    (int(out[j,0])<<16)|(int(out[j,1])<<8)|int(out[j,2])))
        else:
            out = vista.sky_full(ux, uy, uz, env, frame, vista.World(1))
            out = np.clip(out, 0, 255).astype(np.int64).reshape(-1, 3)
            for j in range(len(ux)):
                records.append((ci, frame, int(ux[j]), int(uy[j]), int(uz[j]),
                                (int(out[j,0])<<16)|(int(out[j,1])<<8)|int(out[j,2])))
        # extra random + directed vectors per config
        extra = []
        for k in range(220):
            if k < 40:
                # around planet centre (call it dir C± small)
                p = np.array([vista.Hero.C[0] + rng.randint(-3000, 3000),
                              vista.Hero.C[1] + rng.randint(-3000, 3000),
                              vista.Hero.C[2] + rng.randint(-3000, 3000)], dtype=np.int64)
                a, b, c = vista.norm_q15(p[0], p[1], p[2])
            elif k < 80:
                # around vertical / horizon for clouds/aurora/stars
                uy_ = rng.randint(-32767, 32767)
                ang = rng.uniform(0, 2*np.pi)
                mag = int(np.sqrt(max(0, 32767*32767 - uy_*uy_)))
                a = int(mag * np.cos(ang)); c = int(mag * np.sin(ang)); b = uy_
            else:
                a, b, c = vista.norm_q15(rng.randint(-32767, 32767), rng.randint(-32767, 32767), rng.randint(-32767, 32767))
            extra.append((int(a), int(b), int(c)))
        for fno in ([frame] if ci != 1 else [frame, frame + 31]):
            for i in range(0, len(extra), 2 if ci != 1 else 4):
                a, b, c = extra[i]
                out0 = vista.sky_full(np.array([a], dtype=np.int64), np.array([b], dtype=np.int64),
                                      np.array([c], dtype=np.int64), env, fno, vista.World(1))
                out = np.asarray(out0).reshape(-1, 3)[0]
                rgb = (max(0,min(255,int(out[0])))<<16)|(max(0,min(255,int(out[1])))<<8)|max(0,min(255,int(out[2])))
                records.append((ci, fno, a, b, c, rgb))

    with open(os.path.join(ROOT, 'sim', 'skyfull_vecs.mem'), 'w', newline='\n') as f:
        for ci, frame, a, b, c, rgb in records:
            w = ((ci & 3) << 94) | ((frame & 0xFFFF) << 78) | ((a & 0xFFFF) << 62) | ((b & 0xFFFF) << 46) | ((c & 0xFFFF) << 30) | ((rgb & 0xFFFFFF) << 6)
            f.write(f"{w:024x}\n")
    with open(os.path.join(ROOT, 'sim', 'skyfull_meta.vh'), 'w', newline='\n') as f:
        f.write('// Generated by model/gen_skyfull_vecs.py\n')
        f.write(f'localparam integer SKYFULL_NN = {len(records)};\n')
        for ci, ((t, frame), env) in enumerate(zip(CFGS, cfgs_env)):
            def sv(v): return ("-16'sd"+str(-int(v))) if int(v)<0 else ("16'sd"+str(int(v)))
            f.write(f"localparam signed [15:0] CF{ci}_SUNX = {sv(env['sun'][0])};\n")
            f.write(f"localparam signed [15:0] CF{ci}_SUNY = {sv(env['sun'][1])};\n")
            f.write(f"localparam signed [15:0] CF{ci}_SUNZ = {sv(env['sun'][2])};\n")
            for nm, key in (('SC','sun_col'),('ZEN','zen'),('HOR','hor')):
                for i, ch in enumerate('RGB'):
                    f.write(f"localparam [7:0] CF{ci}_{nm}_{ch} = 8'd{int(env[key][i])};\n")
            f.write(f"localparam [8:0] CF{ci}_DAY = 9'd{env['day']};\n")
            f.write(f"localparam [8:0] CF{ci}_NIGHT = 9'd{env['night']};\n")
    print('sky_full vectors', len(records))

if __name__ == '__main__':
    main()
