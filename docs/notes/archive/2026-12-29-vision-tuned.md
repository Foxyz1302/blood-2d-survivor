# Vision/light tuning (2026-12-29)

**Status:** superseded — superseded by `2026-12-29-vision-tuned2.md`, then `../2026-12-29-circle-vision.md` + `../2026-12-29-mask-res.md`. Archived; text below preserved.

Branch `exp/vision-tuned`: original baseline vision chain + analytic shadowed
flashlight, temporal bounce, fixed 4-step chunked sweep and GPU timestamps.

Knobs changed from `main` (`e94d598`):
- `WALL_DEPTH` 32.0 → 0.0, `WALL_FADE` 12.0 (unchanged), `vis_blur.wgsl`
  max-dilation radius 8 → 1 mask px and Gaussian ±8 → ±1 (normalized),
  reducing total vision penetration to ~0.8 of a 32 px block.
- `LIGHT_ATTEN` 0.0014 → 0.00093 (~1.5× light travel distance);
  `beam_fade` 900 → 1350 and `beam_atten` 0.0008 → 0.00053 for the flashlight.

Reference screenshots (seed 42, Ultra) are saved in
`/mnt/torrents/Projects/blood/reference-shots/2026-12-29-vision-tuned/`.
vs `2026-12-29-main-baseline/shot_090.png`: 2.14% of bright pixels went dark,
0.00% newly bright, mean RGB 13.63/14.03/14.38 → 15.54/15.76/16.33,
lit fraction 0.3159 → 0.2912.
