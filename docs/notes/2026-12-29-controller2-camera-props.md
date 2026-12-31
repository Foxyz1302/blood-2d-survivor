# Controller merge, camera smoothing, prop lighting (2026-12-29)

**Status:** current — controller/camera merge and prop paint hooks implemented on main; prop `occ` encoding was later refined by `2026-12-29-prop-vision-toggle.md`.

- Merged `exp/controller2` (`a58d1ff`) into `exp/fixes-combined`; resolved uniform
  conflict by moving player capsule cos/sin into free slots 192/196
  (`player_cos`/`player_sin`); `mask_aa_strength` stays 184, `flash_bounce_gain`
  188.
- Camera: `Game.cam_x/cam_y` + `camera_smooth` exponential follow (15/s X,
  10/s Y, clamped frame dt); window loop and web `web_frame` use it; resets in
  `regenerate`; full-scene headless readback still uses centered `camera_view`.
- Props now write `occ.r = 255` inside their shape so the sweep treats them as
  solid (light blocked, bounce emission, lit faces); `clear_rect_base` restores
  tile base `occ.r` when they move; albedo painting unchanged.
