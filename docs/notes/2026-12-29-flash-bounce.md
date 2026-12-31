# 2026-12-29 — bounded flashlight-to-bounce coupling (exp/flash-bounce)

**Status:** current — implemented on main; later refined by `2026-12-29-prop-vision-toggle.md` and `2026-12-30-normal-maps.md`.

Blood 0.0.26, bgpu-native v0.1.4 (GTX 1080), native default 512×224 d16
preset, 1280×1280 visibility mask, seed 42, B2D_SETTLE=4 unless noted.
Verified on branch `exp/flash-bounce` based on `exp/vision-maskres` (a5732b3).

## 1. Baseline A/B: does existing bounce do anything?

`tuning.json` `bounce_gain` 0.0 vs 0.6 on the unmodified build (`v2` at
a5732b3), per-pixel RGB absolute diff over 4096×1792:

| frame | mean abs | max | >2/255 | >5/255 | >10/255 | mean RGB 0.0 → 0.6 |
|---|---|---|---|---|---|---|
| 0 | 1.4304 | 24 | 25.55% | 14.01% | 0.73% | [11.74,13.14,14.22] → [13.03,14.60,15.75] |
| 30 | 0.6310 | 14 | 16.66% | 0.61% | 0.03% | [8.07,9.17,9.71] → [8.63,9.81,10.40] |
| 90 | 0.5328 | 15 | 14.33% | 0.28% | 0.02% | [6.63,6.82,7.91] → [7.10,7.35,8.50] |

Bounce is technically active but only lifts thin lamp-adjacent wall borders and
tile edges by ~2–5/255 (max 24). It never touches the flashlight cone because
the analytic beam in `vis_raw.wgsl` B / `composite.wgsl` is not in the sweep's
emission. Plain verdict: too subtle to notice in motion.

## 2. Implementation

- Uniform 184 (`reserved5` → `flash_bounce_gain`) in all four WGSL `Params`
  structs (256-byte layout, 6-entry bind layout, 191 ultra dispatches and
  dispatch order unchanged). `Tuning.flash_bounce_gain`, `apply_tuning`
  (clamped 0..2.5), `FLASH_BOUNCE_GAIN=0.8` in `src/passes_core.blood`
  (synced into `web/src`), `tuning.json`, and `docs/notes/2026-12-29-live-tuning.md`.
- `shaders/material.wgsl`: for solid cells, `flash_at(cell_center)` evaluates
  the same analytic cone/range/attenuation and 32 px tile-DDA shadow as
  `vis_raw.wgsl`, then adds `vec3f(beam_r,beam_g,beam_b) * beam *
  flash_bounce_gain` to the temporal bounce seed `ext * (0.8 * bounce_gain)`.
  Total incident seed is hard-capped at 1.2 (sweep-level) to bound the
  temporal loop `Le/(1-rho)`, and emission is `alb * seed / emission_scale`.
  The crisp analytic direct cone in `vis_raw.wgsl` / `composite.wgsl` is kept.
- `shaders/composite.wgsl`: solid faces now shade with `sample_indirect()` —
  display radiance from the 4 cardinal *open* neighbours — instead of their own
  display texel (which is the wall's own bounce emission, since solid cells
  have zero transmission). This removes double counting with the analytic
  direct cone. Without it, `flash_bounce_gain=0.4` clipped the right wall to
  `[238,255,255]` and `1.2` to `[255,255,255]`; with it, the wall stays near
  its baseline `[186,206,255]`. Composite fix alone vs original build: mean
  abs 0.4231 (f0, max 86) and 0.1321 (f30, max 44).

## 3. Measured effect of the new dial (same composite fix, 0.0 vs 0.8)

| frame | mean abs | max | >2/255 | >5/255 | >10/255 | mean RGB 0.0 → 0.8 | sat>250 0.0 → 0.8 |
|---|---|---|---|---|---|---|---|
| 0 | 2.8580 | 118 | 25.28% | 20.44% | 11.67% | [13.17,14.73,15.85] → [15.22,17.18,19.93] | 0.441% → 0.598% |
| 30 | 1.5115 | 118 | 14.05% | 9.45% | 6.45% | [8.67,9.85,10.44] → [9.74,11.15,12.62] | 0.116% → 0.146% |
| 90 | 0.6976 | 85 | 6.69% | 5.38% | 3.21% | → [7.63,7.99,9.54] | 0.091% → 0.093% |

For reference, `flash_bounce_gain=1.2` gives mean abs 3.9254 (f0), 2.2622
(f30), 1.0471 (f90) and sat>250 0.736% at f0 (brightest beam-floor tiles
approaching 255); 0.8 is the modest default. Visible effect: a blue-white
diffuse spill around flashlight-lit wall faces and corridor corners, in
addition to the still-crisp analytic cone; colour follows the beam tint.

## 4. Stability, performance, verification

- `B2D_SETTLE=150` vs 4 at frames 0/30/90: mean abs 0.0315/0.0125/0.0086,
  max 1/255 — temporal feedback has converged, no runaway.
- `sat>250` over frames 0/30/60/90/120: 0.598/0.146/0.063/0.093/0.068%
  (lamp/bulb cores and a small number of full-flash beam-floor tiles);
  no white blowout in film or shots.
- `--jumptest`: tap apex 410.50525, held apex 359.39868 (unchanged).
- `--bench 20`: CPU submit 2.098 ms/frame, GPU compute p50 11.63 ms, draw
  p50 0.73 ms (1 timestamp sample). `--bench 60`: compute p50 10.33/10.37 ms
  with `flash_bounce_gain=0.8` vs 10.43/10.57 ms at 0.0 (DDA cost within
  noise); CPU submit ~1.12–1.16 ms/frame. The ~10 ms compute p50 is on the
  1280×1280 mask branch (roughly 2× the 5.25 ms measured on the 640-mask
  `exp/flashlight` branch).
- `$BLOOD check` ok, `$BLOOD test` 40/40, `$BLOOD build --release -o v2` ok,
  `cd web && ./build.sh` + all 3 Node tests ok.

## Caveats

- The flashlight bounce seed is an analytic per-solid-cell approximation of
  the irradiance landing on that wall face (same cone/DDA as `vis_raw.wgsl`),
  not a directional emitter in the sweep. Its re-emission into the sweep is
  isotropic, so the indirect spill is a cell-scale diffuse approximation
  rather than true multi-bounce geometry; soft penumbra and shadow are still
  governed by the analytic direct cone.
- Coupling is temporal (one frame lag through display → material → sweep),
  converging in ~4 static frames; first frame of a new world starts cold.
- Solid-face shading now uses adjacent open-cell radiance for all lights,
  which slightly changes lamp-bounce wall borders (0.42/0.13 mean abs on
  frames 0/30) in exchange for removing the flashlight double count.
