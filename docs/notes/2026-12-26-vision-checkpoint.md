# Vision checkpoint — baseline DDA + soft wall fade (2026-12-26)

Reference visual: user screenshot `pasted-image-1.png` in the 2026-12-26
checkpoint message (lit room with green/pink/orange lamps, soft faded vision
edges/wall shadows). User verdict: "kinda what I want from the vision +
lighting, but something is not quite there still." Keep this state recoverable
while iterating on vision.

## Exact composition (reproduced from the hot-reload accident)

- **Shader** (`shaders/composite.wgsl`): clean baseline `b521a9f` per-pixel
  32px tile-DDA visibility (no mask pass, no memory, no blobby wall fill).
- **Compiled passes constants** (`src/passes_core.blood`, matching the
  `0d49967` binary):
  - `VISION_RADIUS = 16.0`
  - `VISION_SOFT = 2.0`
  - `PERSONAL_GAIN = 0.28`, `PERSONAL_RADIUS = 64.0`
  - `WALL_DEPTH = 2.0`, `WALL_FADE = 30.0`
- **Everything else**: baseline `b521a9f` — baseline floor tile albedo, box
  physics, runtime dynamic sweep, 4 shader passes, 5-entry executor binds.

## Why it happened

The live window was the `0d49967` build (which compiled the `57ab816` pass
constants above) while reverting the shader files restored `b521a9f`'s
`composite.wgsl`. Shader hot reload swapped in the baseline DDA composite while
the binary kept the `0d49967` uniforms (`wall_depth=2`, `wall_fade=30`), giving
soft trailing visibility fade behind walls. Rebuilding after the revert reset
constants to `wall_depth=32`, `wall_fade=12` and lost the effect.

## Recovering this checkpoint

Commit/tag on main: `Checkpoint: baseline DDA + 0d49967 soft fade constants`
(see `git tag -l 'vision-checkpoint-*'`). The constants above in
`src/passes_core.blood` + baseline `shaders/composite.wgsl` reproduce the look
without relying on hot reload.
