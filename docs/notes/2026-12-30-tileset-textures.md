# Tileset / terrain textures (2026-12-30, exp/textures)

**Status:** current — implemented on main; normal maps live in a separate slot 9 map (`2026-12-30-normal-maps.md`), while `albedo.a` stays 255 here.

Branch: `exp/textures` based on `main` @ `a44d3a2` (Blood 0.0.27, native Linux).
Goal: replace the procedural checker/mortar terrain in `albedo` with a
generated 32 px tile atlas + autotiling, variation, contact AO and biome
material families, without touching `occ`, the sweep, vision, Box2D or the
256-byte uniform bind layout.

## Decision: how textures are handled

- **Stay tile-aligned to the 32 px grid.** Collision, occ, light cells (8/16/32 px)
  and the vis DDA are 32 px-tile based. No dual-grid offset for v1.
- **Solid walls: 47-tile blob autotiling built from quarter-tile sub-blob pieces.**
  Each exposed tile picks one of the 47 normalized 8-neighbour masks (corners
  gated on both adjacent cardinals). The generator composes every mask from
  four 16 px quarters per material (full / top edge / side edge / outer rounded
  corner / concave inner corner), rounds outer corners (r = 6.5 px), and adds
  a distance-field bevel rim: top-facing lip bright, bottom-facing dark, side
  rims intermediate; concave corners get darkening; moss/roots/fungus drape on
  top-facing edges per family. Corner cuts are painted as floor + contact AO so
  the silhouette is rounded without alpha or a second layer. This is a 47-frame
  blob table expanded from 5 quarter shapes (Core Keeper / Tileset Roundup
  pattern), not a hand-authored 47-sheet.
- **Variation**
  - 3 wall body sets (A/B/C), each with all 47 masks, + 3 extra interior fills
    (6 interior variants total). Set/fill chosen by deterministic hash(tx,ty,seed).
  - Floors: 4 base variants + 8 decal frames (crack a/b, moss a/b, pebbles a/b,
    debris a/b) with **8-way runtime orientation** (4 rotations + optional
    mirror, chosen by hash) -> 8 apparent variants per frame. Decals ~24% of
    open tiles; 76% base.
  - No baked directional lighting; albedo carries only neutral top-lit bevels
    and contact AO so the runtime radiance sweep still supplies all light color.
- **Contact AO / transitions**: open tiles get a quantized contact-AO multiply
  from their 8-neighbour wall mask (`floor_ao_q`, top/bottom/left/right edge
  falloffs + diagonal corner shadows). Adjacent wall frames round their outer
  corners into the same floor material. Platforms get 5 frames: single, left
  end, mid, mid_b, right end (metal brackets on ends, plank seams, knot).
  `TILE_NEON` gets 2 ceiling-fixture frames (tube lamp / pendant lantern) and
  `TILE_CRYSTAL` 2 floor crystal-cluster frames; both stay opaque full tiles
  over the family floor, with the existing emissive `occ.GBA` disc still doing
  the actual glow.
- **Material families / biomes**: 4 families selected by `gen_config.biome % 4`
  (data in `FAMILIES` in the generator; all 4 atlases are baked):
  0 Ruins (cool slate + moss, timber platforms, pale quartz),
  1 Fungal Hollow (packed earth/rock + heavy moss + teal spore accents),
  2 Drowned Vaults (wet teal slate + rust rim tint + copper platforms),
  3 Abyssal Core (dark columnar basalt + violet crystal flecks/veins).
  `TILE_SOLID/PLATFORM/NEON/CRYSTAL/EMPTY` semantics are unchanged.
- **`albedo.a`** stays 255; **no normal maps** here (separate `exp/normals`
  experiment). Normals do not fit this radiance-sweep pipeline without a light
  direction field; `albedo.a` remains free for a later reflectivity/treatment pass.
- **Fallback**: if `assets/tileset.png` is missing or invalid, `raster_*`
  falls back to the old procedural checker/mortar (`raster_tile_base_legacy`).

## Atlas format

`assets/tileset.png`: RGBA8 **512 x 1344** (16 cols x 42 rows of 32 px frames,
660 frames used), ~135 KB PNG, + `assets/tileset.json` manifest (layout, blob
keys, family names). Layout per family, `FAMILY_STRIDE = 165`:

| frames | contents |
|---:|---|
| 0..140 | wall blob: 3 sets x 47 normalized masks (`TS_BLOB_KEYS` ascending 0..255, index 46 = 255 interior) |
| 141..143 | extra interior wall fills |
| 144..147 | floor base variants (4) |
| 148..155 | floor decals: crack a/b (0-1), moss a/b (2-3), pebbles a/b (4-5), debris a/b (6-7) |
| 156..160 | platform: single, left, mid, mid_b, right |
| 161..162 | neon: tube lamp, pendant lantern |
| 163..164 | crystal: two clusters |

Family base = `family * 165`. Frame coordinates: `col = frame % 16`,
`row = frame / 16`. The same constants are duplicated in `tools/gen_tileset.py`
and `src/tileset.blood` (keep in sync; tests check blob keys/hash/picks).
Regenerate with `python3 tools/gen_tileset.py` (~6 s; deterministic).
`--preview` also writes raw/lit mock cave maps per family (default
`$TMPDIR/tileset_preview`, override `TILESET_PREVIEW_DIR`).

## Runtime integration

- `src/tileset.blood`: atlas decode via `pkg/image` (`decode_tileset`), pure
  helpers for hash (`ts_h32` matching the Python generator), blob
  normalization/index, raw neighbor mask, frame pickers, `floor_ao_q`,
  orientation source mapping (`ts_src_xy` = numpy rot90+flip), family lookup.
- `src/game_core.blood`: `Game.tileset: TileSet`; `raster_tile_base` blits one
  atlas frame per tile into `albedo` (+ `occ.r`, zeroing GBA before emissives
  repaint). Open tiles run contact AO inside the same blit. `clear_rect_base`
  re-blits clipped base tiles for prop dirty rects without touching `occ.GBA`.
  `raster_tile` re-rasters the 3x3 neighbourhood so neighbour-dependent
  autotile/AO stays correct on tile edits. `raster_world` unchanged in shape.
- `src/main.blood`: `tileset_load("assets/tileset.png")` at startup; asset
  poll every 30 frames hot-reloads the atlas (decode + `raster_world` + full
  upload) like `gen_config.json`/shaders. Path is relative to cwd like
  `gen_config.json`.

## Files

- `tools/gen_tileset.py` — generator (numpy + Pillow; deterministic).
- `assets/tileset.png`, `assets/tileset.json` — generated atlas + manifest (committed).
- `src/tileset.blood` — runtime layout/helpers/loader.
- `src/tileset_tests.blood` — 9 tests (hash golden values, blob normalization
  47 keys, neighbor masks, wall/floor/platform/neon/crystal pickers, AO
  quantization, orientation bijection, atlas dimension validation/decode reject).
- `src/game_core.blood`, `src/main.blood` — integration.
- Reference shots: `/mnt/torrents/Projects/blood/reference-shots/2026-12-30-textures/`.

## Verification (measured)

- `$BLOOD test`: 71 passed (62 existing + 9 new), 0 failed.
- `$BLOOD check`: ok; `$BLOOD lint`: no new warnings in `tileset.blood`/tests (existing unrelated warnings remain).
- `./v2 --phystest`: all 7 PASS lines; `./v2 --jumptest`: tap apex 378.5 / held apex 327.4 unchanged expectations.
- `./v2 --bench 20`: 3.66 ms/frame CPU, GPU compute p50 = 8.25 ms, draw p50 = 0.38 ms (1 sample; baseline expected ~9-12 ms; same shaders/uniforms as main).
- Startup raster cost proxy: 5x `B2D_SHOT=0` wall time median **454 ms with atlas**
  vs **485 ms with `assets/tileset.png` hidden (legacy fallback)** — process
  includes Vulkan init; `raster_world` with atlas is not slower than baseline.
  Atlas memory: 2.75 MiB decoded RGBA + 136 KiB PNG in `Game.tileset`.
- Visual review: `B2D_SHOT=0/30/90/120` (seed 42), `shot 300` (props settled),
  seeds 7 and 2026 at frame 120, and biome 1/2/3 shots with temp config
  (`biome` swap) — floors show organic slate/earth/teal/violet variation with
  pebbles/cracks/moss/crystal bits instead of the checker; wall edges have
  rounded corners + bright top lip/dark underside and visible rock face where
  lit; platforms have wood beam + end caps; dark rooms keep readable floor
  mottling and wall silhouettes. Biome 0/1/2/3 all render from the same atlas.

## Caveats / next

- Wall faces are mostly hidden behind the vision mask (WALL_DEPTH 8 px), so in
  normal play walls read mainly as a beveled rim + ~8 px strip; the 47-mask
  blob and moss/root detail matters most on 1-tile pillars/ledges and when
  WALL_DEPTH is raised.
- `TILE_NEON`/`TILE_CRYSTAL` fixture cores are covered by the emissive disc +
  bloom (glow disc r=8 at tile center); the fixture housing remains visible
  around it.
- Biome is global (`cfg.biome % 4`), not per-cave-region/material noise; natural
  cave layers can pick different families by adding per-region/biome tile data
  without changing the atlas format.
- No Wang/dual-grid transitions between two solid materials; materials are
  per-world-biome for now. Next if needed: per-tile material families with
  same 47-blob set, grass/moss overlay tile layer, 2-3 more floor chromatic
  variants.
- Floor frames rotate 90° (and mirror) so bevel-free floor art stays valid;
  wall frames are never rotated/mirrored (bevel must face up).
