"""Check "seed frame hash" lines (serial log of the board, or FRAME lines of sim/tb_top.v)
against the model with the fixed-point controller.

    python check_frames.py <logfile | ->      lines: "00000001 0000 13419BC3" (hex seed, frame, hash)
    python check_frames.py seed frame [...]    print the model hashes
"""
import re, sys
import vista, vista_fixed

_cache = {}
def model_hash(seed, frame):
    key = (seed, frame)
    if key not in _cache:
        _cache[key] = vista.frame_hash(vista_fixed.render_frame(seed, frame))
    return _cache[key]

if __name__ == '__main__':
    a = sys.argv[1:]
    if len(a) >= 2 and all(re.fullmatch(r'\d+', x) for x in a):
        for seed, frame in zip(a[0::2], a[1::2]):
            print(f'{int(seed):08X} {int(frame):04X} {model_hash(int(seed), int(frame)):08X}')
        sys.exit()
    text = sys.stdin.read() if a[0] == '-' else open(a[0], errors='ignore').read()
    ok = bad = 0
    seen = set()
    for m in re.finditer(r'\b([0-9A-Fa-f]{8}) ([0-9A-Fa-f]{4}) ([0-9A-Fa-f]{8})\b', text):
        seed, frame, h = (int(g, 16) for g in m.groups())
        if (seed, frame, h) in seen:
            continue
        seen.add((seed, frame, h))
        want = model_hash(seed, frame)
        if want == h:
            ok += 1
        else:
            bad += 1
        print(f'seed {seed:08X} frame {frame:5d} hash {h:08X} model {want:08X} {"ok" if want == h else "MISMATCH"}', flush=True)
    print(f'{ok} frames match the model, {bad} do not')
