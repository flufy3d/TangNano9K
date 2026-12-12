"""Build the printable OpenSCAD parts, or validate the supplied ASCII STLs."""
from argparse import ArgumentParser
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from tempfile import TemporaryDirectory
import math
import os
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
PARTS = dict(frame=1, hdmi=1, usb=1, usb_gpio=1, trial=2, plate=3)
SCAD = ROOT / "cad" / "nano9k.scad"


def inspect(path, expected):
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
        while stack:
            stack.extend(adj.pop(stack.pop(), ()))
    if count != expected or volume <= 0 or abs(min(p[2] for p in points)) > 1e-4:
        raise ValueError(f"{path}: components={count}, volume={volume}, check orientation")
    size = " x ".join(f"{max(axis)-min(axis):.2f}" for axis in zip(*points))
    print(f"{path.stem:12} {count} shells  {len(points)//3:4} triangles  {size} mm  {volume:.3f} mm3",flush=True)
    return volume


def validate(folder):
    volumes = {p: inspect(folder / (p+".stl"), n) for p,n in PARTS.items()}
    if abs(sum(volumes[p] for p in ("frame","hdmi","usb"))-volumes["plate"]) > 0.5:
        raise ValueError("plate volume differs from individual parts")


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
            list(pool.map(export, [*PARTS, "checks", "checks_gpio"]))
        validate(folder)
        for part in PARTS:
            os.replace(folder / (part+".stl"), args.out / (part+".stl"))


if __name__ == "__main__":
    main()
