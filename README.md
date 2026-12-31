# Blood 2D Survivor — Proof of Concept

Native Linux proof of concept for a 2D survivor-like built in
[Blood](https://blood-lang.org) 0.0.29, with Box2D 3.2 C physics, procedural
128×56-tile rooms, a generated 4-family 32 px tileset atlas, and a runtime
world-anchored radiance-sweep lightmap.

The web/WASM target was dropped for now (preserved in git history). The
Windows build staging is prepared but unverified.

## What is in this POC

- **World and rendering**: procedural 128×56-tile world (22 rooms in the
  committed `gen_config.json`), generated 32 px tileset atlas with 47-blob
  autotiling, contact AO and four biome material families, plus a runtime
  world-anchored radiance sweep (material → horizontal/vertical sweep →
  display → composite every frame).
- **Lighting and visibility**: CPU-baked world normal map and swept
  light-direction field driving normal-mapped diffuse + Blinn-Phong specular;
  temporal albedo bounce; analytic shadowed flashlight; finite-radius
  visibility mask (32 px tile-DDA over a radius-14 viewer disk, 1280-capped
  mask with dilation, Gaussian blur and adaptive anti-aliasing); emissive
  lamps and swaying fruit lights; live visual dials in `tuning.json`.
- **Physics and controller**: Box2D 3.2 dynamic capsule player with
  hover/step-assist, variable jump, double jump, tilt/knockdown/recovery;
  dynamic crates and balls; greedy merged static tile bodies. No joints or
  contact events yet.
- **Audio and input**: SDL3 procedural stereo S16LE 44.1 kHz 16-voice mixer,
  positional sound model with occlusion/pan, keyboard + SDL3 gamepad; left
  click spawns a test sound event.
- **Tooling**: 74 Blood unit tests, headless PPM/PNG capture (`--headless`,
  `B2D_SHOT`, `B2D_FILM`), deterministic physics/jump/sound self-tests,
  CPU + async GPU timestamp bench, live shader/atlas/config reload.

## Build and run

Requirements: Blood 0.0.29 (pinned in `workspace.blood`), SDL3, Box2D 3.2, the
vendored WebGPU headers in `include/`, and `lib/libwgpu_native.so` in `lib/`
(not committed; `bgpu-native v0.1.4`, restore instructions in `AGENTS.md`).

```sh
$BLOOD check
$BLOOD test                       # 74 tests
$BLOOD build --release -o v2
./v2                              # window, default Ultra 512x224 d16
./v2 --bench 20
B2D_SHOT=90:out.png ./v2          # deterministic frame capture
./v2 --headless 120 out.ppm       # headless PPM frame
```

The native binary expects `gen_config.json`, `tuning.json`, `assets/tileset.png`
and `shaders/*.wgsl` relative to the current working directory. See
`AGENTS.md` for compiler/store paths, presets, capture env vars and current
architecture facts.

## Documentation

- **`AGENTS.md`** — current project facts: commands, structure, uniform layout,
  architecture and gotchas. The single source of truth for development.
- **`docs/README.md`** — docs map, tiers and rules for adding notes.
- **`docs/notes/`** — dated implementation notes and design proposals;
  superseded notes are preserved in `docs/notes/archive/`.
- **`skills/blood2d/SKILL.md`** — working guide for agents editing this repo.
- **Research library** (outside git):
  `/mnt/torrents/Projects/blood/research-2026-12-28/` — see its `README.md`.

## Repo layout

```
src/            Blood game core, passes, worldgen, physics/controller,
                audio/sound, tileset/normal-map helpers and tests
shaders/        WGSL: material, sweep, project (display), composite,
                vis_raw, vis_blur
tools/          Tileset/Box2D generators and headless GPU/capture helpers
assets/         Generated tileset atlas + manifest
docs/           Docs map and dated project notes
skills/         Agent skill for this project
include/        Vendored WebGPU headers for the native executor
```
