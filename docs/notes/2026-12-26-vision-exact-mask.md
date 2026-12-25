# Vision smooth penumbra — analytic ellipse emitter mask (2026-12-26)

Branch `agent/vision-smooth` (based on `b521a9f`). All numbers below measured on
this desktop (GTX 1080, wgpu-native 29, Blood 0.0.22) unless marked unverified.

## What changed

- **Executor**: fixed bind group layout extended 5 → 6 entries (binding 5 =
  extra sampled texture, compute+fragment). Native `gpu_exec.c` and web
  `host.js` both fill binding 5 with a safe 1x1 default when omitted;
  `ge_bind` accepts up to 6 resources. Bind groups must still not alias a
  sampled and a storage texture.
- **New pass pipeline** (`src/passes_core.blood`, `shaders/vis_raw.wgsl`,
  `shaders/vis_blur.wgsl`, `shaders/composite.wgsl`):
  1. `vis_raw` (slot 6, RGBA16F): per open mask texel, exact area fraction of
     the player-sized emitter ellipse (semi-axes 10.25 × 16.25 px, inscribed in
     the 22 × 34 player box so it never overlaps solid tiles) visible through
     32 px solid tiles. The emitter is normalized to a unit disc; the pixel's
     view cone is intersected with solid tiles in front of the emitter
     (candidates from the centre tile-DDA plus its 1-tile leading ring),
     blocked slope intervals are merged, and the visible fraction is evaluated
     with the closed-form disc-area CDF `H(t·d/sqrt(1+t²))`. Solid texels
     store R=0, G=0; open texels store R=vis, G=1.
  2. `vis_blur` horizontal (slot 6 → 8) and vertical (slot 8 → 7): separable
     9-tap binomial Gaussian (sigma ≈ 1.414 mask px ≈ 2.8 scene px), normalized
     by the open-pixel coverage channel so solid texels never darken adjacent
     open pixels.
  3. `vis_blur` combine mode (slot 7 + occ → final slot 6): open texels copy
     the blurred visibility; solid texels get whole-tile wall visibility =
     max blurred visibility sampled at open neighbour tile centres
     (8-neighbourhood, so outer wall corners complete the block ring). Crisp
     32 px wall blocks, no per-pixel wall slivers, no bleed into hidden open
     pixels.
  4. `composite.wgsl`: samples final mask (binding 5) bilinearly in screen
     space; early-out `vis <= 0.001`, direct emissive/flashlight/bloom/personal
     light/ambient all gated by that mask. Old per-pixel tile-DDA removed.
- **Mask resolution**: mask textures are fixed 640×640 RGBA16F (slots 6/7/8);
  active dims scale with `out_w/out_h` (max dimension 640, aspect matches view),
  computed identically in shaders (`round`) and dispatch grid (integer `ceil` +
  guard).
- **Uniform flags**: offsets 164 (`reserved0`) = blur horizontal flag, 168
  (`reserved1`) = combine/wall mode; both reset to 0 after the mask passes.
- **Shader/pipeline slots**: 4 = vis_raw, 5 = vis_blur (shared by H/V/combine
  via uniforms). Native reload paths now 6; web `SHADER_PATHS` 6.

## Why this formulation (rejected alternatives)

- Per-ray emitter sampling (5/12/16/32 rays) + blur still quantizes penumbra
  into `1/N` plateaus; in a worst case (1-tile pillar near the player) the
  plateaus are 5–10 mask px wide and survive 9-tap blur. Exact disc-area
  coverage has no ray sampling and is continuous by construction.
- Earlier SDF / silhouette-corner / polar approaches produced ringing, spikes
  or teeth; the angular-interval + closed-form CDF approach only uses exact
  occlusion geometry and never tracks corners heuristically.
- No memory / explored layer was added.

## Verification

- Native: `blood check` ok; `blood test` 9/9 passed; `blood build --release -o v2`;
  `./v2 --headless 120 /tmp/vision-check.ppm` ok (tick=120, player=2421,463).
- Web: `cd web && ./build.sh`; `test_wasm_logic.mjs`, `test_host_mock.mjs`,
  `test_app_mock.mjs` all pass (low/high 374 dispatches, ultra 742; 6 shader
  pipelines; 9 live textures after configure).
- Browser WGSL compile/runtime: loaded `http://127.0.0.1:8081/?v=8` in the
  in-app browser (Chrome/WebGPU), booted, rendered, 374 dispatches/frame, no
  validation errors (tab closed afterwards).
- Algorithm cross-check (offline Python prototype): analytic visibility matched
  dense 1024–2048-sample brute-force ellipse sampling on 400+ random pixels
  across synthetic rooms, pillars, thin walls and wall-hugging player positions
  (max deviation within Monte-Carlo error, no spikes).
- Visual scenarios rendered: real world seed 42 frames 5/20/35/50/65/80/100/120
  (walk/jump through room, doorway, corridor) + dark (`--headless-off 120`);
  synthetic lab scene (scratch copy, not committed): 1-tile partition with
  opening, thin horizontal wall bar, 1x1 and 2x2 pillars, lamps both sides,
  player idle/moving/jumping/hugging the partition wall, dark. Confirmed:
  smooth penumbra wedges, crisp whole-tile outer wall blocks, hidden open
  pixels/lamps behind walls black, no ghost/memory after previously visible
  room becomes hidden, no teeth/rings/bands in zoomed crops (brightened 3x
  gradient checks were monotonic within 8-bit quantization).

## Performance (this desktop)

- `./v2 --bench 60` (CPU submit/backpressure, headless): baseline 4.13 ms/frame,
  new 4.26 ms/frame (noise-level difference).
- Scratch `--benchgpu` (20 frames, Passes.frame + forced readback, delta vs
  readback-only ≈ 21.8 ms): baseline 33.2 ms total → delta ≈ 11.4 ms; new
  32.0 ms total (runs 31.7–33.3) → delta ≈ 10.1 ms. The mask pipeline plus
  bilinear composite sample is not slower than the old per-pixel composite DDA.
- Native window (2560×1080, Ultra 512×224 d16) `frame-stats` p50: baseline
  13.18 ms, new 13.14–13.19 ms (display-paced at ~75 Hz, p95 ~14.8 ms).
  The earlier ~6.3 ms p50 figure was not reproduced in this session's window
  run (both baseline and new sit at ~13.2 ms).

## Caveats

- Emitter shape is an ellipse (10.25×16.25) rather than a circular disc so it
  is guaranteed to stay inside the axis-aligned player box without clipping
  walls; blur adds ≈ 2.8 scene px softness.
- `vis_raw` assumes the player's visual (interpolated) box does not overlap
  solid tiles (0.75 px margin covers normal interpolation); extreme debug
  teleports into walls are not handled specially.
- Wall blocks are per-tile whole-tile visibility from visible open neighbour
  centres; wall brightness in penumbra regions is therefore blocky by design
  (crisp tiles), not per-pixel graded.
- Wall/depth uniforms (`wall_depth`, `wall_fade`, `vision_radius`,
  `vision_soft`) remain in the 256-byte layout for compatibility but are no
  longer used by composite visibility.
