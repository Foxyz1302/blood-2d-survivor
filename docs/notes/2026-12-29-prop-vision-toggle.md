# Prop vision blocking toggle (2026-12-29)

**Status:** current — implemented on main; supersedes archived `archive/2026-12-29-prop-vision.md`.

- Decision: physics props should not all block vision; only large/natural
  occluders (log/plank/boulder) do, while small crates/balls and built pieces
  stay light-only. Live dial `props_block_vision` (uniform offset 200, free
  slot `prop_vision_mode` in all six shader `Params`, 64 fields / 256 bytes):
  0 = only walls block vision, 1 = classified props block (default),
  2 = every solid prop blocks.
- Classification: `prop_blocks_vision(kind, shape, hw, hh)` in
  `src/phys_controller.blood`: kinds 0 wood crate, 1 steel crate, 2 ball never
  block; kinds >= 3 natural (3 log/plank, 4 boulder) block when the largest
  half extent is >= 14 px. `prop_occ_value` maps that to occ.r encoding:
  0 open, 128 light-only prop (0.502), 192 vision-blocking prop (0.753),
  255 wall (1.0). `draw_prop_clipped` writes max(existing, value) so
  overlaps keep the strongest; `clear_rect_base`/`raster_tile_base` restore
  255 wall / 0 open. 192 vs 255 keeps wall-tile detection (all 5 samples
  > 0.95) from misclassifying a big boulder as a wall tile.
- Shaders: light solidity stays occ.r > 0.5 (`material.wgsl`, composite
  open/emissive gates, beam shadow). `vis_raw.wgsl` tracks light and vision
  first-entry in one DDA/march pass via thresholds 0.5 vs
  vis_thresh(mode) = 2.0 / 0.75 / 0.4; `beam_irradiance` uses light_entry,
  visibility fade uses vision entry. `material.wgsl` wall test moved to
  > 0.95 so flashlight shadow of large props is silhouette-accurate.
- Verification (GTX 1080, native release): `$BLOOD check` ok, `$BLOOD test`
  51/51 (new classification/encoding test), `$BLOOD build --release -o v2` ok,
  `./v2 --phystest` 7/7 PASS, `./v2 --jumptest` tap 52.50 px / held 107.31 px
  unchanged, `./v2 --bench 20` 4.03 ms/frame, compute p50 8.73 ms (1 async
  sample; not directly comparable to older multi-sample runs).
- Visual verification (temporary static debug crate at player +110 px in
  beam, log at -120 px near lamps; both reverted): with mode 1 the crate is
  lit, casts its flashlight shadow wedge, and does not carve a vision hole
  (right side matches mode 0); the log blocks vision with a dark wedge from
  the player across the lamp-lit floor. Mode 2 makes the crate also carve a
  black vision wedge behind it; mode 0 removes the log's vision wedge while
  keeping its flashlight/light shadows. Toggle verified by launching with
  `props_block_vision` 0/1/2 in `tuning.json` (same apply_tuning path as the
  live reload), not by editing the file mid-window.
- Caveats: worldgen still only spawns crates and balls, so no natural
  vision blocker appears in normal play until log/boulder spawns are added;
  the classification and rendering path support kinds 3/4. Mode 2 also
  makes worldgen crates/balls block vision (intended "all props" behavior).
