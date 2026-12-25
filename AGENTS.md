# AGENTS.md — Blood 2D Survivor POC

## Overview
Browser/WebGPU + native Linux proof of concept for a 2D survivor-like built in
Blood 0.0.22 with Box2D 3.2, procedural 128×56-tile rooms, and a runtime
world-anchored radiance sweep (material → sweep → display → composite every
frame). Native uses SDL3 + wgpu-native; web compiles the same shared core to
wasm32 and drives it from plain JS WebGPU (`web/host.js`).

## Commands
- Blood compiler: `BLOOD=<path-to-blood-0.0.22/bin/blood>` (or `blood` on PATH).
- Native: `$BLOOD check`, `$BLOOD test` (9 tests), `$BLOOD build --release -o v2`.
- Native runs: `./v2` (window), `./v2 --headless 120 out.ppm`,
  `./v2 --bench 20`, `./v2 --jumptest`.
- Web build: `cd web && ./build.sh` (syncs `../src/{gpu_exec,ecs,worldgen,box2d,game_core,passes_core}.blood`
  into `web/src`, then builds `game.wasm`).
- Web tests: `cd web && node tools/test_wasm_logic.mjs`,
  `node tools/test_host_mock.mjs`, `node tools/test_app_mock.mjs`.
- Serve web: `python3 web/serve.py` (port 8081, `Cache-Control: no-store`).

## Verification loop
- Project follows the global rule: analyze/test only changes that touch
  testable code; run both native check/test/build and the three web Node tests
  when shared Blood or shader/web runtime code changes.
- `web/game.wasm` is committed so the POC runs without the Blood compiler;
  rebuild it after `web/src` or shared Blood changes.

## Structure
- `src/game_core.blood`: shared `Game`, physics/step/raster, camera/aim,
  destructible/dynamic-light hooks (dirty rects, `raster_tile`,
  `set_tile_live`, `move_emissive`/`add_emissive`/`remove_emissive`,
  glowing fruit sway demo). `src/passes_core.blood`: shared `Passes` runtime
  pipeline (material/sweep/display/composite, full/region uploads).
  `src/main.blood` + `src/passes.blood`: thin native shell.
- `shaders/`: shared WGSL used by both targets; `web/shaders/*.wgsl` are
  relative symlinks to `../../shaders/`.
- `web/src/web_game.blood`, `web_passes.blood`, `web_api.blood`: thin web
  wrappers/exports (including `web_move_emissive`, `web_break_tile`).
  Other `web/src/*.blood` files are copies synced by `web/build.sh`; edit the
  originals in `src/`.
- `web/app.js`: presets, controls, UI, Auto tuning; `web/host.js`: generic
  WebGPU implementation of the GpuExec imports.
- `web/serve.py`: no-cache server; bump `?v=` in `web/index.html` and the
  `host.js` import in `web/app.js` when JS changes so stale phone caches drop.

## Gotchas
- All four WGSL `Params` structs must stay byte-identical to the 256-byte
  uniform layout. Offsets 64 = player_gain (0.5), 68/72 = cell_x0/cell_y0
  (u32), 76 = bin_set (u32), 144 = light_atten (per-px distance decay),
  148 = vision_radius, 152 = vision_soft, 156 = personal_gain,
  160 = personal_radius (164..204 reserved), 208 = step, 216..228 = view
  rect, 232/236 = out dims, 248/252 = wall depth/fade (defaults 2/30; keep
  wall_depth < tile width to avoid see-through walls).
- Native hotkeys: 1..5 quality presets, [ ] cycle, P frame-time summary,
  H help; window title shows current preset/grid/dirs. Web profiler toggles
  via settings panel or P; `__bloodWeb.getProfile()` exposes ring/stats.
- Physics is the prototype Box2D greedy solid rectangles/platform boxes with a
  22x34 box player (sharp box, no CCD override); the rounded/segment/CCD
  experiment was reverted due corner snagging — proper character controller is
  deferred. Keep build_physics simple until that lands.
- Lighting is runtime per-frame: material pass (`pipe3 bind4`) -> sweep
  horizontal bins (`bin_set=0`, `light_w` steps) -> sweep vertical bins
  (`bin_set=1`, `light_h` steps) -> display pass (`pipe1 bind2`) -> composite
  (`pipe2 bind3`). Frame uniforms (incl. player_x/y for 50% absorption) must be
  set before the material dispatch. Full texture upload only on world dirty;
  dynamic changes use `GpuUpload.upload_tex_rect` (`ge_upload_tex_rect`) from
  `Game.dirty_rects`; `ge_sweep` batches step uniform snapshots + ping-pong
  dispatches in C and JS host identically.
- Light-map presets must keep square cells aligned to the 32 px tile grid:
  `128×56`, `256×112`, `512×224` (web + native presets; native grid of 512×224
  = 8 px cells). Cell size must divide 32 so material solidity from one occ
  sample is exact.
- Sweep saved-bin parity: even step writes slot 3, odd writes slot 2; display
  reads slot 3 for even step, slot 2 for odd.
- Emissive lamps are discs painted into `occ` GBA (`paint_emissive`); dynamic
  lamps/fruit lights move via `move_emissive` (clears old disc, redraws all
  discs, queues union dirty rect). `set_tile_live`/`raster_tile` re-raster a
  32px tile and rebuild Box2D if collision class changes. Never write occ R
  into GBA; row 0 is ordinary solid border, no lamp table.
- Vision: `passes_core.blood::upload_polar_visibility` casts 256 tile-DDA rays
  per rendered frame from the interpolated player position and uploads 16-bit
  first-wall-entry distances into albedo alpha at pixels (2*i,0)/(2*i+1,0).
  `composite.wgsl::visibility_at` bilinearly interpolates those distances over
  angle and fades by wall_fade (14) behind the hit; open pixels use that.
  Solid pixels use outer-layer block visibility: if any 4-neighbor open tile's
  center is visible, the whole solid tile shows (so wall block textures are
  readable without per-pixel slivers/teeth); otherwise solid pixel is hidden.
  Avoid SDF sphere tracing / discrete multi-ray average / silhouette corner
  tracking — all produced ringing, teeth, or band artifacts.
- Explored memory: `Game.memory` is a COLS*ROWS byte map; `update_memory` in
  `game_core.blood` marks tiles seen via tile-center DDA (radius 24 tiles) ONLY
  when `tile_lit` says the tile is lit (personal radius 120, flashlight cone
  & <1400px, or nearest 2 lamps <650px with lamp LOS). This prevents filling
  memory in pitch-black unlit rooms. Writes 255 to `occ.G` at scene pixel
  (tile_x, tile_y) — top-left 128x56 px of occ (border solid pixels). R stays
  255; material/bloom ignore GBA on solid cells; `raster_tile_base` restores G
  from g.memory. `composite.wgsl::memory_at` bilinearly samples occ.g and draws
  dim grey-blue desaturated memory (factor 0.16) where current vis is low;
  memory never includes lamp emission/radiance so lamps cannot bleed through
  walls.
- `material.wgsl` uses analytic AABB/cell overlap for player absorption and
  4x4 precheck + 8x8 emission taps on emitter cells; sweep applies finite-range
  attenuation in `incoming()`. Personal light is dark-gated (fades out as lamp
  luminance approaches 0.18); radius 96/gain 0.55 reveals dark-room floor while
  staying invisible in lit rooms.
- `web/third_party/box2d` is Box2D 3.2 source (MIT); keep its LICENSE.
- Do not commit `.blood`/`web/.blood`, native `v2`, `tools/ge_test`,
  `lib/libwgpu_native.so`, or `.ppm` frames.
