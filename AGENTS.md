# AGENTS.md — Blood 2D Survivor POC

## Overview
Browser/WebGPU + native Linux proof of concept for a 2D survivor-like built in
Blood 0.0.22 with Box2D 3.2, procedural 128×56-tile rooms, and a baked
world-space radiance lightmap. Native uses SDL3 + wgpu-native; web compiles the
same core to wasm32 and drives it from plain JS WebGPU (`web/host.js`).

## Commands
- Blood compiler: `BLOOD=<path-to-blood-0.0.22/bin/blood>` (or `blood` on PATH).
- Native: `$BLOOD check`, `$BLOOD test` (9 tests), `$BLOOD build --release -o v2`.
- Native runs: `./v2` (window), `./v2 --headless 120 out.ppm`,
  `./v2 --bench 20`, `./v2 --jumptest`.
- Web build: `cd web && ./build.sh` (syncs `../src/{gpu_exec,ecs,worldgen,box2d}.blood`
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
- `src/`: native game (`main.blood`), pass setup/frame (`passes.blood`),
  worldgen/ECS/Box2D bindings, tests.
- `shaders/`: shared WGSL used by both targets; `web/shaders/*.wgsl` are
  relative symlinks to `../../shaders/`.
- `web/src/web_game.blood`, `web_passes.blood`, `web_api.blood`: web-only Blood.
  Other `web/src/*.blood` files are copies synced by `web/build.sh`; edit the
  originals in `src/`.
- `web/app.js`: presets, controls, UI, Auto tuning; `web/host.js`: generic
  WebGPU implementation of the GpuExec imports.
- `web/serve.py`: no-cache server; bump `?v=` in `web/index.html` and the
  `host.js` import in `web/app.js` when JS changes so stale phone caches drop.

## Gotchas
- All four WGSL `Params` structs must stay byte-identical to the 256-byte
  uniform layout. Offsets 64 = player_gain (0.5), 68/72 = cell_x0/cell_y0
  (u32), 76 = bin_set (u32), 208 = step, 216..228 = view rect, 232/236 = out
  dims, 248/252 = wall depth/fade.
- Light map is baked once per world/preset (`upload` or `passes.bake`): material
  pass -> sweep horizontal bins (`bin_set=0`, `light_w` steps) -> sweep vertical
  bins (`bin_set=1`, `light_h` steps). Steady-state frames dispatch only the
  display pass (`project.wgsl`) and composite.
- Light-map presets must keep square cells aligned to the 32 px tile grid:
  `128×56`, `256×112`, `512×224` (web), native `1024×448`. Cell size must
  divide 32 so material solidity from one occ sample is exact.
- Sweep saved-bin parity: even step writes slot 3, odd writes slot 2; display
  reads slot 3 for even step, slot 2 for odd.
- Lamp table lives in the GBA bytes of `occ` row 0 (solid top border, R stays
  255): pixel 0 G = lamp count; two pixels per lamp = packed x/y (12-bit each)
  then cr/cg/cb. `raster_world` in both `src/main.blood` and
  `web/src/web_game.blood` must write it; never overwrite row 0 R.
- Visibility is computed per pixel in `composite.wgsl` via 32 px tile DDA;
  `project.wgsl` still computes grid visibility only to gate the lamp-shadow
  loop. Keep `tile_solid` sampling occ R at `(tx*32+16, ty*32+16)`.
- `web/third_party/box2d` is Box2D 3.2 source (MIT); keep its LICENSE.
- Do not commit `.blood`/`web/.blood`, native `v2`, `tools/ge_test`,
  `lib/libwgpu_native.so`, or `.ppm` frames.
