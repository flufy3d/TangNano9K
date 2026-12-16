"""VSP microcode image for VISTA: program layout, per-frame globals and model cross-checks.

    python vsp_prog.py test [seed frame_seconds ...]   compare the emulated microcode with model/vista.py
    python vsp_prog.py stats                            instruction counts per pixel class

Program layout
    0  JMP getpix            reset entry
    2  JMP setup             a GETPIX of thread 0 comes here when a frame setup is pending
    put: PUT, getpix: GETPIX (wait for a pixel), dispatch on the class, sky / land / water code,
    each ending with JMP put; then the frame setup program
The layers live in mc_*.py; each exports GLOBALS (per-frame values) and emit_* functions.
"""
import sys
import numpy as np
import vista
from vsp import *  # noqa: F401,F403
import mc_sky
import mc_setup

LAYER_MODULES = [mc_sky]
for _name in ('mc_stars', 'mc_planet', 'mc_aurora', 'mc_land', 'mc_water'):
    try:
        LAYER_MODULES.append(__import__(_name))
    except ImportError:
        pass
    except Exception as _e:                      # a layer under construction must not break the rest
        print('warning: layer', _name, 'not loaded:', repr(_e), file=sys.stderr)


def all_globals():
    out = {}
    for m in LAYER_MODULES:
        for k, f in m.GLOBALS.items():
            assert k not in out or out[k] is f, 'global defined twice: ' + k
            out[k] = f
    return out


def have(name):
    return any(m.__name__ == name for m in LAYER_MODULES)


def build(setup=None):
    """Assemble the complete microcode image."""
    p = Prog()
    for name in all_globals():
        p.g(name)
    p.JMP('getpix')                 # 0: reset entry
    p.JMP('getpix')                 # 1
    p.JMP('setup')                  # 2: SETUP_ENTRY (taken by GETPIX of thread 0)
    # ------------------------------------------------------------------ pixel loop
    p.label('put')
    p.PUT('col', 'pix')
    p.label('getpix')
    p.GETPIX('cls')
    p.BR('NE', 'cls', p.c(CLS_LAND), 'notland')
    p.JMP('land')
    p.label('notland')
    p.BR('NE', 'cls', p.c(CLS_WATER), 'sky')
    p.JMP('water')
    # ------------------------------------------------------------------ sky pixel
    p.label('sky')
    mc_sky.emit_cloud_req(p, 'dx', 'dy')
    mc_sky.emit_sky_base(p, 'dx', 'dy', 'dz', 'col', 'sb')
    mc_sky.emit_cloud_pre(p, 'dy', 'dz')
    if have('mc_stars'):
        sys.modules['mc_stars'].emit_stars(p, 'dx', 'dy', 'dz', 'col')
    if have('mc_planet'):
        sys.modules['mc_planet'].emit_planet(p, 'dx', 'dy', 'dz', 'col')
    mc_sky.emit_cloud_blend(p, 'dy', 'col')
    if have('mc_aurora'):
        sys.modules['mc_aurora'].emit_aurora(p, 'dx', 'dy', 'dz', 'col')
    p.JMP('put')
    # ------------------------------------------------------------------ land / water pixels
    p.label('land')
    if have('mc_land'):
        sys.modules['mc_land'].emit_land(p, 'col')
    else:
        p.MOV('col', p.cv(255, 0, 255))
    p.JMP('put')
    p.label('water')
    if have('mc_water'):
        sys.modules['mc_water'].emit_water(p, 'col')
    else:
        p.MOV('col', p.cv(0, 255, 255))
    p.JMP('put')
    # ------------------------------------------------------------------ frame setup (thread 0)
    p.label('setup')
    if setup is None:
        mc_setup.emit_setup(p, all_globals())
    else:
        setup(p)
    p.OUT(P_START, p.zero)
    p.JMP('getpix')
    return p


def layer_prog(emit):
    """Program that runs one emitter between GETPIX and PUT('col', 'pix') - for layer tests."""
    p = Prog()
    for name in all_globals():
        p.g(name)
    p.JMP('getpix')
    p.JMP('getpix')
    p.JMP('getpix')
    p.label('put')
    p.PUT('col', 'pix')
    p.label('getpix')
    p.GETPIX('cls')
    emit(p)
    p.JMP('put')
    return p


def run_layer(emu, cls=CLS_SKY, pix=0, d=(0, 0, 0), pos=(0, 0, 0), t=0, **presets):
    """Run a layer_prog for one pixel; presets poke named private registers first (e.g. col=...).

    Returns (r, g, b) of the PUT.
    """
    for name, v in presets.items():
        emu.priv[emu.prog.regs[name]] = s36(int(v))
    r = emu.run_pixel(cls, pix, d, pos, t)
    return r[1:]


def fill_globals(emu, env, frame):
    """Set the per-frame globals straight from the model (what the setup program must produce)."""
    for name, f in all_globals().items():
        emu.shared[emu.prog.glob_idx[name]] = s36(int(f(env, frame)))
    for port, v in zip((P_SUNX, P_SUNY, P_SUNZ), env['sun']):      # the shadow unit's sun vector
        emu.outp[port] = int(v)


# ----------------------------------------------------------------------------- model reference
def model_frame(seed, t_sec, env=None, pose=None, frame=None):
    """Per-pixel march results and the reference image of model/vista.py."""
    wd = vista.World(seed)
    if pose is None:
        pose = vista.pose_for_shot(wd, t_sec)
    if frame is None:
        frame = int(round(t_sec * 30.0))
    if env is None:
        env = vista.scene_env(t_sec, seed)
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
    img = np.clip(img, 0, 255)
    cls = np.where(hit, np.where(water, CLS_WATER, CLS_LAND), CLS_SKY)
    return dict(wd=wd, env=env, frame=frame, pose=pose, cls=cls, d=(dx, dy, dz), p=(px, py, pz), t=t, img=img)


def emu_frame(prog, mf, seed, classes=(CLS_SKY, CLS_LAND, CLS_WATER), step=1, check=True):
    """Shade the pixels of a model frame with the emulator; returns (image, mask, emu)."""
    tab = Tables(vista, seed)
    emu = Emu(prog, tab, check=check)
    fill_globals(emu, mf['env'], mf['frame'])
    n = mf['cls'].size
    out = np.zeros((n, 3), dtype=np.int64)
    mask = np.zeros(n, dtype=bool)
    dx, dy, dz = (v.tolist() for v in mf['d'])
    px, py, pz = (v.tolist() for v in mf['p'])
    tt = mf['t'].tolist()
    cl = mf['cls'].tolist()
    per = {c: [0, 0] for c in (CLS_SKY, CLS_LAND, CLS_WATER)}
    for i in range(0, n, step):
        c = cl[i]
        if c not in classes:
            continue
        pix = ((i // 200) << 8) | (i % 200)
        before = emu.count
        r = emu.run_pixel(c, pix, (dx[i], dy[i], dz[i]), (px[i], py[i], pz[i]), tt[i])
        per[c][0] += 1
        per[c][1] += emu.count - before
        assert r is not None and r[0] == pix
        out[i] = r[1:]
        mask[i] = True
    emu.per_class = per
    return out, mask, emu


def compare(seed, t_sec, classes=(CLS_SKY, CLS_LAND, CLS_WATER), step=1, prog=None, verbose=True):
    prog = prog or build()
    mf = model_frame(seed, t_sec)
    out, mask, emu = emu_frame(prog, mf, seed, classes, step)
    bad = np.flatnonzero(mask & (out != mf['img']).any(axis=1))
    names = {CLS_SKY: 'sky', CLS_LAND: 'land', CLS_WATER: 'water'}
    if verbose:
        stat = ' '.join(f'{names[c]}:{v[0]}px/{(v[1] / v[0] if v[0] else 0):.1f}i' for c, v in emu.per_class.items())
        print(f'seed {seed} t {t_sec}: {int(mask.sum())} pixels, {bad.size} mismatches | {stat} | '
              f'warnings {emu.warn}')
        for i in bad[:5]:
            print('   pix', i, 'cls', int(mf['cls'][i]), 'emu', out[i].tolist(), 'model', mf['img'][i].tolist(),
                  'd', [int(v[i]) for v in mf['d']])
    return bad.size, emu


if __name__ == '__main__':
    mode = sys.argv[1] if len(sys.argv) > 1 else 'test'
    if mode == 'test':
        args = [float(a) for a in sys.argv[2:]]
        shots = list(zip(args[0::2], args[1::2])) or [(1, 0.0), (5, 0.0)]
        prog = build()
        print('program words', len(prog.code), 'constants', prog.nconst, 'globals', prog.nglob,
              'registers', len(prog.regs))
        total = 0
        for seed, t in shots:
            n, _ = compare(int(seed), t, prog=prog)
            total += n
        print('TOTAL MISMATCHES', total)
    elif mode == 'list':
        print(build().listing())
