# AGENTS.md — Blood 2D Survivor POC

## Overview
Native Linux proof of concept for a 2D survivor-like built in Blood 0.0.28 (pinned
in `package.blood`) with Box2D 3.2 C, procedural 128×56-tile rooms, a generated
4-family 32 px tileset atlas, and a runtime world-anchored radiance sweep
(material → sweep → display → composite every frame) with CPU-baked normal maps
and a retained sweep light-direction field driving normal-mapped diffuse +
Blinn-Phong specular. Native uses SDL3 + `gpu_exec.c` against the wgpu-native 29
C ABI; `lib/libwgpu_native.so` is **bgpu-native v0.1.4** (pure-Blood wgpu built
with Blood 0.0.25, pixel-identical to wgpu-native on our shaders), with the
Windows `wgpu_native.dll` + `.dll.lib` staged in `lib/` (Win32 HWND surface and
`windows: Link` prepared; Windows build itself unverified). The web/WASM target
was dropped for now (preserved in git history).

## Commands
- Blood compiler: `BLOOD=/mnt/torrents/Projects/blood/tools/blood-0.0.28/blood`
  (or `blood` on PATH); store on HDD:
  `BLOOD_CACHE_DIR=/mnt/torrents/Projects/blood/.blood-cache`,
  `BLOOD_CACHE_MAX_GB=64` (shared 10 GiB default can evict other worktrees).
- Native: `$BLOOD check`, `$BLOOD test` (74 tests), `$BLOOD build --release -o v2`.
- Live tuning: `tuning.json` at the project root is watched every frame by
  `reload_assets` → `apply_tuning` (`src/passes.blood`); keys are
  `light_atten`, `wall_depth`, `wall_fade`, `bounce_gain`, `beam_penumbra`,
  `direct_beam_gain`, `flash_bounce_gain`, `beam_fade`, `beam_atten`,
  `mask_aa_strength`, `props_block_vision`, `normal_strength`, `spec_gain`
  (values clamped, malformed JSON ignored). WGSL shaders hot-reload via
  `Passes.reload`; quality preset switches reset defaults and reapply the last
  tuning; Blood/C changes need `$BLOOD build --release -o v2`.
- Tileset: `python3 tools/gen_tileset.py` regenerates `assets/tileset.png` +
  `assets/tileset.json` (~6 s, deterministic; `--preview` also writes raw/lit
  mock cave maps to `$TMPDIR/tileset_preview`, override `TILESET_PREVIEW_DIR`).
  The window hot-reloads the atlas when the PNG changes (polled every 30 frames,
  then `raster_world`); a missing/invalid atlas falls back to legacy procedural
  tiles.
- Native runs: `./v2` (window, default Ultra 512×224 d16), `./v2 [SEED]`,
  `./v2 --headless 120 out.ppm`, `./v2 --headless-off 120 out.ppm`,
  `./v2 --bench 20`, `./v2 --jumptest`, `./v2 --phystest` (deterministic
  controller feel checks: push ratios, crate stand/walk-off, wall/landing
  bounce, fling/recovery, hover step), `./v2 --soundtest` (prints
  distance/pan/occlusion/mix peaks for click-source positions + click
  conversion; no window needed). Native hotkeys: `1..5` quality presets
  (Minimal 128×56 d8, Low 256×112 d8, Medium 256×112 d16, High 512×224 d8,
  Ultra 512×224 d16), `[`/`]` cycle, `P` frame-time summary + GPU timestamp,
  `H`/`?` help, `Esc` quit; window title shows current preset/grid/dirs.
  Left click in the window spawns a test `SoundEvent` at the clicked world
  point.
- Visual capture (b2d-style): `B2D_SHOT=90:out.png ./v2` (step 90 frames,
  render/readback, PNG), `B2D_FILM=120:prefix ./v2` with `B2D_EVERY` (default
  60) writes `prefix_NNN.png`; `tools/shot_sheet.py` tiles PNGs. Headless
  capture renders `B2D_SETTLE` (default 4) static passes before readback so
  temporal bounce feedback converges. `B2D_FLING=FRAME` fires a scripted
  impulse (-700 px/s x, +120 px/s y, +8.5 rad/s spin) at that frame in
  `B2D_SHOT`/`B2D_FILM` for knockdown/tilt/recovery captures.

## Verification loop
- Project follows the global rule: analyze/test only changes that touch
  testable code; run native check/test/build when Blood, shader or GPU host
  code changes.

## Structure
- `src/audio.blood`: native SDL3 procedural audio (`SdlAudio`, **stereo
  interleaved S16LE 44.1 kHz** (`AUDIO_CHANNELS=2`), 16-voice pure-Blood
  tone/noise/PolyBLEP pulse mixer using `pkg/audio`'s `audio.poly_blep`,
  per-voice equal-power L/R gains and one-pole low-pass state); existing
  cues are center-panned, `audio_spatial_tone`/`audio_play_sound` take pan +
  cutoff; `main` calls `Sdl.init(8240)` (video+audio+gamepad), `audio_open`,
  wall-time-paced `audio_pump(a, audio_frames_for_ns(dt))` (4 bytes/frame),
  and closes on window exit. `src/sound_physics.blood` + `_tests.blood`: pure
  positional model (inverse distance `ref=96 px` to `range=1200 px` with
  last-25% fade, clamp `dx/640` equal-power pan, tile-DDA occlusion counting
  `TILE_SOLID` tiles: gain `0.5^n` floor 0.01, cutoff `18000*0.55^n` floor
  450 Hz capped 15 tiles, `window_to_world`).
  `src/input_map.blood`: SDL3 `SdlPad` gamepad polling mapped to `IN_*` bits.
  `src/char_controller.blood`: `ground_probe`, `CharState`/`char_update`
  (coyote, buffer, variable jump) driving `Game.char` in `game_core.step`, plus
  `JUMP_HOLD_TICKS=14` tuning and tests.
  `src/worldgen.blood` + `src/worldgen_tests.blood`: deterministic seeded
  room/corridor/platform/lamp/crate/ball generation (`GenConfig` clamps:
  `room_count` 1..24, `lamp_density` 0..8, etc.); `src/ecs.blood` SoA ECS.
- `src/phys_controller.blood`: controller constants + pure helpers (`goal_force`,
  `upright_torque`, `hover_force`, `step_lift_force`, `impact_knockdown`,
  `balance_*`, `control_forces`, `prop_sample`/`prop_bound`).
  `src/fan_light.blood`: pure-Blood DDA `fan_cast` + additive `fan_shine` from
  b2d Cavern, tested and available as a reference/fallback; not wired into the
  GPU sweep pipeline. `src/path.blood` + `src/path_tests.blood`: pure-Blood
  2D `Paths` (JPS/bucket queue) + `Flow` (multi-goal flow field) ported from
  b2d v0.12.0 with 7 tests; tested utility module, not wired into gameplay.
  `src/normal_map.blood` + `src/normal_map_tests.blood`: pure procedural
  surface height/spec bake (wall bricks, floor slabs + value-noise puddle
  ripples, platforms, crystal/neon facets, box/ball props), normal encode and
  hash/noise helpers; consumed by `game_core` raster paths.
- `src/tileset.blood` + `src/tileset_tests.blood` + `tools/gen_tileset.py` +
  `assets/tileset.png`: generated 4-family 32 px tileset atlas (512×1344 RGBA,
  660 frames) and pure runtime helpers (hash, 47-blob mask/index, frame
  pickers, contact AO, orientation). `raster_tile_base` blits one atlas frame
  per tile into `albedo.rgb` (+ binary `occ.r`, zeroing GBA before emissive
  repaint); open tiles apply per-pixel contact AO; `raster_tile` re-rasters the
  3×3 neighbourhood; `clear_rect_base` re-blits clipped base tiles for prop
  dirty rects without touching `occ.GBA`.
  `src/game_core.blood`: shared `Game`, physics/step/raster, camera/aim,
  destructible/dynamic-light hooks (dirty rects, `raster_tile`,
  `set_tile_live`, `move_emissive`/`add_emissive`/`remove_emissive`, glowing
  fruit sway demo), `create_player_body`/`drive_step`/`player_supported`,
  hover/step-assist rays, dynamic prop bodies and albedo/occ/normal prop
  painting (`sync_props`, `clear_rect_base`, `draw_props_in_rect`,
  `paint_all_props`), world normal-map bake in `raster_tile_base` /
  `write_tile_normal_pixel` (`Game.normal` CPU mirror).
  `src/passes_core.blood`: shared `Passes` runtime pipeline
  (material/sweep/display/composite, full/region uploads including normal
  map slot 9 and light-direction field slot 10).
  `src/main.blood` + `src/passes.blood`: thin native shell (CLI, hotkeys,
  presets, tuning). `src/phys_harness.blood` + `src/phys_tests.blood`: native
  `--phystest` arena and pure helper unit tests.
- `shaders/`: six WGSL shaders loaded by `Passes.reload` and hot-reloaded live:
  `material`, `sweep`, `project`, `composite`, `vis_raw`, `vis_blur`.

## Ecosystem research
- Discovery sources: https://blood.directory/ (static directory),
  https://blood-watch.kit-langton.workers.dev/ (hourly repo/line tracker),
  https://buildwithblood.com/ (showcase; check freshness).
- Check existing Blood game engines/games too, not only new repos — notably
  `bjarneo/b2d` (v0.16.0 verified on Blood 0.0.28; menus/widgets/cells/virtual
  lists/gamepad/touch; see b2d's `docs/menus.md`, `src/menu.blood`, `src/widgets.blood`),
  `Joseluk/bgpu`, `Blood-Libs/taffy`, `Morphexe/hematite`,
  `anveld-dev/bandage`.
- Research library (not in git): `/mnt/torrents/Projects/blood/research-2026-12-28/`
  — start at its `README.md` (`reports/` curated, `reports/archive/` superseded,
  `raw/` unindexed source material). Project docs map and tiers: `docs/README.md`.

## Gotchas
- All six WGSL `Params` structs must stay byte-identical to the 256-byte uniform
  layout (64 4-byte scalars). `gpu_exec.h`'s `GeParams` names/comments are a
  stale legacy snapshot — source of truth is the six `Params` structs plus the
  offsets written in `src/passes_core.blood` / `src/passes.blood`. Offsets:
  0..20 dims/bins/dirs; 24 filter_strength; 28 emission_scale; 32 time; 36
  flash_mode; 40/44 player_x/y; 48/52 facing_x/y; 56/60 flash offset/radius;
  64 player_gain (0.5); 68/72 cell_x0/y0 (u32); 76 bin_set (u32); 80
  beam_range; 84 beam_fade; 88/92 cone inner/outer; 96/100/104 ambient RGB;
  108/112/116 radiance/emit_near/beam gains; 120/124/128 beam RGB; 132/136
  bloom radius/sigma; 140 beam_atten; 144 light_atten; 148/152 vision
  radius/soft; 156/160 personal_gain/radius; 164/168 vis_blur reserved0/1
  (horizontal/vertical flag, dilation-vs-blur flag, rewritten each frame);
  172/176/180 bounce_gain/beam_penumbra/direct_beam_gain; 184/188
  mask_aa_strength/flash_bounce_gain; 192/196 player_cos/sin; 200/204
  prop_vision_mode/normal_strength; 208/212 step/frame; 216..228 view rect
  x/y/w/h; 232/236 out dims; 240/244 spec_gain/core_gain; 248/252
  wall_depth/wall_fade (keep wall_depth <= tile width or walls go see-through).
  Frame uniforms (incl. `player_x/y` for 50% absorption) must be set before the
  material dispatch. Tuning defaults: `light_atten 0.00093`, `wall_depth 8`,
  `wall_fade 20`, `bounce_gain 0.6`, `beam_penumbra 14`, `direct_beam_gain 1.5`,
  `flash_bounce_gain 0.8`, `beam_fade 1350`, `beam_atten 0.00053`,
  `mask_aa_strength 0.75`, `props_block_vision 1`, `normal_strength 1.0`,
  `spec_gain 0.8`.
- Physics is Box2D 3.2 C (`src/box2d.blood`, 29 raw bindings: capsule,
  force/torque/mass/rotation, query cast; no joints/CCD/contact-events yet)
  with greedy solid rectangles/platform boxes. Filter categories: 1 tile,
  2 player, 4 prop, 8 query; support/hover rays mask 1|4=5, step-assist rays
  mask 1 (tiles only). Player is a density-20 dynamic capsule (R=12 px,
  half-segment=5 px, mass ~5.5 kg), friction/restitution 0, upright PD torque
  (4 Hz, zeta 0.9, ±300 rad/s²) with angular damping 2.5, tilt clamp ±0.70 rad
  and omega clamp ±6 rad/s. `drive_step` drives horizontal motion with a
  capped goal-velocity force (`MAX_ACCEL=22 m/s² × mass`, 1.6× reversal boost,
  air control 0.5), capped jump impulse (`mass × JUMP_IMPULSE_MAX=22 m/s`),
  3-ray hover spring (`HOVER_ENABLED=true`, ride 8 px, ray 22 px, 8 Hz/zeta 1,
  max lift 4× gravity; rays hit tiles+props) and tile-only step assist
  (2.5 m/s upward goal velocity into a ≤1-tile riser). Knockdown triggers on
  external dv (|dx|>7 m/s, |dy|>14 m/s), tilt >0.45 rad or omega >12 rad/s;
  locks steering/upright/hover for 18 ticks then ramps authority over 20;
  landing/jump/wall-walk impulses do not trigger. Grounding is 3 down rays from
  player center against tiles+props (range 17+8+4 px, |vy|≤2.5 m/s,
  normal.y>0.45) OR the tile probe gated by |vy|<120 px/s; `Game.char`
  (`CharState`) owns coyote/buffer/variable jump, plus one `air_jumps` charge.
  All shapes set restitution 0; tiles/crates friction 0.6, balls 0.5, player 0.
  `build_physics` destroys/recreates the whole world on regeneration and on
  `set_tile_live` collision-class changes, rebuilding crates/balls too; spawned
  crates (light density 2.5, every 4th heavy 120, half 12 px) and balls
  (density 16, radius 10 px) are placed at floor rest height, skip near-spawn/
  overlapping props, and are dynamic. Tile edits have no gameplay caller, so
  incrementality is not required yet; if gameplay destruction arrives bind
  `b2DestroyBody`, track rect→body IDs and rebuild only intersecting statics.
  `tools/gen_box2d.py` validates required structs/functions.
- Dynamic props paint `albedo` and `occ.r` with strongest-wins max encoding:
  0 open, 128 light-only prop, 192 vision-blocking prop, 255 wall.
  `prop_blocks_vision` (kind >= 3 natural log/boulder and extent >= 14 px;
  crates/balls never) picks 192 vs 128. `sync_props` reads body transforms each
  step, clears old/new bounds with `clear_rect_base` (restores tile base
  occ.r), redraws intersecting props (`draw_prop_clipped`/`prop_sample`: wood
  crate, steel crate, striped orange ball; rotated with body), and queues
  `dirty_rects`. `raster_world` repaints all props; `raster_tile` repaints
  overlapping props. Camera uses `camera_smooth` exponential follow
  (`cam_x`/`cam_y`, ~15/s X, ~10/s Y); `camera_view_at` clamps to scene bounds.
  Committed `gen_config.json` uses `lamp_density: 0.5` (in-code
  `default_config` 1.0; worldgen clamps 0..8); `lamp_density: 0` leaves only
  the 3 `setup_fruits` fruit lamps + flashlight as emitters.
- Lighting is runtime per-frame: material (`pipe3 bind4`) -> sweep horizontal
  (`bin_set=0`, `ceil(light_w/4)` chunks) -> sweep vertical (`bin_set=1`,
  `ceil(light_h/4)` chunks) -> display (`pipe1 bind2`) -> composite (`pipe2
  bind3`). `sweep.wgsl` advances 4 sequential steps/dispatch in workgroup shared
  memory (11 owned + 4 halo rows, 15×17 threads, explicit f16 rounding): at
  512×224 d16 that is 184 sweep dispatches (191 compute ops + composite draw)
  instead of 736 (743 + draw). Full texture upload (albedo 0, occ 1, normal 9)
  only on world dirty; dynamic changes use `GpuUpload.upload_tex_rect`
  (`ge_upload_tex_rect`) from `Game.dirty_rects`; `ge_sweep` batches step
  uniform snapshots + ping-pong dispatches in C. Bind group layout has 9
  entries (0/1/2 sampled, 3 uniform, 4 rgba16float storage, 5/6/7 sampled, 8
  second rgba16float storage; missing entries default 1×1/zero). `bind_all`
  maps pipes 0..9 with per-pipe lists: project `b2 = [2,3,1,0,4,6,7,8,10]`,
  composite `b3 = [0,4,1,0,6,7,9,10]`, material `b4 = [1,0,1,0,5,4]`, sweep
  `b0 = [2,5,1,0,3]`/`b1 = [3,5,1,0,2]`, vis_raw `b5 = [1,1,1,0,6]`, mask
  passes `b6..b9` on slots 6/7/8.
- Light-map presets must keep square cells aligned to the 32 px tile grid:
  `128×56`, `256×112`, `512×224` (512×224 = 8 px cells). Cell size must divide
  32 so aligned wall cells stay exactly solid/open; props use 3×3 sub-cell
  coverage for partial cells.
- Sweep saved-bin parity: one dispatch has a single `outImg`, so all 4 steps of
  a chunk write saved averages to the same slot. Even chunk (`step / 4` even)
  writes slots 3 (state) and 3 (saved), odd chunk writes slot 2; `project.wgsl`
  reads slot 3 for even `step / 4`, slot 2 for odd (reduces to old step parity
  when `CHUNK_STEPS = 1`).
- Emissive lamps are discs painted into `occ` GBA (`paint_emissive`); dynamic
  lamps/fruit lights move via `move_emissive` (clears old disc, redraws all
  discs, queues union dirty rect). `set_tile_live`/`raster_tile` re-raster a
  32px tile and rebuild Box2D if collision class changes. Never write occ R
  into GBA; row 0 is ordinary solid border, no lamp table.
- Vision: per-pixel 32px tile-DDA (`shaders/vis_raw.wgsl`) with
  `WALL_DEPTH=8`/`WALL_FADE=20`. R is the max over a radius-14 viewer disk:
  center ray + two vis-only rays from origins offset ±14 px perpendicular to
  the player→pixel direction (corner/ledge peeking); pixels <14 px from player
  are trivially visible. The center ray also supplies the light entry for the
  direct beam shadow. Wall tiles = center + 4 tile-corner occ samples all
  > 0.95 (255 walls only, so large vision props are never wall tiles). Non-wall
  tile segments march occ at ≤5 px steps with 3-step bisection tracking light
  entry (> 0.5: walls + all props) and vision entry (`prop_vision_mode` 0:
  none, 1: > 0.75 = 192, 2: > 0.4 = 128/192); beam shadow uses light entry,
  visibility uses vision entry. `material.wgsl` reuses the wall+light ray test
  (> 0.5 solid) for its facet `flash_at`. Mask textures are 1280×1280 RGBA16F
  slots 6/7/8 (`MASK_MAX=1280`), mask dims scaled by `min(1, 1280/max(out_w,
  out_h))`, `ceil(mw/8) × ceil(mh/8)` dispatch grid (5 mask dispatches):
  raw → 6; ±2 mask px max-dilation H then V (`reserved1=1, reserved0=1/0`;
  6→8→7); ±3-tap normalized separable Gaussian (7 taps, sigma 4 mask px;
  `reserved1=0`; 7→6→7); composite samples slot 7 via 4×4 B-spline when
  `mask_aa_strength > 0` and mixes the distance-adaptive wider Gaussian blur
  (±9 taps, sigma up to 8) that `vis_blur.wgsl` also applies to R and B.
  Visibility is purely multiplicative; no exact emitter cone mask, no memory,
  no outer-block neighbour rule.
- `material.wgsl` computes 3×3 occ coverage per cell (walls exact, props
  partial): transmission `A = (1 - cov) × player_absorb`; open part carries
  lamp emission (4×4 precheck + 8×8 taps), covered part carries albedo bounce
  weighted by `cov`; 2×2 capsule SDF sampling (uniform 192/196) for player
  absorption; sweep applies finite-range attenuation in `incoming()`. Personal
  light is dark-gated (fades as lamp luminance approaches 0.18), radius 64/gain
  0.28. `composite.wgsl` draws the player as a rotated capsule SDF (radius 12,
  half-segment 5) with rim band in both in-shadow and lit branches.
- Normal-mapped lighting: slot 9 = world normal map (RGBA8 4096×1792, R/G =
  normal xy `0.5+0.5*N`, B = height, A = spec/gloss; `Game.normal`, uploaded
  with albedo/occ); slot 10 = light-direction field (RGBA16F light_w×light_h,
  RG = luminance-weighted dominant direction toward light from saved sweep
  bins, |v| = confidence; written by `project.wgsl` binding 8, sampled by
  `composite.wgsl` binding 7). Composite binds normal at 6, multiplies swept/
  beam diffuse by `clamp(N.z + 0.85*dot(N.xy, dir)*conf, 0.05, 2)` (personal
  0.55, beam dir toward player), and adds Blinn-Phong `pow(N·H,
  mix(10,52,spec_mask)) * spec_mask * spec_gain` (lamp tinted by swept radiance
  × confidence, beam by beam color × 1.35). Flat normals + `spec_gain=0`
  reproduce pre-normal output to 1/255. Dials: `normal_strength` (204),
  `spec_gain` (240).
- Bounce lives in `material.wgsl` (bind `b4` has 6 entries: t0=occ, t1=albedo,
  binding5 = previous display radiance slot 4). Solid cells re-emit
  `albedo × 4-neighbour exterior irradiance × BOUNCE_GAIN / emission_scale`
  (172, 0.6 max) from the previous frame's display texture; converges in ~4
  frames, no extra dispatch/texture. Solid cells also add bounded flashlight
  irradiance (`flash_at(cell_center)`, same cone/DDA shadow, weighted by
  `flash_bounce_gain` 188) to the bounce seed; composite solid faces shade from
  adjacent open-cell radiance (`sample_indirect`) to avoid double-counting the
  direct cone. Open cells carry lamps only: **never inject a flashlight cone
  into per-cell isotropic emission** — the sweep integrates over beam area and
  all directions, so brightness grows with visible beam length and clips white.
  Instead the flashlight is analytic direct light in `vis_raw.wgsl` B using the
  player→pixel 32 px tile-DDA's `first_entry` (`beam = flash_scale × cone ×
  range × shadow / (1 + dist × beam_atten)`, one bounded scalar,
  `BEAM_PENUMBRA=14` at 176), passed unchanged through `vis_blur.wgsl`, and
  added once in `composite.wgsl` as `alb × beam_rgb × B × vis ×
  DIRECT_BEAM_GAIN` (180). Keeps bulb flare/player tint; no double counting.
- Native `gpu_exec.c` optionally requests `WGPUFeatureName_TimestampQuery`
  (4-query set: compute pass start/end, draw pass start/end) and exposes
  `ge_gpu_time_ns(ctx, [compute_ns, draw_ns])` — a non-stalling async readback
  returning 1 when a sample is ready. `--bench` prints compute/draw p50/max;
  `P` in the window prints the latest sample.
- `lib/libwgpu_native.so` / `wgpu_native.dll` are gitignored drop-in binaries
  from `Joseluk/bgpu` release `bgpu-native-v0.1.4` (MIT, built with Blood
  0.0.25, wgpu-native v29.0.1.1 ABI, byte-identical WebGPU headers). Restore
  from `https://github.com/Joseluk/bgpu/releases/download/bgpu-native-v0.1.4/bgpu-native-{linux,windows}-x86_64.zip`
  and verify with `SHA256SUMS`; wgpu-native 29.0.1.1 is an equivalent fallback.
- Do not commit `.blood`, native `v2`, `tools/ge_test`,
  `lib/libwgpu_native.so`, or `.ppm` frames.
- Tileset atlas layout constants are duplicated in `tools/gen_tileset.py` and
  `src/tileset.blood` (keep in sync): 165 frames/family = 141 wall (3 sets ×
  47 normalized blob keys in ascending mask order, index 46 = 255 interior) +
  3 extra interior fills + 4 floor bases + 8 decals + 5 platforms + 2 neon +
  2 crystal; hash `ts_h32` matches the Python generator. Wall frames are never
  rotated/mirrored (bevel must face up); floor/decal frames rotate 90° and
  optionally mirror by hash. Family = `cfg.biome % 4`. `albedo.a` stays 255
  (normal/reflectivity data lives in slot 9 normal map); `assets/tileset.png`
  loads relative to cwd like `gen_config.json`.
