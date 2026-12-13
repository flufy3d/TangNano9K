"""Preview v2 worlds.

    python gallery.py sheet <first_seed> <count> <out.png> [early_gen late_gen] [only=tug,topo,wet]
    python gallery.py gif   <seed> <out.gif> [gens] [every]

A sheet shows each world twice (early | late), reduced to half size. With only=, seeds are scanned
upwards from first_seed and the sheet shows the first <count> worlds of each listed family
("wet" is any world swept wet).
"""
import sys
import numpy as np
from PIL import Image, ImageDraw
import world
from world import W, H


def half(rgb):
    return rgb.reshape(H // 2, 2, W // 2, 2, 3).mean(axis=(1, 3)).astype(np.uint8)


def job(args):
    seed, snaps = args
    log = []
    w = world.make_world(seed, log)
    imgs = []
    for t in range(1, max(snaps) + 1):
        w.step()
        if t in snaps:
            imgs.append(half(w.image()))
    return seed, w.kind, w.describe(), imgs, log, w.attempt


def tag_job(seed):
    """The family of a seed's final world, or 'wet' when it is swept wet."""
    w = world.make_world(seed)
    return seed, "wet" if w.wet else w.kind


def scan(pool, first, count, only):
    """The first `count` seeds of each family in `only`, family by family."""
    found = {k: [] for k in only}
    seed = first
    while any(len(v) < count for v in found.values()):
        batch = []
        for s in range(seed, seed + 64):
            k = world.pick_family(world.Rng(s)).__name__.split("_")[1]
            if (k in found and len(found[k]) < count) or ("wet" in found and k in ("gen", "bz")):
                batch.append(s)
        seed += 64
        for s, k in pool.imap(tag_job, batch, chunksize=1):
            if k in found and len(found[k]) < count:
                found[k].append(s)
    return [s for k in only for s in found[k]]


if __name__ == "__main__":
    mode = sys.argv[1]
    if mode == "sheet":
        from multiprocessing import Pool
        from collections import Counter
        first, count, out = int(sys.argv[2], 0), int(sys.argv[3]), sys.argv[4]
        only = [a[5:].split(",") for a in sys.argv[5:] if a.startswith("only=")]
        nums = [int(a) for a in sys.argv[5:] if a.isdigit()]
        snaps = tuple(nums[:2]) if len(nums) >= 2 else (150, 900)
        with Pool(7) as pool:
            seeds = scan(pool, first, count, only[0]) if only else range(first, first + count)
            res = pool.map(job, [(s, snaps) for s in seeds], chunksize=1)
        count = len(res)
        cols = 4
        tw, th = 2 * (W // 2 + 2) + 6, H // 2 + 16
        sheet = Image.new("RGB", (cols * tw, ((count + cols - 1) // cols) * th), (40, 40, 40))
        d = ImageDraw.Draw(sheet)
        kinds, rej = Counter(), Counter()
        for i, (seed, kind, desc, imgs, log, attempt) in enumerate(res):
            x0, y0 = (i % cols) * tw, (i // cols) * th
            for j, a in enumerate(imgs):
                sheet.paste(Image.fromarray(a), (x0 + j * (W // 2 + 2), y0 + 14))
            d.text((x0 + 2, y0 + 1), f"{seed:08x}: {desc}", fill=(230, 230, 230))
            kinds[kind] += 1
            rej.update(log)
            print(f"{seed:08x} {desc:50s} attempts={attempt + 1}", flush=True)
        sheet.save(out)
        print("shown:", dict(kinds))
        print("dropped candidates:", dict(rej))
        print("wrote", out)
    elif mode == "gif":
        seed, out = int(sys.argv[2], 0), sys.argv[3]
        gens = int(sys.argv[4]) if len(sys.argv) > 4 else 600
        every = int(sys.argv[5]) if len(sys.argv) > 5 else 3
        w = world.make_world(seed)
        frames = []
        for t in range(gens):
            w.step()
            if t % every == 0:
                frames.append(Image.fromarray(w.image()).quantize(64))
        frames[0].save(out, save_all=True, append_images=frames[1:], duration=40, loop=0)
        print("wrote", out, "-", w.describe())
