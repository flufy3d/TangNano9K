"""VISTA fixed-point model gallery.

    python gallery.py sheet <out.png>            12-shot contact sheet (400x240 tiles)
    python gallery.py frames <dir>               selected 800x480 reference frames
    python gallery.py one <seed> <seconds> <out.png> [scale]

The frames come from model/vista.py, the bit-exact integer reference renderer.
Screen output is the internal 200x120 RGB888 frame scaled 4x4 (nearest neighbour).
"""
import os
import sys
from PIL import Image, ImageDraw
import vista

SHOTS = [
    (1, 0.0, "seed 1  0s  golden coast"),
    (1, 10.0, "seed 1  10s approach"),
    (1, 18.0, "seed 1  18s sunset"),
    (1, 30.0, "seed 1  30s aurora"),
    (1, 46.0, "seed 1  46s deep night"),
    (1, 56.0, "seed 1  56s night flight"),
    (5, 0.0, "seed 5  0s  spire bay"),
    (5, 10.0, "seed 5  10s planet rise"),
    (5, 18.0, "seed 5  18s dusk"),
    (5, 30.0, "seed 5  30s aurora"),
    (5, 46.0, "seed 5  46s night sea"),
    (5, 74.0, "seed 5  74s dawn"),
]

HERO_FRAMES = [
    (5, 0.0, "hero-01-seed5-000s"),
    (1, 18.0, "hero-02-seed1-018s"),
    (1, 30.0, "hero-03-seed1-030s"),
    (5, 74.0, "hero-04-seed5-074s"),
]


def render_scaled(seed, t, scale=4):
    img, _ = vista.render_frame(seed, t)
    big = Image.fromarray(img).resize((img.shape[1] * scale, img.shape[0] * scale), Image.NEAREST)
    return big


def sheet(out):
    cols, rows = 4, 3
    tw, th = 400, 240
    sh = Image.new("RGB", (cols * tw, rows * th), (20, 20, 24))
    d = ImageDraw.Draw(sh)
    for i, (seed, t, label) in enumerate(SHOTS):
        im = render_scaled(seed, t, 2).resize((tw, th), Image.NEAREST)
        x0, y0 = (i % cols) * tw, (i // cols) * th
        sh.paste(im, (x0, y0))
        d.rectangle([x0, y0, x0 + 190, y0 + 13], fill=(10, 10, 14))
        d.text((x0 + 3, y0 + 1), label, fill=(235, 235, 235))
        print("rendered", label, flush=True)
    sh.save(out)
    print("wrote", out)


def frames(outdir):
    os.makedirs(outdir, exist_ok=True)
    for seed, t, name in HERO_FRAMES:
        im = render_scaled(seed, t, 4)
        p = os.path.join(outdir, name + ".png")
        im.save(p)
        print("wrote", p, flush=True)


def one(seed, t, out, scale=4):
    render_scaled(seed, t, scale).save(out)
    print("wrote", out)


if __name__ == "__main__":
    mode = sys.argv[1] if len(sys.argv) > 1 else "sheet"
    if mode == "sheet":
        sheet(sys.argv[2] if len(sys.argv) > 2 else "../docs/gallery.png")
    elif mode == "frames":
        frames(sys.argv[2] if len(sys.argv) > 2 else "../docs/frames")
    elif mode == "one":
        scale = int(sys.argv[5]) if len(sys.argv) > 5 else 4
        one(int(sys.argv[2], 0), float(sys.argv[3]), sys.argv[4], scale)
    else:
        raise SystemExit(__doc__)
