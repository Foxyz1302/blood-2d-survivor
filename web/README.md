# Web / WebGPU / WASM build

Same Blood game core as the native target, compiled to
`wasm32-unknown-unknown` and driven by a plain-JS WebGPU host.

## Build

Requirements: Blood 0.0.22 (`$BLOOD` or `blood` on PATH), clang with a
`wasm32` target, `wasm-ld`, Node.js for tests.

```sh
./build.sh
node tools/test_wasm_logic.mjs
node tools/test_host_mock.mjs
node tools/test_app_mock.mjs
```

`build.sh` copies shared modules from `../src` (`gpu_exec`, `ecs`, `worldgen`,
`box2d`) into `web/src`; the rest of `web/src` is web-only. `game.wasm` is
committed so the POC can be served without a compiler.

Checks that need no GPU: `node --check app.js`, `node --check host.js`, and
the three Node tests above (the mock tests drive the committed `game.wasm`
against mock WebGPU/DOM layers).

## Serve

```sh
python3 serve.py        # 0.0.0.0:8081, Cache-Control: no-store
# open http://localhost:8081/?v=10
```

Serve over `http://localhost` or HTTPS (WebGPU secure-context requirement).
`serve.py` sends `no-store` headers. When JS changes, bump the `?v=` module
cache-buster in `index.html` (`app.js?v=10`) and the `host.js` import in
`app.js` (`host.js?v=10`) so phone/browser caches drop the old bundle.

## Files

- `app.js` — boot, input, HUD/panel, presets, Auto tuning, 30 FPS cap,
  optional frametime profiler (`P` / panel toggle, `getProfile()`), and
  optional feature-detected debug hooks on `window.__bloodWeb`.
- `host.js` — WebGPU implementation of the generic GpuExec imports
  (`ge_*`), uniform arena, batched `ge_sweep`.
- `shaders/` — symlinks to `../../shaders/*.wgsl` (shared with native):
  `material`, `sweep`, `project` (display), `composite`.
- `src/web_api.blood` — exported `web_init` / `web_configure` / `web_step` /
  `web_frame` / `web_info`; optional debug exports `web_move_emissive` and
  `web_break_tile` when built in.
- `src/web_game.blood` — web copy of the game setup/step/raster.
- `src/web_passes.blood` — web pass setup/configure/frame; runs runtime
  material + sweep + display passes and the composite draw.
- `c/` + `third_party/box2d/` — minimal WASM shims and Box2D 3.2 source (MIT).

## Runtime lighting

There is no static baked world map. Every frame runs the full lighting chain
on the dynamic world:

1. **Material** (`material.wgsl`) — one texel per light-grid cell,
   area-averaging albedo/emissive and transmission over the world textures.
2. **Sweep** (`sweep.wgsl`) — horizontal bins (`bin_set=0`, `light_w` steps)
   then vertical bins (`bin_set=1`, `light_h` steps) across the whole grid.
3. **Display** (`project.wgsl`) — visible grid window, player absorption from
   the lamp table in `occ` row 0, outputs radiance + grid visibility.
4. **Composite** (`composite.wgsl`) — bilinear radiance, per-pixel tile-DDA
   visibility, flashlight, personal light, bloom and player overlay.

`app.js` only chooses light-grid dimensions, direction count, blur, and
output resolution; `web_configure` is called when dims or dirs change. Light
grid cells must stay square and divide the 32 px tile size.

Optional debug exports (feature-detected; may not exist in a given
`game.wasm`): `web_move_emissive(handle, idx, x, y, cr, cg, cb)` and
`web_break_tile(handle, tx, ty)`. They are reachable raw via
`window.__bloodWeb.wasm` / `.raw`, or through the guarded
`__bloodWeb.moveEmissive(...)` / `__bloodWeb.breakTile(...)` helpers
(`__bloodWeb.debugExports` reports availability).

## Presets (in `app.js`)

| Preset | Render width max | Light grid (world cells) | Dirs | Max pixels |
|---|---:|---|---:|---:|
| minimal | 360 | 128×56 | 8 | 360*202 |
| low | 480 | 256×112 | 8 | 480*270 |
| medium | 640 | 256×112 | 16 | 640*360 |
| high | 960 | 256×112 | 16 | 960*540 |
| ultra | 1280 | 512×224 | 16 | 1280*720 |

Auto steps along minimal → low → medium → high → ultra. Touch Auto starts at
Low; desktop Auto starts at Medium. The HUD reports the active grid as
`light 256×112·d16`. Settings (quality + 30 FPS cap) persist in
`localStorage`.

## Controls

| Action | Touch | Keyboard / mouse |
|---|---|---|
| Move left / right | hold ◀ / ▶ | ← / → or A / D |
| Jump (hold higher; one air jump) | hold JUMP | hold Space / W / ↑ |
| Aim flashlight | touch/drag on scene | move mouse |
| Cycle flashlight (Off/Full/Half/Strobe) | 🔦 | V |
| Reseed world | ⟳ Reseed | R |
| Quality / 30 FPS cap | ⚙ panel | — |
| Frametime profiler | ⚙ panel | P |

URL parameter `?seed=<u64>` selects the initial world seed (default `42`).
The ⚙ panel shows render size, active light grid/dirs, lighting status,
flashlight mode, seed, and a Reseed button.

## Frametime profiler

Toggle it with `P` or the ⚙ panel's Profiler row (persisted in
`localStorage`). When enabled it draws a top-left overlay (non-interactive,
`pointer-events: none`) with the last 120 rAF deltas as bars, plus avg/median/
p95/max ms, current FPS, JS `web_step` and `web_frame` call wall time, spike
counts (>25 ms, >33 ms), preset/render/light-grid context, host dispatch/draw
counts, and adapter info. The DOM/canvas refresh at most 4 times per second;
the ring buffers are preallocated and recording only runs while enabled.

Spikes (>25 ms) are kept in a 64-entry ring with breakdown
`{frame, dt, steps, stepMs, frameMs, preset, tick}`; >33 ms spikes also log a
throttled `console.warn`. `window.__bloodWeb.getProfile()` returns the current
stats, context, host counters, renderer info, recent samples and spike ring;
`window.__bloodWeb.setProfiler(bool)` toggles recording from code.
