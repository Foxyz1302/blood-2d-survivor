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

## Serve

```sh
python3 serve.py        # 0.0.0.0:8081, Cache-Control: no-store
# open http://localhost:8081/?v=4
```

Serve over `http://localhost` or HTTPS (WebGPU secure-context requirement).
When JS changes, bump the `?v=` cache-buster in `index.html` and the
`host.js` import in `app.js`; `serve.py` sends no-store headers.

## Files

- `app.js` — boot, input, HUD/panel, presets, Auto tuning, 30 FPS cap.
- `host.js` — WebGPU implementation of the generic GpuExec imports
  (`ge_*`), uniform arena, batched `ge_sweep`.
- `shaders/` — symlinks to `../../shaders/*.wgsl` (shared with native).
- `src/web_api.blood` — exported `web_init` / `web_configure` / `web_step` /
  `web_frame` / `web_info`.
- `src/web_game.blood` — web copy of the game setup/step/raster.
- `src/web_passes.blood` — web pass setup/configure/frame (bake + display).
- `c/` + `third_party/box2d/` — minimal WASM shims and Box2D 3.2 source (MIT).

## Current presets (in `app.js`)

| Preset | Render width max | Light map (world) | Dirs | Max pixels |
|---|---:|---|---:|---:|
| minimal | 360 | 128×56 | 8 | 360*202 |
| low | 480 | 256×112 | 8 | 480*270 |
| medium | 640 | 256×112 | 8 | 640*360 |
| high | 960 | 256×112 | 16 | 960*540 |
| ultra | 1280 | 512×224 | 16 | 1280*720 |

Touch Auto starts at Low; desktop Auto starts at Medium. Light map is baked
once per world/preset; steady-state frames run only the view-window display
pass and composite.

See the repository root `README.md` for controls and architecture.
