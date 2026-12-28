#!/usr/bin/env python3
"""Tile PNG captures (e.g. B2D_FILM frames) into one contact sheet.

Uses Pillow when available, otherwise ffmpeg's tile filter. Example:
  B2D_FILM=120:/tmp/opencode/b2d-uptake/film ./v2
  python3 tools/shot_sheet.py 'film_*.png' -o sheet.png --cols 2 --cell 640
"""

import argparse
import glob
import math
import os
import subprocess
import sys
import tempfile


def expand_files(patterns):
    paths = []
    for pat in patterns:
        hits = sorted(glob.glob(pat))
        paths.extend(hits if hits else [pat])
    return [p for p in paths if os.path.isfile(p)]


def sheet_pillow(paths, out, cols, cell):
    from PIL import Image, ImageDraw

    tiles = []
    for p in paths:
        im = Image.open(p).convert("RGB")
        h = max(1, round(im.height * cell / im.width))
        tiles.append((p, im.resize((cell, h), Image.Resampling.LANCZOS)))
    th = max(t.height for _, t in tiles)
    cols = cols or math.ceil(math.sqrt(len(tiles)))
    rows = math.ceil(len(tiles) / cols)
    pad, label = 4, 16
    sheet = Image.new("RGB", (cols * (cell + pad) + pad, rows * (th + pad + label) + pad), (16, 16, 16))
    draw = ImageDraw.Draw(sheet)
    for i, (p, tile) in enumerate(tiles):
        x = pad + (i % cols) * (cell + pad)
        y = pad + (i // cols) * (th + pad + label)
        sheet.paste(tile, (x, y))
        draw.text((x + 2, y + th + 2), os.path.basename(p), fill=(220, 220, 220))
    sheet.save(out)


def sheet_ffmpeg(paths, out, cols, cell):
    cols = cols or math.ceil(math.sqrt(len(paths)))
    rows = math.ceil(len(paths) / cols)
    with tempfile.TemporaryDirectory(prefix="shot_sheet_") as d:
        for i, p in enumerate(paths):
            os.symlink(os.path.abspath(p), os.path.join(d, "f_%05d.png" % i))
        vf = "scale=%d:-2,tile=%dx%d:padding=4:margin=4:color=0x101010" % (cell, cols, rows)
        cmd = ["ffmpeg", "-y", "-loglevel", "error", "-framerate", "1",
               "-i", os.path.join(d, "f_%05d.png"), "-vf", vf, "-frames:v", "1", out]
        subprocess.run(cmd, check=True)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("inputs", nargs="+", help="PNG paths or glob patterns")
    ap.add_argument("-o", "--output", default="contact_sheet.png")
    ap.add_argument("--cols", type=int, default=0, help="columns (default: square-ish)")
    ap.add_argument("--cell", type=int, default=512, help="cell width in px")
    a = ap.parse_args()
    paths = expand_files(a.inputs)
    if not paths:
        print("shot_sheet: no input files", file=sys.stderr)
        return 1
    try:
        sheet_pillow(paths, a.output, a.cols, a.cell)
    except ImportError:
        try:
            sheet_ffmpeg(paths, a.output, a.cols, a.cell)
        except (OSError, subprocess.CalledProcessError) as e:
            print("shot_sheet: need Pillow or ffmpeg: %s" % e, file=sys.stderr)
            return 1
    print("shot_sheet: %d frames -> %s" % (len(paths), a.output))
    return 0


if __name__ == "__main__":
    sys.exit(main())
