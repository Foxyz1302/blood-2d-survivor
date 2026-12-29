# Blood 2D Survivor — Proof of Concept

Working-name proof of concept for a 2D survivor-like built in the
Blood language (v0.0.22), with Box2D 3.2 physics, procedural
rooms, and a runtime world-space radiance-sweeping lightmap. The web/WASM
target was dropped for now (preserved in git history).

The current build is a runnable sandbox: explore a 128×56-tile procedural
world (22 rooms), run/jump/double-jump, aim a flashlight, toggle light
presets, and test lighting/visibility/player-absorption behaviour.

## What is in this POC

- **Blood 0.0.22 game core** (`src/`): fixed 60 Hz loop, SoA/ECS state,
  deterministic seeded worldgen, Box2D 3.2 direct bindings, procedural
  rasterised scene (albedo + occluder/emissive maps).
- **Runtime world-anchored radiance sweep** (`shaders/`): every frame builds
  an area-averaged material grid (emission + occluders + player 50%
  absorption), sweeps the whole 4096×1792 world into saved directional bins
  (8 bins × 8/16 dirs), and reconstructs radiance for the view. Nothing is
  static-baked: destructible tiles and moving/added/removed emissive lamps or
  fruit lights update through compact RGBA region uploads and appear in the
  next sweep.
- **Visibility mask** (`shaders/vis_raw.wgsl` + `vis_blur.wgsl`): clean
  baseline 32px tile-DDA mask widened by max-dilation (radius 8 mask px) and
  blurred by separable 17-tap Gaussian passes (sigma 4 mask px), sampled
  bilinearly by composite for radius see-around and smooth edges without
  changing baseline shadow geometry.
- **Dynamic emissive demo**: glowing fruit lamps near spawn sway more as the
  player passes; dynamic emissives/tile edits update through dirty-rect uploads.
- **Vision**: baseline tile-DDA visibility mask + dilation + 17-tap separable
  Gaussian blur (640×640 slots 6/7/8, 5 mask dispatches) — finite radius
  see-around and smooth edge; no memory layer, outer-block fill, polar/SDF
  tables, or exact emitter cone shadows.
- **Lighting keepers**: finite-range sweep attenuation, subtle dark-gated
  personal light (radius 64, gain 0.28), analytic player-cell absorption +
  denser emitter sampling, runtime dynamic sweep, fruit demo.
- **Physics**: simple Box2D box/rect prototype for now; proper character
  controller deferred (rounded/segment/CCD experiment reverted).
- **Frametime profiler**: native `P`/periodic rolling stats, hotkeys `1..5` /
  `[` `]` for grid presets, window-title HUD.
- **Flashlight + player light**: mouse/touch aim mapped through the camera,
  cone beam, subtle personal aura, no player self-emission in the light
  field.
- **Double jump** with variable jump height.
- **Native Linux target** (`gpu_exec.c`, SDL3 + wgpu-native).

## Build from source

### Native Linux

Requirements: Blood 0.0.22, SDL3, Box2D 3.2, wgpu-native 29 headers
(`include/webgpu/`) and `libwgpu_native.so` in `lib/` (not committed), plus
the Nix/Clang toolchain expected by the local Blood setup.

```sh
blood check
blood test                       # 9 tests
blood build --release -o v2
./v2 --jumptest
./v2 --headless 120 out.ppm      # write a headless frame
./v2 --bench 20                  # CPU submit timing (headless GPU)
```

The native binary expects `gen_config.json` and `shaders/*.wgsl` in the
current working directory.

## Live tuning and worldgen knobs

- `tuning.json` is re-read each frame by the native build (and re-applied on
  quality changes). `mask_aa_strength` (0..1, default 0.75) controls shadow-edge
  anti-aliasing: distance-adaptive Gaussian on both visibility `R` and analytic
  beam `B` in `vis_blur.wgsl`, plus a 4×4 B-spline mask upsample in
  `composite.wgsl`. `0.0` restores the exact pre-AA mask chain.
- `gen_config.json` `lamp_density` is a fractional `f32` (clamped 0..8):
  `0.0` generates no lamps, `1.0` reproduces the original ~30 lamps across
  22 rooms (27 generated + 3 fruit emissives), `0.3` ≈ 30% and `0.5` ≈ half
  of that count. Counts per room use deterministic golden-ratio dither over
  the room index so fractional values scale smoothly without perturbing the
  RNG stream at integer values. `setup_fruits` always adds 3 glowing fruit
  emissives near spawn regardless of `lamp_density`.

## Architecture notes

- **Scene**: 128×56 tiles, 32 px/tile → 4096×1792 px; 22 generated rooms;
  lamps are 8 px emissive discs in the occluder/emissive RGBA texture.
- **Material pass** (`shaders/material.wgsl`, every frame): one texel per
  light cell; area-averages emission over 4×4 samples, stores
  cell-size-scaled density (RGB) + transmission (A), and applies 50%
  player absorption in cells inside the player AABB. Cell sizes divide
  32 px so tile solidity is exact from one sample.
- **Sweep** (`shaders/sweep.wgsl`, every frame): 8 bins × 8/16 dirs, split
  into two orientation passes (`bin_set=0` horizontal bins, `bin_set=1`
  vertical bins) via the batched `ge_sweep` executor call; saved bin
  averages ping-pong between slots 2/3 by step parity.
- **Display pass** (`shaders/project.wgsl`): reconstructs averaged saved-bin
  radiance for the visible world-grid window into slot 4.
- **Composite** (`shaders/composite.wgsl`): bilinear world-radiance sample,
  bilinear blurred visibility mask (binding 5, slot 7), subtle dark-gated
  personal light (radius 64/gain 0.28), flashlight cone,
  emissive bloom from `occ`, and player overlay. Sweep transports attenuated
  radiance (`light_atten`); material uses analytic player-AABB/cell overlap +
  8x8 emitter-cell samples. Floor tile albedo is back to baseline.
- **Dynamic updates** (`src/game_core.blood`): `DirtyRect` queue +
  `raster_tile`/`set_tile_live` (destructible tiles), `move_emissive` /
  `add_emissive` / `remove_emissive` (moving lamps/fruit lights) upload only
  changed regions through `ge_upload_tex_rect`; full upload only on
  world regen.
- **Executor** (`gpu_exec.c`): fixed 6-entry bind layout
  (3 sampled textures, 256-byte uniform, rgba16float storage), plus batched
  `ge_sweep` and `ge_upload_tex_rect`; uniform offsets 68/72/76 hold
  `cell_x0`/`cell_y0`/`bin_set` (u32), offset 64 is player transmission
  (0.5).
- Historical design notes (initial contract/audit, bounce report, lighting
  research, world units/streaming/destruction/layers architecture) are in
  `docs/notes/`.

## Repo layout

```
src/            Blood native game, passes, worldgen, Box2D bindings, tests
shaders/        Shared WGSL: sweep, material, project (display), composite
tools/          Box2D binding generator + API dump + headless GPU test C
docs/notes/     Archived initial contract/perf/uniform notes
include/        Vendored WebGPU headers for the native executor
```
