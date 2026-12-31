# Config and live-tuning fixes (2026-12-29)

**Status:** current — fixes implemented on main. Verification mentions the dropped web target; native behavior still applies.

Three real bugs behind "tuning.json only affects light_atten" and lights
vanishing with `lamp_density = 0`:
1. `Passes.frame` overwrote uniform offsets 248/252 (`WALL_DEPTH`/`WALL_FADE`)
   every frame with compile-time constants, immediately cancelling live edits to
   those `tuning.json` dials. Removed from `frame`; `set_defaults` +
   `apply_tuning` remain the only writers.
2. `apply_native_quality` → `Passes.configure` calls `set_defaults`, resetting
   all dials when quality presets change. Now reapplies the last decoded
   `Tuning` after `configure`.
3. `paint_emissive` skipped pixels where `occ.r != 0`, so swaying fruit lights
   (3 hardcoded emissives from `setup_fruits`, present even at
   `lamp_density = 0`) disappeared abruptly when drifting over a solid tile.
   Now paints GBA on any tile while never touching `occ.r`.

Verified by `B2D_SHOT=90` before/after editing wall_depth/wall_fade/
bounce_gain/direct_beam_gain: mean abs diff 1.666/255, 5.64% pixels >10,
max 90. `check`, 40 tests, native + web build + 3 Node tests pass.
