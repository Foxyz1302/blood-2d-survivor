---
name: blood2d
description: Make, change, test and capture this Blood 0.0.28 2D survivor POC (native SDL3/wgpu-native, Box2D 3.2, WGSL radiance sweep). Use when working on src/*.blood, shaders/*.wgsl, tools/* or when asking about Game, Passes, Box2D, lighting, visibility, tileset, presets or headless capture in this project.
---

# blood2d

A 2D survivor-like POC in Blood 0.0.28: procedural 128×56-tile rooms, Box2D
3.2 C physics, generated 32 px tileset atlas, and a per-frame radiance sweep
(material → sweep → display → composite) with normal maps, an analytic
shadowed flashlight, temporal bounce and a visibility mask. Native uses SDL3 +
`gpu_exec.c` against the wgpu-native 29 C ABI (`lib/libwgpu_native.so` is
bgpu-native v0.1.4). The web/WASM target is dropped. This is not b2d: do not
use `b2d.Host`, `b2d.open`, `g.dt()` or other b2d names. Language docs:
https://blood-lang.org.

**`AGENTS.md` is canonical** for commands, compiler/store paths, architecture,
the 256-byte uniform layout, bind groups, presets, controls and gotchas. Read
it before changing code; this skill is the working method.

## Working loop

```sh
$BLOOD check
$BLOOD test                       # 74 tests
$BLOOD build --release -o v2      # Blood/C changes need this + restart
./v2                              # window, default Ultra 512x224 d16
B2D_SHOT=90:out.png ./v2          # deterministic frame capture
B2D_FILM=120:prefix ./v2          # + B2D_EVERY (default 60), B2D_SETTLE
./v2 --headless 120 out.ppm
./v2 --bench 20                   # CPU submit + async GPU timestamp
./v2 --phystest                   # / --jumptest / --soundtest
```

- Inspect a rendered frame after visual changes instead of guessing. Use
  `B2D_SHOT`, `B2D_FILM` (+ `B2D_FLING=FRAME` for knockdown capture) or
  `--headless`; `tools/shot_sheet.py` tiles PNGs. `B2D_SETTLE` (default 4)
  converges temporal bounce before readback.
- `--bench`/hotkey `P` report CPU submit and non-stalling GPU timestamp
  samples; never treat CPU submit time as GPU or vsync cost.
- Live tuning: edit `tuning.json` while `./v2` runs (next-frame dials, clamped
  in `apply_tuning`, keys listed in `AGENTS.md`). WGSL shaders hot-reload via
  `Passes.reload`; atlases are polled every 30 frames. Blood/C changes still
  need a rebuild.
- Tileset: `python3 tools/gen_tileset.py` regenerates
  `assets/tileset.png`/`assets/tileset.json` (~6 s, deterministic; `--preview`
  writes mock cave maps to `$TMPDIR/tileset_preview`).

## Program shape and rules

- `main()` provides the services once; every function using them declares
  `needs`: `Sdl`, `SdlAudio`, `SdlPad`, `GpuExec`, `GpuSweep`, `GpuUpload`,
  `Box2d`, `std.sys.Host`. Nothing provides `b2d.Host`.
- Pass mutable state explicitly: `step(mut g, input, DT)`,
  `Passes.frame(mut g.passes, ...)`, `Passes.configure(mut g.passes, ...)`.
  Service calls stay plain: `GpuExec.set_u32(ctx, ...)`, `Sdl.ticks_ns()`.
- Blood idioms: `pub`/`priv` explicit; `let` is mutable (no `let mut`); no
  trailing semicolons; no comments unless asked (`///` exported docs only).
  Write f32 literals with a decimal point: `10.0`, not `10`.
- Shared core: `src/game_core.blood`, `src/passes_core.blood`,
  `src/box2d.blood`, `src/ecs.blood`, `src/worldgen.blood`. Thin native shell:
  `src/main.blood` + `src/passes.blood`. Shaders live in `shaders/*.wgsl`
  (six: material, sweep, project, composite, vis_raw, vis_blur).
- Fixed physics `DT = 1.0 / 60.0`; accumulator with at most 5 steps/frame and
  interpolated render position; input edge detection in `step()`.
- Constants: scene `4096×1792`, 32 px tiles, `SCALE=50.0` px/m, y flipped in
  physics (`to_my`/`to_py`), default seed 42. Input bits: `IN_LEFT=1`,
  `IN_RIGHT=2`, `IN_JUMP=16`, `IN_VISION=32`, `IN_RESTART=64`.
- Pure-helper modules stay free of GPU/FFI where possible and have
  `*_tests.blood`: `phys_controller`, `char_controller`, `sound_physics`,
  `normal_map`, `tileset`, `fan_light`, `path`, `worldgen`, `audio`, `box2d`.

## Where to change what

| Task | Files |
|---|---|
| Lighting/visibility/shader look | `shaders/*.wgsl`, `src/passes_core.blood`, `src/passes.blood`, `tuning.json` |
| Gameplay, physics wiring, raster/upload | `src/game_core.blood`, `src/worldgen.blood`, `src/phys_controller.blood`, `src/char_controller.blood` |
| Tileset atlas/autotiling/normal maps | `tools/gen_tileset.py`, `assets/`, `src/tileset.blood`, `src/normal_map.blood`, `src/game_core.blood` |
| Shell, CLI, hotkeys, capture, tuning watch | `src/main.blood`, `src/passes.blood`, `src/input_map.blood` |
| Audio/sound model | `src/audio.blood`, `src/sound_physics.blood` |
| Tests | `src/*_tests.blood` (74 `test "..."` blocks) |

## Ordering pitfalls

- `ge_dispatch`/`ge_draw` snapshot the 256-byte uniform shadow at dispatch
  time: set `bin_set`/`cell_x0`/`cell_y0`/`step` before the right dispatch and
  do not mutate shadow bytes mid-encode. Keep even/odd sweep ping-pong parity
  (`b0`/`b1`, saved slots 2/3).
- All six WGSL `Params` structs must stay byte-identical to the 256-byte
  layout (offsets in `AGENTS.md`; `gpu_exec.h`'s `GeParams` is a stale legacy
  snapshot). Do not grow the 9-entry bind group layout casually; `bind_all` in
  `passes_core.blood` maps pipes 0..9 to compact per-pipe slot lists (missing
  bindings default to 1×1/zero).
- Update `albedo`/`occ`/`normal` before `Passes.frame`; the shell clears
  `g.dirty`/`g.dirty_rects` after the frame. Full texture uploads only on
  world/shader/asset dirty; dynamic edits queue dirty rects.
- Prop `occ.r` is strongest-wins: 0 open, 128 light-only, 192 vision-blocking,
  255 wall. Never write occ R into GBA (emissive discs live there); row 0 is an
  ordinary solid border. Keep tileset layout constants in `tools/gen_tileset.py`
  and `src/tileset.blood` in sync.
- Flashlight is analytic direct light in `vis_raw.wgsl` B passed through
  `vis_blur.wgsl` and added once in `composite.wgsl`; never inject the cone
  into per-cell sweep emission (see `AGENTS.md` bounce/flashlight note).

## Look up exact names

No generated API doc exists. Use:
- `$BLOOD map --sig` — every public signature in the package and its deps.
- `src/game_core.blood` — `Game`, `new_game_core`, `step`, `default_config`,
  `camera_view`, `update_facing`, `raster_tile`, `set_tile_live`, emissive hooks.
- `src/passes_core.blood` — `Passes`, `Passes.init_core`/`configure`/`frame`,
  `GpuExec`/`GpuSweep`/`GpuUpload` signatures, uniform defaults, `bind_all`.
- `src/main.blood`, `src/passes.blood` — CLI, hotkeys, presets, tuning, reload.
- `AGENTS.md` — current facts and gotchas; `docs/README.md` — docs map.
  Archived notes in `docs/notes/archive/` and raw research material are dated
  evidence, not current truth: verify against code/AGENTS before trusting.
