# 2026-12-31 — Game UI foundation (`exp/uifound`)

**Status:** current — global game-UI foundation and bounded demo screen on the
bgpu host; inventory/container/quickbar screen built on it (see
`2026-12-31-inventory-ui.md`); crafting screens not built yet.

Branch `exp/uifound` (worktree `/mnt/torrents/Projects/blood/exp-uifound`)
from `main` @ `f3147d5` (Blood 0.0.28). The old CPU-canvas inventory
experiment (`exp/invui`) is not merged; real game UI is separate from the
untouched debug overlay (F1/F2/F3, slot 11 bit 31).

## Architecture

```
window events (bgpu_window) + pointer/key mapping (main.blood)
        │
        ▼
ui.Input ──► ui.Runtime (last-frame zones, focus/layers, scroll, carry, text focus)
        │        │
        │        ▼
        │   ui.Frame = Runtime + DrawList + FontSet + GlyphAtlas + viewport/scale
        │        │  widgets: button/toggle/slider/tabs/text_field/cell/tooltip/context_menu
        │        ▼
        │   ui.DrawList: 8×vec4 (128 B) instanced records in physical px
        │   ui.GlyphAtlas: 1024² R8 shelf-packed masks (4 subpixel bins, CPU copy + dirty rects)
        │   ui.icons: 256×128 RGBA8 procedural atlas, 8 tiles of 64 px
        ▼
game.gpu_ui_prepare → host instance/atlas upload before Passes.frame
        │
        ▼
game.gpu_draw / encode_submit:
  compute passes → composite pass (unchanged) → UI render pass (LoadOp=Load on same target view)
```

- **Dedicated GPU pass**: own BGL/pipeline layout/pipeline/shader
  (`shaders/ui.wgsl`, `src/bgpu_host.blood`), no change to the game's 256-byte
  `Params` or game BGL. BGL: 0 read-only storage instances (vertex+fragment),
  1 R8 glyph atlas, 2 RGBA8 icon atlas, 3 32-byte uniform (viewport, atlas
  sizes, sRGB target flag). One instanced draw: 6 vertices × count, 128 B
  records: rect, per-corner radii, fill1/fill2, border color, attrs
  (border_w/kind/flags/clip_radius), clip rect, atlas rect, shadow blur/border
  helper. Kinds: 0 SDF rounded box (per-corner radii, 1 px AA, inset border,
  solid/linear gradient h/v), 1 R8 glyph (`textureLoad` 1:1 physical pixels),
  2 RGBA8 icon (manual bilinear in tile), 3 soft shadow (smoothstep SDF
  falloff). Per-instance AABB clip + optional rounded clip discard;
  premultiplied `ONE / ONE_MINUS_SRC_ALPHA` blending. Shader is hot-reloaded
  from `shaders/ui.wgsl` while open (`gpu_ui_reload`).
- **sRGB window targets**: when the UI pipeline target format is sRGB
  (`Rgba8UnormSrgb`/`Bgra8UnormSrgb`), shader converts sRGB colors to linear
  before output so the window matches headless unorm captures; headless sets
  flag 0 and stays byte-identical. (Live window before this looked washed out.)
- **Resources**: texture slots 13 (R8 glyph) and 14 (RGBA8 icons), max 4096
  instances (512 KiB storage buffer), 32-byte uniform. `pick_headless_dims`
  now scans only slots 0..12 so UI atlases never become the offscreen target.
  UI resources are created lazily on first open; closed UI does no upload,
  draw, shader read or texture allocation.
- **Timestamps**: query set expanded 4→6 (compute 0/1, composite 2/3, UI 4/5).
  `gpu_time_ns` fills `out[2]` when a 3-element slice is passed; existing
  2-element callers still get compute/draw. `--bench` reports UI GPU time.
- **Debug overlay independence**: debug UI still composites in the game pass
  (slot 11/bit 31) and is untouched. Game UI pass runs after composite, so if
  both are open game UI draws above debug overlay; F1 debug menu keeps input
  priority (UI input suppressed while it is open).

## Dependencies, licenses, vendoring

- **Hematite v0.3.2** (`Morphexe/hematite` @ `a215891f…`, MIT) → vendored
  pure-Blood **Blood Browser** packages `base`, `raster`, `fonts`, `unorm`
  under `vendor/blood-browser/` as workspace members (17.7k lines; TTF/OTF
  CFF/CFF2/WOFF/WOFF2, shaping GSUB/GPOS/bidi/line-break, exact AA mask
  rasterizer). Blood `brotli` added to `package.lock` (`fonts` dep). Two
  `.to_owned()`→`.clone()` fixes in `base/atoms.blood` for 0.0.28. Licenses:
  MIT (`vendor/blood-browser/LICENSE`, `HEMATITE-LICENSE.txt`,
  `HEMATITE-THIRD-PARTY.md`, `UNICODE-LICENSE.txt`, `fonts/OFL.txt`);
  provenance in `vendor/blood-browser/README.md`. `fonts/fallback_data.blood`
  ships unused; UI loads real TTF files.
- **Taffy v0.2.0** (`Blood-Libs/taffy`) pinned as `.Git` dep tag `v0.2.0`
  (`package.lock` commit `ffc96af3…`, MIT), same pin as exp/invui. Used for
  the demo panel layout (root flex centering, panel/header/body/footer flex,
  left/right columns, CSS Grid 4×2 cells 48 px + 6 px gaps). Layout is rebuilt
  per frame while open (included in 0.17 ms CPU build).
- **Fonts**: `assets/fonts/LiberationSans-Regular.ttf` + `-Bold.ttf` (SIL OFL
  1.1, `LiberationSans-OFL.txt`, `assets/fonts/README.md`). Real TTF shaping,
  physical-px rasterization, Cyrillic works.
- **bgpu/bgpu-window patches**: `vendor/bgpu/pkg/bgpu-window` adds
  `Window.display_scale` (X11 estimates DPI from screen mm, clamps 1..3;
  other backends 1.0) and X11 shifted letter keysyms map to `Char` (so letter
  case uses host shift state). Env override `B2D_DPI_SCALE` pins scale.
- No new C dependencies; SDL3 still only audio/gamepad/timer (`ui_raster.c`
  untouched for debug overlay only).

## Scaling / DPI

- Logical units: `ui_scale_effective(user_scale, display_scale) =
  clamp(user*display, 0.75, 2.5)`; logical viewport = physical output /
  scale; every draw list rect snaps edge coordinates to physical pixels
  (`round(x*scale)`, right/bottom edges snapped separately). Text layout uses
  logical font sizes (stable wrapping), glyphs rasterize at physical
  `size*scale` and cache by `(face, glyph, size bits, subpixel bin)`.
- Live: `display_scale` from `Window.display_scale` (or `B2D_DPI_SCALE`),
  user scale from `B2D_UI_SCALE` (0.5..3.0, default 1.0). Resize updates
  `out_w/out_h` each frame; scale changes produce new physical glyph sizes
  (old cache entries remain until atlas fills). No OS scale-change event or
  per-monitor hotplug handling yet; Wayland/Win32/AppKit display scale = 1.0
  unless env override.

## Text stack

- `ui.FontSet` wraps `fonts.FontDb` + regular/bold `FaceId`s; loads
  `assets/fonts/LiberationSans-{Regular,Bold}.ttf`; fallback to half-em
  metrics if missing (no glyphs drawn). 128-slot measure cache keyed by FNV
  hash(text)+size bits+bold (hits/misses counters); `wrap` greedy word wrap by
  space, preserves `\n`, measures through cache; `line_height/ascent` from
  `FontDb.metrics`.
- `ui.GlyphAtlas` 1024×1024 R8, shelf packer + 1 px padding, 4 horizontal
  subpixel bins (matching Hematite placement: pen x, floor(x+0.125), sub bin
  quarter offset, baseline floor(y+0.5), mask offsets), cache keyed by
  face/glyph/size/sub; dirty rect list uploaded with `gpu_upload_tex_rect`
  after build; `clear_cache` resets. No eviction/multi-page: overflow skips the
  new glyph and increments `overflow` (not hit in demo).
- `text_draw_line` shapes at physical size, emits glyph instances at integer
  physical pixel rects with atlas texel rect; returns logical width.
- Legacy debug overlay still uses the LPGL-noted 8×8 bitmap table; no game UI
  path uses it.

## UI core and widgets (`namespace ui`)

- `ui_core.blood`: `Rect`, `Input` (pointer buttons/move, wheel, key edges,
  shift/ctrl, text), `Zone` (id/tag/rect/layer/flags/area), `Runtime`
  (last-frame zones for hit testing: hover/press/release on same zone,
  drag threshold 6 px, drop target/outside, wheel area via zone area, focus
  with top-layer trap, Tab/Shift+Tab, spatial nearest (behave-style cone
  score), focus tag retention, pointer focus vs keyboard focus-visible, text
  edit focus, carry state, scroll states, internal clipboard), `TextEdit`
  (UTF-8 prev/next, caret/selection, insert/delete/backspace/home/end/select-all/
  cut/paste), `Scroll` + `ui_visible_range` (overscan 1 row, clamped) +
  `scroll_ensure_visible` + `scroll_thumb_geom`, `Frame` owning
  Runtime/DrawList/FontSet/GlyphAtlas + `begin/end`, scroll smoothing
  (exponential 18/s), tooltip clamp helper.
- `ui_widgets.blood`: `Frame.text/text_centered/text_wrapped/focus_ring/card`,
  `button`, `toggle`, `slider` (track click/drag, quantized step, Left/Right
  when focused, Enter resets to min), `tabs`, `text_field` (click caret, drag
  caret, selection, Shift+arrows, Ctrl+A/C/X/V internal clipboard, placeholder,
  horizontal caret scroll, clipped), `cell` (slot/icon/count/carry highlight/
  focus ring), `tooltip` (measure/wrap/clamp), `context_menu` (popup layer,
  focusable items, Enter/click). Widgets are immediate functions consuming
  last-frame hit geometry with stable ids/tags; state lives in app structs.
- `ui_draw.blood`: `DrawList` (bytes buffer, 4096 cap + dropped counter, clip
  stack depth 8 with intersection, logical→physical snapping, box/shadow/
  icon/glyph/line/gradient helpers, instance field readers for tests).
- `ui_icons.blood`: procedural 8-icon RGBA8 atlas (Gear/Sword/Hammer/Flask/
  Pack/Shield/Heart/Book) at 64 px tiles (256×128), AA SDF coverage composited
  at boot.
- `ui_theme.blood`: `Rgba` helpers + semantic colors (dark cyan functional
  palette) and `Theme` tokens (pad/gap/radius/border/font sizes/caption/body/
  title/heading/list row 28 px/scrollbar 6 px).

## Demo screen + controls/env

`ui_demo.blood` (`GameUi` = Frame + DemoState + icons/scale/time/perf):
bounded "UI Foundation" modal/window demo, not shipped game UI.

- Content: typography card (24 bold heading, 14 body, 10.5 caption incl.
  Cyrillic `Каменный топор ×3`, 8 icon atlas row with tooltips), right card
  with tabs (`Settings`: Test click counter, Audio toggle, Volume slider;
  `Display`: scale/logical/output text; `Controls`: hint list), cells card
  (Taffy Grid 4×2, drag swap/move, drop outside → world/dropped count, Enter
  keyboard pick/drop, right-click context menu Clear/Move to next/Drop to
  world/Cancel, hover tooltips), virtual list card (2000 generated rows,
  filter `TextEdit` case-insensitive ASCII substring, visible-range only
  rows built/drawn with 1-row overscan, wheel + scrollbar drag + arrow/
  PageUp/PageDown/Home/End focus navigation with scroll-into-view, click
  selects row), modal dim vs `Window` non-blocking mode toggle, info tooltip
  with hover delay 0.15 s, close X, footer hints + live instance/rows/scale
  stats.
- `F4` toggles game UI; clicking X closes it. Esc order: active context
  menu/carry → consumed by UI (closes menu/cancels drag/pick); else if debug
  menu open → closes debug menu; else if game UI open → closes game UI; else
  quits. F1–F3/F11 still work while game UI is open; modal UI blocks gameplay
  keys/pointer/world-click sounds; `Window` mode blocks pointer/world click
  but lets gameplay movement keys run (UI keyboard nav only when modal or
  context menu open). Debug menu owns input while open.
- Env: `B2D_UI=open|window|aside|modal|tooltip|tooltipcell|scroll|focus|
  listfocus|drag|context|typed|tab1|tab2` (comma-separated tokens; empty/off/
  none = closed), `B2D_UI_SCALE`, `B2D_DPI_SCALE`, `B2D_SIZE`. Scenarios warm
  a couple of CPU frames to register zones then apply pointer/focus/scroll/
  carry/context state (headless capture runs only CPU UI frames + one GPU
  upload). Live `B2D_UI=<tokens>` starts in that state.
- Main mapping (`ui_append_key_text`, key codes): letters case from shift,
  digits, X11 printable keysyms; Enter/Space/Tab/Backspace/arrows/Delete/
  Home/End/PageUp/PageDown (X11 keysyms + Windows VK codes); mouse left/right,
  wheel, Ctrl+A/C/X/V internal clipboard. ASCII only (no SDL text input/IME
  yet).

## Verification

- `$BLOOD check` ok; `$BLOOD test bloodrc2` **135/135** (122 existing + 13
  new in `src/ui_tests.blood`: scale/theme/rect/draw-list encoding/clip/
  overflow, icon atlas coverage, zone hit test + modal focus trap + Tab/
  spatial/activation/pointer/outside release, drag threshold/wheel area/carry
  transitions, visible-range/ensure-visible/thumb math, TextEdit UTF-8/
  selection/cut, widget clicks/toggle/slider/tabs/text-field over multiple
  frames, Taffy layout at 1280×544/2560×1080/3440×1440/2048×896/1706×720,
  font measure cache/wrap/glyph atlas/dirty/overflow/text draw, demo filter/
  scenarios).
- `$BLOOD build --release -o v2`; `./v2 --phystest` all PASS (7);
  `./v2 --jumptest` unchanged (tap apex 378.51, held 327.41, jumps=2).
- Pixel-identical closed: `B2D_SIZE=1280x544 B2D_SHOT=90` game md5
  `9338ff414d3c71a52f7d0a60a7c2066e` and `B2D_DEBUG_UI=all` debug md5
  `482d492ecbe3688fc30ced3cb010e0a8` match pre-change baselines; headless
  `B2D_UI=open` capture unchanged before/after sRGB flag work (flag 0 on unorm
  targets); no validation errors.
- Live Xvfb `1280x544` (`B2D_DISPLAY=x11`): F4 open; click Test click
  (0→1 clicks); slider click (65→35); mouse drag cell sword→flask swaps cells;
  drag release in gap/outside drops count 3; wheel scrolls virtual list;
  filter field typing `axe` filters 2000→250 rows (11 drawn); cell tooltip on
  hover; Modal→Window toggle removes dim; Esc closes UI then quits. Live
  screenshots in reference shots (`live-*.png`).
- Reference shots + README:
  `/mnt/torrents/Projects/blood/reference-shots/2026-12-31-uifound/`
  (required resolutions/scales, scenarios, baselines, live).
- Perf (`./v2 --bench 20`, output target 4096×1792, 1280×760 logical panel,
  857 instances, 20 visible rows; off output path unchanged):
  - UI off: 3.45 ms/frame CPU submit; no UI work; game/overlay pixels
    identical.
  - UI open 1×: CPU build 0.176 ms/frame (Taffy+shaping+draw list), prepare
    0.255 ms/frame (glyph dirty/uploads + 107 KB instance write + uniform);
    GPU UI pass p50 0.60–0.69 ms across runs (1 sample; 857 instances, ~1.1M px panel).
  - UI open 1.5×: build 0.174 ms, prepare 0.251 ms, GPU UI pass 0.85 ms
    (panel 1920×1140 physical).
  - Closed cost zero; target <0.5–1 ms GPU met (0.60–0.85 ms); CPU build+
    prepare ~0.43 ms.

## Caps / caveats / next steps

- Fixed caps: 4096 instances (extras dropped), 1024² R8 glyph atlas with no
  eviction/multi-page, single 256×128 icon atlas (no atlas growth or PNG
  loading; icons procedural placeholders). Next: atlas eviction/packing from
  item icon PNGs or packed atlas asset.
- Fonts: only regular/bold Liberation Sans; no fallback chain wired beyond
  single FaceId, no hinting/autofit (Hematite `paint` autofit not extracted),
  no color emoji/complex script fallback beyond FontDb shaping. Text input is
  ASCII keys (no SDL text-input/IME, no OS clipboard; internal clipboard only);
  punctuation on Windows not mapped. SDL text-input integration and on-screen
  keyboard later.
- DPI: X11 physical-mm estimate + env override, others 1.0; no per-monitor
  scale-change handling; no safe-area insets (desktop); logical-to-physical
  snapping avoids seams but fractional scale border widths are fractional AA.
- Caching: Taffy layout and text shaping redone per open frame (fast at this
  scale: 0.17 ms); retained dirty layout/shape cache later. Virtual list is
  fixed-row-height with 1-row overscan and linear filter scan only on text
  change; variable-height Fenwick/sticky headers later. Text shape cache is
  FontDb's 32-run cache; measure cache 128 slots; hash-only cache keys.
- Interaction: gamepad hooks deferred (keyboard+mouse first); spatial nav is
  cone score, no explicit neighbor overrides; slider keyboard Left/Right
  adjusts value (Tab/Up/Down leave), text field arrows stay in field; modal
  focus trap = max registered focusable layer. Tooltip delay fixed 0.15 s;
  context menu single-level; no submenus/scrollable menus.
- Live modal vs debug overlay layering: game UI pass is after composite, so
  when both debug overlay and game UI are open game UI covers debug overlay
  visually; debug menu still owns input. Optionally split debug into its own
  later pass or hide game UI while debug menu open.
- Host merge note: this worktree is based on `main` @ `f3147d5`;
  `bgpu_host.blood` gained UI fields/functions/timestamp count 6 and
  `pick_headless_dims` slot bound; canonical main's later presentation/resize
  changes (if merged) must keep those additions and 48-byte timestamp
  resolve. `ui_srgb` flag detects sRGB surface formats; if surface format
  selection changes, verify live colors again.
- Legacy debug overlay still uses slot 11/bit 31 and the old LPGL-noted
  bitmap font; not shipped game UI. Keep it debug-only.
- Next: inventory/containers/quickbar/crafting/building screens on the
  existing `Frame` widgets + Taffy layout + `inventory/crafting` modules
  (nested containers list -> variable-height list/Fenwick, item icon atlas,
  drag/drop cells wired to authoritative inventory ops, quickbar strip HUD),
  world-anchored container panel, settings menu, gamepad mapping, text
  input/IME, atlas eviction, retained layout cache, visual art pass.
