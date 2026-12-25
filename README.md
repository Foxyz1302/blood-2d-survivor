# Blood 2D Survivor — Proof of Concept

Working-name proof of concept for a 2D survivor-like built in the
Blood language (v0.0.22), with Box2D 3.2 physics, procedural
rooms, a baked world-space radiance-sweeping lightmap, and a browser/WebGPU
target compiled to WebAssembly.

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
- **Per-pixel visibility** (`shaders/composite.wgsl`): 32px tile-DDA line of
  sight gives continuous vision/shadow boundaries at any resolution.
- **Dynamic emissive demo**: glowing fruit lamps near spawn sway more as the
  player passes; `web_move_emissive` / `web_break_tile` debug exports expose
  moving lamps and destructible tile updates.
- **Smooth vision + memory**: `passes_core.blood` casts 256 CPU tile-DDA rays
  per render frame and uploads entry distances (16-bit, polar table in albedo
  alpha row 0); `composite.wgsl` bilinearly interpolates the polar limit for
  open pixels (smooth angular penumbra + radial fade, no SDF ringing/teeth or
  silhouette spikes). Solid blocks show the whole outer wall layer when an
  adjacent open tile is visible; deep walls/behind-wall are blocked. Explored
  tiles are remembered on CPU only when actually lit (personal/flashlight/lamp
  LOS) and stored in top-left `occ.G`; composite shows them as a dim grey-blue
  memory layer with no lamp/radiance leak. Dark-gated personal light (radius
  96) reveals nearby floor in darkness.
- **Physics**: simple Box2D box/rect prototype for now; proper character
  controller deferred (rounded/segment/CCD experiment reverted).
- **Frametime profiler**: web overlay (settings panel or `P`) with graph,
  p50/p95/max, JS step/frame timings and spike ring; native `P`/periodic
  rolling stats, hotkeys `1..5` / `[` `]` for grid presets, window-title HUD.
- **Flashlight + player light**: mouse/touch aim mapped through the camera,
  cone beam, subtle personal aura, no player self-emission in the light
  field.
- **Double jump** with variable jump height.
- **Shared Blood core**: `src/game_core.blood` + `src/passes_core.blood` are
  the single implementation used by both targets (web copies are synced by
  `web/build.sh` and compiled to wasm).
- **Native Linux target** (`gpu_exec.c`, SDL3 + wgpu-native) and **web/WASM
  target** (`web/`: plain-JS WebGPU host + Box2D WASM; no browser framework).

## Run the web POC

Requirements: a WebGPU-capable browser (desktop Chrome/Edge, or Chrome on
Android with WebGPU) and a secure context (`http://localhost` or HTTPS).
The repo includes a prebuilt `web/game.wasm` so no compiler is needed just
to run it.

```sh
python3 web/serve.py          # no-cache static server on 0.0.0.0:8081
# open http://localhost:8081/?v=4
```

`serve.py` sets `Cache-Control: no-store`; the `?v=4` query is the module
cache-buster for `index.html`/`app.js`/`host.js`.

On a phone connected via SSH local port forwarding (Termius Local rule:
phone local 8081 → PC 127.0.0.1:8081), open `http://localhost:8081/?v=4`.

Native runs with `./v2 [seed]`; hotkeys: `1` Minimal `128×56 d8`,
`2` Low `256×112 d8`, `3` Medium `256×112 d16`, `4` High `512×224 d8`,
`5` Ultra `512×224 d16`, `[`/`]` cycle, `P` print frame-time summary,
`H` help. Web settings panel has quality/FPS cap/profiler; `P` toggles it.

Controls:

| Action | Touch | Keyboard / mouse |
|---|---|---|
| Move left / right | hold ◀ / ▶ | ← / → or A / D |
| Jump (hold higher; one air jump) | hold JUMP | hold Space / W / ↑ |
| Aim flashlight | touch/drag on scene | move mouse |
| Cycle flashlight (Off/Full/Half/Strobe) | 🔦 | V |
| Reseed world | ⟳ Reseed | R |
| Quality / 30 FPS cap | ⚙ panel | — |

URL parameter `?seed=<u64>` selects the initial world seed (default `42`).

Presets in `web/app.js`:

| Preset | Canvas backing max | Light map (world cells) | Dirs |
|---|---|---|---|
| Minimal | 360 px wide / ≤72.7k px | 128×56 | 8 |
| Low | 480 px wide / ≤129.6k px | 256×112 | 8 |
| Medium | 640 px wide / ≤230.4k px | 256×112 | 8 |
| High | 960 px wide / ≤518.4k px | 512×224 | 8 |
| Ultra | 1280 px wide / ≤921.6k px | 512×224 | 16 |

Native default matches Ultra (`512×224`, dirs 16, bins 8).

The light map is baked once on load, reseed, or when the preset's light
grid/dirs changes; steady-state frames only run the view-window display
pass and the composite.

## Build from source

### Web / WASM

Requirements: Blood 0.0.22, clang with a `wasm32` target, `wasm-ld`, Node.js
for the tests.

```sh
cd web
./build.sh
node tools/test_wasm_logic.mjs
node tools/test_host_mock.mjs
node tools/test_app_mock.mjs
```

`build.sh` copies shared modules (`gpu_exec`, `ecs`, `worldgen`, `box2d`)
from `../src` into `web/src`, then compiles `game_web` to `game.wasm`.
`web/shaders/*.wgsl` are symlinks to the shared root `shaders/`.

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
  per-pixel multi-origin disc-LOS visibility over 32 px tiles (5 lateral
  disc samples, 22 px emitter radius, wall depth 2 px / fade 34 px), stronger
  dark-gated personal light (invisible in lit rooms, reveals floor in dark),
  flashlight cone, emissive bloom from `occ`, and player overlay.
  Sweep transports attenuated radiance (`light_atten`) so light has finite
  reach; material uses analytic player-AABB/cell overlap + denser emitter
  sampling to avoid moving blockiness.
- **Dynamic updates** (`src/game_core.blood`): `DirtyRect` queue +
  `raster_tile`/`set_tile_live` (destructible tiles), `move_emissive` /
  `add_emissive` / `remove_emissive` (moving lamps/fruit lights) upload only
  changed regions through `ge_upload_tex_rect`; full upload only on
  world regen.
- **Executor** (`gpu_exec.c`, `web/host.js`): fixed 5-binding layout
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
web/            Browser POC: app.js, host.js, WebGPU executor host, WASM
web/src/        web-only Blood API/game/passes + synced shared modules
web/third_party/box2d  Box2D 3.2 source (MIT) for the WASM build
tools/          Box2D binding generator + API dump + headless GPU test C
docs/notes/     Archived initial contract/perf/uniform notes
include/        Vendored WebGPU headers for the native executor
```
