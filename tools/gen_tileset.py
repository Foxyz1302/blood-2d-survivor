#!/usr/bin/env python3
"""Procedural 32 px tileset generator for blood-2d-survivor.

Writes assets/tileset.png (RGBA8, 512 x 1312 = 16 x 41 frames of 32 px) and
assets/tileset.json (manifest). The atlas layout constants here mirror
src/tileset.blood -- keep them in sync.

Per family (biome palette), FAMILY_STRIDE = 165 frames:
  0..140   wall blob autotiles: 3 sets (A/B/C) x 47 normalized 8-neighbour masks
  141..143 extra interior wall fills
  144..147 floor base variants (4)
  148..155 floor decals: crack a/b, moss a/b, pebbles a/b, debris a/b
  156..160 platforms: single, left, mid, mid_b, right
  161..162 neon (ceiling lamp) variants
  163..164 crystal (floor cluster) variants
"""
import json
import math
import os
import random
import sys
import tempfile

import numpy as np
from PIL import Image

TILE = 32
COLS = 16
FAMILY_COUNT = 4
WALL_SETS = 3
WALL_BLOCKS = 47
EXTRA_FILLS = 3
FLOOR_BASE = 4
FLOOR_DECALS = 8
PLATFORM_FRAMES = 5
NEON_FRAMES = 2
CRYSTAL_FRAMES = 2
WALL_STRIDE = WALL_SETS * WALL_BLOCKS  # 141
OFF_EXTRA = WALL_STRIDE  # 141
OFF_FLOOR = OFF_EXTRA + EXTRA_FILLS  # 144
OFF_DECAL = OFF_FLOOR + FLOOR_BASE  # 148
OFF_PLATFORM = OFF_DECAL + FLOOR_DECALS  # 156
OFF_NEON = OFF_PLATFORM + PLATFORM_FRAMES  # 161
OFF_CRYSTAL = OFF_NEON + NEON_FRAMES  # 163
FAMILY_STRIDE = OFF_CRYSTAL + CRYSTAL_FRAMES  # 165
TOTAL_FRAMES = FAMILY_COUNT * FAMILY_STRIDE
ROWS = (TOTAL_FRAMES + COLS - 1) // COLS  # 42
ATLAS_W = COLS * TILE
ATLAS_H = ROWS * TILE

# Tile ids (mirror src/ecs.blood)
TILE_EMPTY = 0
TILE_SOLID = 1
TILE_PLATFORM = 2
TILE_NEON = 3
TILE_CRYSTAL = 4


def c(r, g, b):
    return (r / 255.0, g / 255.0, b / 255.0)


# ---------------------------------------------------------------------------
# Palettes: 4 biome families, same shape language, different hues/details.
# ramps go dark -> light.
# ---------------------------------------------------------------------------
FAMILIES = [
    {
        "name": "ruins",
        "title": "Ruins (slate + moss)",
        "wall": [c(48, 56, 74), c(76, 86, 106), c(106, 117, 138), c(132, 144, 164), c(164, 175, 192), c(204, 212, 224)],
        "floor": [c(32, 37, 48), c(48, 54, 68), c(66, 73, 88), c(86, 94, 110), c(108, 116, 132)],
        "moss": [c(40, 76, 46), c(66, 114, 60), c(100, 152, 76), c(148, 188, 96)],
        "accent": [c(120, 132, 150), c(164, 176, 192), c(206, 216, 228)],
        "wood": [c(52, 34, 22), c(88, 58, 34), c(122, 82, 48), c(158, 112, 66), c(198, 152, 92)],
        "metal": [c(42, 48, 60), c(86, 94, 110), c(140, 150, 168), c(196, 206, 222)],
        "glass": [c(232, 236, 214), c(252, 250, 232), c(255, 248, 220)],
        "crystal": [c(96, 150, 178), c(152, 208, 222), c(206, 240, 246), c(246, 254, 255)],
        "corner_r": 6.5,
        "moss_amt": 0.34,
        "moss_bottom": False,
        "rust": 0.0,
        "veins": 0.0,
        "style": "slate",
    },
    {
        "name": "fungal",
        "title": "Fungal Hollow (earth + moss + fungus)",
        "wall": [c(38, 30, 26), c(64, 52, 42), c(92, 76, 58), c(118, 100, 76), c(150, 132, 100), c(186, 168, 130)],
        "floor": [c(26, 24, 20), c(40, 37, 30), c(58, 53, 40), c(76, 69, 50), c(96, 88, 64)],
        "moss": [c(36, 62, 34), c(58, 96, 46), c(92, 136, 62), c(140, 176, 84)],
        "accent": [c(52, 124, 116), c(96, 180, 160), c(176, 232, 204)],
        "wood": [c(60, 42, 28), c(98, 72, 46), c(136, 102, 66), c(176, 138, 92), c(214, 178, 126)],
        "metal": [c(44, 40, 34), c(84, 78, 66), c(132, 124, 106), c(190, 182, 162)],
        "glass": [c(206, 226, 168), c(236, 248, 204), c(250, 255, 224)],
        "crystal": [c(64, 132, 118), c(112, 190, 168), c(170, 234, 214), c(234, 254, 246)],
        "corner_r": 6.5,
        "moss_amt": 0.58,
        "moss_bottom": False,
        "rust": 0.0,
        "veins": 0.0,
        "style": "soil",
    },
    {
        "name": "vaults",
        "title": "Drowned Vaults (wet teal slate + copper)",
        "wall": [c(28, 44, 50), c(46, 68, 74), c(68, 94, 98), c(92, 120, 122), c(124, 154, 154), c(166, 196, 194)],
        "floor": [c(20, 34, 41), c(33, 52, 60), c(48, 70, 78), c(64, 88, 96), c(82, 108, 114)],
        "moss": [c(32, 74, 66), c(54, 110, 96), c(86, 148, 128), c(128, 186, 160)],
        "accent": [c(112, 58, 28), c(166, 90, 40), c(222, 146, 72)],
        "wood": [c(52, 36, 30), c(84, 58, 44), c(120, 82, 58), c(160, 112, 76), c(204, 154, 106)],
        "metal": [c(34, 36, 42), c(72, 76, 86), c(118, 124, 136), c(176, 184, 198)],
        "glass": [c(196, 236, 242), c(228, 248, 252), c(248, 255, 255)],
        "crystal": [c(66, 140, 172), c(112, 196, 222), c(172, 236, 248), c(238, 254, 255)],
        "corner_r": 6.5,
        "moss_amt": 0.16,
        "moss_bottom": False,
        "rust": 0.26,
        "veins": 0.0,
        "style": "slate",
    },
    {
        "name": "abyss",
        "title": "Abyssal Core (basalt + violet crystal)",
        "wall": [c(24, 22, 36), c(38, 36, 58), c(56, 54, 82), c(78, 76, 108), c(108, 106, 142), c(156, 154, 192)],
        "floor": [c(19, 18, 30), c(31, 30, 48), c(46, 44, 66), c(62, 60, 88), c(80, 78, 110)],
        "moss": [c(64, 44, 96), c(102, 74, 144), c(146, 112, 190), c(192, 160, 228)],
        "accent": [c(128, 54, 152), c(186, 94, 208), c(236, 164, 246)],
        "wood": [c(34, 32, 46), c(56, 52, 72), c(82, 78, 104), c(112, 106, 138), c(150, 144, 180)],
        "metal": [c(24, 22, 34), c(54, 50, 72), c(94, 88, 118), c(156, 150, 186)],
        "glass": [c(226, 196, 246), c(244, 226, 255), c(255, 244, 255)],
        "crystal": [c(118, 62, 168), c(176, 104, 218), c(224, 168, 246), c(250, 230, 255)],
        "corner_r": 6.5,
        "moss_amt": 0.0,
        "moss_bottom": False,
        "rust": 0.0,
        "veins": 0.30,
        "style": "basalt",
    },
]


# ---------------------------------------------------------------------------
# Hash / noise helpers (all deterministic, tileable on a 32x32 torus)
# ---------------------------------------------------------------------------
def h32(x, y, seed=0):
    x = int(x)
    y = int(y)
    seed = int(seed)
    n = (x * 374761393 + y * 668265263 + seed * 1442695041) & 0xFFFFFFFF
    n = ((n ^ (n >> 13)) * 1274126177) & 0xFFFFFFFF
    return (n ^ (n >> 16)) & 0xFFFFFFFF


def rnd(x, y, seed=0):
    return h32(x, y, seed) / 4294967295.0


def tile_hash(tx, ty, seed):
    return h32(tx + 4096, ty + 8192, seed)


def value_noise(seed, cell, size=TILE):
    """Toroidal smooth value noise in 0..1."""
    g = size // cell
    grid = [[rnd(i, j, seed) for j in range(g)] for i in range(g)]
    out = np.zeros((size, size), dtype=np.float32)
    for y in range(size):
        fy = y / cell
        iy = int(fy) % g
        iy1 = (iy + 1) % g
        ty = fy - int(fy)
        sy = ty * ty * (3.0 - 2.0 * ty)
        for x in range(size):
            fx = x / cell
            ix = int(fx) % g
            ix1 = (ix + 1) % g
            tx_ = fx - int(fx)
            sx = tx_ * tx_ * (3.0 - 2.0 * tx_)
            a = grid[iy][ix] * (1 - sx) + grid[iy][ix1] * sx
            b = grid[iy1][ix] * (1 - sx) + grid[iy1][ix1] * sx
            out[y, x] = a * (1 - sy) + b * sy
    return out


def voronoi(seed, n_cells, size=TILE, threshold=1.25):
    rng = random.Random(seed)
    pts = [(rng.uniform(0, size), rng.uniform(0, size)) for _ in range(n_cells)]
    cell_off = [rng.choice([-1, 0, 0, 0, 1]) for _ in range(n_cells)]
    cell_id = np.zeros((size, size), dtype=np.int32)
    edge = np.zeros((size, size), dtype=bool)
    for y in range(size):
        for x in range(size):
            d1 = 1e9
            d2 = 1e9
            c1 = 0
            for i, (sx, sy) in enumerate(pts):
                dx = abs(x + 0.5 - sx)
                dx = min(dx, size - dx)
                dy = abs(y + 0.5 - sy)
                dy = min(dy, size - dy)
                d = dx * dx + dy * dy
                if d < d1:
                    d2 = d1
                    d1 = d
                    c1 = i
                elif d < d2:
                    d2 = d
            cell_id[y, x] = c1
            edge[y, x] = (math.sqrt(d2) - math.sqrt(d1)) < threshold
    return cell_id, cell_off, edge


# ---------------------------------------------------------------------------
# 8-neighbour blob mask -> 47 normalized keys
# bit0 N, bit1 E, bit2 S, bit3 W, bit4 NE, bit5 SE, bit6 SW, bit7 NW
# ---------------------------------------------------------------------------
def normalize_blob(mask):
    n = mask & 1
    e = (mask >> 1) & 1
    s = (mask >> 2) & 1
    w = (mask >> 3) & 1
    ne = (mask >> 4) & 1 if (n and e) else 0
    se = (mask >> 5) & 1 if (s and e) else 0
    sw = (mask >> 6) & 1 if (s and w) else 0
    nw = (mask >> 7) & 1 if (n and w) else 0
    return n | (e << 1) | (s << 2) | (w << 3) | (ne << 4) | (se << 5) | (sw << 6) | (nw << 7)


BLOB_KEYS = sorted({normalize_blob(m) for m in range(256)})
BLOB_INDEX = {k: i for i, k in enumerate(BLOB_KEYS)}
assert len(BLOB_KEYS) == 47


def clamp_i(v, lo, hi):
    return lo if v < lo else hi if v > hi else v


def ramp(colors, idx):
    return colors[clamp_i(int(idx), 0, len(colors) - 1)]


def np_ramp(colors, idx):
    arr = np.array(colors, dtype=np.float32)
    return arr[np.clip(idx, 0, len(colors) - 1)]


# ---------------------------------------------------------------------------
# Body texture generators (index maps into fam["wall"] / fam["floor"])
# ---------------------------------------------------------------------------
def add_crack_walk(idx, seed, x0, y0, length, color, light_side=None, light_color=None):
    rng = random.Random(seed)
    x, y = x0, y0
    dx, dy = rng.choice([(1, 0), (0, 1), (1, 1), (1, -1)])
    for _ in range(length):
        if 0 <= x < TILE and 0 <= y < TILE:
            idx[y, x] = color
            if light_side is not None:
                lx, ly = x + light_side[0], y + light_side[1]
                if 0 <= lx < TILE and 0 <= ly < TILE:
                    idx[ly, lx] = max(idx[ly, lx], light_color)
        if rng.random() < 0.28:
            dx, dy = rng.choice([(1, 0), (0, 1), (1, 1), (1, -1), (-1, 0), (0, -1), (-1, 1), (-1, -1)])
        x += dx
        y += dy
        if not (0 <= x < TILE and 0 <= y < TILE):
            break


def make_wall_body(fam, seed):
    """Returns (idx 32x32 in wall ramp 0..5, acc 32x32 accent index or -1).
    acc >= 10 selects fam["moss"][acc - 10]; acc 0.. selects fam["accent"][acc]."""
    style = fam["style"]
    idx = np.full((TILE, TILE), 2, dtype=np.int32)
    acc = np.full((TILE, TILE), -1, dtype=np.int32)
    seed2 = seed * 131 + 7
    rng = random.Random(seed2 + 11)

    if style == "soil":
        # packed earth: mottled clumps, clods, pebbles, roots, spores
        n1 = value_noise(seed2, 8)
        n2 = value_noise(seed2 + 3, 4)
        for y in range(TILE):
            for x in range(TILE):
                m = n1[y, x] * 0.62 + n2[y, x] * 0.38
                if m > 0.60:
                    idx[y, x] = 3
                elif m < 0.40:
                    idx[y, x] = 1
        # clod speckle: tiny 1px dark/light bits inside clumps
        for y in range(TILE):
            for x in range(TILE):
                v = rnd(x // 2, y // 2, seed2 + 31)
                if v < 0.10:
                    idx[y, x] = clamp_i(idx[y, x] - 1, 0, 3)
                elif v > 0.93:
                    idx[y, x] = clamp_i(idx[y, x] + 1, 1, 4)
        # embedded pebbles (2-3)
        for _ in range(2 + rng.randrange(2)):
            px, py = rng.randrange(2, TILE - 4), rng.randrange(2, TILE - 4)
            w, h = rng.choice([2, 3]), rng.choice([1, 2])
            for yy in range(py, py + h):
                for xx in range(px, px + w):
                    idx[yy, xx] = 4 if yy == py else 3
            idx[min(TILE - 1, py + h), px:px + w] = 1
            idx[py, max(0, px - 1)] = 1
        # roots: 1-2 wiggly dark walks with a side highlight
        for _ in range(1 + rng.randrange(2)):
            add_crack_walk(idx, seed2 + 40 + _, rng.randrange(TILE), rng.randrange(TILE),
                           rng.randrange(7, 13), 0, (0, 1), 1)
        # teal spore dots
        for _ in range(1 + rng.randrange(2)):
            fx, fy = rng.randrange(2, TILE - 2), rng.randrange(2, TILE - 2)
            acc[fy, fx] = 1
            idx[fy, fx] = 0
            if rng.random() < 0.5:
                acc[fy, max(0, fx - 1)] = 0
    elif style == "basalt":
        # columnar basalt: vertical columns split into shaded segments
        x = 0
        while x < TILE:
            w = rng.choice([5, 6, 7, 8])
            y = 0
            while y < TILE:
                h = rng.randrange(6, 13)
                shade = rng.choice([1, 2, 2, 3])
                for yy in range(y, min(TILE, y + h)):
                    for xx in range(x, min(TILE, x + w)):
                        # slight pixel variation toward column edges
                        v = shade
                        if xx == min(TILE - 1, x + w - 1):
                            v = 0 if rnd(xx, yy // 3, seed2 + 5) < 0.75 else 1
                        elif xx == x and rnd(xx, yy // 4, seed2 + 6) < 0.25:
                            v = min(3, shade + 1)
                        idx[yy, xx] = v
                # horizontal segment seam
                sy = min(TILE - 1, y + h - 1)
                for xx in range(x, min(TILE, x + w - 1)):
                    if rnd(xx // 2, sy, seed2 + 7) < 0.8:
                        idx[sy, xx] = 0 if rnd(xx, sy, seed2 + 8) < 0.7 else 1
                y += h
            x += w
        # macro tone + sparse grit
        macro = value_noise(seed2 + 3, 16)
        for y in range(TILE):
            for x in range(TILE):
                if idx[y, x] in (2, 3):
                    if macro[y, x] > 0.68:
                        idx[y, x] = 3
                    elif macro[y, x] < 0.32 and idx[y, x] == 2:
                        idx[y, x] = 1
                if rnd(x // 2, y // 2, seed2 + 21) < 0.04:
                    idx[y, x] = clamp_i(idx[y, x] - 1, 0, 3)
        # violet crystal flecks / short vein on ~45% of variants
        if rng.random() < 0.45:
            fx, fy = rng.randrange(3, TILE - 4), rng.randrange(3, TILE - 3)
            acc[fy, fx] = 1
            acc[fy, fx + 1] = 0
            acc[fy - 1, fx] = 2
            idx[fy, fx] = 0
            idx[fy, fx + 1] = 1
            idx[fy - 1, fx] = 0
            if rng.random() < 0.6:
                acc[fy + 1, fx] = 0
                idx[fy + 1, fx] = 0
        if rng.random() < 0.30:
            vx, vy = rng.randrange(TILE), rng.randrange(TILE)
            for _ in range(7):
                if 0 <= vx < TILE and 0 <= vy < TILE:
                    acc[vy, vx] = 2 if rnd(vx, vy, seed2 + 77) < 0.25 else 1
                    idx[vy, vx] = 0
                vx += rng.choice([1, 1, 0, -1])
                vy += rng.choice([1, 0, 1])
    else:  # slate / rock
        # chunky broken slate: a few large cells, mostly flat tone, sparse cracks
        cell_id, cell_off, edge = voronoi(seed2, 5, threshold=1.9)
        macro = value_noise(seed2 + 3, 16)
        fine = value_noise(seed2 + 5, 8)
        for y in range(TILE):
            for x in range(TILE):
                cid = int(cell_id[y, x])
                v = 2 + cell_off[cid]
                m = macro[y, x] * 0.65 + fine[y, x] * 0.35
                if m > 0.62:
                    v += 1
                elif m < 0.38:
                    v -= 1
                idx[y, x] = clamp_i(v, 1, 3)
        # outline only selected cell boundaries (broken, not a full net)
        for y in range(TILE):
            for x in range(TILE):
                if not edge[y, x]:
                    continue
                cid = int(cell_id[y, x])
                if rnd(cid, 23, seed2) < 0.42:
                    if rnd(x // 3, y // 3, seed2 + 9) < 0.38:
                        continue
                    idx[y, x] = 0 if rnd(x, y, seed2 + 13) < 0.60 else 1
        # one crisp fracture with 1px highlight
        add_crack_walk(idx, seed2 + 40, rng.randrange(TILE), rng.randrange(TILE),
                       rng.randrange(6, 11), 0, (0, 1), 3)
        # subtle chunky grit (~4% blocks clamped 1..4)
        for gy in range(TILE // 2):
            for gx in range(TILE // 2):
                g = rnd(gx, gy, seed2 + 21)
                if g < 0.04:
                    for yy in (gy * 2, gy * 2 + 1):
                        for xx in (gx * 2, gx * 2 + 1):
                            idx[yy, xx] = clamp_i(idx[yy, xx] - 1, 1, 3)
                elif g > 0.96:
                    for yy in (gy * 2, gy * 2 + 1):
                        for xx in (gx * 2, gx * 2 + 1):
                            idx[yy, xx] = clamp_i(idx[yy, xx] + 1, 1, 4)
        # pale quartz glint sometimes
        if rng.random() < 0.5:
            for _ in range(2):
                fx, fy = rng.randrange(2, TILE - 3), rng.randrange(2, TILE - 2)
                acc[fy, fx] = 2
                acc[fy, fx + 1] = 1
                idx[fy, fx] = 0
                idx[fy, fx + 1] = 1
        # occasional mossy seam inside the rock
        if rng.random() < 0.3:
            cx, cy = rng.randrange(5, TILE - 5), rng.randrange(5, TILE - 5)
            for yy in range(cy - 2, cy + 3):
                for xx in range(cx - 3, cx + 4):
                    d = math.hypot(xx - cx, (yy - cy) * 1.5)
                    if d < 2.2 + 0.5 * math.sin(xx * 1.7):
                        acc[yy, xx] = 10 + (1 if d < 1.2 else 0)
                        idx[yy, xx] = 0
    return idx, acc


def make_floor_body(fam, seed):
    idx = np.full((TILE, TILE), 2, dtype=np.int32)
    rng = random.Random(seed + 131)
    n1 = value_noise(seed + 101, 8)
    n2 = value_noise(seed + 103, 16)
    for y in range(TILE):
        for x in range(TILE):
            m = n1[y, x] * 0.55 + n2[y, x] * 0.45
            if m > 0.685:
                idx[y, x] = 3
            elif m < 0.315:
                idx[y, x] = 1
    # faint chunky grit
    for gy in range(TILE // 2):
        for gx in range(TILE // 2):
            g = rnd(gx, gy, seed + 111)
            if g < 0.032:
                for yy in (gy * 2, gy * 2 + 1):
                    for xx in (gx * 2, gx * 2 + 1):
                        idx[yy, xx] = clamp_i(idx[yy, xx] - 1, 1, 3)
            elif g > 0.968:
                for yy in (gy * 2, gy * 2 + 1):
                    for xx in (gx * 2, gx * 2 + 1):
                        idx[yy, xx] = clamp_i(idx[yy, xx] + 1, 1, 3)
    # sparse single-pixel flecks
    for _ in range(rng.randrange(3, 6)):
        x, y = rng.randrange(TILE), rng.randrange(TILE)
        idx[y, x] = rng.choice([1, 1, 3, 3, 4])
    # short hairline crack on half of the variants
    if rng.random() < 0.5:
        add_crack_walk(idx, seed + 140, rng.randrange(4, 26), rng.randrange(4, 26),
                       rng.randrange(4, 8), 1, (1, 0), 3)
    # tiny embedded pebble on some variants
    if rng.random() < 0.40:
        cx, cy = rng.randrange(4, TILE - 5), rng.randrange(4, TILE - 5)
        idx[cy, cx] = 3
        idx[cy, cx + 1] = 4
        idx[cy + 1, cx] = 1
    return idx


# ---------------------------------------------------------------------------
# Floor pixels (used for carved wall corners and platform/neon/crystal floor)
# ---------------------------------------------------------------------------
FLOOR_BODIES = {}


def floor_rgb_pixel(fam_i, x, y):
    fam = FAMILIES[fam_i]
    idx = FLOOR_BODIES[fam_i][0]
    return ramp(fam["floor"], idx[y % TILE, x % TILE])


# ---------------------------------------------------------------------------
# Wall frame composer: sub-blob corners + distance-field bevel + moss/rust
# ---------------------------------------------------------------------------
def solid_mask_of(neighbors, carve=True):
    """neighbors: 8-bit raw mask (bit0 N, 1 E, 2 S, 3 W, 4 NE..7 NW).
    Returns bool 32x32 solid map, normalized mask, list of concave corners."""
    nm = normalize_blob(neighbors)
    N = bool(nm & 1)
    E = bool(nm & 2)
    S = bool(nm & 4)
    W = bool(nm & 8)
    NE = bool(nm & 16)
    SE = bool(nm & 32)
    SW = bool(nm & 64)
    NW = bool(nm & 128)
    R = 6.5
    solid = np.ones((TILE, TILE), dtype=bool)
    if carve:
        yy, xx = np.mgrid[0:TILE, 0:TILE]
        px = xx + 0.5
        py = yy + 0.5
        # TL: N and W open
        if not N and not W:
            solid &= ~((px < R) & (py < R) & ((R - px) ** 2 + (R - py) ** 2 > R * R))
        if not N and not E:
            solid &= ~((px > TILE - R) & (py < R) & ((px - (TILE - R)) ** 2 + (R - py) ** 2 > R * R))
        if not S and not W:
            solid &= ~((px < R) & (py > TILE - R) & ((R - px) ** 2 + (py - (TILE - R)) ** 2 > R * R))
        if not S and not E:
            solid &= ~((px > TILE - R) & (py > TILE - R) & ((px - (TILE - R)) ** 2 + (py - (TILE - R)) ** 2 > R * R))
    concave = []
    if N and W and not NW:
        concave.append((0.0, 0.0))
    if N and E and not NE:
        concave.append((float(TILE), 0.0))
    if S and W and not SW:
        concave.append((0.0, float(TILE)))
    if S and E and not SE:
        concave.append((float(TILE), float(TILE)))
    return solid, nm, concave


def frame_from_neighbors(fam, fam_i, body_idx, body_acc, neighbors, seed_frame):
    fam_cols = fam["wall"]
    solid, nm, concave = solid_mask_of(neighbors, carve=True)
    N = bool(nm & 1)
    E = bool(nm & 2)
    S = bool(nm & 4)
    W = bool(nm & 8)

    # build 40x40 halo solidity, padded 4 px around tile
    PAD = 4
    HS = TILE + PAD * 2
    halo_solid = np.zeros((HS, HS), dtype=bool)
    # inside tile: carved solidity
    halo_solid[PAD:PAD + TILE, PAD:PAD + TILE] = solid
    # ring: neighbor tile solidity (cardinal/diagonal); inside neighbor area use solid var
    if N:
        halo_solid[0:PAD, PAD:PAD + TILE] = True
    if S:
        halo_solid[PAD + TILE:HS, PAD:PAD + TILE] = True
    if W:
        halo_solid[PAD:PAD + TILE, 0:PAD] = True
    if E:
        halo_solid[PAD:PAD + TILE, PAD + TILE:HS] = True
    NE = bool(nm & 16)
    SE = bool(nm & 32)
    SW = bool(nm & 64)
    NW = bool(nm & 128)
    if N and W and NW:
        halo_solid[0:PAD, 0:PAD] = True
    if N and E and NE:
        halo_solid[0:PAD, PAD + TILE:HS] = True
    if S and W and SW:
        halo_solid[PAD + TILE:HS, 0:PAD] = True
    if S and E and SE:
        halo_solid[PAD + TILE:HS, PAD + TILE:HS] = True

    # distance to nearest open pixel in halo (brute force within window)
    RGB = np.zeros((TILE, TILE, 3), dtype=np.float32)
    open_ys, open_xs = np.where(~halo_solid)
    # quick reject: interior tile with no open pixels near
    dist = np.full((TILE, TILE), 99.0, dtype=np.float32)
    dirx = np.zeros((TILE, TILE), dtype=np.float32)
    diry = np.zeros((TILE, TILE), dtype=np.float32)

    if len(open_xs) > 0:
        # limit open pixels to those within 10 px of the tile rect
        keep = (open_xs >= PAD - 9) & (open_xs <= PAD + TILE + 8) & (open_ys >= PAD - 9) & (open_ys <= PAD + TILE + 8)
        open_xs = open_xs[keep]
        open_ys = open_ys[keep]
        if len(open_xs) > 0:
            yy, xx = np.mgrid[0:TILE, 0:TILE]
            for oy, ox in zip(open_ys, open_xs):
                dx = (ox - PAD) + 0.5 - (xx + 0.5)
                dy = (oy - PAD) + 0.5 - (yy + 0.5)
                d2 = dx * dx + dy * dy
                m = (d2 < dist * dist) & solid & (d2 <= 9.0 * 9.0)
                if not m.any():
                    continue
                d = np.sqrt(d2)
                dist = np.where(m, d, dist)
                dirx = np.where(m, dx / np.maximum(d, 1e-6), dirx)
                diry = np.where(m, dy / np.maximum(d, 1e-6), diry)

    # direction to nearest open (unit) for rim classification; dirx/diry point to open
    topness = np.clip(-diry, 0.0, 1.0)
    botness = np.clip(diry, 0.0, 1.0)
    sidelen = 1.0 - np.abs(diry)

    rng_hashes = np.array([[rnd(x, y, seed_frame) for x in range(TILE)] for y in range(TILE)], dtype=np.float32)

    # carved floor pixels: nearest solid distance for contact AO
    carve_mask = ~solid
    carve_ao = np.ones((TILE, TILE), dtype=np.float32)
    if carve_mask.any():
        sol_ys, sol_xs = np.where(solid)
        for y, x in np.argwhere(carve_mask):
            dmin = 99.0
            for sy, sx in zip(sol_ys, sol_xs):
                dx = sx - x
                dy = sy - y
                if abs(dx) > 8 or abs(dy) > 8:
                    continue
                d = math.hypot(dx, dy)
                if d < dmin:
                    dmin = d
            carve_ao[y, x] = 0.50 + 0.50 * min(1.0, dmin / 5.5)

    for y in range(TILE):
        for x in range(TILE):
            if not solid[y, x]:
                fr, fg, fb = floor_rgb_pixel(fam_i, x, y)
                a = carve_ao[y, x]
                # slight cool shadow tint in carved corners
                RGB[y, x, 0] = fr * a
                RGB[y, x, 1] = fg * a
                RGB[y, x, 2] = fb * (a * 0.98 + 0.02)
                continue
            base = int(body_idx[y, x])
            d = float(dist[y, x])
            up = float(topness[y, x])
            dn = float(botness[y, x])
            sd = float(sidelen[y, x])
            h = float(rng_hashes[y, x])
            rim = 0  # 0 none, 1 top, 2 bottom, 3 side
            if d < 1.55:
                if up >= 0.5:
                    base = 5 if h > 0.52 else 4
                    rim = 1
                elif dn >= 0.5:
                    base = 0 if h > 0.22 else 1
                    rim = 2
                else:
                    base = 4 if h > 0.54 else 3
                    rim = 3
            elif d < 2.9:
                if up >= 0.5:
                    base = 4 if h > 0.18 else 3
                    rim = 1
                elif dn >= 0.5:
                    base = min(base - 1, 1)
                    if base < 0:
                        base = 0
                    rim = 2
                else:
                    base = min(base + 1, 4) if h > 0.55 else base
                    rim = 3 if h > 0.55 else 0
            else:
                # concave inner corner AO
                for (cx, cy) in concave:
                    dd = math.hypot(x + 0.5 - cx, y + 0.5 - cy)
                    if dd < 4.0:
                        base = min(base, 1)
                    elif dd < 6.8:
                        base = min(base, max(0, base - 1))
            acc_i = int(body_acc[y, x])
            if acc_i >= 10 and d >= 2.9:
                r, g, b = fam["moss"][acc_i - 10]
            elif acc_i >= 0 and d >= 2.9:
                r, g, b = fam["accent"][acc_i]
            else:
                r, g, b = fam_cols[clamp_i(base, 0, 5)]

            # rust tinting on rim for wet vaults
            rust_p = fam["rust"]
            if rust_p > 0.0 and rim in (1, 2, 3) and h < rust_p:
                rr = fam["accent"]
                if rim == 1:
                    r, g, b = rr[2] if h < rust_p * 0.4 else rr[1]
                else:
                    r, g, b = rr[1] if h < rust_p * 0.5 else rr[0]
            RGB[y, x] = (r, g, b)

    # ---- edge overlays: moss drape on top-facing edges, crystal glints ----
    moss_amt = fam["moss_amt"]
    if moss_amt > 0.0:
        moss = fam["moss"]
        n1 = value_noise(seed_frame + 301, 8)
        n2 = value_noise(seed_frame + 302, 4)
        thresh = 1.0 - moss_amt
        for y in range(TILE):
            for x in range(TILE):
                if not solid[y, x]:
                    continue
                d = float(dist[y, x])
                up = float(topness[y, x])
                if up >= 0.55 and d < 6.5:
                    mval = n1[y, x] * 0.58 + n2[y, x] * 0.42
                    if mval > thresh:
                        depth = (mval - thresh) / max(moss_amt * 0.75, 0.01)
                        # ragged lower cutoff: deeper drape only at strong peaks
                        if d <= 1.5:
                            r, g, b = moss[3] if depth > 0.95 and rnd(x, y, seed_frame + 4) < 0.5 else moss[2]
                        elif d <= 3.4:
                            if depth > 0.25:
                                r, g, b = moss[2] if depth > 0.7 else moss[1]
                            else:
                                r, g, b = RGB[y, x]
                        elif d <= 6.0 and depth > 0.62:
                            r, g, b = moss[1] if depth > 0.9 else moss[0]
                        else:
                            continue
                        RGB[y, x] = (r, g, b)
                if fam["name"] == "fungal" and up >= 0.55 and 1.0 <= d < 3.4:
                    if rnd(x, y, seed_frame + 909) < 0.016:
                        RGB[y, x] = fam["accent"][2]
    return RGB


# ---------------------------------------------------------------------------
# Floor frames
# ---------------------------------------------------------------------------
def build_floor_frame(fam, fam_i, seed, decal=None):
    idx = make_floor_body(fam, seed).copy()
    rng = random.Random(seed + 501)
    if decal == "crack":
        x0 = rng.randrange(4, 14) if (seed % 2 == 0) else rng.randrange(18, 28)
        y0 = rng.randrange(2, 10)
        add_crack_walk(idx, seed + 600, x0, y0, rng.randrange(12, 19), 0, (0, 1), 1)
        add_crack_walk(idx, seed + 601, rng.randrange(10, 22), rng.randrange(8, 18),
                       rng.randrange(6, 10), 0, (1, 0), 1)
        # a sparse light catch on part of the main crack
        for _ in range(3):
            x = rng.randrange(2, TILE - 2)
            y = rng.randrange(2, TILE - 2)
            if idx[y, x] == 0 and idx[y, x + 1] != 0:
                idx[y, x + 1] = 3
    elif decal == "moss":
        cx = rng.randrange(4, 12) if (seed % 2 == 0) else rng.randrange(20, 28)
        cy = rng.randrange(4, 12) if (seed % 3 == 0) else rng.randrange(18, 28)
        blob = np.zeros((TILE, TILE), dtype=bool)
        for y in range(TILE):
            for x in range(TILE):
                d = math.hypot(x - cx, (y - cy) * 1.2)
                wob = 1.6 * math.sin(x * 1.1 + seed) + 1.3 * math.sin(y * 1.5 + seed * 0.7)
                if d < 4.6 + wob:
                    blob[y, x] = True
                # a few trailing speckles around the patch
                elif d < 8.5 and rnd(x // 2, y // 2, seed + 44) < 0.14:
                    blob[y, x] = True
        moss = np.array(fam["moss"], dtype=np.float32)
        n1 = value_noise(seed + 777, 4)
        for y in range(TILE):
            for x in range(TILE):
                if blob[y, x]:
                    v = n1[y, x]
                    k = 0 if v < 0.30 else (1 if v < 0.72 else (2 if v < 0.93 else 3))
                    idx[y, x] = -1
                    rgb_px = moss[k]
        # rendered below
    elif decal == "pebbles":
        for _ in range(rng.randrange(2, 4)):
            cx, cy = rng.randrange(3, TILE - 6), rng.randrange(3, TILE - 6)
            w = rng.choice([2, 3, 3, 4])
            h = rng.choice([2, 2, 3, 3])
            for yy in range(cy, min(TILE, cy + h)):
                for xx in range(cx, min(TILE, cx + w)):
                    if (xx - cx) + (yy - cy) < w + h - 2 and rnd(xx, yy, seed + 5) > 0.08:
                        idx[yy, xx] = 3 if yy == cy else 4
            for xx in range(cx, min(TILE, cx + w + 1)):
                yy = min(TILE - 1, cy + h)
                idx[yy, xx] = 0 if rnd(xx, yy, seed + 6) < 0.75 else idx[yy, xx]
    elif decal == "debris":
        acc = fam["accent"]
        mcol = fam["moss"]
        for _ in range(rng.randrange(6, 11)):
            x = rng.randrange(1, TILE - 1)
            y = rng.randrange(1, TILE - 1)
            idx[y, min(TILE - 1, x + 1)] = 1
            idx[min(TILE - 1, y + 1), x] = 1
            kind = rng.randrange(3)
            if kind == 0:
                idx[y, x] = 4
            elif kind == 1:
                idx[y, x] = 3

    rgb = np_ramp(fam["floor"], np.where(idx < 0, 2, idx))
    if decal == "moss":
        moss = np.array(fam["moss"], dtype=np.float32)
        n1 = value_noise(seed + 777, 4)
        for y in range(TILE):
            for x in range(TILE):
                if idx[y, x] < 0:
                    v = n1[y, x]
                    k = 0 if v < 0.34 else (1 if v < 0.78 else (2 if v < 0.95 else 3))
                    rgb[y, x] = moss[k]
        # tiny accent specks (mushroom/spore/crystal) -- 1px, sparse
        acc = fam["accent"]
        for _ in range(2):
            x, y = rng.randrange(5, TILE - 5), rng.randrange(5, TILE - 5)
            if idx[y, x] < 0:
                rgb[y, x] = acc[1]
                if rng.random() < 0.5 and idx[y + 1, x] < 0:
                    rgb[y + 1, x] = acc[2]
    elif decal == "debris":
        # recolor some debris pixels with family accents for readable pops
        acc = np.array(fam["accent"], dtype=np.float32)
        rng2 = random.Random(seed + 1203)
        for _ in range(3):
            x, y = rng2.randrange(2, TILE - 2), rng2.randrange(2, TILE - 2)
            rgb[y, x] = acc[1]
            if x + 1 < TILE:
                rgb[y, x + 1] = acc[0]
    return np.clip(rgb, 0.0, 1.0)


# ---------------------------------------------------------------------------
# Platform frames: floor base + timber/copper/obsidian beam at y 24..31
# ---------------------------------------------------------------------------
def build_platform_frame(fam, fam_i, seed, kind):
    """kind: 0 single, 1 left, 2 mid, 3 mid_b, 4 right."""
    rgb = build_floor_frame(fam, fam_i, FLOOR_SEEDS[fam_i][0], None).copy()
    wood = fam["wood"]
    metal = fam["metal"]
    rng = random.Random(seed + 1001)
    x0 = 0
    x1 = TILE - 1
    if kind == 1:  # left end (no platform to the left)
        x0 = 1
    if kind == 4:  # right end (no platform to the right)
        x1 = TILE - 2
    top = 23
    # beam rows: 23-24 light lip, 25-28 body, 29 dark, 30 underscore, 31 shadow
    for x in range(x0, x1 + 1):
        end_gap = (kind == 1 and x < 4) or (kind == 4 and x > TILE - 5)
        end_gap_any = (kind == 0 and (x < 4 or x > TILE - 5))
        edge_round = (kind == 1 and x == 1) or (kind == 4 and x == TILE - 2) or (kind == 0 and (x == 1 or x == TILE - 2))
        ytop = top + (1 if edge_round else 0)
        # top lip
        rgb[ytop, x] = wood[4]
        rgb[ytop + 1, x] = wood[3] if rnd(x, 1, seed) > 0.25 else wood[4]
        for y in range(ytop + 2, 29):
            # grain: mostly base with darker grain streaks
            g = wood[2]
            if rnd(x // 3, y, seed + 3) < 0.28:
                g = wood[1]
            if rnd(x // 5, y, seed + 4) > 0.86:
                g = wood[3]
            rgb[y, x] = g
        rgb[29, x] = wood[1]
        rgb[30, x] = wood[0]
        rgb[31, x] = (wood[0][0] * 0.72, wood[0][1] * 0.72, wood[0][2] * 0.72)
        # plank seams
        if kind in (0, 1, 2, 3, 4):
            seam = (x - (5 if kind == 1 else 0)) % 11 == 0
            if seam and x0 + 4 <= x <= x1 - 4:
                for y in range(ytop + 1, 29):
                    rgb[y, x] = wood[0]
                rgb[ytop + 1, x] = wood[2]
        # metal brackets near ends
        if end_gap_any or (kind == 1 and x <= 4) or (kind == 4 and x >= TILE - 5):
            for y in range(ytop, 31):
                rgb[y, x] = metal[1] if y not in (ytop, 30) else metal[0]
            rgb[ytop, x] = metal[3] if (x % 2 == 0) else metal[2]
            if (x == (2 if kind in (1, 0) else TILE - 3)):
                rgb[ytop + 3, x] = metal[2]
        # knots on mid_b
        if kind == 3 and x in range(15, 20):
            pass
    if kind == 3:
        # knot
        kx, ky = 17, 26
        for yy in range(ky - 1, ky + 2):
            for xx in range(kx - 1, kx + 2):
                rgb[yy, xx] = wood[0] if (xx in (kx - 1, kx + 1) or yy in (ky - 1, ky + 1)) else wood[1]
        rgb[ky, kx] = wood[0]
    # soft drop shadow on floor just below platform (row 31 already dark)
    return np.clip(rgb, 0.0, 1.0)


# ---------------------------------------------------------------------------
# Neon (ceiling lamp) & Crystal frames
# ---------------------------------------------------------------------------
def build_neon_frame(fam, fam_i, seed, variant):
    rgb = build_floor_frame(fam, fam_i, FLOOR_SEEDS[fam_i][0], None).copy()
    metal = fam["metal"]
    glass = fam["glass"]

    def put(x, y, col):
        if 0 <= x < TILE and 0 <= y < TILE:
            rgb[y, x] = col

    # ceiling mounting plate along top
    for x in range(10, 22):
        put(x, 0, metal[0])
        put(x, 1, metal[1])
        put(x, 2, metal[1] if 11 <= x <= 20 else metal[0])
    put(15, 2, metal[2])
    put(16, 2, metal[2])
    if variant == 0:
        # hanging rod + horizontal tube lamp
        for y in range(3, 9):
            put(15, y, metal[1])
            put(16, y, metal[0])
        # housing frame y 8..22, x 5..26
        for y in range(8, 23):
            for x in range(5, 27):
                in_body = 9 <= y <= 21 and 6 <= x <= 25
                if not in_body:
                    continue
                # rounded ends
                if (x in (6, 25)) and (y in (9, 20, 21)):
                    put(x, y, rgb[y, x])
                    continue
                if y in (9, 20):
                    col = metal[2]
                elif y in (10, 19):
                    col = metal[0]
                elif y in (11, 12, 17, 18):
                    col = metal[1] if x < 9 or x > 22 else glass[0]
                else:  # core rows 13..16
                    if x < 8 or x > 23:
                        col = metal[1]
                    elif y in (14, 15):
                        col = glass[2] if 10 <= x <= 21 else glass[1]
                    else:
                        col = glass[0]
                put(x, y, col)
        # end caps
        for y in range(10, 21):
            put(6, y, metal[1] if y not in (10, 20) else metal[2])
            put(25, y, metal[0] if y not in (10, 20) else metal[1])
        # little highlight glint
        put(11, 14, glass[2])
        put(19, 15, glass[1])
    else:
        # pendant lantern: chain + diamond glass in metal cage
        for y in range(3, 8):
            put(15 if y % 2 == 0 else 16, y, metal[1])
        # cap
        for x in range(12, 20):
            put(x, 8, metal[1])
        for x in range(13, 19):
            put(x, 9, metal[2])
        # glass diamond rows 10..21
        for y in range(10, 22):
            half = 6 - abs((y - 15.5) / 2.0)
            half = int(min(6, max(1, round(half))))
            for x in range(16 - half, 16 + half):
                if x < 0 or x >= TILE:
                    continue
                edge = (x == 16 - half or x == 16 + half - 1) or y in (10, 21)
                vertical_rib = (x == 12 or x == 19) and 11 <= y <= 20
                if edge:
                    put(x, y, metal[1] if y not in (10, 21) else metal[2])
                elif vertical_rib:
                    put(x, y, metal[0])
                elif abs(x - 16) <= 2 and 12 <= y <= 19:
                    put(x, y, glass[2] if 13 <= y <= 18 else glass[1])
                else:
                    put(x, y, glass[0])
        # bottom finial
        put(15, 22, metal[2])
        put(16, 22, metal[2])
        put(15, 23, metal[1])
        put(16, 23, metal[1])
    return np.clip(rgb, 0.0, 1.0)


def build_crystal_frame(fam, fam_i, seed, variant):
    rgb = build_floor_frame(fam, fam_i, FLOOR_SEEDS[fam_i][0], None).copy()
    cr = fam["crystal"]
    rock = [fam["wall"][0], fam["wall"][1], fam["floor"][0]]

    def shard(cx, base_y, height, half_w, lean):
        # draw a faceted crystal: left facet darker, right facet lighter, centre ridge bright
        for i in range(height):
            y = base_y - i
            if y < 0 or y >= TILE:
                continue
            t = i / max(1, height - 1)
            w = max(1, int(round(half_w * (1.0 - t * 0.85))))
            ox = int(round(lean * (i / max(1, height - 1))))
            for dx in range(-w, w + 1):
                x = cx + ox + dx
                if x < 0 or x >= TILE:
                    continue
                if dx == -w or (w == 1 and dx == 0 and lean != 0 and False):
                    col = cr[0]
                elif dx < 0:
                    col = cr[1]
                elif dx == 0:
                    col = cr[3] if t < 0.75 else cr[2]
                else:
                    col = cr[2]
                # tip
                if i == height - 1:
                    col = cr[2] if dx == 0 else cr[1]
                rgb[y, x] = col

    if variant == 0:
        # one tall central shard + two small flankers
        shard(16, 30, 20, 4, 1)
        shard(11, 30, 11, 3, -1)
        shard(21, 30, 12, 3, 1)
    else:
        # cluster of four varied shards
        shard(13, 30, 14, 3, -1)
        shard(19, 30, 19, 4, 1)
        shard(23, 30, 9, 2, 1)
        shard(9, 30, 8, 2, -1)
    # dark rock base mound along the floor rows 28..31
    for x in range(6, 26):
        d = math.hypot((x - 15.5) / 10.0, 1.0)
        if d <= 1.0:
            top = 29 + int(0.8 * math.sin(x * 1.4))
            rgb[30, x] = rock[0]
            rgb[31, x] = (rock[0][0] * 0.7, rock[0][1] * 0.7, rock[0][2] * 0.7)
            if 10 <= x <= 21:
                rgb[29, x] = rock[1]
            if 12 <= x <= 19:
                rgb[28, x] = rock[1] if (x % 3 != 0) else rock[0]
    # sparkle pixels
    rng = random.Random(seed + 1301)
    for _ in range(3):
        x = rng.randrange(8, 24)
        y = rng.randrange(12, 26)
        if tuple(rgb[y, x]) != tuple(rgb[y, 0]):
            rgb[y, x] = cr[3]
    return np.clip(rgb, 0.0, 1.0)


# ---------------------------------------------------------------------------
# Atlas assembly
# ---------------------------------------------------------------------------
FLOOR_SEEDS = [[1000 + i * 37 + k * 11 for k in range(8)] for i in range(FAMILY_COUNT)]


def build_atlas():
    atlas = np.zeros((ATLAS_H, ATLAS_W, 4), dtype=np.float32)
    atlas[..., 3] = 1.0
    manifest = {
        "tile": TILE,
        "cols": COLS,
        "rows": ROWS,
        "width": ATLAS_W,
        "height": ATLAS_H,
        "family_count": FAMILY_COUNT,
        "family_stride": FAMILY_STRIDE,
        "wall_sets": WALL_SETS,
        "wall_blocks": WALL_BLOCKS,
        "off_extra": OFF_EXTRA,
        "off_floor": OFF_FLOOR,
        "off_decal": OFF_DECAL,
        "off_platform": OFF_PLATFORM,
        "off_neon": OFF_NEON,
        "off_crystal": OFF_CRYSTAL,
        "blob_keys": BLOB_KEYS,
        "families": [],
    }

    def put_frame(fam_i, frame, rgb, opaque=True):
        idx = fam_i * FAMILY_STRIDE + frame
        col = idx % COLS
        row = idx // COLS
        y0 = row * TILE
        x0 = col * TILE
        atlas[y0:y0 + TILE, x0:x0 + TILE, :3] = rgb
        atlas[y0:y0 + TILE, x0:x0 + TILE, 3] = 1.0

    for fi, fam in enumerate(FAMILIES):
        manifest["families"].append({"name": fam["name"], "title": fam["title"]})
        # bodies for wall sets + extra fills
        bodies = []
        for s in range(WALL_SETS + EXTRA_FILLS):
            seed = 7000 + fi * 1009 + s * 53
            bodies.append(make_wall_body(fam, seed))
        FLOOR_BODIES[fi] = [make_floor_body(fam, FLOOR_SEEDS[fi][k]) for k in range(FLOOR_BASE)]

        # wall frames: for each set, all 47 normalized masks
        for s in range(WALL_SETS + EXTRA_FILLS):
            body_idx, body_acc = bodies[s]
            if s < WALL_SETS:
                for bi, key in enumerate(BLOB_KEYS):
                    # raw neighbor mask: expand normalized mask back (corners already gated)
                    rgb = frame_from_neighbors(fam, fi, body_idx, body_acc, key,
                                               9000 + fi * 131 + s * 17 + bi)
                    put_frame(fi, s * WALL_BLOCKS + bi, rgb)
            else:
                k = s - WALL_SETS
                rgb = frame_from_neighbors(fam, fi, body_idx, body_acc, 255,
                                           9000 + fi * 131 + s * 17)
                put_frame(fi, OFF_EXTRA + k, rgb)

        # floor base
        for k in range(FLOOR_BASE):
            rgb = build_floor_frame(fam, fi, FLOOR_SEEDS[fi][k], None)
            put_frame(fi, OFF_FLOOR + k, rgb)
        # floor decals: 2 patterns each of crack, moss, pebbles, debris
        decs = ["crack", "crack", "moss", "moss", "pebbles", "pebbles", "debris", "debris"]
        for k, dec in enumerate(decs):
            dseed = 5000 + fi * 733 + k * 61
            rgb = build_floor_frame(fam, fi, dseed, dec)
            put_frame(fi, OFF_DECAL + k, rgb)
        # platforms
        for k in range(PLATFORM_FRAMES):
            rgb = build_platform_frame(fam, fi, 1234 + fi * 97 + k * 5, k)
            put_frame(fi, OFF_PLATFORM + k, rgb)
        # neon
        for k in range(NEON_FRAMES):
            rgb = build_neon_frame(fam, fi, 2000 + fi * 31 + k, k)
            put_frame(fi, OFF_NEON + k, rgb)
        # crystal
        for k in range(CRYSTAL_FRAMES):
            rgb = build_crystal_frame(fam, fi, 3000 + fi * 31 + k, k)
            put_frame(fi, OFF_CRYSTAL + k, rgb)

    img = (np.clip(atlas[..., :3], 0.0, 1.0) * 255.0 + 0.5).astype(np.uint8)
    alpha = (np.clip(atlas[..., 3], 0.0, 1.0) * 255.0 + 0.5).astype(np.uint8)
    rgba = np.dstack([img, alpha])
    return Image.fromarray(rgba, "RGBA"), manifest


# ---------------------------------------------------------------------------
# Preview renderer: mirrors runtime rule selection in src/tileset.blood
# ---------------------------------------------------------------------------
def floor_ao_q(mask, lx, ly):
    """Quantized 0..24 AO multiplier on open tiles from neighboring solids.
    mask bits: N=1 E=2 S=4 W=8 NE=16 SE=32 SW=64 NW=128 (raw neighbor solidity).
    Mirrors floor_ao_q in src/tileset.blood exactly."""
    f = 1.0
    x = lx + 0.5
    y = ly + 0.5
    if mask & 1:
        t = max(0.0, 1.0 - y / 10.0)
        f *= 1.0 - 0.40 * t * t
    if mask & 4:
        t = max(0.0, 1.0 - (TILE - y) / 10.0)
        f *= 1.0 - 0.40 * t * t
    if mask & 8:
        t = max(0.0, 1.0 - x / 9.0)
        f *= 1.0 - 0.34 * t * t
    if mask & 2:
        t = max(0.0, 1.0 - (TILE - x) / 9.0)
        f *= 1.0 - 0.34 * t * t
    for bit, dx, dy in ((128, x, y), (16, TILE - x, y), (64, x, TILE - y), (32, TILE - x, TILE - y)):
        if mask & bit:
            d = math.hypot(dx, dy)
            if d < 8.0:
                s_ = 1.0 - d / 8.0
                f *= 1.0 - 0.30 * s_ * s_ * s_
    return int(f * 24.0 + 0.5)


def preview_render(tiles, family=0, seed=777):
    """tiles: 2D list [rows][cols] of tile ids. Returns RGB float image."""
    rows = len(tiles)
    cols = len(tiles[0])
    out = np.zeros((rows * TILE, cols * TILE, 3), dtype=np.float32)

    def tile_at(x, y):
        if x < 0 or y < 0 or x >= cols or y >= rows:
            return TILE_SOLID
        return tiles[y][x]

    for ty in range(rows):
        for tx in range(cols):
            t = tiles[ty][tx]
            frame = None
            is_wall = False
            if t == TILE_SOLID:
                is_wall = True
                raw = 0
                for bit, dx, dy in ((1, 0, -1), (2, 1, 0), (4, 0, 1), (8, -1, 0),
                                    (16, 1, -1), (32, 1, 1), (64, -1, 1), (128, -1, -1)):
                    if tile_at(tx + dx, ty + dy) == TILE_SOLID:
                        raw |= bit
                nm = normalize_blob(raw)
                bi = BLOB_INDEX[nm]
                if nm == 255:
                    sel = tile_hash(tx, ty, seed + 5) % (WALL_SETS + EXTRA_FILLS)
                    if sel < WALL_SETS:
                        frame = sel * WALL_BLOCKS + bi
                    else:
                        frame = OFF_EXTRA + (sel - WALL_SETS)
                else:
                    s = tile_hash(tx, ty, seed + 3) % WALL_SETS
                    frame = s * WALL_BLOCKS + bi
            else:
                r = tile_hash(tx, ty, seed + 11) % 100
                if t == TILE_PLATFORM:
                    lp = tile_at(tx - 1, ty) == TILE_PLATFORM
                    rp = tile_at(tx + 1, ty) == TILE_PLATFORM
                    if lp and rp:
                        kind = 3 if (tile_hash(tx, ty, seed + 13) % 4 == 0) else 2
                    elif lp:
                        kind = 4
                    elif rp:
                        kind = 1
                    else:
                        kind = 0
                    frame = OFF_PLATFORM + kind
                elif t == TILE_NEON:
                    frame = OFF_NEON + (tile_hash(tx, ty, seed + 17) % NEON_FRAMES)
                elif t == TILE_CRYSTAL:
                    frame = OFF_CRYSTAL + (tile_hash(tx, ty, seed + 19) % CRYSTAL_FRAMES)
                else:
                    if r < 76:
                        frame = OFF_FLOOR + (tile_hash(tx, ty, seed + 23) % FLOOR_BASE)
                    elif r < 82:
                        frame = OFF_DECAL + 0 + (tile_hash(tx, ty, seed + 23) % 2)
                    elif r < 88:
                        frame = OFF_DECAL + 2 + (tile_hash(tx, ty, seed + 23) % 2)
                    elif r < 94:
                        frame = OFF_DECAL + 4 + (tile_hash(tx, ty, seed + 23) % 2)
                    else:
                        frame = OFF_DECAL + 6 + (tile_hash(tx, ty, seed + 23) % 2)
            idx = family * FAMILY_STRIDE + frame
            tile_rgb = ATLAS_F[family * FAMILY_STRIDE + frame]
            if not is_wall and t in (TILE_EMPTY, TILE_PLATFORM, TILE_NEON, TILE_CRYSTAL) and frame >= OFF_FLOOR and frame < OFF_PLATFORM:
                # floor base + decal frames get 4-way rotation + optional mirror
                ori = tile_hash(tx, ty, seed + 29) % 8
                rot = ori % 4
                if rot:
                    tile_rgb = np.rot90(tile_rgb, rot)
                if ori >= 4:
                    tile_rgb = tile_rgb[:, ::-1]
            out[ty * TILE:(ty + 1) * TILE, tx * TILE:(tx + 1) * TILE] = tile_rgb
            if not is_wall:
                mask = 0
                for bit, dx, dy in ((1, 0, -1), (2, 1, 0), (4, 0, 1), (8, -1, 0),
                                    (16, 1, -1), (32, 1, 1), (64, -1, 1), (128, -1, -1)):
                    if tile_at(tx + dx, ty + dy) == TILE_SOLID:
                        mask |= bit
                if mask != 0:
                    for ly in range(TILE):
                        for lx in range(TILE):
                            q = floor_ao_q(mask, lx, ly)
                            if q < 24:
                                px = out[ty * TILE + ly, tx * TILE + lx]
                                for ch in range(3):
                                    b = int(px[ch] * 255.0 + 0.5)
                                    px[ch] = ((b * q + 12) // 24) / 255.0
    return np.clip(out, 0.0, 1.0)


ATLAS_F = None


def load_preview_atlas(frames):
    global ATLAS_F
    ATLAS_F = np.zeros((TOTAL_FRAMES, TILE, TILE, 3), dtype=np.float32)
    for f in range(TOTAL_FRAMES):
        ATLAS_F[f] = frames[f]


def frames_from_atlas(img):
    a = np.asarray(img.convert("RGB"), dtype=np.float32) / 255.0
    frames = []
    for i in range(TOTAL_FRAMES):
        col = i % COLS
        row = i // COLS
        frames.append(a[row * TILE:(row + 1) * TILE, col * TILE:(col + 1) * TILE])
    return frames


def mock_map(cols=32, rows=18, seed=5):
    rng = random.Random(seed)
    tiles = [[TILE_SOLID for _ in range(cols)] for _ in range(rows)]
    # carve two irregular rooms + connecting corridor
    for _ in range(3):
        rx, ry = rng.randrange(2, cols - 10), rng.randrange(2, rows - 6)
        rw, rh = rng.randrange(7, 11), rng.randrange(4, 7)
        for y in range(ry, min(rows - 2, ry + rh)):
            for x in range(rx, min(cols - 2, rx + rw)):
                if 0 < x < cols - 1 and 0 < y < rows - 1:
                    # wobble edges
                    if (x in (rx, rx + rw - 1) and rng.random() < 0.3) or (y in (ry, ry + rh - 1) and rng.random() < 0.25):
                        continue
                    tiles[y][x] = TILE_EMPTY
    # cave blobs in solid
    for _ in range(10):
        cx, cy = rng.randrange(2, cols - 2), rng.randrange(2, rows - 2)
        r = rng.uniform(1.2, 2.6)
        for y in range(rows):
            for x in range(cols):
                if math.hypot(x - cx, (y - cy) * 1.2) < r:
                    tiles[y][x] = TILE_EMPTY
    # border always solid
    for x in range(cols):
        tiles[0][x] = TILE_SOLID
        tiles[rows - 1][x] = TILE_SOLID
    for y in range(rows):
        tiles[y][0] = TILE_SOLID
        tiles[y][cols - 1] = TILE_SOLID
    # find floors to add features
    for y in range(1, rows - 1):
        for x in range(1, cols - 1):
            if tiles[y][x] == TILE_EMPTY and tiles[y + 1][x] == TILE_SOLID:
                if rng.random() < 0.08 and tiles[y - 1][x] == TILE_EMPTY:
                    tiles[y][x] = TILE_CRYSTAL
            if tiles[y][x] == TILE_SOLID and tiles[y + 1][x] == TILE_EMPTY and tiles[y - 1][x] == TILE_SOLID:
                if rng.random() < 0.12:
                    tiles[y][x] = TILE_NEON
    # platforms
    for y in range(2, rows - 2):
        for x in range(2, cols - 4):
            if tiles[y][x] == TILE_EMPTY and tiles[y - 1][x] == TILE_EMPTY and rng.random() < 0.04:
                for k in range(rng.randrange(2, 5)):
                    if x + k < cols - 1 and tiles[y][x + k] == TILE_EMPTY:
                        tiles[y][x + k] = TILE_PLATFORM
    return tiles


def write_preview(img, path, family=0, scale=2, lit=False):
    tiles = mock_map()
    rgb = preview_render(tiles, family=family)
    if lit:
        # rough game-like ambient + two warm lamp discs to sanity-check readability
        h, w = rgb.shape[:2]
        ambient = np.array([0.9, 1.0, 1.25], dtype=np.float32) * 0.24
        out = rgb * ambient
        ys, xs = np.mgrid[0:h, 0:w].astype(np.float32)
        for lx, ly, col, rad, inten in (
            (w * 0.36, h * 0.42, (1.0, 0.78, 0.45), 230.0, 1.35),
            (w * 0.72, h * 0.55, (0.55, 0.85, 1.0), 190.0, 1.0),
        ):
            d = np.hypot(xs - lx, ys - ly)
            l = np.clip(1.0 - d / rad, 0.0, 1.0) ** 2.0 * inten
            out += rgb * l[..., None] * np.array(col, dtype=np.float32)
        rgb = np.clip(out, 0, 1)
    im = Image.fromarray((rgb * 255.0 + 0.5).astype(np.uint8), "RGB")
    if scale != 1:
        im = im.resize((im.width * scale, im.height * scale), Image.NEAREST)
    im.save(path)


def main():
    args = sys.argv[1:]
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    out_dir = os.path.join(root, "assets")
    os.makedirs(out_dir, exist_ok=True)
    img, manifest = build_atlas()
    if "--preview" in args:
        tmp = os.environ.get("TILESET_PREVIEW_DIR") or os.path.join(tempfile.gettempdir(), "tileset_preview")
        os.makedirs(tmp, exist_ok=True)
        img.save(os.path.join(tmp, "atlas.png"))
        load_preview_atlas(frames_from_atlas(img))
        for fi in range(FAMILY_COUNT):
            write_preview(img, os.path.join(tmp, f"mock_f{fi}.png"), family=fi, scale=2)
            write_preview(img, os.path.join(tmp, f"lit_f{fi}.png"), family=fi, scale=1, lit=True)
        print("preview ->", tmp)
    if "--no-write" not in args:
        png_path = os.path.join(out_dir, "tileset.png")
        img.save(png_path, optimize=True)
        with open(os.path.join(out_dir, "tileset.json"), "w") as f:
            json.dump(manifest, f, indent=2)
            f.write("\n")
        print(f"wrote {png_path} ({img.width}x{img.height}), {TOTAL_FRAMES} frames, "
              f"{FAMILY_COUNT} families x {FAMILY_STRIDE} frames")


if __name__ == "__main__":
    main()
