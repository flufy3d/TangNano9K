"""Build the printable OpenSCAD parts, or validate the supplied ASCII STLs."""
from argparse import ArgumentParser
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
from itertools import product
from pathlib import Path
from tempfile import TemporaryDirectory
import math
import os
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
PARTS = dict(frame=1, hdmi=1, usb=1, usb_gpio=1, clip=1, trial=2, fit=2, rails=2, plate=3)
RAILS = ("hdmi", "usb", "usb_gpio")
SCAD = ROOT / "cad" / "nano9k.scad"


def inspect(path, expected, components=None):
    points = [tuple(map(float, s.split()[1:])) for s in path.read_text().splitlines()
              if s.strip().startswith("vertex ")]
    if not points or len(points) % 3 or not all(math.isfinite(x) for p in points for x in p):
        raise ValueError(f"{path}: invalid ASCII STL")
    edges = Counter()
    adj = defaultdict(set)
    volume = 0.0
    for i in range(0, len(points), 3):
        a,b,c = points[i:i+3]
        u,v,w = (j-k for j,k in zip(b,a))
        x,y,z = (j-k for j,k in zip(c,a))
        n = v*z-w*y, w*x-u*z, u*y-v*x
        if math.hypot(*n) < 1e-8:
            raise ValueError(f"{path}: degenerate triangle {i//3}")
        volume += sum(j*k for j,k in zip(a,n))/6
        for p,q in ((a,b),(b,c),(c,a)):
            edges[p,q] += 1
            adj[p].add(q)
    if any(n != 1 or edges[q,p] != 1 for (p,q),n in edges.items()):
        raise ValueError(f"{path}: open, non-manifold or inconsistently wound edge")
    count = 0
    while adj:
        count += 1
        stack = [next(iter(adj))]
        shell = set()
        while stack:
            point = stack.pop()
            if point in adj:
                shell.add(point)
                stack.extend(adj.pop(point))
        if components is not None:
            components.append(shell)
    if count != expected or volume <= 0 or abs(min(p[2] for p in points)) > 1e-4:
        raise ValueError(f"{path}: components={count}, volume={volume}, check orientation")
    size = " x ".join(f"{max(axis)-min(axis):.2f}" for axis in zip(*points))
    print(f"{path.stem:12} {count} shells  {len(points)//3:4} triangles  {size} mm  {volume:.3f} mm3",flush=True)
    return volume


def normalized(points):
    origin = tuple(map(min, zip(*points)))
    return {tuple(v-o for v,o in zip(pt, origin)) for pt in points}


def match(a, b, label):
    """Compare vertices up to translation and ASCII STL rounding, without reflections."""
    tolerance = .002
    def key(pt):
        return tuple(math.floor(x/tolerance) for x in pt)

    def check(points, target):
        grid = defaultdict(list)
        for t in target:
            grid[key(t)].append(t)
        for pt in points:
            x,y,z = key(pt)
            if not any(math.dist(pt,t) < tolerance
                       for i,j,k in product((0,-1,1), repeat=3)
                       for t in grid.get((x+i,y+j,z+k), ())):
                raise ValueError(f"{label}: no matching vertex near {pt}")

    a,b = normalized(a),normalized(b)
    check(a,b)
    check(b,a)


def check_hand(name, shell):
    # The board is offset from centre. With the rail outer face on the bed
    # and the feet toward -Y, the HDMI jaws must be at the +X end.
    pts = normalized(shell)
    length,height,_ = map(max,zip(*pts))
    jaws = [x for x,y,z in pts if .16*length < x < .84*length and y < .60*height]
    if not jaws or (min(jaws)+max(jaws)-length) * (1 if name=="hdmi" else -1) <= 0:
        raise ValueError(f"{name}: reversed or missing PCB jaws")


def check_coupons(shells):
    clip = shells["clip"][0]
    for name in ("trial", "fit"):
        coupon, hook = sorted(shells[name], key=lambda s: min(p[0] for p in s))
        match(hook, clip, name+" / clip")
        if name == "fit":
            # Ignore the new cut face. Keep the two pads and both sockets.
            stop = max(x for x,y,z in coupon) - .05
            match({p for p in coupon if p[0] < stop},
                  {p for p in shells["frame"][0] if p[0] < stop}, "fit / frame")

    # Check the free ends on every actual rail against the test hook.
    # Omit the inboard tail where the coupon is cut off the beam.
    stop = max(x for x,y,z in clip) - 3.5
    expected = {p for p in clip if p[0] < stop}
    for name in RAILS:
        rail = normalized(shells[name][0])
        length = max(p[0] for p in rail)
        match({p for p in rail if p[0] < stop}, expected, name+" / first hook")
        match({(length-x,y,z) for x,y,z in rail if length-x < stop},
              expected, name+" / second hook")


def validate(folder, references=False):
    shells = defaultdict(list)
    volumes = {p: inspect(folder / (p+".stl"), n, shells[p]) for p,n in PARTS.items()}
    for name in RAILS:
        shell = shells[name][0]
        check_hand(name, shell)
        if references:
            # Undo the print rotation (determinant +1), never mirror a mesh.
            upright = {(z,-x,-y) if name=="hdmi" else (-z,x,-y) for x,y,z in shell}
            ref = folder / ("ref_"+name+".stl")
            points = {tuple(map(float,s.split()[1:])) for s in ref.read_text().splitlines()
                      if s.strip().startswith("vertex ")}
            match(upright,points,name+" vs assembly")
    for layout in ("rails","plate"):
        parts = sorted(shells[layout], key=lambda s: min(y for x,y,z in s))
        names = ["hdmi","usb"]
        if layout == "plate":
            names.insert(0,"frame")
        if abs(sum(volumes[n] for n in names)-volumes[layout]) > .5:
            raise ValueError(f"{layout}: volume differs from individual parts")
        for name,part in zip(names,parts):
            match(part,shells[name][0],layout+" / "+name)
    check_coupons(shells)


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--openscad", default=shutil.which("openscad.com") or
                        shutil.which("openscad") or r"D:\Program Files\OpenSCAD\openscad.com")
    parser.add_argument("--verify-only", action="store_true", help="check STL topology without OpenSCAD")
    parser.add_argument("--out", type=Path, default=ROOT / "stl")
    args = parser.parse_args()
    if args.verify_only:
        validate(args.out)
        return
    args.out.mkdir(exist_ok=True, parents=True)
    with TemporaryDirectory(dir=args.out) as temp:
        folder = Path(temp)
        def export(name):
            part = "checks" if name.startswith("checks") else name
            gpio = "true" if name == "checks_gpio" else "false"
            path = folder / (name+".stl")
            cmd = [args.openscad, "-o", str(path), "-D", f'part="{part}"',
                   "-D", "side_exit="+gpio, str(SCAD)]
            r = subprocess.run(cmd, capture_output=True, timeout=360)
            log = r.stdout+r.stderr
            if r.returncode or b"ERROR:" in log or b"WARNING:" in log or not path.is_file():
                raise RuntimeError(f"{name}: {log.decode(errors='replace')}")
            if part == "checks" and abs(inspect(path,1)-1.0)>1e-5:
                raise ValueError(f"{name}: interference detected")
        with ThreadPoolExecutor(max_workers=3) as pool:
            list(pool.map(export, [*PARTS, *("ref_"+n for n in RAILS), "checks", "checks_gpio"]))
        validate(folder, references=True)
        for part in PARTS:
            os.replace(folder / (part+".stl"), args.out / (part+".stl"))


if __name__ == "__main__":
    main()
