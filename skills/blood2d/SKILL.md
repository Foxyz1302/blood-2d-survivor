---
name: blood2d
description: Make, change, test and speed up this Blood 0.0.26 2D survivor POC (native SDL3/wgpu-native + WebGPU/wasm32). Use when working on src/*.blood, shaders/*.wgsl, web/*, or when asking about Game, Passes, Box2D, lighting, presets or headless capture in this project.
---

# blood2d

A 2D survivor-like POC in Blood 0.0.26: procedural 128x56-tile rooms, Box2D 3.2
physics, and a per-frame radiance sweep (material -> sweep -> display -> vision
mask -> composite). Native uses SDL3 + wgpu-native 29 C ABI (`lib/libwgpu_native.so` is bgpu-native
v0.1.4, pixel-identical); web compiles the same shared core to wasm32 and
drives it from plain JS (`web/host.js`). This is not b2d:
do not use `b2d.Host`, `b2d.open`, `g.dt()` or any other b2d names. Language docs:
https://blood-lang.org.

## Commands

Blood 0.0.26 compiler: `BLOOD=/mnt/torrents/Projects/blood/tools/blood-0.0.26/blood`
with `BLOOD_CACHE_DIR=/mnt/torrents/Projects/blood/.blood-cache` and
`BLOOD_CACHE_MAX_GB=64`.

```sh
$BLOOD check
$BLOOD test
$BLOOD build --release -o v2
./v2                          # window
./v2 --headless 120 out.ppm   # deterministic frame dump
./v2 --headless-off 120 out.ppm
./v2 --jumptest               # tap vs held jump apex
./v2 --bench 20               # CPU submit only, no GPU wait
cd web && ./build.sh          # syncs shared src/*.blood into web/src, builds game.wasm
cd web && node tools/test_wasm_logic.mjs
cd web && node tools/test_host_mock.mjs
cd web && node tools/test_app_mock.mjs
python3 web/serve.py          # port 8081, no-store
```

Run native check/test/build and all three web Node tests when shared Blood,
shader or web runtime code changes. `web/game.wasm` is committed so web runs
without the compiler; rebuild it after `web/src` or shared Blood changes.

## Program shape and rules

- `main()` provides the services once; every function using them declares
  `needs`. Native: `provide { Sdl, GpuExec, GpuSweep, GpuUpload, Box2d, std.sys.Host }`.
  Nothing provides `b2d.Host`.
- Pass mutable state explicitly: `step(mut g, input, DT)`,
  `Passes.frame(mut g.passes, ...)`, `Passes.configure(mut g.passes, ...)`.
  Service calls stay plain: `GpuExec.set_u32(ctx, ...)`, `Sdl.ticks_ns()`.
- Blood idioms: `pub`/`priv` explicit, `let` is mutable (no `let mut`), no
  trailing semicolons, no comments unless asked (`///` exported docs only).
- Write f32 literals with a decimal point: `10.0`, not `10`.
- Shared core: `src/game_core.blood`, `src/passes_core.blood`, `src/box2d.blood`,
  `src/ecs.blood`, `src/worldgen.blood`. Thin shells: `src/main.blood` +
  `src/passes.blood` (native), `web/src/web_game.blood`, `web_passes.blood`,
  `web_api.blood` (web). `web/build.sh` copies the shared files into `web/src`,
  so edit the originals in `src/`. `shaders/*.wgsl` are shared; `web/shaders/*.wgsl`
  are relative symlinks. Fixed physics `DT = 1.0 / 60.0`; accumulator with at most
  5 steps/frame, interpolated render position; input edge detection in `step()`.
- Input bits: `IN_LEFT=1`, `IN_RIGHT=2`, `IN_JUMP=16`, `IN_VISION=32`,
  `IN_RESTART=64`. Scene `4096x1792`, 32 px tiles, `SCALE=50.0` px/m, y flipped
  (`to_my`/`to_py`). Default seed 42.

## Capture and controls

- Headless: `./v2 --headless 120 out.ppm` steps 120 frames with scripted input
  (right on frames 10..90, jump on 30 and 70, vision pulse on 5), renders the
  composite and writes PPM. `--headless-off` forces flash mode 0.
- Env capture (b2d-style, native): `B2D_SHOT=FRAME:path.png` renders frame N with
  the same scripted input, readback + PNG encode, then exits 0;
  `B2D_FILM=FRAMES:prefix` writes `prefix_NNN.png` every `B2D_EVERY` (default 60).
  Old `--headless` PPM stays intact. Fixed `DT` and seed make runs comparable.
  No keys are pressed in capture mode: start the game in the state you want to see.
- Native hotkeys: `1..5` quality presets, `[` / `]` cycle, `P` frame-time summary
  (also printed every 300 frames), `H` or `?` help, `Esc` quit. Window title shows
  preset/grid/dirs. Web: `P` toggles profiler, `V` vision pulse, `R` restart,
  `A`/`D`/arrows move, `Space`/`W`/Up jump; `web/app.js` settings panel + Auto.
- Debug hooks: `window.__bloodWeb.getProfile()`, `setProfile(name)`, `setQuality`,
  `setProfiler`, `moveEmissive`, `breakTile`. Bump `?v=` in `web/index.html` and
  the `host.js` import in `web/app.js` when JS changes; use `python3 web/serve.py`
  so stale phone caches drop.

## Quality presets

- All light grids use square cells aligned to the 32 px tile grid: `128x56`
  (32 px cells), `256x112` (16 px), `512x224` (8 px). Cell size must divide 32
  so material solidity from one `occ` sample is exact. `BINS=8`, dirs 8 or 16.
- Native `preset_dims`: 1 Minimal 128x56 d8, 2 Low 256x112 d8, 3 Medium 256x112
  d16, 4 High 512x224 d8, 5 Ultra 512x224 d16 (default Ultra, blur off).
- Web `PRESETS` add canvas backing widths 360/480/640/960/1280 and `maxPixels`;
  Auto ladder minimal..ultra starts at low on touch, tuned on 60-frame rAF
  average (down at >21.5 ms, up at <12.5 ms). Pure canvas resize only changes
  `out_w`/`out_h` uniforms; call `Passes.configure` only when grid/dirs change.

## GPU, uniforms and vision

- 256-byte uniform blob (`GeParams`); all six WGSL `Params` structs must stay
  byte-identical. Frame uniforms (including `player_x`/`player_y` at offsets
  40/44 for 50% absorption) must be set before the material dispatch.
  Key offsets: 64 `player_gain` (0.5), 68/72 `cell_x0`/`cell_y0` (u32),
  76 `bin_set` (u32), 144 `light_atten` (0.0014 per-px decay), 148 `vision_radius`
  (22.0), 152 `vision_soft` (2.0), 156 `personal_gain` (0.28), 160
  `personal_radius` (64.0), 164..204 reserved, 208 `step`, 216..228 view rect,
  232/236 out dims, 248/252 wall depth/fade (32.0/12.0 in `passes_core.blood`;
  keep wall depth <= tile width or walls become see-through).
- Bind layout has 6 entries in native `gpu_exec.c` and `web/host.js` (binding 5
  sampled texture, default 1x1). `bind_all` maps pipes to bind slots 0..9;
  material is `pipe3 bind4`, display is `pipe1 bind2`, composite is `pipe2 bind3`.
  Saved-bin parity: even step writes slot 3, odd writes slot 2; display reads
  slot 3 for even step, slot 2 for odd. `ge_sweep` batches step uniform
  snapshots + ping-pong dispatches identically in C and JS host.
- Vision: exact clean baseline per-pixel 32 px tile-DDA (`shaders/vis_raw.wgsl`,
  same `visibility_at`, wall depth/fade geometry), then `vis_blur.wgsl`, then
  max-dilation (reserved1>0.5; radius 8 mask px ~16 scene px horizontal then
  vertical; slot 6 -> 8 -> 7), then separable 17-tap Gaussian (sigma 4 mask px,
  reserved1=0; 7 -> 6 -> 7); composite samples slot 7 bilinearly via binding 5.
  Mask textures 640x640 RGBA16F slots 6/7/8, fixed 80x80 dispatch (5 mask
  dispatches). No emitter cone mask, no memory, no outer-block neighbour rule.
  Floor albedo pattern is baseline; personal light is dark-gated near lamps.
- Box2D 3.2 C (`src/box2d.blood`, 18 raw bindings, no joints/CCD/events yet):
  greedy merged solid rectangles + platform boxes and a 22x34 sharp box player.
  `Game.char` (`CharState` + `char_update`) drives grounded/coyote/buffer/hold
  plus one `air_jumps` charge; `JUMP_HOLD_TICKS=14` preserves held-jump apex.
  `build_physics` destroys and recreates the entire world on regeneration and
  on `set_tile_live` collision-class changes — make it incremental before
  ragdoll bodies/joints can survive tile breaks.

## Dynamic uploads and speed

- Per `Passes.frame`: 1 material dispatch, 2 `ge_sweep` batches (`bin_set=0`
  horizontal `light_w` steps, `bin_set=1` vertical `light_h` steps, `step_offset=208`),
  1 view-clipped display dispatch, 5 vision mask dispatches at 80x80, 1 composite
  draw, and present unless headless. Sweep is ~75-80% of GPU time: lower
  `light_w`/`light_h`/`dirs` first.
- Full `GpuExec.upload_tex` of albedo (slot 0) and occ (slot 1) only when
  `g.dirty` (world regeneration / shader reload; ~22 MB). Dynamic lamp and tile
  edits queue `g.dirty_rects` via `queue_dirty_rect` (merges overlaps, collapses
  to one bounding rect past 32 rects) and upload with `GpuUpload.upload_tex_rect`
  (`ge_upload_tex_rect`): 32x32 tile for `raster_tile`, union bbox +-10 px around
  old/new disc for `move_emissive`/`add_emissive`/`remove_emissive`. The shell
  clears `g.dirty` and `g.dirty_rects` after `Passes.frame`; never leave them set.
- Emissive lamps are 8 px radius discs painted into `occ` GBA by
  `paint_emissive`; never write `occ` R into GBA. Row 0 is an ordinary solid
  border, no lamp table.
- What breaks ordering: `ge_dispatch` snapshots the 256 B uniform shadow at
  dispatch time, so set `bin_set`/`cell_x0`/`cell_y0`/`step` before the right
  batch and do not mutate shadow bytes mid-encode; keep even/odd bind parity;
  update `occ` before `Passes.frame`; keep C and JS `ge_sweep` identical.
  `Passes.reload` checks shader files every native frame and sets `g.dirty` on change.
- Profiler keys: native `P` prints p50/p95/max/avg ms over the last 300 frames;
  `--bench 20` and the window's frame time measure CPU submit/present, NOT GPU
  completion (verify GPU time with readback/timestamps before calling something
  GPU- or vsync-bound). Web `P` toggles the profiler; `__bloodWeb.getProfile()`
  exposes ring/stats (`dt`, `stepMs`, `frameMs`, spikes, `host.stats.dispatches`
  /`draws`, preset/grid/dirs/out dims, renderer info).

## b2d uptake modules (native)

- `src/audio.blood`: `SdlAudio` service + `Audio` (S16LE mono 44.1 kHz,
  16 voices, `audio_pulse` uses `pkg/audio`'s `audio.poly_blep`). `main` inits
  SDL video+audio+gamepad (`8240`), calls `audio_open`,
  `audio_tone`/`audio_pulse`/`audio_noise` on events and paces
  `audio_pump(mut a, audio_frames_for_ns(dt))` from SDL ticks; silent if no
  device. See `src/audio_tests.blood` for deterministic sample behavior.
- `src/input_map.blood`: `SdlPad` service + `pad_read(handle)` returning `IN_*`
  bits; first gamepad opened with `SdlPad.open_gamepad(0)` and OR-ed with
  keyboard `held` each frame.
- `src/char_controller.blood`: `ground_probe` is the shared core's strict
  top-surface check; `CharState` + `char_update` (coyote/buffer/variable jump)
  now drive `Game.char` in `game_core.step` with `air_jumps` layered on top.
- `src/fan_light.blood`: pure-Blood Cavern-style DDA `fan_cast` + additive
  `fan_shine`, tested; not wired into the GPU sweep pipeline yet.
- `src/path.blood` + `src/path_tests.blood`: pure-Blood 2D `Paths` + `Flow`
  from b2d v0.12.0 (7 tests); tested utility module, no gameplay wiring yet.

## Look up exact names

There is no `docs/api.md` generated for this project. Use:
- `$BLOOD map --sig` — every public signature in the package and its deps.
- `src/game_core.blood` — `Game`, `new_game_core`, `step`, `default_config`,
  `camera_view`, `update_facing`, `raster_tile`, `set_tile_live`, emissive hooks.
- `src/passes_core.blood` — `Passes`, `Passes.init_core`/`configure`/`frame`,
  `GpuExec`/`GpuSweep`/`GpuUpload` signatures, uniform defaults, `bind_all`.
- `src/main.blood`, `src/passes.blood` — CLI, hotkeys, presets, shader reload.
- `AGENTS.md` — current project facts and gotchas; `gpu_exec.h` for the C uniform
  layout (older `docs/notes/` reports are dated measurements, verify before trusting).
