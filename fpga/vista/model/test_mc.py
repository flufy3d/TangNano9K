"""Full-frame regression of the VSP microcode against the model.

    python test_mc.py [fixed] [seed,frame ...]

Runs the setup program for the frame (fixed-point controller, model/vista_fixed.py), shades
every pixel with the emulator and compares with the model image; prints mismatches and the
executed instructions per pixel class.
"""
import sys, time
import numpy as np
import vista, vista_fixed, vsp_prog
from vsp import *  # noqa: F401,F403


def run(prog, seed, frame, classes=(CLS_SKY, CLS_LAND, CLS_WATER), verbose=True):
    wd = vista.World(seed)
    pose = vista_fixed.pose_for_frame(wd, frame)
    env = vista_fixed.env_fixed(frame)
    mf = vsp_prog.model_frame(seed, None, env=env, pose=pose, frame=frame)
    emu = Emu(prog, Tables(vista, seed))
    emu.run_setup(frame, seed)                       # globals come from the microcode itself
    n = mf['cls'].size
    out = np.zeros((n, 3), dtype=np.int64)
    dx, dy, dz = (v.tolist() for v in mf['d'])
    px, py, pz = (v.tolist() for v in mf['p'])
    tt, cl = mf['t'].tolist(), mf['cls'].tolist()
    per = {c: [0, 0, 0] for c in (CLS_SKY, CLS_LAND, CLS_WATER)}
    mask = np.zeros(n, dtype=bool)
    for i in range(n):
        c = cl[i]
        if c not in classes:
            continue
        before = emu.count
        r = emu.run_pixel(c, ((i // 200) << 8) | (i % 200), (dx[i], dy[i], dz[i]), (px[i], py[i], pz[i]), tt[i])
        k = emu.count - before
        per[c][0] += 1; per[c][1] += k; per[c][2] = max(per[c][2], k)
        out[i] = r[1:]
        mask[i] = True
    bad = np.flatnonzero(mask & (out != mf['img']).any(axis=1))
    names = {CLS_SKY: 'sky', CLS_LAND: 'land', CLS_WATER: 'water'}
    total = sum(v[1] for v in per.values())
    if verbose:
        stat = ' '.join(f'{names[c]} {v[0]}px {(v[1] / v[0] if v[0] else 0):.0f}i(max {v[2]})' for c, v in per.items())
        badc = {names[c]: int((mf['cls'][bad] == c).sum()) for c in per}
        print(f'seed {seed} frame {frame:5d}: mismatches {bad.size} {badc} | {stat} | total {total / 1e6:.2f}M instr'
              f' | warn {emu.warn}', flush=True)
        for i in bad[:3]:
            print('     pix', i, 'cls', cl[i], 'emu', out[i].tolist(), 'model', mf['img'][i].tolist())
    img = out.astype(np.uint8).reshape(vista.H_DEF, vista.W_DEF, 3)
    return bad.size, total, img


if __name__ == '__main__':
    args = sys.argv[1:]
    shots = [tuple(int(v) for v in a.split(',')) for a in args] or \
        [(1, 0), (1, 300), (1, 540), (1, 900), (1, 1380), (5, 0), (5, 900), (5, 2220), (2, 0), (3, 0), (7, 150)]
    prog = vsp_prog.build()
    print('program', len(prog.code), 'words; pool constants', prog.nconst, '; globals', prog.nglob, flush=True)
    t0 = time.time()
    tot = 0
    for seed, frame in shots:
        tot += run(prog, seed, frame)[0]
    print('TOTAL MISMATCHES', tot, f'({time.time() - t0:.0f}s)')
