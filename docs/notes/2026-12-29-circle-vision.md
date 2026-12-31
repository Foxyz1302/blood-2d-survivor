# Finite-radius viewer disk visibility (2026-12-29)

**Status:** current — implemented on main; supersedes archived `archive/2026-12-29-vision-tuned2.md` (and its predecessors).

Branch `exp/circle-vision` on canonical `main` @ `87e1529`, Blood 0.0.26,
bgpu-native v0.1.4, GTX 1080.

## Goal

The prior vision source offset ray origins inward along the player→pixel ray
(`origin = pp + dir * 14`), which only skipped the first 14 px and gave no
lateral peeking around corners or ledges. Replace it with a genuine radius-14
viewer-disk visibility source while keeping the 1280-wide mask chain, smooth
edges, beam shadow, prop-vision thresholds, wall depth/fade and uniform layout
unchanged.

## Design picked

`shaders/vis_raw.wgsl`:

- Center ray from the player to the pixel uses the existing tile DDA and
  returns the vision entry (for R) and light entry (for the analytic direct
  beam B/shadow). The center ray is unchanged from baseline except for using
  the origin at `pp` directly rather than offsetting it by 14 px; entries and
  wall-depth/fade math are identical.
- If center visibility is not already 1, cast two vis-only DDA rays from the
  disk's perpendicular extremes: `pp ± 14 px * perp(normalize(p - pp))`.
  Visibility R is the max of center and those two origins (early-exits on 1).
  This is the support-extreme approximation to union-over-disk visibility:
  for a corner/ledge occluder the visible side is fully seen by the extreme
  origin on that side, which widens the shadow by the disk radius without
  introducing discrete-origin spokes.
- Pixels within radius 14 of the player stay trivially visible (same as
  baseline wall-face behaviour).
- New `trace_vis`/`march_vis_entry` path only tracks the vision threshold and
  breaks at first vision oracle hit; it honours `vision_thresh()` so
  `props_block_vision` 0/1/2 keeps working. No new dispatch, texture, binding
  or uniform field; compile-time `SRC_RADIUS = 14.0`, free uniform slot 204
  untouched.

### Alternatives tested

- 8-origin ring union (full circle) rendered nearly identically to the
  two-perpendicular-origin field: on actual frames 30/36/90/120 max pixel
  difference was ≤3/255 after the same blur chain. But it cost roughly double
  the baseline compute (earlier prototype ~20 ms vs ~11 ms GPU compute p50)
  because every occluded pixel casts 8 extra DDAs.
- 4-origin cross (`±perp`, `±dir`) did not visibly improve over two origins
  and cost ~2 ms more.
- Increasing the existing mask dilation was rejected: it leaks around wall
  boundaries and dilates through thin occluders instead of peeking only from
  the disk.
- Prior geometric/polar/full-res attempts (`exp/dda-circle`, `exp/vision2`,
  `exp/vision-fullres`) already showed wedges/wobble/slivers; the mask-res
  envelope approach avoids them.

## Verification

- `$BLOOD check` ok; `$BLOOD test` 62/62 pass; `$BLOOD build --release -o v2`
  ok; `./v2 --phystest` all 7 PASS; `./v2 --jumptest` tap apex 52.50 px, held
  107.31 px (unchanged).
- `./v2 --bench 20` stock (single async timestamp sample, noisy):
  final CPU 3.68–4.25 ms/frame, compute p50 9.27–11.04 ms across runs (orig CPU
  4.02 ms/frame, compute p50 8.54 ms).
- Reliable GPU compare: temporary bench patch polling the timestamp each frame
  (reverted, helper binary deleted), 3 interleaved reps of `--bench 60`:
  baseline compute p50 8.42 / 8.05 / 7.97 ms; final 9.66 / 9.58 / 9.49 ms —
  about +1.5–1.6 ms (~+18–19%) compute for genuine disk peeking.
- Visual: `reference-shots/2026-12-29-circle-vision/` has `B2D_SHOT=0/30/90/120`
  PNGs and base-vs-final crops. Base clips lamp discs behind wall corners;
  final reveals them smoothly (frames 60/90/120), with no black slivers/spokes,
  no cross-wall leak, unchanged corridor beam and smooth bilinear/cubic edges.
- Wobble: `B2D_FILM=121` with `B2D_EVERY=1` reviewed across frames 54–65
  (lamp reveal/occlusion corner), 86–97 and 116–120; boundaries move smoothly
  frame to frame with no popping or angular crawl.
- Props: default `props_block_vision=1` centre semantics unchanged (crates
  light-only); `props_block_vision=2` toggled via `tuning.json` makes crates
  cast vision shadows with the same disk peeking; `0` and `1` were identical
  on this world (no vision-blocking props present).
- Center-only path was verified to match baseline rendering on non-peek
  pixels; differences vs baseline are confined to newly revealed corners /
  wall faces and lamp reveals.

## Caveats

- The two-origin perpendicular set is an approximation to the full disk union;
  on synthetic multi-obstacle / narrow-door-off-axis tests it can miss a small
  fraction of the extreme disk support that an 8-origin ring catches, but on
  the actual scene frames it matched the 8-origin ring within ≤3/255.
- Radius is compile-time 14 px (player capsule radius 12 + 2); uniform slot 204
  is free if a live dial is wanted later.
- Cost is ~+1.5 ms GPU compute p50 (~+18%), mostly on occluded/shadow pixels
  that run the two extra vis-only DDA casts.
