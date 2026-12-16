"""Test vectors for src/vsp_noise.v: {cfg[3:0], x[19:0], z[19:0], n[7:0]} per line, two seeds."""
import os, random, sys
HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
import vista, vsp

N = 12000
def main():
    rng = random.Random(0x4E5A)
    cfgs = list(range(12)) + [15]
    meta = []
    for seed in (1, 5):
        tab = vsp.Tables(vista, seed)
        lines = []
        edge = [-524288, 524287, 0, -1, 1, 255, 256, 257, -255, -256, -257, 511, 512, 2047, 2048, -2048, 16383, 16384, -16384]
        for i in range(N):
            cfg = cfgs[i % len(cfgs)] if i < 4000 else rng.choice(cfgs)
            if i < 600:
                x, z = rng.choice(edge), rng.choice(edge)
            elif i < 3000:
                x, z = rng.randint(-3000, 3000), rng.randint(-3000, 3000)
            else:
                x, z = rng.randint(-524288, 524287), rng.randint(-524288, 524287)
            if cfg == 15:
                n = tab.val[z & 63]
            else:
                k, ox, oz = vsp.NOISE_CFG[cfg]
                n = tab.noise2(x, z, k, ox, oz)
            assert 0 <= n <= 255
            lines.append(f'{(cfg << 48) | ((x & 0xFFFFF) << 28) | ((z & 0xFFFFF) << 8) | n:013X}')
        with open(os.path.join(ROOT, 'sim', f'nzu_vecs_seed{seed}.mem'), 'w', newline='\n') as f:
            f.write('\n'.join(lines) + '\n')
    with open(os.path.join(ROOT, 'sim', 'nzu_meta.vh'), 'w', newline='\n') as f:
        f.write(f'localparam integer NVEC = {N};\n')
    print('wrote', N, 'vectors per seed')
if __name__ == '__main__':
    main()
