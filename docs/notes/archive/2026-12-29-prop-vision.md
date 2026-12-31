# Prop vision and light occlusion fix (2026-12-29)

**Status:** superseded — refined by `../2026-12-29-prop-vision-toggle.md` (vision/light thresholds and 128/192 prop encoding); shared occ coverage/bisection facts are summarized in `../../../AGENTS.md`. Archived; text below preserved.

- Root cause: `vis_raw.wgsl` and `material.wgsl` tested solidity at the 32 px
  tile center pixel (`occ.r > 0.5`), so a crate/ball blocked only when it
  covered that center (spawned props sit on tile centers; once displaced they
  stopped blocking) and then blocked the whole tile. Flashlight shadow used the
  same tile-center test, while the lamp sweep used one occ center sample per
  light cell.
- Fix: `vis_raw.wgsl` (and facet `flash_at` in `material.wgsl`) identifies a
  wall tile by center + 4 tile-corner occ samples (all solid). Non-wall tile
  segments ray-march occ at <=5 px steps with 3 bisection refinement steps, so
  prop silhouettes are sub-pixel accurate anywhere in a tile while wall hits
  stay exact at the tile face. `material.wgsl` computes 3x3 occ coverage per
  cell: transmission `(1 - cov) * player_absorb`; open part emits lamp light
  (4x4 precheck + 8x8 taps) and covered part emits albedo bounce weighted by
  `cov`; neighbor exterior radiance uses the neighbor's open fraction. Wall
  cells stay exact (0/1); no uniform/bind/layout changes; live `tuning.json`
  dials unchanged.
- Verification (GTX 1080, native release): `$BLOOD check` ok, `$BLOOD test`
  50/50, `$BLOOD build --release -o v2` ok, `./v2 --phystest` 7/7 PASS
 , `./v2 --jumptest` tap/held apex unchanged, `./v2 --bench 20`
  new compute p50 7.65 ms (same-session baseline runs 7.15-8.18 ms; 120-frame
  baseline 6.74 ms vs new 7.40 ms; difference is within run noise).
- Visual self-review: temporary prop-spawn hook (reverted) placed a crate in
  the flashlight beam at 8 x/y offsets spanning tile-center, tile-boundary and
  center-free positions; every offset rendered the crate lit and cast a
  smooth shadow wedge behind it. A ball in the beam behaved identically. A
  crate next to a lamp with flashlight off cast visible shadows from the lamp
  and nearby lamps (confirmed by diff against the no-crate frame), was lit on
  the lamp-facing side, and did not blow out. Normal `B2D_SHOT=0/30/90/120`
  frames showed unchanged walls, anti-aliased mask edges and no blowout.
- Caveat: `vis_raw.wgsl` now does up to ~10 occ loads per non-wall tile
  crossing plus 3 bisection loads on a hit (walls short-circuit at 5 corner
  checks); no measurable GPU compute regression beyond run noise. Composite
  emissive gating remains per-pixel `occ.r`; prop light occlusion is now
  consistent in visibility, direct flashlight and sweep.
