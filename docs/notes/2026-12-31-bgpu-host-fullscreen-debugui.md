# 2026-12-31 — bgpu host follow-up: fullscreen + debug UI/logo port

**Status:** current — implemented and merged on main; measurements are dated evidence.

Branch `exp/bgpuhost` on top of the Blood-native bgpu host port. Covers two
user follow-ups.

## 1. Fullscreen

- `vendor/bgpu/pkg/bgpu-window`: local patch adds
  `WindowOptions.fullscreen: bool = false`, `Window.is_fullscreen`,
  `Window.set_fullscreen(mut Window, bool)` and stores windowed size.
  - X11: starts at 0,0 screen size via `XDisplayWidth/Height`; sends EWMH
    `_NET_WM_STATE_FULLSCREEN` ClientMessage (`_NET_WM_STATE` add/remove) and
    `XMoveResizeWindow` to 0,0/screen or 80,80/windowed size.
  - Wayland: sends `xdg_toplevel.set_fullscreen` (opcode 11, null output) and
    `unset_fullscreen` (12); relies on configure `.Resized`.
  - Win32: `WS_POPUP|WS_VISIBLE` borderless at monitor size via
    `GetSystemMetrics`/`SetWindowLongPtrA`/`SetWindowPos`; restores overlapped
    window at windowed size.
  - AppKit: `toggleFullScreen:` with style-mask state check.
- `src/main.blood`: window opens with `fullscreen: true` (default desktop
  fullscreen, matching old SDL3 fullscreen); F11 or Alt+Enter toggles
  fullscreen and immediately resizes the bgpu surface
  (`gpu_host_resize`). `.Resized` events keep surface/config/window in sync;
  mouse coordinates are window-relative and unchanged.
- Verified under fresh Xvfb `:96` 2560×1080x24 with `B2D_DISPLAY=x11`:
  initial geometry `X=0 Y=0 WIDTH=2560 HEIGHT=1080`; F11 toggled to `80,80
  2560x1080` windowed and back to `0,0 2560x1080`; after resizing windowed
  to 1280×720, F11 returned to screen size and Alt+Enter toggled again;
  P printed `gpu-time: compute=16.86 ms draw=0.35 ms`; Esc exited cleanly.
  Fullscreen menu/logo screenshot checked.
- Caveats: Wayland, Win32 and AppKit paths compile in the vendored package but
  were not runtime-tested here. Under Xvfb there is no WM, so EWMH handling
  was not exercised by a real WM (move/resize path was); a desktop WM should
  honor the standard `_NET_WM_STATE_FULLSCREEN` message.

## 2. Debug UI + logo port (`exp/debugui` + `exp/logo`)

Merged the feature files from `exp/logo` @ `1f51148` (includes `exp/debugui`
@ `34aa8f1`): `src/ui_overlay.blood`, `ui_overlay_tests.blood`,
`src/debug_ui.blood`, `src/debug_draw.blood`, `debug_draw_tests.blood`,
`src/logo.blood`, `logo_tests.blood`, `ui_raster.c`, updated
`shaders/composite.wgsl`, and ray-trace instrumentation in
`src/game_core.blood` / `src/phys_harness.blood`.

Adapted to the bgpu host instead of `gpu_exec.c`:

- **bgpu_host**: fixed BGL extended to 10 entries (binding 9 = sampled overlay,
  default 1×1); `gpu_bind` accepts up to 10 slots; `gpu_upload_tex_rect`
  validates `(h-1)*row_bytes + w*bpp` so full-stride overlay slices work;
  `gpu_draw(..., target_tex, uniform)` renders to slot 12 capture target when
  headless+capture_on (offscreen fallback otherwise) and records target
  metadata; `gpu_readback` handles offscreen or slot targets with generation
  check and aligned rows.
- **Passes**: overlay/capture fields; slot 11 1×1 RGBA8 initialized in
  `init_core`; composite `b3` is now 10 entries
  `[0,4,1,0,6,7,9,10,8,11]`; `set_overlay_rects` (full upload on size change +
  dirty-rect uploads), `clear_overlay`, `configure_capture`; uniform offset 212
  carries `frame | overlay_on<<31`.
- **composite.wgsl**: binding 9 (`t6`) nearest 1:1 overlay sample, frame bit 31
  gate, premultiplied-over blend in both return paths; overlay off unchanged.
- **main**: merged debug UI state, F1 menu / F2 HUD / F3 world layers, full
  keyboard + mouse menu interaction (using bgpu_window events, menu open
  suppresses gameplay input and click sound), perf ring + CPU step/submit/UI +
  retained GPU timestamps, `B2D_DEBUG_UI`, `B2D_DEBUG_DRAW`, `B2D_DEBUG_LOGO`,
  `B2D_SIZE`, debug env in `--bench` (prints overlay build/upload ms),
  capture readback through separate buffer (dimension-aware `write_frame`/
  `write_ppm`), `UiRaster` provided in `main`.
- **package.blood**: `ui_*` FFI symbols + `c_sources: ["ui_raster.c"]`
  (Linux and Windows; Windows still links SDL3/box2d, no wgpu-native DLL).
- `src/game_core.blood` keeps the earlier bgpu host change (no GpuExec needs;
  `clear_history` flag) plus the debugui ray trace recording; physics calls
  and outputs unchanged.

## Verification (Blood 0.0.28, release, GTX 1080 Vulkan)

- `$BLOOD check`: ok.
- `$BLOOD test bloodrc2`: **94/94 passed** (74 + 16 debugui + 4 logo).
- `$BLOOD build --release -o v2`: ok.
- `./v2 --phystest`: 7/7 PASS; `./v2 --jumptest`: identical apexes/output.
- Debug-off captures pixel-identical to bgpu-host baseline:
  - `B2D_SHOT=90` default 4096×1792 SHA-256
    `ca908b4def61f2230fe404ff30b78826cb5730442359628920e5042b87d6b3c3`.
  - `./v2 --headless 120` PPM SHA-256
    `1036e94958b7dac0bd6f3f5ba6cc3b708998ddd8d62286a52aefbe5deff76e1c`.
- Debug UI captures **pixel-identical** (PIL ImageChops bbox None) to
  `/mnt/torrents/Projects/blood/reference-shots/2026-12-31-logo/` and
  `2026-12-30-debugui/` references:
  - 1280×544 f90 menu+HUD, menu-only, HUD-only, `B2D_DEBUG_LOGO=0`;
  - 2560×1080, 3440×1440 (21:9) and default 4096×1792 (2× UI) menu+HUD;
  - 1280×544 f8 all layers + menu/HUD; 3440×1440 f8 all layers;
  - 1280×544 f90 physics / tiles layers; f89 rays hits.
- Live X11 fullscreen Xvfb smoke: F1 opens menu with logo, click at row
  `Blood logo` (menu crop changed, no click sound), F3 toggles layers, Esc
  closes menu then quits.
- Perf (`--bench 20`, headless): debug off 3.44 ms/frame CPU, compute p50
  17.5 ms first run (cold) / ~9.3 ms later, draw ~0.34–0.38 ms. Overlay at
  4096×1792: menu+HUD only 1.85 ms/frame (build 0.43 + upload 1.42), total
  4.17 ms/frame; all layers 16.4 ms/frame (build 4.11 + upload 12.28), total
  18.7 ms/frame (heavy opt-in full-screen upload; slightly higher than the old
  C host due to bgpu staging path). Live Xvfb fullscreen menu+HUD UI ~0.24 ms.

## Remaining caveats

- No hard functional blockers on Linux/X11; debug UI and logo match reference
  pixels exactly and debug-off is unchanged.
- Wayland/Win32/AppKit fullscreen and Wayland window paths are implemented but
  untested at runtime; X11 EWMH fullscreen with a real WM is untested (Xvfb
  no-WM resize/geometry verified).
- Debug UI is still a CPU rasterizer + RGBA8 upload; world layers full-screen
  upload is the known heavy opt-in case.
- `gpu_exec.c`/`gpu_exec.h`/`include/webgpu/`/`lib/libwgpu_native.so` remain
  unused legacy reference; `ui_raster.c` is now the only C source.
