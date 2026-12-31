# 2026-12-31 — bgpufix2: smooth live resize + vsync/FPS pacing

**Status:** current — code and measurements for `exp/bgpufix2` off main `f3147d5`.

## 1. Resize stalls — root cause and fix

**Root cause (confirmed):**
1. `main.run_window` called `gpu_host_resize(mut h, w, h)` synchronously inside
   the event drain for **every** `.Resized` (X11 `ConfigureNotify`) event.
   Each call ran `Surface.configure`, which in bgpu-core/Vulkan unconfigures the
   swapchain (device poll wait, `device_wait_idle`, destroy semaphores/swapchain)
   and recreates it. A WM live-resize drag emits dozens of ConfigureNotify
   events, so each frame could run many full idle waits + swapchain rebuilds,
   producing ~1 s latency or only updating on mouse release.
2. Latent leak: if a window draw failed/skipped (Outdated/Timeout/Occluded),
   pending compute ops + uniform-arena snapshots stayed in `GpuHost`. After
   ~4096 accumulated snapshots `gpu_draw` failed before drawing and never
   cleared them, leaving a black window spinning at 0 ms/frame (reproduced
   with a 100-resize burst before the fix).
3. The Outdated retry called `configure_surface_again(h)` after
   `std.mem.take(mut h.surface)`, so `h.surface` was `.None` and the configure
   was a no-op, making the retry fail.

**Fix (`src/bgpu_host.blood`, `src/main.blood`):**
- `.Resized` events only let `bgpu_window.Window.next_event` update window
  size; main calls `gpu_host_resize(mut h, win_w, win_h)` once per frame.
- `gpu_host_resize` records desired size + `last_resize_ns` (std.perf), never
  configures directly. `desired_w/h` vs `surf_w/h` drives lazy reconfigure.
- `draw_window`:
  - While the size is still changing and the old swapchain acquires, frames
    keep presenting (stretched by the compositor) so dragging stays smooth.
  - If acquire returns Outdated, configure immediately using the **local
    surface** (new `configure_surface_to`) and retry acquire.
  - Present status `.Outdated`/`.Lost` sets `force_reconfig`.
  - When size has been stable for `RESIZE_SETTLE_NS = 50 ms` (or
    `force_reconfig`), configure once to exact window size.
- `gpu_draw` clears `uniform_count` and `pending` after a failed/skipped window
  draw, closing the arena-wedge/black-window path.

**Verified under Xvfb `:95` 1280×720, `B2D_DISPLAY=x11`:**
- 100 rapid scripted `xdotool windowsize` alternations (400×300 ↔ 1000×600)
  then resize to 800×450: window geometry 800×450, root screenshot crop
  non-black (97,400 px, center `(243,255,255)`), clean Esc exit. Before the
  pending-clear fix the same burst wedged into 0 ms frames/black.
- 20-resize burst + 800×450 settle same result (97,369 non-black px).
- Fullscreen default confirmed: opens `X=0 Y=0 WIDTH=1280 HEIGHT=720`; F11
  toggles to windowed `80,80` (requested 2560×1080) and back to `0,0` screen
  size; fullscreen screenshot non-black.

**Caveat:** real KDE/X11-WM live drag was not available in Xvfb (no WM);
the event coalescing/lazy settle logic is WM-agnostic. If a WM's Vulkan
acquire always returns Outdated every drag frame, configure still happens at
most once per frame (vs once per ConfigureNotify before).

## 2. Monitor vsync / present mode

- Previous bgpu host preferred `.Mailbox` when offered, which presents uncapped
  (no monitor sync). **Default is now `.Fifo` (vsync/monitor-capped)**, matching
  the old SDL expectation.
- `B2D_PRESENT=fifo|vsync|mailbox|immediate|nosync|fifo_relaxed` (case
  insensitive, trimmed). If the surface does not offer the requested mode, a
  warning is printed and it falls back to `.Fifo`.
- Startup log prints `present=PresentMode.<mode>`; `B2D_PRESENT=immediate`
  verified selecting `PresentMode.Immediate`; `mailbox`/`fifo_relaxed` under
  Xvfb NVIDIA surface are unsupported and fall back to `Fifo` with warning.
- Uncapped use: `B2D_PRESENT=immediate` (or `mailbox` where supported) with
  `B2D_FPS_CAP=0`.

## 3. FPS cap

- Env `B2D_FPS_CAP=0|N` (N 1..1000; 0/empty = no extra cap). Invalid/overflow
  warns and ignores.
- Live `tuning.json` field `fps_cap` (default 0, clamped 0..1000) read through
  `Tuning` → `Passes.fps_cap`; env `B2D_FPS_CAP` overrides tuning when set.
- Window loop paces at end of frame: sleeps floor(remaining ms) then spins the
  sub-ms remainder until `frame_start + 1e9/cap`. Removed the old implicit
  `Sdl.delay(1)` on zero simulation steps so `immediate`/`mailbox` + cap 0 is
  genuinely uncapped.
- Verified via debug HUD screenshots:
  - `B2D_FPS_CAP=10` (default Fifo): `FPS 10.0 avg 100.00 max 100.05 ms`.
  - Live edit `tuning.json` adding `"fps_cap": 10` while running: log
    `tuning: applied tuning.json`; HUD ring avg moved from 36.34 ms (27.5 fps,
    uncapped) to 55.43 ms (18 fps during the 120-frame ring transition; max
    105.79 ms reflects the 100 ms capped frames), then restored tuning.json.
- Catches: env cap tested on Xvfb; live field tested live. `--bench`/headless
  are unaffected (no pacing in bench/capture).

## 4. Square window zoom note

Resizing square makes the world look zoomed out because `camera_view` keeps a
fixed visible world width of 1280 px and scales height with aspect
(`view_h = 1280 * out_h / out_w`); unchanged as requested. Not a bgpu issue.

## Verification

- `$BLOOD check`: ok.
- `$BLOOD test bloodrc2`: 122/122 passed.
- `$BLOOD build --release -o v2`: ok.
- `B2D_SHOT=90` default 4096×1792 SHA-256 `ca908b4d…` (pixel-identical to
  baseline); `B2D_SIZE=1280x544 B2D_DEBUG_UI=1 B2D_SHOT=90` pixel-identical to
  logo reference shot.
- `--bench 20`: see run log (submit ~3.4 ms/frame, compute ~9 ms).
- `--phystest` 7 PASS, `--jumptest` identical (run on final build).
