# AGENTS.md — Blood 2D Survivor POC

## Overview
Native Linux proof of concept for a 2D survivor-like built in
Blood 0.0.29 (pinned) with Box2D 3.2 C, procedural 128×56-tile rooms, and a
runtime world-anchored radiance sweep (material → sweep → display → composite
every frame) with procedural tile/prop normal maps and a retained sweep
light-direction field driving normal-mapped diffuse + Blinn-Phong specular.
Native host and renderer are Blood-native **bgpu v0.1.5** (`pkg/bgpu` +
`pkg/bgpu-window`, vendored under `vendor/bgpu/` in a Blood workspace):
`src/bgpu_host.blood` owns the GPU device/surface/resource tables and drives
the same six WGSL shaders plus the native-pixel debug UI/logo overlay and a
dedicated GPU game-UI pass (`shaders/ui.wgsl`, instanced SDF panels/glyphs/
icons, real Liberation Sans text via vendored Blood Browser fonts, Taffy
layout) driving a non-blocking inventory/container/ground/quickbar screen over
the real item/inventory definitions plus the separate F4 foundation demo;
`bgpu_window` handles the window, keys, mouse, title and default fullscreen,
while SDL3 is initialized only for audio + gamepad + timer (no SDL video
window). C `gpu_exec.c`/`gpu_exec.h`, `include/webgpu/` and
`lib/libwgpu_native.so` remain in the tree as unused legacy fallback only;
nothing links or calls them. The web/WASM target was dropped for now
(preserved in git history before this commit).

## Commands
- Blood compiler: `BLOOD=/mnt/torrents/Projects/blood/tools/blood-0.0.29/blood`
  (or `blood` on PATH); store on HDD:
  `BLOOD_CACHE_DIR=/mnt/torrents/Projects/blood/.blood-cache`,
  `BLOOD_CACHE_MAX_GB=64` (shared 10 GiB default can evict other worktrees).
- Native: `$BLOOD check`, `$BLOOD test bloodrc2` (149 tests; plain `$BLOOD test`
  also runs the vendored bgpu/fonts workspace members' tests), `$BLOOD build --release -o v2`.
  Window display backend for tests: `B2D_DISPLAY=x11|wayland` (default `.Any`);
  the window opens fullscreen desktop by default (F11 or Alt+Enter toggles).
  Presentation: default `B2D_PRESENT=fifo` (vsync); options `mailbox`,
  `immediate`, `fifo_relaxed` (unsupported modes warn and fall back to Fifo).
  Optional FPS cap: `B2D_FPS_CAP=0|N` (0/unset = no extra cap, 1..1000) or
  live `tuning.json` field `fps_cap` (env overrides tuning; default 0).
- Live tuning: edit `tuning.json` while `./v2` runs (uniform dials applied next frame, no rebuild); WGSL shaders hot-reload via `Passes.reload`; Blood/C changes need `$BLOOD build --release -o v2`.
- Tileset: `python3 tools/gen_tileset.py` regenerates `assets/tileset.png` + `assets/tileset.json` (~6 s, deterministic; `--preview` also writes raw/lit mock cave maps to `$TMPDIR/tileset_preview`, override `TILESET_PREVIEW_DIR`). The window hot-reloads the atlas when the PNG changes (polled every 30 frames, then `raster_world`); a missing/invalid atlas falls back to legacy procedural tiles.
- Native runs: `./v2` (window), `./v2 --headless 120 out.ppm`,
  `./v2 --bench 20`, `./v2 --jumptest`, `./v2 --phystest` (deterministic
  controller feel checks: push ratios, crate stand/walk-off, wall/landing
  bounce, fling/recovery, hover step), `./v2 --soundtest` (prints
  distance/pan/occlusion/mix peaks for click-source positions + click
  conversion; no window needed).
- Debug UI / overlay: F1 debug menu, F2 HUD, F3 world layers (off ↔
  tiles+physics+rays); Esc closes the menu when open else quits. Env:
  `B2D_DEBUG_UI=1|menu|hud|all|none|<layer tokens>`,
  `B2D_DEBUG_DRAW=tiles,physics,rays,lights,labels,all|none`,
  `B2D_DEBUG_LOGO=0|off|...` (default on), `B2D_SIZE=WxH` (64..4096,
  capture/headless output size; default 4096×1792). Overlay renders at native
  output pixels (1× for height ≤1600, 2× above) with compact 280×223 menu
  (11 rows incl. `Blood logo`), 280×72 HUD, procedural 66×19 logo/drips and
  11×11 HUD mark; menu rows are clickable/keyboard-driven; `--bench` prints
  overlay build/upload timing when visible.
- Game UI (separate from debug UI): two mutually exclusive screens in `GameUi`
  (`ui_demo.blood`). `I` toggles the non-blocking inventory panel (world
  continues; A/D/Space/V/R pass, arrows/Tab/Enter navigate UI while panel open;
  search text focus or open context menu temporarily blocks gameplay keys;
  quickbar HUD persists after closing the panel until Esc closes it; Esc chain:
  cancel drag/context → close container → close panel → hide HUD → F4 demo →
  debug menu → quit). `Q/E/Z/X` use quick slots 1–4, `C` toggles main hand,
  `F` toggles off-hand/hands pocket; hotkeys work panel-open, HUD-only or
  before first open (which activates HUD and places demo crate/ground markers
  near the current player position). `F4` toggles the separate "UI Foundation"
  demo (opening closes inventory layer, and vice versa); demo modal/Window
  semantics unchanged. Env `B2D_UI=open|window|aside|modal|tooltip|tooltipcell|
  scroll|focus|listfocus|drag|context|typed|tab1|tab2` (demo) and
  `B2D_INV_UI=open|grid|container|drag|dragvalid|draginvalid|dragsplit|
  grounddrop|tooltip|tooltipbox|quicktip|context|hud|quickbar|unknown|
  search:<text>,searchfocus|tools|gear|use|mats|weight|type|focus|off`
  (inventory; comma-separated; empty/off/none = closed), `B2D_UI_SCALE`
  (0.5..3.0, default 1), `B2D_DPI_SCALE` (0.5..4.0 test override; otherwise
  X11 physical-DPI estimate / 1.0 other backends). `--bench` prints
  `ui: build/prepare` and UI GPU pass p50/max when either screen is active.
  Demo: typography+icons, tabs, button/toggle/slider, filter text field +
  2000-row virtual list, 4×2 cells drag/drop, tooltips, context menu.
  Inventory: worn/main/off-hand slots + capacity bars, grouped collapsible
  pack list or icon grid, search/filter chips/sort, quickslot + hands dock,
  world crate marker → draggable container panel, ground markers/list,
  drag/drop with ghost/valid-invalid highlight/split half, shift/ctrl/double
  click + context menus, tooltips, world drop reticle.
- Visual capture (b2d-style): `B2D_SHOT=90:out.png ./v2` (step 90 frames,
  render/readback, PNG), `B2D_FILM=120:prefix ./v2` with `B2D_EVERY` (default
  60) writes `prefix_NNN.png`; `tools/shot_sheet.py` tiles PNGs. Headless
  capture renders `B2D_SETTLE` (default 4) static passes before readback so
  temporal bounce feedback converges. `B2D_FLING=FRAME` fires a scripted
  impulse (-700 px/s x, +120 px/s y, +8.5 rad/s spin) at that frame in
  `B2D_SHOT`/`B2D_FILM` for knockdown/tilt/recovery captures.

## Verification loop
- Project follows the global rule: analyze/test only changes that touch
  testable code; run native check/test/build when Blood, shader or GPU host
  code changes.

## Structure
- `src/audio.blood`: native SDL3 procedural audio (`SdlAudio`, **stereo
  interleaved S16LE 44.1 kHz** (`AUDIO_CHANNELS=2`), 16-voice pure-Blood
  tone/noise/PolyBLEP pulse mixer using `pkg/audio`'s `audio.poly_blep`,
  per-voice equal-power L/R gains and one-pole low-pass state); existing
  cues are center-panned, `audio_spatial_tone`/`audio_play_sound` take pan +
  cutoff; `main` calls `Sdl.init(0x2011)` (timer+audio+gamepad, no video),
  `audio_open`, wall-time-paced `audio_pump(a, audio_frames_for_ns(dt))` (4 bytes/frame),
  and closes on window exit. `src/sound_physics.blood` + `_tests.blood`: pure
  positional model (inverse distance `ref=96 px` to `range=1200 px` with
  last-25% fade, clamp `dx/640` equal-power pan, tile-DDA occlusion counting
  `TILE_SOLID` tiles: gain `0.5^n` floor 0.01, cutoff `18000*0.55^n` floor
  450 Hz capped 15 tiles, `window_to_world`); native left-click in
  `run_window` spawns a test `SoundEvent` at the clicked world point.
  `src/input_map.blood`: SDL3 `SdlPad` gamepad polling mapped to `IN_*` bits.
  `src/char_controller.blood`: `ground_probe`, `CharState`/`char_update`
  (coyote, buffer, variable jump) driving `Game.char` in `game_core.step`, plus
  `JUMP_HOLD_TICKS=14` tuning and tests.
  `src/worldgen.blood` + `src/worldgen_tests.blood`: deterministic seeded
  room/corridor/platform/lamp/crate/ball generation (`GenConfig` clamps:
  `room_count` 1..24, `lamp_density` 0..8, etc.); `src/ecs.blood` SoA ECS.
  `src/fan_light.blood`: pure-Blood DDA `fan_cast` + additive `fan_shine` from
  b2d Cavern, tested and available as a reference/fallback; not wired into the
  GPU sweep pipeline. `src/path.blood` + `src/path_tests.blood`: pure-Blood
  2D `Paths` (JPS/bucket queue) + `Flow` (multi-goal flow field) ported from
  b2d v0.12.0 with 7 tests; tested utility module, not wired into gameplay.
  `src/normal_map.blood` + `src/normal_map_tests.blood`: pure procedural
  surface height/spec bake (wall bricks, floor slabs + value-noise puddle
  ripples, platforms, crystal/neon facets, box/ball props), normal encode and
  hash/noise helpers; consumed by `game_core` raster paths.
- `src/phys_controller.blood`: controller constants + pure helpers (`goal_force`,
  `upright_torque`, `hover_force`, `step_lift_force`, `impact_knockdown`,
  `balance_*`, `control_forces`, `prop_sample`/`prop_bound`).
  `src/tileset.blood` + `src/tileset_tests.blood` + `tools/gen_tileset.py` +
  `assets/tileset.png`: generated 4-family 32 px tileset atlas (512×1344 RGBA,
  660 frames) and pure runtime helpers (hash, 47-blob mask/index, frame
  pickers, contact AO, orientation). `raster_tile_base` blits one atlas frame
  per tile into `albedo.rgb` (+ binary `occ.r`, zeroing GBA before emissive
  repaint); open tiles apply per-pixel contact AO; `raster_tile` re-rasters the
  3×3 neighbourhood; `clear_rect_base` re-blits clipped base tiles for prop
  dirty rects without touching `occ.GBA`.
  `src/item_defs.blood` + `src/inventory.blood` + `src/crafting.blood` +
  matching `*_tests.blood` + `assets/items/{tags,qualities,materials,items,recipes}.json`:
  pure item/inventory/crafting foundation, not wired into gameplay/UI.
  `item_defs` loads/validates integer-unit item and recipe JSON (grams, mL, mm,
  60 Hz ticks; strict unknown fields; structured `DataError` diagnostics; no
  dangling tag/quality/material/item/recipe refs; overlapping component groups
  and dead tool groups rejected). Sample data: 20 items, 13 recipes, 25 tags,
  8 qualities, 6 materials; `base:branch` and `base:stick` share tag `stick`.
  `inventory`: slot pool with worn `back`/`belt`/`body`, `wielded`, built-in
  hands pocket (750 mL / 1500 g / 750 mL opening / 350 mm), nested container
  pockets (rigid vs non-rigid effective volume, weight, opening/length/volume
  limits, allowed/denied tags, max nest depth 4, cycle guard), add/merge/split,
  remove by def/tag, transfer, pickup/drop/equip, recursive carried weight and
  volume, carry capacity/overweight speed factor, tool lookup with broken-tool
  quality disabling. `crafting`: `KnownRecipes` (start recipes + recipe-ID
  unlock/blueprint/craft-grant), deterministic bounded matcher (tools first,
  quality levels, summed tool wear/durability, tool reuse across groups,
  no tool/component double-use, tag alternatives, batch scaling, non-consuming
  inputs), missing-requirement diagnostics, atomic instant craft (validates on
  a cloned inventory, output fit/weight failure leaves original unchanged).
  Timed craft jobs/stations are deferred.
  `src/game_core.blood`: shared `Game`, physics/step/raster, camera/aim,
  destructible/dynamic-light hooks (dirty rects, `raster_tile`,
  `set_tile_live`, `move_emissive`/`add_emissive`/`remove_emissive`, glowing
  fruit sway demo), `create_player_body`/`drive_step`/`player_supported`,
  hover/step-assist rays, dynamic prop bodies and albedo/occ/normal prop
  painting (`sync_props`, `clear_rect_base`, `draw_props_in_rect`,
  `paint_all_props`), world normal-map bake in `raster_tile_base` /
  `write_tile_normal_pixel` (`Game.normal` CPU mirror).
  `src/passes_core.blood`: shared `Passes` runtime pipeline
  (material/sweep/display/composite, full/region uploads including normal
  map slot 9 and light-direction field slot 10); `Passes` holds config,
  shader byte cache, the 256-byte uniform shadow, `clear_needed`, overlay
  on/dims and capture on/dims, while GPU handles live in `GpuHost`.
  `src/ui_overlay.blood` + `ui_overlay_tests.blood` + `ui_raster.c`: reusable
  premultiplied RGBA8 software canvas (8×8 bitmap font, panels/rects/lines/
  arrows/circles/capsules/text, dirty rect lists, formatting, layout helpers);
  `UiRaster` C clear/fill/text rasterizer (FFI `ui_*`, `ui_raster.c` in
  `c_sources`). `src/debug_draw.blood` + `debug_draw_tests.blood`: debug
  flag/layer registries, `ViewMap`, world primitives, `DebugRay`/`RayTrace`
  and tile/physics/ray/light/label layers. `src/debug_ui.blood`: `DebugUi`,
  120-frame perf ring, compact 1×/2× menu/HUD, overlay build.
  `src/logo.blood` + `logo_tests.blood`: procedural pixel-art Blood wordmark,
  drips, HUD drop mark and `B2D_DEBUG_LOGO` toggle.
  `src/bgpu_host.blood`: Blood-native bgpu renderer/host (linear `GpuHost`
  owning Instance/Adapter/Device/Surface; fixed 10-entry bind layout, shader/
  pipeline/texture/bind tables, 1 MiB uniform arena with 256-byte dynamic
  offset snapshots, compute+composite submission, offscreen/capture targets,
  aligned readback, timestamp query set + async map readback, surface resize).
  `src/main.blood` + `src/passes.blood`: thin native shell (bgpu_window event
  loop + SDL3 audio/gamepad, fullscreen toggle, F1–F3/menu input, debug env,
  overlay build/upload, capture/headless/bench commands).
  `workspace.blood` + `vendor/bgpu/`: pinned bgpu v0.1.5 (MIT, commit
  `320d8dc0f6cac5428bd3a4b7a96ba4095af1cdbd`) packages bnaga, bgpu-types,
  bgpu-vk, bgpu-d3d12, bgpu-gl, bgpu-metal, bgpu-hal, bgpu-core, bgpu,
  bgpu-window; `bgpu-window` has local patches `Window.set_title`,
  `WindowOptions.fullscreen`/`Window.set_fullscreen`/`Window.is_fullscreen`
  (X11 EWMH fullscreen + move/resize, Wayland xdg_toplevel opcodes 11/12,
  Win32 borderless popup + SetWindowLongPtrA/SetWindowPos, AppKit
  toggleFullScreen:).
  `src/phys_harness.blood` + `src/phys_tests.blood`: native `--phystest`
  arena and pure helper unit tests.
  `src/ui_*.blood` (`namespace ui`) + `src/ui_tests.blood` + `shaders/ui.wgsl`:
  separate game-UI foundation (distinct from debug `debug_ui`/`ui_overlay`).
  `ui_theme` tokens/scale math; `ui_text` `FontSet` (Liberation Sans regular/
  bold from `assets/fonts/`, measure cache, wrap) + 1024² R8 `GlyphAtlas`
  shelf cache/dirty uploads; `ui_draw` 128-byte instance `DrawList` (clips,
  snapping, shapes/icons/glyphs); `ui_icons` procedural 256×512 / 32-tile RGBA8
  atlas (8 UI icons + 20 sample item icons + fallback box/bag, `item_icon_for`);
  `ui_core` zones/last-frame hit test/focus trap/spatial nav/scroll/carry/
  TextEdit/Frame; `ui_widgets` button/toggle/slider/tabs/text_field/cell/
  tooltip/context_menu; `ui_demo` Taffy-laid-out demo screen, GameUi wrapper
  (owns `inv: game.InvUi`), capture scenarios. Inventory modules:
  `quickbar` (def-link quickbar/hands/actions/resolution), `inv_ops` (atomic
  swap/equip/stow/use + snapshot-rollback cross-inventory moves),
  `inv_world` (`WorldContainer`, `GroundMarker`, `WorldCtx` projection,
  proximity/drop-point/tooltip helpers), `inv_ui` (`InvUi` state, demo seed,
  rows/filter/sort/grid model), `inv_ui_ops` (wrappers, drag/drop validation,
  context actions, layout), `inv_ui_draw` (immediate-mode inventory/quickbar/
  container/ground/world-marker renderer), with `inv_ops_tests` +
  `inv_ui_tests`. `vendor/blood-browser/{base,raster,fonts,unorm}` is the
  MIT Hematite v0.3.2 text stack (see its README); `taffy` v0.2.0 is a pinned
  Git dep in `package.blood`/`package.lock`; `brotli` locked for `fonts`.
  `tools/` none added; reference screenshots outside git under
  `/mnt/torrents/Projects/blood/reference-shots/2026-12-31-uifound/` and
  `.../2026-12-31-invui2/`.
- `shaders/`: WGSL shaders loaded by `Passes.reload` and hot-reloaded live.

## Ecosystem research
- Discovery sources: https://blood.directory/ (static directory),
  https://blood-watch.kit-langton.workers.dev/ (hourly repo/line tracker),
  https://buildwithblood.com/ (showcase; check freshness).
- Check existing Blood game engines/games too, not only new repos — notably
  `bjarneo/b2d` (v0.16.0 verified on Blood 0.0.28; menus/widgets/cells/virtual
  lists/gamepad/touch; see b2d's `docs/menus.md`, `src/menu.blood`,
  `src/widgets.blood`), `Joseluk/bgpu`, `Blood-Libs/taffy`,
  `Morphexe/hematite`, `anveld-dev/bandage`.
- Research library (not in git): `/mnt/torrents/Projects/blood/research-2026-12-28/`
  — start at its `README.md` (`reports/` curated, `reports/archive/` superseded,
  `raw/` unindexed source material). Project docs map and tiers: `docs/README.md`.

## Gotchas
- Native host/uniform ordering: `GpuHost` is a linear value owned by `main`
  and passed as `mut h`; `Game`/`Passes` hold only non-linear bgpu handles.
  `gpu_dispatch` snapshots `p.uniform` (256 B) into the uniform arena at a
  256-byte stride at dispatch time; `gpu_draw` snapshots the render uniform,
  writes the arena once before submit, records all pending dispatches in one
  compute pass (ping-pong bind slots still alternate), then the composite render
  pass in the same command buffer. Never mutate uniforms mid-encode expecting
  them to change; the snapshot already happened.
- Workspace/testing: vendored bgpu packages are workspace members, so
  `$BLOOD test` runs their tests too; use `$BLOOD test bloodrc2` for this
  project's 149 tests. `$BLOOD check` covers the whole workspace.
- Surface/resize: `bgpu_window.Window.next_event` emits `.Resized` and already
  updates window size; **never reconfigure the surface per event** (each
  `Surface.configure` waits device idle and rebuilds the Vulkan swapchain —
  per-ConfigureNotify calls caused seconds-long live-resize stalls). Main calls
  `gpu_host_resize(mut h, win_w, win_h)` once per frame; the host only records
  desired size/resize time, keeps presenting the old swapchain while actively
  resizing, reconfigures immediately on acquire Outdated (using the local
  surface, since `h.surface` is taken out) or `.Outdated`/`.Lost` present
  status, and otherwise reconfigures once the size has been stable for
  `RESIZE_SETTLE_NS` (50 ms). Failed/skipped window draws clear pending ops +
  uniform arena so a resize storm can never fill the 4096-slot arena and wedge
  drawing. Window frames acquire surface texture, render, submit and
  `present_with_status` inside `gpu_draw`. Default present mode is Fifo
  (monitor vsync); `B2D_PRESENT=mailbox|immediate|fifo_relaxed` opts out when
  the surface supports it (fallback Fifo + warning otherwise). Window loop
  pacing: env `B2D_FPS_CAP` overrides live `Passes.fps_cap` from tuning.json;
  cap 0 leaves uncapped pacing (Fifo still vsyncs), >0 sleeps/spins to
  `1e9/cap` ns per frame; no implicit `Sdl.delay(1)` when steps==0. Headless
  renders into an RGBA8 offscreen target sized to the largest RGBA8 texture
  (4096×1792), and `gpu_readback` copies with 256-byte aligned rows.
  `gpu_shader`/`gpu_pipeline` use a Validation error scope so bad WGSL keeps
  the previous pipeline and logs the bgpu diagnostic.
- Timestamps: `GpuHost` requests `TIMESTAMP_QUERY` when the adapter supports
  it, writes compute pass timestamps (0,1) and render pass timestamps (2,3),
  resolves to a 32-byte buffer and starts `map_async(.Read)`; `gpu_time_ns`
  polls non-stallingly (`poll(.Poll)`), reads/unmaps when `Mapped`, scales
  ticks by `device.get_timestamp_period()` and returns `[compute_ns, draw_ns]`.
  Window `P` and the debug HUD/menu retain the latest delivered sample;
  `--bench` prints p50/max (plus overlay build/upload when debug UI visible).
- Debug overlay architecture: native output-resolution RGBA8 canvas
  (`out_w×out_h`, premultiplied) in texture slot 11 (10-entry bind group adds
  binding 9 = overlay), sampled 1:1 nearest in `composite.wgsl` binding 9;
  frame-uniform bit 31 enables it, so overlay-off skips canvas build/upload
  and stays pixel-identical. `Canvas` dirty rects upload via
  `Passes.set_overlay_rects`/`gpu_upload_tex_rect` using the full canvas row
  stride (host validates needed bytes as `(h-1)*row_bytes + w*4`); texture
  slot 12 is the optional `B2D_SIZE` capture target (`configure_capture`,
  `gpu_draw` target slot 12 when headless+capture_on; readback supports
  offscreen or slot targets). `Game.trace`/`PlayerDrive.trace` record 16
  fixed raycasts in `game_core` (same Box2D calls, no physics change);
  `debug_draw` layers consume them. `UiRaster` must be provided in `main`
  and in Canvas tests (`provide { UiRaster }`).
- Fullscreen: default window opens fullscreen desktop (bgpu `WindowOptions
  fullscreen: true`; no SDL video window); F11 or Alt+Enter calls
  `Window.set_fullscreen`; the next frame's `gpu_host_resize` reconciles the
  surface/size. X11 sends `_NET_WM_STATE_FULLSCREEN` and sets 0,0/screen
  size (works with/without a WM); Wayland requests xdg_toplevel set/unset
  fullscreen and relies on configure Resized; Win32 switches WS_POPUP style
  at monitor size; AppKit uses `toggleFullScreen:`.
- Window/input: keys from `bgpu_window` are uppercase `Char(u8)` for letters/
  digits and `Other(u32)` for symbols (`[`/`]` 91/93 or 219/221 on Win32);
  left mouse is `.Left` on `.MouseButton`; click still spawns the spatial
  test sound. SDL3 is only initialized with timer+audio+gamepad flags.
- All six WGSL `Params` structs must stay byte-identical to the 256-byte
  uniform layout. Offsets 64 = player_gain (0.5), 68/72 = cell_x0/cell_y0
  (u32), 76 = bin_set (u32), 144 = light_atten (per-px distance decay),
  148 = vision_radius, 152 = vision_soft, 156 = personal_gain,
  160 = personal_radius, 172 = bounce_gain, 176 = beam_penumbra,
  180 = direct_beam_gain, 184 = mask_aa_strength, 188 = flash_bounce_gain,
  192/196 = player cos/sin (rotated capsule visual and material absorption),
  164/168 = vis_blur pass control flags (reserved0/reserved1, rewritten each
  frame), 200 = prop_vision_mode (live `props_block_vision`: 0 walls only,
  1 classified vision props, 2 all solid props), 204 = normal_strength,
  208 = step, 216..228 = view rect, 232/236 = out dims, 240 = spec_gain
  (was unused `los_soft`), 244 = core_gain, 248/252 = wall depth/fade
  (keep wall_depth <= tile width to avoid see-through walls). `gpu_exec.h`'s
  `GeParams` names are a stale legacy snapshot; source of truth is the six
  `Params` structs plus `passes_core`/`passes` writes. Tuning defaults:
  `light_atten 0.00093`, `wall_depth 8`, `wall_fade 20`, `bounce_gain 0.6`,
  `beam_penumbra 14`, `direct_beam_gain 1.5`, `flash_bounce_gain 0.8`,
  `beam_fade 1350`, `beam_atten 0.00053`, `mask_aa_strength 0.75`,
  `props_block_vision 1`, `normal_strength 1.0`, `spec_gain 0.8`; UI-only
  `Tuning.fps_cap` (default 0, clamped 0..1000) is not in the uniform blob.
- Native hotkeys: 1..5 quality presets, [ ] cycle, P frame-time summary,
  H/? help, I inventory, Q/E/Z/X quick slots, C/F main/off hand, F1 debug
  menu, F2 HUD, F3 world layers, F4 UI demo, F11/Alt+Enter fullscreen, Esc
  back/quit; window title shows current preset/grid/dirs. Menu: Up/Down or
  W/S move, Left/Right/A/D/Enter/Space adjust/toggle, digits 1..9 activate
  row, mouse hover highlights and click activates; menu open suppresses
  gameplay input and click-sound spawning.
- Physics is Box2D 3.2 C (`src/box2d.blood`, 29 raw bindings: capsule,
  force/torque/mass/rotation, query cast; no joints/CCD/contact-events yet)
  with greedy solid rectangles/platform boxes. Filter categories: 1 tile,
  2 player, 4 prop, 8 query; support/hover rays mask 1|4=5, step-assist rays
  mask 1 (tiles only). Player is a density-20 dynamic capsule (R=12 px,
  half-segment=5 px, mass ~5.5 kg), friction/restitution 0, upright PD torque
  (4 Hz, zeta 0.9, ±300 rad/s²) with angular damping 2.5, tilt clamp ±0.70 rad
  and omega clamp ±6 rad/s. `drive_step` drives horizontal motion with a
  capped goal-velocity force (`MAX_ACCEL=22 m/s² × mass`, 1.6× reversal boost,
  air control 0.5), capped jump impulse (`mass × JUMP_IMPULSE_MAX=22 m/s`),
  3-ray hover spring (`HOVER_ENABLED=true`, ride 8 px, ray 22 px, 8 Hz/zeta 1,
  max lift 4× gravity; rays hit tiles+props) and tile-only step assist
  (2.5 m/s upward goal velocity while pressing into a ≤1-tile riser).
  Knockdown triggers on external dv (|dx|>7 m/s, |dy|>14 m/s), tilt >0.45 rad
  or omega >12 rad/s, locks steering/upright/hover for 18 ticks then ramps
  authority over 20 ticks; landing/jump/wall-walk impulses do not trigger.
  Grounding is 3 down rays from player center against tiles+props (range
  17+8+4 px, requires |vy|≤2.5 m/s and normal.y>0.45) OR the tile probe gated
  by |vy|<120 px/s; `Game.char` (`CharState`, unchanged) still owns
  coyote/buffer/variable jump, plus one `air_jumps` charge. All shapes set
  restitution 0; tiles/crates friction 0.6, balls 0.5, player 0. `build_physics`
  destroys and recreates the whole world on regeneration and on
  `set_tile_live` collision-class changes, rebuilding crates/balls too; spawned
  crates (light density 2.5, every 4th heavy 120, half 12 px) and balls
  (density 16, radius 10 px) are placed at their tile-floor rest height,
  skip near-spawn/overlapping props, and are dynamic bodies. Tile edits have
  no gameplay caller, so incrementality is not a
  prerequisite; if gameplay destruction arrives bind `b2DestroyBody`, track
  rect→body IDs and rebuild only intersecting statics. Native/wasm share the
  headers; `tools/gen_box2d.py` validates all required structs/functions.
- Dynamic props are painted into `albedo` and `occ.r` with strongest-wins max
  encoding: 0 open, 128 light-only prop, 192 vision-blocking prop, 255 wall.
  `prop_blocks_vision` (kind >= 3 natural log/boulder and extent >= 14 px;
  crates/balls never) picks 192 vs 128. `sync_props` reads body transforms each
  step, clears old/new bounds with `clear_rect_base` (restores tile base
  occ.r), redraws all intersecting props (`draw_prop_clipped`/`prop_sample`,
  light wooden crate, dark steel heavy crate, striped orange ball; rotates with
  body angle), and queues `dirty_rects`. `raster_world` repaints all props; `raster_tile`
  repaints overlapping props. Camera follows the player through `camera_smooth`
  (exponential smoothing `cam_x`/`cam_y`, ~15/s horizontal, ~10/s vertical)
  instead of locked 1:1 follow; `camera_view_at` clamps to scene bounds.
  Committed `gen_config.json` uses `lamp_density: 0.5` (in-code `default_config`
  1.0; worldgen clamps 0..8); `lamp_density: 0` leaves only the 3
  `setup_fruits` fruit lamps + flashlight as emitters.
- Lighting is runtime per-frame: material pass (`pipe3 bind4`) -> sweep
  horizontal bins (`bin_set=0`, `ceil(light_w / 4)` chunks) -> sweep vertical
  bins (`bin_set=1`, `ceil(light_h / 4)` chunks) -> display pass (`pipe1 bind2`)
  -> composite (`pipe2 bind3`). `sweep.wgsl` advances 4 sequential steps per
  dispatch in workgroup shared memory (11 owned rows + 4 halo rows, 15x17
  threads) with explicit f16 state rounding, so 512x224 d16 is 184 sweep
  dispatches (191 total) instead of 736 (743 total). Frame uniforms (incl.
  player_x/y for 50% absorption) must be set before the material dispatch. Full
  texture upload (albedo slot 0, occ slot 1, normal slot 9) only on world
  dirty; dynamic changes use `gpu_upload_tex_rect` from `Game.dirty_rects`;
  `passes_core.sweep` snapshots each step uniform and alternates ping-pong
  bind slots; `Passes.clear_history` only sets `clear_needed`, and
  `Passes.frame` uploads zero history textures before the first frame after
  init/configure/regenerate (so `game_core.step`/`regenerate` need no GPU
  service).
- Light-map presets must keep square cells aligned to the 32 px tile grid:
  `128×56`, `256×112`, `512×224` (native presets; grid of 512×224
  = 8 px cells). Cell size must divide 32 so aligned wall cells stay exactly
  solid/open; props use 3x3 sub-cell coverage for partial cells.
- Sweep saved-bin parity: one dispatch has a single `outImg`, so all 4 steps of
  a chunk write saved averages to the same slot. Even chunk (`step / 4` even)
  writes slots 3 (state) and 3 (saved), odd chunk writes slot 2; `project.wgsl`
  reads slot 3 for even `step / 4`, slot 2 for odd (reduces to the old step
  parity when `CHUNK_STEPS = 1`).
- Emissive lamps are discs painted into `occ` GBA (`paint_emissive`); dynamic
  lamps/fruit lights move via `move_emissive` (clears old disc, redraws all
  discs, queues union dirty rect). `set_tile_live`/`raster_tile` re-raster a
  32px tile and rebuild Box2D if collision class changes. Never write occ R
  into GBA; row 0 is ordinary solid border, no lamp table.
- Vision is a blurred visibility mask built from per-pixel 32px tile-DDA
  (`shaders/vis_raw.wgsl`, `WALL_DEPTH=8`/`WALL_FADE=20`, ~1.2 block penetration
  from the radius-14 viewer disk). Viewer visibility R is finite-radius disk
  peeking: the max of the center ray and two vis-only rays cast from origins
  offset ±14 px perpendicular to the player→pixel direction (per-pixel
  perpendicular extremes of the viewer disk, giving corner/ledge peeking), with
  pixels <14 px from the player trivially visible. The center ray also supplies
  the light entry used by the direct beam shadow, so flashlight shadowing stays
  centered on the player. Wall tiles are identified by
  center + 4 tile-corner occ samples all > 0.95 (255 walls only, so large
  vision props are never mistaken for wall tiles); non-wall tile segments
  ray-march occ at ≤5 px steps with 3-step bisection refinement tracking both
  light entry (> 0.5: walls + all props) and vision entry (prop_vision_mode 0:
  none, 1: > 0.75 = 192, 2: > 0.4 = 128/192). Beam shadow uses light entry;
  visibility uses vision entry. `material.wgsl` reuses the wall + light ray
  test (> 0.5 solid) for its facet `flash_at`.
  `shaders/vis_blur.wgsl` runs ±2 mask px max-dilation (reserved1>0.5; ≈12.8
  scene px H then V; raw slot 6 → 8 → 7), followed by ±1-tap normalized separable
  Gaussian blur ±3 taps (reserved1=0; 7 → 6 → 7); composite samples slot 7 bilinearly
  via binding 5. Mask textures are 1280×1280 RGBA16F slots 6/7/8, computed `(mw+7)/8 × (mh+7)/8`
  dispatch grid (5 mask dispatches). Visibility is purely multiplicative.
  Fixed bind layout has 10 entries in `src/bgpu_host.blood` (0/1/2 sampled,
  3 dynamic uniform arena, 4 rgba16float storage, 5/6/7 sampled, 8 second
  rgba16float storage, 9 sampled overlay; missing entries default 1×1
  sample/storage). No exact emitter cone mask, no
  memory, no outer-block neighbour rule.
  Floor albedo pattern in `raster_tile_base` is baseline; personal light
  subtle dark-gated radius 64/gain 0.28.
- `material.wgsl` computes 3×3 occ coverage per cell (walls exact, props
  partial): transmission `A = (1 - cov) × player_absorb`; open part carries
  lamp emission (4x4 precheck + 8x8 taps) and covered part carries albedo
  bounce weighted by `cov`; 2×2 capsule SDF sampling (uniform 192/196) for
  player absorption; sweep applies finite-range attenuation in `incoming()`.
  Personal light is dark-gated (fades out as lamp luminance approaches 0.18);
  subtle radius 64/gain 0.28. `composite.wgsl` draws the player as a rotated
  capsule SDF (radius 12, half-segment 5) with a rim band, in both the
  in-shadow and lit branches, so tilt and hover gap are visible.
- Normal-mapped lighting: slot 9 = world normal map (RGBA8 4096×1792, R/G =
  normal xy `0.5+0.5*N`, B = height, A = spec/gloss; `Game.normal`, uploaded
  with albedo/occ); slot 10 = light-direction field (RGBA16F light_w×light_h,
  RG = luminance-weighted dominant direction toward the light from the saved
  sweep bins, |v| = confidence; written by `project.wgsl` binding 8, sampled
  by `composite.wgsl` binding 7). `composite.wgsl` binds normal at binding 6;
  project `b2 = [2,3,1,0,4,6,7,8,10]`, composite
  `b3 = [0,4,1,0,6,7,9,10,8,11]` (binding 9 = overlay slot 11). Composite multiplies swept/beam diffuse by
  `clamp(N.z + 0.85*dot(N.xy, dir)*conf, 0.05, 2)` (personal 0.55, beam dir
  toward player) and adds Blinn-Phong `pow(N·H, mix(10,52,spec_mask)) *
  spec_mask * spec_gain` (lamp term tinted by swept radiance * confidence;
  beam term by beam color * 1.35). Flat normals with `spec_gain=0` reproduce
  pre-normal output to 1/255. Dials: `tuning.json` `normal_strength` (204) and
  `spec_gain` (240).
- Bounce lives in `material.wgsl` (bind `b4` has 6 entries: t0=occ, t1=albedo,
  binding5=previous display radiance slot 4). Solid cells re-emit
  `albedo × 4-neighbour exterior irradiance × BOUNCE_GAIN / emission_scale`
  (uniform 172, 0.6 max) using the previous frame's display texture; converges
  in ~4 frames with no extra dispatch or texture. Open cells carry lamps only:
  **never inject a flashlight cone into per-cell isotropic emission** — the
  sweep integrates emission over beam area and all directions, so brightness
  grows with visible beam length and clips white. Instead the flashlight is
  analytic direct light computed in `vis_raw.wgsl` B using the player→pixel
  32 px tile-DDA's `first_entry` (`beam = flash_scale × cone × range × shadow /
  (1 + dist × beam_atten)`, bounded by one scalar, `BEAM_PENUMBRA=14` at 176),
  passed unchanged through `vis_blur.wgsl`, and added once in `composite.wgsl`
  as `alb × beam_rgb × B × vis × DIRECT_BEAM_GAIN` (uniform 180). Keeps bulb
  flare and player-body tint; no double counting with swept radiance.
- Native `bgpu_host.blood` requests `TIMESTAMP_QUERY` when available and
  exposes `gpu_time_ns` (4-query set: compute start/end, draw start/end) via
  non-stalling async readback; `--bench` prints compute/draw p50/max and
  window `P` prints the retained latest sample.
- Legacy only, unused by the build: `gpu_exec.c`/`gpu_exec.h`,
  `include/webgpu/`, `lib/libwgpu_native.so` (bgpu-native v0.1.4 C ABI).
  bgpu is vendored source under `vendor/bgpu/`; Windows no longer needs a
  wgpu-native DLL, but still needs SDL3 + box2d link libraries (and Vulkan/
  D3D12 are loaded by bgpu at runtime); Windows build remains unverified.
  Local vendor patches: `Window.set_title` and fullscreen support in
  `bgpu-window`; 0.0.29 `std.ffi.CStr` inline-buffer fix for `Lookup.missing`
  in `vendor/bgpu/pkg/bgpu-vk/loader.blood`.
- Do not commit `.blood`, native `v2`, `tools/ge_test`,
  `lib/libwgpu_native.so`, or `.ppm` frames.
- Game UI GPU pass: separate BGL/pipeline/pipeline layout in `bgpu_host.blood`
  (binding 0 read-only storage instances, 1 R8 glyph atlas, 2 RGBA8 icon
  atlas, 3 32-byte uniform), appended after composite with `LoadOp=Load` on
  the same target view; no game BGL/Params changes. UI resources use texture
  slots 13/14 (created lazily on first open), max 4096 instances (128 B each;
  extras dropped and counted), glyph atlas 1024² R8 + 32-byte uniform
  (`vp_w,vp_h,glyph_w,h,icon_w,h,srgb_flag,0`). `pick_headless_dims` scans
  only slots < 13 so UI atlases never become the offscreen target. Timestamp
  query set count 6 (compute 0/1, composite 2/3, UI 4/5, 48-byte resolve);
  `gpu_time_ns` fills `out[2]` only when given a 3-element slice. UI shader
  converts sRGB theme colors to linear when pipeline target is sRGB
  (`ui_srgb` flag set in `gpu_ui_reload`) so window matches headless unorm
  captures; headless flag 0 is byte-identical. `gpu_ui_reload` reads
  `shaders/ui.wgsl` when open; closed UI does no upload/shader/pass work.
  `Window.display_scale` (bgpu-window patch) is X11 physical-DPI estimate
  (clamped 1..3), 1.0 elsewhere; effective scale = clamp(user*display,
  0.75..2.5); layout logical, rects snapped physical, glyphs rasterized at
  physical px. UI input is ASCII keys + mouse/wheel (X11 keysyms + Windows VK
  mapping in main; no SDL text input/IME; Ctrl+A/C/X/V internal clipboard).
  Live modal UI blocks gameplay hotkeys except F1–F3/F4/F11; debug menu keeps
  input priority; game UI pass renders after composite so it sits above debug
  overlay when both are open. `ui_*` module names live in `namespace ui`,
  separate from debug overlay `Canvas`/`UiRaster` in `namespace game`.
- Inventory UI (`game.InvUi` via `ui.game_ui_*`): the panel is left-docked
  (`invui_layout`: Taffy flex, 200 px character column + pack column, max
  960×760 logical, width capped left of screen center so player/
  markers stay visible; quickbar 382×86 bottom-center; container 356×480 max
  at right, header-draggable and clamped above quickbar). Closed boot is
  byte-identical because no game UI layer is drawn until `I`/quickbar
  hotkey/env scenario activates `inv.hud_on`; HUD-only state draws quickbar
  and passes world clicks not over quickbar slots. Inventory is non-blocking
  Window (no dim); arrows are stripped from gameplay movement while the panel
  is open and sent to UI focus, A/D/Space/V/R still play; `game_ui_text_focused`
  (search field) or `inv.ctx_open` blocks gameplay keys (`game_ui_blocks_gameplay`);
  Enter/Space activate UI only when keyboard focus is visible/context/text
  field. Pressing `I` is ignored while typing/context/demo; `F4` demo and
  inventory layers are mutually exclusive. Esc order: close ctx/drag in frame
  → close container → close panel (HUD stays) → hide HUD → close F4 demo →
  close debug menu → quit; `game_ui_escape` implements the non-frame steps.
  Quickbar keys route to `invui_hotkey` in main's gameplay branch, so they also
  work with HUD-only/closed (activating HUD); search focus/context suppress
  them. Demo world items (crate + 4 ground stacks) are positioned on open tiles
  relative to the player on the first UI activation (`invui_place_demo` guarded
  by `world_placed`; headless scenarios call place before `invui_frame`), so
  open tiles/cwd `assets/items/` are needed for demo content; closed gameplay
  does not touch them. World items are placeholder `WorldContainer`/`GroundMarker`
  records synced to `Inventory.ground`; drop point clamps to `DROP_MAX_RADIUS`
  (110 px) around the player and UI drops pass empty tiles (no tile-solid clamp
  yet). Zone IDs encode drop targets (quickbar/equip/pack/container/ground);
  `invui_drop_valid` simulates on cloned inventories before highlight/apply;
  all row/cell/equip/ground/container drags go through `invui_apply_drop` →
  `inv_ops` rollback transactions. List rows (incl. group headers and nearby
  ground rows, `space=2`) are fixed 28 px and virtualized; grid mode flattens
  carried pack items as `INV_ID_ITEM_BASE` cells (ground stays list/markers);
  group collapse keys use `invui_group_zone(space, owner, pocket)`. Item icon
  mapping is by def ID in `ui_icons` (20 sample IDs → icons 8..27; undefined →
  28 box / 29 bag if container/wearable); `DrawList.icon` clamps to
  `ICON_TILES=32` not `ICON_COUNT=8`. `world_placed` resets per
  `invui_load_demo` so main can place demo world items on first open;
  `invui_sync` marks rows dirty after transactions while `invui_tick_sync` is
  the per-frame quiet sync. Reference captures/live script notes in
  `/mnt/torrents/Projects/blood/reference-shots/2026-12-31-invui2/`.
- Item JSON loads from `assets/items/` relative to cwd like `gen_config.json`
  and `assets/tileset.png`; tests that load the real item data need the project
  root as cwd. Item recipe IDs are namespaced (`pack:snake_case`); tags,
  qualities, and materials are lowercase snake_case vocabulary tokens. Stack
  instance IDs are stable in-session, but partial stack merges/transfers may
  create or consume stack instances.
- Tileset atlas layout constants are duplicated in `tools/gen_tileset.py` and
  `src/tileset.blood` (keep in sync): 165 frames/family = 141 wall (3 sets ×
  47 normalized blob keys in ascending mask order, index 46 = 255 interior) +
  3 extra interior fills + 4 floor bases + 8 decals + 5 platforms + 2 neon +
  2 crystal; hash `ts_h32` matches the Python generator. Wall frames are never
  rotated/mirrored (bevel must face up); floor/decal frames rotate 90° and
  optionally mirror by hash. Family = `cfg.biome % 4`. `albedo.a` stays 255
  (no normal/reflectivity data yet); `assets/tileset.png` is loaded relative
  to cwd like `gen_config.json`.
