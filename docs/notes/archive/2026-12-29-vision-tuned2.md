# Vision tuning v2 (2026-12-29)

**Status:** superseded — superseded by `../2026-12-29-circle-vision.md` + `../2026-12-29-mask-res.md`. Archived; text below preserved.

Branch `exp/vision-tuned2`, on top of `exp/vision-tuned`. Answers to the two
issues seen there:
- **Blockiness:** caused by shrinking the mask blur to ±1 tap and dilation to
  ±1 mask px on a 640×280 mask (6.4 output px per texel). Restored a ±3-tap
  normalized Gaussian and ±2 mask px dilation; edges are smooth again.
- **Point vs circular source:** `vis_raw.wgsl` now casts from the player's
  circular boundary (`origin = player + dir * 14 px`) with a single DDA per
  mask texel — finite-radius corner peeking without the multi-origin union
  wedges/spokes of `exp/dda-circle`.
- **Penetration:** `WALL_DEPTH` 0 → 8, `WALL_FADE` 12 → 20, so vision reaches
  far enough to show the +50% light penetration from `LIGHT_ATTEN=0.00093`
  while remaining well below the original baseline (~95 px).

Reference shots: `/mnt/torrents/Projects/blood/reference-shots/2026-12-29-vision-tuned2/`.
Frame 90 vs main baseline: mean abs 4.769; vs tuned1: 0.468; mean RGB
13.63/14.03/14.38 → 16.02/16.22/16.76; lit fraction 0.3159 → 0.298.
