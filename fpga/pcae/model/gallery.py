"""Render a contact sheet of worlds: python gallery.py <first_seed> <count> <out.png> [gens]

Also reports per-seed late activity, with the hardware watchdog rule applied
(fewer than 512 changed cells for 128 generations in a row -> new soup).
"""
import sys
import numpy as np
from PIL import Image
from ca_core import step, palette_lut, W, H
from seedmap import derive, soup_grid, resoup_state

WD_CELLS, WD_GENS = 512, 128


def run_world(seed, gens, snaps):
    P, soup = derive(seed)
    g, last = soup_grid(P, soup)
    quiet = resoups = 0
    imgs = []
    ch = 0
    for t in range(1, gens + 1):
        n = step(g, P)
        ch = int((n != g).sum())
        g = n
        quiet = quiet + 1 if ch < WD_CELLS else 0
        if quiet >= WD_GENS:
            g, last = soup_grid(P, resoup_state(last))
            quiet = 0
            resoups += 1
        if t in snaps:
            imgs.append(palette_lut(P, t * P["spd"])[g])
    return P, imgs, ch, resoups


if __name__ == "__main__":
    first, count, out = int(sys.argv[1], 0), int(sys.argv[2]), sys.argv[3]
    gens = int(sys.argv[4]) if len(sys.argv) > 4 else 900
    snaps = (gens // 6, gens)
    cols = 3
    rows = (count + cols - 1) // cols
    sheet = Image.new("RGB", (cols * 2 * (W + 2), rows * (H + 2)), (60, 60, 60))
    for i in range(count):
        P, imgs, ch, rs = run_world(first + i, gens, snaps)
        for j, a in enumerate(imgs):
            sheet.paste(Image.fromarray(a), (((i % cols) * 2 + j) * (W + 2), (i // cols) * (H + 2)))
        print(f"{first + i:08x} fam{P['fam']} {P['name']:16s} N{P['nlast'] + 1:<3d} sym{P['sym']} reg{P['region']} "
              f"dens{P['dens']:<3d} spd{P['spd']} pal{P['pstyle']} cyc{P['pcycle']} ch={ch / (W * H):.3f} resoups={rs}", flush=True)
    sheet.save(out)
