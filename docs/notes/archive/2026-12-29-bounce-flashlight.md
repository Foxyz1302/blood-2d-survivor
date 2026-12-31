# 2026-12-29 — bounce + shadowed flashlight (exp/bounce)

**Status:** superseded — in-sweep flashlight replaced by analytic direct light (`../2026-12-29-analytic-flashlight.md`); temporal bounce extended by `../2026-12-29-flash-bounce.md`. Archived; text below preserved.

Verified on Blood 0.0.26, GTX 1080 / bgpu-native v0.1.4, native default
512×224 d16 preset, seed 42.

## Implementation
- No new WGSL files, pipes, textures, binds, or dispatches. The 256-byte
  `Params`, 6-entry bind layout, and 5-dispatch vision chain are unchanged.
- `src/passes_core.blood`: `b4` material bind gains a 6th entry (binding 5 =
  previous frame's display radiance, texture slot 4), `GpuExec.bind(..., 6)`;
  `BOUNCE_GAIN=0.6` at uniform 172, `BEAM_PENUMBRA=20.0` at uniform 176.
- `shaders/material.wgsl`: solid cells emit `albedo × exterior irradiance ×
  BOUNCE_GAIN / emission_scale` from 4 cardinal air neighbours of the previous
  frame's display radiance (temporal multi-bounce feedback, worst-case loop
  gain `≈0.58 < 1`). Open cells emit the flashlight cone with Amanatides–Woo
  DDA occlusion on the 32 px tile grid and distance-based soft penumbra
  past the first solid tile; normalized by `radiance_gain × emission_scale × 2.2`
  to cancel geometric accumulation of a continuous per-cell emitter in the
  sweep. `flash_scale` keeps Off/Full/Half/Strobe and beam tint/attenuation.
- `shaders/composite.wgsl`: analytic `flashlight_beam` overlay removed; the
  bulb flare and player-body highlight remain (same beam colors and modes).
- `src/main.blood`: headless `render_readback` renders `B2D_SETTLE` static
  passes (default 4) before readback so temporal bounce converges in shots
  and film.

## Measurements
- `BLOOD check` ok, `BLOOD test` 40/40, `--jumptest` unchanged
  (tap apex 410.50525, held apex 359.39868).
- `--bench 20` (CPU submit only, no GPU sync): baseline 1.993 ms/frame →
  2.035 ms/frame (+0.042 ms, +2.1%). Zero extra dispatches; DDA is GPU-side
  and not measured by `--bench`.
- `B2D_SHOT=30/90` vs baseline PNG: mean abs pixel diff 9.285 (frame 30)
  and 6.858 (frame 90); 33.7% / 32.1% of pixels change by >5/255.
  Isolated bounce (gain 0.6 vs 0.0 at settle 150): mean abs 2.942,
  max 34/255, mean chroma (max−min RGB) +1.32.
- Stability (`B2D_SETTLE=1/4/20/60/150` at frame 90): mean RGB
  15.9/17.4/17.4/17.4/17.4; settle 150 vs 4 mean abs diff 0.032 (max 2),
  settle 20/60/150 bit-identical. `B2D_FILM=150` frames 90/120 show no
  runaway or saturation increase (sat>250 ≈ 0.19% / 0.11%, lamp cores).
- Web: `web/build.sh` + all 3 Node tests pass; 375/743 dispatches unchanged,
  6 pipelines, 9 textures, 10 bind groups.

## Caveats
- Bounce is temporal: one frame lag on moving lamps; first render of a new
  world/preset starts from zero and converges in ~4 frames.
- Flashlight cone is an area emitter on every air cell passing DDA visibility,
  not a single point source; shadow softness is a fixed 20 px fade past the
  first solid tile rather than true area-light penumbra.
- `vis` viewer-mask dilation still lets the composite reveal lit areas a few
  px past walls (unchanged from baseline); the flashlight itself is blocked
  by both DDA and the sweep's solid cells.
