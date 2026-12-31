# 2026-12-30 — 2D normal mapping + swept-light direction field (exp/normals)

**Status:** current — implemented on main.

Blood 0.0.27, bgpu-native v0.1.4 (GTX 1080), native Linux, default Ultra
512×224 d16 preset, seed 42, B2D_SETTLE=4 unless noted. Verified on branch
`exp/normals` based on `main` @ `a44d3a2`.

## What shipped

- **World normal map** (new texture slot 9, RGBA8 4096×1792, 28.0 MiB):
  R/G = world-space normal XY (`0.5 + 0.5*N`), B = height, A = specular/gloss
  mask. Baked CPU-side into a new `Game.normal` mirror alongside albedo/occ in
  `raster_tile_base` / `clear_rect_base` / `draw_prop_clipped`, and uploaded on
  the same full-or-dirty-rect path (`Passes.frame` takes a `normal` slice;
  ge_upload_tex_rect slot 9).
- **Light-direction field** (new texture slot 10, RGBA16F light_w×light_h,
  0.875 MiB): `project.wgsl` now also writes RG = luminance-weighted dominant
  light direction toward the light; `|v|` = directional confidence (0 for
  cancelled/even lighting). No extra dispatch: `project` writes display
  radiance through binding 4 and the direction field through new storage
  binding 8. Bin→to-light sector centers (45° each, derived from the sweep
  axis/reverse/shift signs in `sweep.wgsl`):

  | bin | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 |
  |---|---|---|---|---|---|---|---|---|
  | xy toward light | (-.924,+.383) | (-.924,-.383) | (-.383,-.924) | (+.383,-.924) | (+.924,-.383) | (+.924,+.383) | (+.383,+.924) | (-.383,+.924) |

  The sweep already paid for 8 directional bins; `project` previously summed
  them into isotropic RGB. Retaining a luminance-weighted vector costs 8
  dot/add ops per light cell and 1 texture read per composite pixel.
- **Composite normal shading + Blinn-Phong specular** in `composite.wgsl`
  (bindings 6 = normal map, 7 = light direction field):
  - decode `N = normalize(vec3((Ntex.rg*2-1)*normal_strength, sqrt(1-|xy|²)))`
    (normal_strength = uniform 204, `reserved9` → `normal_strength`, default
    1.0; `spec_gain` = uniform 240, old unused `los_soft`, default 0.8).
  - lamp diffuse modulation: `clamp(N.z + 0.85*conf*dot(N.xy, ldir), .05, 2)`
    applied to the swept radiance term (flat N gives exactly 1.0);
  - flashlight diffuse: `clamp(N.z + 0.85*dot(N.xy, dir_to_player), .05, 2)`
    applied to the analytic beam term; personal light uses 0.55 factor;
  - lamp specular: `L = normalize(vec3(ldir*0.78, 1))`, `H = normalize(L+V)`
    (`V=(0,0,1)`), `gloss = mix(10, 52, spec_mask)`,
    `pow(N·H, gloss)*spec_mask*spec_gain*conf`, tinted by `rad`;
  - flashlight specular: same half-vector with `dir_to_player`, multiplied by
    `beam_rgb*beam*direct_beam_gain*1.35*spec_gain`; added on top of albedo,
    not multiplied by it.
- **Host/bind layout**: fixed group 0 layout extended from 6 to 9 entries
  (0/1/2 sampled, 3 uniform, 4 rgba16float storage, 5/6/7 sampled, 8
  rgba16float storage); `ge_bind` accepts up to 9 slots and validates
  binding 4/8 as RGBA16F storage. `gpu_exec.h` comments updated; FFI and all
  entry points unchanged. Bind table:
  - project `b2 = [2,3,1,0,4,6,7,8,10]` (binding 8 = light field storage slot 10)
  - composite `b3 = [0,4,1,0,6,7,9,10]` (binding 6 = normal slot 9, binding 7
    = light field slot 10, dummy storage binding 4 = slot 6)
  - all other bind groups unchanged (defaults fill bindings 6–8).
- **Synthetic normal source** (`src/normal_map.blood` + tests):
  - wall tiles: raised bricks matching the existing mortar grid (`lx<=1`,
    `ly<=1`, `ly%16<=1`) with rounded 3–4 px bevels, per-brick height/spec
    hash, fine grain, and a 4 px falloff toward open neighbours (rim bevel);
  - floor tiles: 32 px flagstone slabs with 3 px edge bevel + grain, plus
    low-frequency value-noise puddles (~15–20% coverage) whose normals flatten
    and carry a gentle ripple; spec mask 0.16–0.26 dry → 0.88 wet;
  - platforms: rounded/ribbed 8 px bar; neon/crystal tiles: peaked facets with
    spec 0.82;
  - props: boxes get 2.2 px edge bevels (wood spec 0.20, heavy steel 0.64),
    balls get sphere normals with spec 0.86; rotated with the body angle.
  Normals are central differences of the 34×34 height apron around each tile
  (so tile boundaries are seamless), scaled by `NORMAL_BAKE_GAIN=7.0`; height
  gradient sign: `N.xy = -grad(h)*gain`. This is intentionally isolated in
  `normal_map.blood` so an authored atlas height/normal source can replace
  the per-tile bake later.
- **Tuning**: new `Tuning.normal_strength` (0..2) and `Tuning.spec_gain`
  (0..2) in `src/passes.blood`/`tuning.json`, live-applied at offsets 204/240.

## Verification & visual evidence

- `$BLOOD check` ok; `$BLOOD test` 65/65 pass (3 new normal-map tests);
  `$BLOOD build --release -o v2` ok; `--phystest` all 7 PASS; `--jumptest`
  tap apex 378.513 / held apex 327.407 (unchanged physics).
- A/B isolation: with `normal_strength=0, spec_gain=0` in `tuning.json`,
  B2D_SHOT=0/120 matches the a44d3a2 baseline pixel-for-pixel up to 1/255
  (mean abs < 7e-7) — existing sweep/bounce/flashlight/vision outputs are
  preserved exactly.
- Full-scene mean RGB (B2D_SHOT, before → after): frame 0
  `[15.36,19.61,20.60] → [16.08,20.41,21.08]`; frame 120
  `[9.55,11.83,12.37] → [10.22,12.56,12.85]` (~+4–6%, no blowout); dark rooms
  stay black/moody.
- Captures (`/mnt/torrents/Projects/blood/reference-shots/2026-12-30-normals/`):
  - `before_shot_000/030/090/120.png` (a44d3a2 baseline, raw 4096×1792)
  - `after_shot_000/030/090/120.png` (normal-mapped, raw 4096×1792)
  - `cmp_shot_000/030/090/120.png` (before-over-after 1:1 world-scale 1280×560)
  - `zoom_wall_pair.png`, `zoom_floor_pair.png` (before|after crops at 100%
    output resolution), `zoom_floor_lamp_0.png`, `zoom_puddle_0.png`,
    `zoom_props_0.png`, `zoom_wall_filmic_120.png`, `zoom_corridor_120.png`
  - `film_sheet.png` + `film_000..150.png` (B2D_FILM=151 every 30, B2D_FLING=95
    knockdown/recovery; no ghosting/instability from normal data)
- Visual summary: brick/stone walls show directional normal relief and
  beveled rim highlights from lamps; the flashlight picks out wet stone puddle
  ripples and specular glints; wooden crate edges, steel crate/ball spec masks
  and platform rims respond to the same lights; non-lit areas remain dark.

## Performance / cost

- Dispatch count unchanged: 191 ultra dispatches (material 1 + sweep 184 +
  project 1 + vis 5 + composite draw 1); no extra passes or samplers.
- `--bench 20` before: compute p50 8.12 ms, draw p50 0.38 ms; after:
  compute p50 8.14 ms, draw p50 0.35 ms (repeat runs 8.09–9.19 ms compute,
  0.34–0.38 ms draw; 1 timestamp sample per run, GPU timestamp readback
  resolves only once in short headless runs). CPU submit ~3.5 ms/frame
  (before 3.66, after 3.49–3.66) / `--bench 60` 1.57 ms/frame.
- Memory: +28.0 MiB VRAM normal map (slot 9) + 28.0 MiB CPU `Game.normal`
  mirror; +0.875 MiB VRAM light-direction field (slot 10). Startup B2D_SHOT=0
  ~1.0 s including normal bake and 84 MiB full upload (albedo+occ+normal).

## Caveats

- Direction comes from 8 luminance-weighted 45° bins, not per-light transport:
  multiple opposing lamps cancel → confidence drops and normal/spec response
  fades smoothly to isotropic. Specular highlight colour is the swept radiance
  RGB (good enough for colored lamps/fruit), not an analytic per-lamp light
  position; flashlight diffuse/spec use its real origin at the player.
- Normal map is a procedural synthetic placeholder (not the incoming authored
  tile atlas); per-tile bake + props are designed to be swapped for atlas
  normal sheets later. The 28 MiB + CPU mirror doubles world texture memory
  vs albedo/occ (Dead Cells cut normal maps on mobile for this reason).
- Puddle ripple/coverage is heuristic; all shading dials (`normal_strength`,
  `spec_gain`) are live in `tuning.json`. High-frequency normal grain uses
  nearest texel sampling like albedo, so fractional render presets inherit
  the same pixel-grid shimmer as existing albedo art.
