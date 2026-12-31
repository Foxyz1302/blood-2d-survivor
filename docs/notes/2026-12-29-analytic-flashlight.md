# 2026-12-29 — analytic direct flashlight (exp/flashlight)

**Status:** current — implemented on main; supersedes the in-sweep flashlight in archived `archive/2026-12-29-bounce-flashlight.md`; later refined by `2026-12-29-prop-vision-toggle.md`, `2026-12-29-mask-res.md`, `2026-12-29-circle-vision.md`, `2026-12-29-flash-bounce.md` and `2026-12-30-normal-maps.md`.

Verified on Blood 0.0.26, GTX 1080 / bgpu-native v0.1.4, native default
512×224 d16 preset, seed 42, compared against `exp/bounce` at `e9f2e5b`.

## Implementation
- `shaders/material.wgsl`: removed `beam_visibility` DDA and the per-cell beam
  emission block; open cells carry only lamp emission, solid cells keep
  `exp/bounce`'s temporal albedo bounce (`BOUNCE_GAIN=0.6`, uniform 172).
- `shaders/vis_raw.wgsl`: `visibility_at` now returns `(vis, first_entry)` from
  its existing player→pixel 32 px tile DDA; `beam_irradiance` writes the
  analytic spotlight into mask B:
  `flash_scale(flash_mode,time) × smoothstep((dot(facing,dir)-cone_inner)/(cone_outer-cone_inner))
   × smoothstep((beam_range-dist)/beam_fade) × shadow(first_entry,dist) / (1+dist×beam_atten)`.
  `shadow = 1 - smoothstep((dist - first_entry - 12)/BEAM_PENUMBRA)` keeps the
  first wall face lit and feathers ~14 px past the first solid tile.
  Output `vec4f(vis, 1.0, beam, 1.0)`.
- `shaders/vis_blur.wgsl`: B passed through both dilation and Gaussian passes
  (`textureLoad(t0, here, 0).b`), so the cone edge stays crisp and never blurs
  across walls.
- `shaders/composite.wgsl`: `mask_sample` returns bilinear `(vis, 0, beam)`;
  adds `alb × vec3f(beam_r,beam_g,beam_b) × beam × vis × direct_beam_gain`
  inside the existing `alb * (...)` bracket. Bulb flare and player highlight
  unchanged. `DIRECT_BEAM_GAIN=1.5` at uniform 180, `BEAM_PENUMBRA=14.0` at 176
  (`src/passes_core.blood`). All four WGSL `Params` structs byte-identical
  (256 bytes); 6-entry BGL and dispatch counts unchanged.
- Cherry-picked `WGPUFeatureName_TimestampQuery` / `ge_gpu_time_ns` from
  `794f807` (`exp/vision`) into `gpu_exec.c`, `gpu_exec.h`,
  `src/gpu_exec.blood`, `src/main.blood`, preserving `B2D_SETTLE`.
- Synced `web/src`, rebuilt `web/game.wasm`.

## Visual self-review (B2D_SHOT 0/30/90/120, B2D_FILM 120 every 30)
- Frame 0 full flash (`flash=1`): `exp/bounce` shows an overexposed white-blue
  blob with no cone silhouette (mean 39.51, p99 255, sat>250 2.55%); analytic
  direct shows a distinct ~70° cone with diagonal wall shadow and soft doorway
  penumbra (mean 22.15, p99 205, sat>250 0.57%).
- Frame 30 (half flash): corridor mean `[31.9, 29.3, 36.1]` vs bounce
  `[62.3, 64.4, 89.5]`, max 156 vs 249. Frame 90: corridor mean
  `[31.6, 38.6, 57.1]` vs bounce `[65.9, 78.6, 120.2]`, max 79 vs 146.
  Full-flash validation at frame 90 (temporary `flash=1`): corridor mean
  `[61.7, 72.9, 108.4]`, max 145, sat>250 0.27% (lamp cores/bulb only).
- Brightness now decays with distance from the bulb, not with visible beam
  length; lamp pools and temporal bounce remain visible (bounce on vs off at
  frame 90: mean abs 1.402, max 54/255, 29.1% of pixels change >2).
- Iterations: (1) initially mis-indexed `Params` reserved fields in three
  shaders, shifting offsets by 8 bytes so `direct_beam_gain` read 0 — fixed to
  byte-identical 64-scalar layouts; (2) reduced `BEAM_PENUMBRA` 20→14 and set
  `DIRECT_BEAM_GAIN=1.5` so the half-flash shots keep a readable cone without
  clipping in full flash; (3) kept a 12 px pre-wall margin in `shadow` so wall
  faces stay lit instead of darkening across the first tile.

## Measurements
- `$BLOOD check` ok, `$BLOOD test` 40/40, `$BLOOD build --release -o v2` ok.
- `./v2 --jumptest`: tap apex 410.50525, held apex 359.39868 (unchanged).
- `./v2 --bench 20`: CPU submit 3.049 ms/frame, `gpu-time: compute p50=5.25 ms
  max=5.25 ms | draw p50=0.30 ms` (1 sample). `--bench 60`: CPU submit
  2.477 ms/frame, `compute p50=4.87 ms | draw p50=0.29 ms` (2 samples).
- `cd web && ./build.sh` + all 3 Node tests pass; 375/743 dispatches unchanged.

## Caveats
- Single-origin shadow with fixed ~14 px penumbra past the first tile, not
  distance-scaled 3-origin geometric penumbra; the viewer mask still uses
  dilation + Gaussian blur (older permissive vision on this branch).
- Direct beam is gated by viewer visibility (`vis`), so see-around dilation
  defines where the beam can appear; no separate emitter cone LOS.
- Peak direct irradiance is 1.0 × `DIRECT_BEAM_GAIN` × albedo; pointing a full
  flashlight at a very bright wall surface can locally approach white, though
  no blowout was observed in the tested shots.
- GPU timestamp readback is non-stalling and yields only 1–2 samples over a
  20–60 frame headless bench loop; p50 is reported from those samples.
