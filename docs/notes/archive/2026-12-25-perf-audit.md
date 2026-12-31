# Blood Game V2 — performance audit (read-only, 2026-12-25)

**Status:** historical — 2026-12-25 audit of the old pipeline; re-verify against current code/tooling before using any numbers. Archived; text below preserved.

Scope: audit only. No changes were made to `/tmp/opencode/blood-game-v2/{src,shaders,web,package.blood,gen_config.json}`.
All experiments ran in a disposable copy under `/tmp/opencode/perf-audit-scratch/`.

Files read: `src/main.blood`, `src/passes.blood`, `src/box2d.blood`, `src/gpu_exec.blood`,
`gpu_exec.c`, `gpu_exec.h`, `shaders/{sweep,project,visblur,composite}.wgsl`,
`package.blood`, `gen_config.json`, `UNIFORM.md`, `CONTRACT-V2.md`,
`web/src/{web_passes,web_game,web_api}.blood`, `web/package.blood`,
`~/.config/opencode/skills/blood/SKILL.md`.

---

## 0. Measurement setup and headline findings

Environment: NVIDIA GeForce GTX 1080, wgpu-native 29 (`backend=6`), Blood 0.0.22.
Scratch-only mode `--benchgpu N` was added in the copy: each frame runs
`Passes.frame(...)` **and** `ge_readback(...)` to force GPU completion, then
separately measures readback-only cost. `delta = total - readback-only` is the
best available proxy for GPU frame time + CPU submit. Readback-only was
~7.7–8.0 ms and noisy; total is more stable. `--bench` measures CPU submit only
(no GPU wait). Do not confuse these with phone numbers — all phone/WebGPU
figures below are estimates from bytes/loads, not measured on a phone.

**Important measurement caveat for the native game:** `run_window` in
`src/main.blood:425-436` times `Passes.frame` (non-blocking submit + present)
and reports ~8.2 ms/frame. That is not GPU completion time. In this scratch
sync benchmark the same full-resolution baseline (2560×218, dirs=16, headless
2560×1088) takes **~17.9 ms** of GPU+submit delta on this GTX 1080. The 8.2 ms
window number can therefore be CPU submit/present backpressure while the GPU
is actually the bottleneck (~56 fps). Verify on the real machine with GPU
timestamp queries or a wait-for-idle measurement before trusting the "vsync
limited at 75 Hz" conclusion.

### Measured scratch results (GTX 1080, headless, 15-frame median unless noted)

| Variant | total incl-readback ms | delta ms | CPU `--bench` ms |
|---|---:|---:|---:|
| Baseline (all original) | 25.78 | 17.86 | ~1.13–1.18 |
| + project DDA visibility | 24.80 | 16.98 | — |
| + composite early-out (vis≤0.001) | 25.10 | 17.27 | — |
| + sweep C2 (branchless state loads) | 18.12 | 10.25 | — |
| + sweep C2 + DDA + early-out | 16.68 | 8.85 | — |
| sweep C1 (same idea, generic path) | ~18.1 | ~10.2 | — |

Pass attribution from nop-shader experiments on the baseline (delta ~17.6 ms):
`sweep` ≈ **13.4 ms**, `project` ≈ 0.8 ms, `visblur` ≈ <0.4 ms,
`composite` ≈ 0.7–1.0 ms, remaining ~2.7 ms is submit/sync/base overhead.

Result: **sweep is ~75–80% of the GPU frame on this card**, and a 20-line
branch-hoisting rewrite of `sweep.wgsl` removes ~43% of the whole frame with
zero pixel change. Reducing light resolution + dirs removes another ~55–80%.

### Pixel-exactness of verified variants (seed 42, 20-step headless frame, 2560×1088)

| Variant | max channel diff | differing channel samples |
|---|---:|---:|
| Sweep C1 / C2 vs reference | 0 | 0 / 8,355,840 |
| Composite early-out (threshold 0.001) | 0 | 0 / 8,355,840 (41.3% of pixels pure black) |
| Project 32 px tile DDA | 4 / 255 | 2.26% (0 samples > 8) |

DDA difference is only the visibility fade boundary due to tile-entry vs
2 px-sample first-hit distance (≤2 px × fade slope).

### Measured configuration scaling (with C1 + DDA + early-out shaders)

| light grid, dirs | total ms | delta ms | CPU submit ms |
|---|---:|---:|---:|
| 512×218, 16 | 17.80 | 9.94 | ~1.02 |
| 512×218, 8 | 14.14 | 6.45 | ~1.01 |
| 256×109, 16 | 11.73 | 3.77 | ~0.72 |
| 256×109, 8 | 11.10 | 3.26 | ~0.71 |
| 192×82, 8 | 10.87 | 2.77 | ~0.69 |
| 128×55, 8 | 9.27 | 1.45 | ~0.57 |

(Original unoptimized shaders: 512×218/d16 CPU 1.18, d8 1.00, 256×109/d16 0.77,
256×109/d8 0.72, 192×82/d8 0.67, 128×55/d8 0.59 ms.)

---

## 1. GPU shader costs and exact changes

### 1.1 `shaders/sweep.wgsl` — dominant cost

Current work per frame (512×218, bins=8, dirs_per_bin=16):
- 512 sequential dispatches (ping-pong dependency, one compute pass in
  `gpu_exec.c` `encode_pending_compute`), grid `x=8, y=17, z=8`,
  `workgroup_size(64)` ⇒ **35,651,584 launched threads/frame**.
- Valid threads: 4 horizontal bins × 512 steps × 218 rows × 17 + 4 vertical
  bins × 218 steps × 512 rows × 17 = **15,179,776** (42.6% of launched).
  892,928 pixel-bin visits = 14,286,848 direction threads + 892,928 average threads.
- Per direction thread: `material_at` = 1 load of occ (RGBA8) + 2 `length()`
  sqrts + two redundant `light_to_scene` recomputations; `filter_direction` =
  3 `sample_direction` × (`incoming` = 2 loads of state t0) = 6 t0 loads;
  1 state store. Plus `weight_at`/`slope_at` trig: ~11 `cos` + 3 `tan` per
  direction thread.
- Per average thread: `bin_average` loops 16 × `incoming` = **32 sequential
  t0 loads** + 16 `weight_at` (32 `cos`) + 2 stores (state + saved).
- Totals: **114.3M t0 loads + 14.3M t1 loads = 128.6M `textureLoad`s/frame**
  (~1.09 GB logical read+write; see §3). Only the state region (512×136×8 =
  544 KiB) is hot; saved region writes 7.14 MB/frame.

Why it is slow on this GPU: the per-load `if (step == 0 || row < 0 || row >= row_extent(bin))`
guard inside `read_light()` prevents load scheduling/ILP and makes
`bin_average` (single thread per row/bin/step, only 64 workgroups per
dispatch = very low occupancy) latency-bound for 16 dependent iterations.
Measured attribution: removing the `bin_average` loop alone cut delta from
17.6 → 10.9 ms; making the whole filter constant → 8.3 ms; removing trig
(linearized `weight_at`/`slope_at`) changed nothing (17.2 vs 17.6 ms);
making `material_at` trivial after C1 changed nothing (~0.1 ms noise); static
unroll of the 16-loop changed nothing (17.4 ms).

**Change S1 (highest priority, small, verified pixel-identical): hoist
`step == 0` out of the inner loop and make reads branchless.**
- In `cs()`: after computing `row/bin/dir/step/extent`, handle `step == 0` once:
  - `dir == dpb`: store zero to both state address and saved address.
  - `dir < dpb`: `here = material_at(pixel)`; store `vec4f(here.rgb, 1.0)`.
  - `return`.
- For `step > 0`, replace `read_light` with:
  - Straight load: `textureLoad(t0, vec2i(row, bin*stride + dir), 0).rgb`
    (already bounds-checked by `cs`).
  - Diagonal load: compute `dr = row + shift[bin]`, `ok = dr >= 0 && dr < extent`,
    `rr = clamp(dr, 0, max(extent-1, 0))`, load at `rr` and
    `select(vec3f(0.0), v, ok)`.
  - Must clamp **and** mask: for horizontal bins `extent = light_h = 218` while
    texture width is 512, so row 218 is in-bounds but belongs to vertical-bin
    state. Raw OOB/neighbor reads are a correctness trap.
- Measured on scratch: delta 17.9 → ~10.1–10.6 ms (~-40% whole frame);
  pixel diff max 0. Effort: ~20 lines WGSL (S). Quality risk: none if done as above.
- C1 (generic masked `read_light` + hoisted step-0) and C2 (direct straight +
  masked diagonal) were both pixel-identical; C2 was ~0.3–0.5 ms faster but
  within measurement noise. Either is fine.

**Change S2 (already planned for presets): reduce `DIRS` 16→8** (`passes.blood:6`
and uniform offset 20, dispatch `y = DIRS+1`; shader loops on `u.dirs_per_bin`
already). With C1+DDA+early at 512×218: delta 9.94 → 6.45 ms (-35%), total
17.8 → 14.1 ms. Effort S. Quality: angular resolution halves; watch banding on
directional falloff and soft shadows. Trap: `passes.blood:57-66` loops
`i < DIRS` writing 16 slopes/weights into a uniform layout with only 8 slots
(each section): slope[8..15] overwrites weight[0..7] at offsets 176–204;
weight[8..15] overwrites step/frame/view/out at 208–236 (currently masked only
because shaders ignore those table fields and `Passes.frame` re-writes
208–236 every frame). Fix the writer (cap at 8, or pack 32×f16 into the 16
existing u32 fields) before ever reading the tables from WGSL.

**Change S3 (biggest lever, already planned): lower light resolution.**
Measured with C1+DDA+early: 512×218/d16 delta 9.94 → 256×109/d16 3.77 (-62%);
256×109/d8 3.26 (-67%); 192×82/d8 2.77 (-72%); 128×55/d8 1.45 (-85%).
Also cuts CPU submit 1.02 → 0.69 ms and texture memory 7.7 MB → ~2.0 MB per
ping-pong texture. Quality: blurrier light/shadow edges, coarser LOS; see blur
footprint trap in §7.

**Change S4 (medium effort, verified ~-0.95 ms): skip no-op vertical bins after
`step >= light_h` and shrink the x grid for horizontal-only steps.**
Currently 294 of 512 dispatches have all 4 vertical bins early-out, and x=8
workgroups launch 512 rows when horizontal bins only use 218 rows. Remap
`id.z` for `step >= light_h` to the 4 horizontal bins `{0,1,4,5}` and dispatch
`x=ceil(light_h/64)=4, z=bins/2=4` (grid 272 vs 1088 workgroups, launched
threads 35.7M → 20.3M). Measured 17.3 → 16.4 ms delta (~-0.95 ms) with CPU
submit 1.18 → 1.03 ms. Dispatches stay 512, so web JS call overhead unchanged.
Effort M (shader bin remap + Blood loop). Low priority after S3 unless native
still default-res.

**Change S5 (deep, mobile bandwidth win): share material and bin-average across
directions in a workgroup.** Current `dir` lives in the dispatch y-dimension,
so all 17 lanes for a row are in different workgroups; every direction thread
recomputes `material_at` (16× redundant) and the average lane re-reads all 32
direction state loads (25% of all state loads) sequentially.
Proposed layout: `workgroup_size(128)` covering 7 rows × 17 lanes (119/128 active);
`grid.x = ceil(row_extent/7)`, `grid.y = bins`. Within a workgroup:
- lane 16 per row computes `material_at(pixel)` once → shared `array<vec4f,7>`,
  `workgroupBarrier()`, lanes 0..15 read it (removes 16× occ loads/sqrt/div).
- lanes 0..15 compute `outgoing` and write to shared `array<vec3f,7*16>`;
  barrier; lane 16 reduces 16 shared values with `weight_at` (removes 32
  sequential t0 loads per visit from the latency-critical path).
- Optionally stage straight state loads once per row into shared memory too.
Estimate (not built as a prototype): 20–35% further reduction on mobile;
on desktop after C1 the latency tail is smaller, so measure. Effort L, quality
identical. Only worth it if phone profiling still shows sweep ALU/L2-bound
after S1+S2+S3.

**Change S6 (medium, low priority on desktop): precompute material/emission
light-res map once per frame** into an rgba16float texture (111,616 threads:
one occ load + player distance) and bind it at sweep binding 2 (currently a
dummy t2; bind groups 0/1 both have spare binding 2). Replaces 14.3M occ loads
(57 MB/frame) + 14.3M sqrt/div with 14.3M loads from an 0.89 MB L2-resident
texture. Measured trivial-material after C1 saved only ~0.1 ms on GTX 1080;
expected 5–15% of sweep on phone bandwidth/ALU, unverified. Effort M, quality identical.

**Change S7 (low priority): slope/weight trig.** Measured negligible on desktop
(see above). On mobile SFUs it may matter more. If changed, either precompute
packed f16 tables in the 16 existing uniform u32 fields (144–208) and fix
`passes.blood`/`web_passes.blood` writers, or use shader-local tables and
compact the filter coefficients: `left = 0.25*0.5*(pos(dir+1)-pos(dir-1))*n`,
`right = 0.25*0.5*(pos(dir+2)-pos(dir))*n` (telescoping removes half the `cos`
calls). No quality risk; verify Tint allows dynamic indexing of local arrays.

### 1.2 `shaders/project.wgsl` — visibility raymarch is the cost

Per light pixel: 8 saves texture loads (7.14 MB/frame total) plus
`visibility_at` 2 px-step raymarch over the 11.1 MB RGBA8 occ texture.
Measured on the reference map (scratch debug occ render + Python simulation):
- 2 px raymarch: **avg 201.9 steps/light pixel, max 484**, total **22.5M
  occ textureLoads/frame** (~90 MB raw, scattered over 11 MB texture).
- 32 px tile DDA: avg **16.2 tile steps, max 39** (+82% hit rays) ⇒ ~1.8M loads
  (7.2 MB), **12.5× fewer steps**, active cache footprint ~348 KB of lines.

**Change P1 (verified, good value on mobile): replace 2 px stepping with a tile
DDA over 32 px cells.** Occupancy is tile-aligned (`raster_world` sets occ.r=255
for every pixel of `TILE_SOLID` tiles only; platforms/neon/crystal are not
occluders), so sampling occ at `(tx*32+16, ty*32+16)` is exact. DDA entry time
becomes `first_entry`; keep existing `wall_end = first_entry + wall_depth`,
`behind = dist - wall_end`, `smooth01(behind / wall_fade)` semantics.
Measured on GTX 1080: total 25.78 → 24.80 ms (-0.98 ms, ~-5.5% frame delta;
more on mobile where 11 MB scatter loads are expensive). Pixel diff max 4/255,
2.26% of channel samples, none >8/255. Effort M (~50 lines WGSL). Quality risk
negligible. Traps: DDA assumes 32 px tile-aligned occluders (revisit if crates
or destructibles become occ); keep edge clamp to match `occ_solid`'s clamp
semantics; keep safety step cap (>114 sufficient for 80×34); `abs(dir) < 1e-6`
guards for zero components; handle player start tile.

Cheaper fallback if DDA is deferred: nothing else gets close. 4 px stepping
would only ~2× reduce steps and risks skipping corners; early exit at
`t ≥ dist - wall_depth` saves only the last ~16 steps. Do DDA.

### 1.3 `shaders/visblur.wgsl` — 50 loads/pixel, separable win for mobile

Actual code is 7×7 (`dy,dx = -3..3`) plus a center load = **50 loads per light
texel** (comment says 5×5 — stale). 111,616 × 50 × 8 B = **44.6 MB/frame reads**.
Every tap re-clamps and loads RGBA16F even though only `.a` is used.

**Change B1 (small-medium): two-pass separable 7+7** (weights `(4-|dx|)*(4-|dy|)`
factor already, exact same result). Pass 1: horizontal 7 taps of radiance alpha
→ new temp texture (slot 6, rgba16float `light_w × light_h`, `SAMPLED|STORAGE`,
0.89 MB). Pass 2: vertical 7 taps of temp alpha + 1 center RGB load from
radiance → output slot 5. Loads 50 → 15 (~70% fewer), 44.6 MB → ~13.4 MB reads
+ 1.79 MB temp writes; extra bind group + dispatch. Requires new texture slot
and one extra `ge_bind` group (fixed 3-sampled-texture layout still works:
temp is t0 in pass 2, radiance t0 in pass 1). Effort S–M. Quality identical.
On desktop measured visblur is <0.4 ms (noise); priority is phone bandwidth.
Smaller alternative: 5×5 kernel (26 loads, ~48% fewer) with slight blur change.
Or disable blur on Low preset (web already has a `blur` flag; note web bind bug §6).

### 1.4 `shaders/composite.wgsl` — full-res fill; early-out is cheap and exact

Per screen fragment (2,785,280 at 2560×1088): 15 texture loads — albedo 1,
`occ_at` 1, `sample_radiance` 4, `bloom_emission` 9 — ~211.7 MB logical
reads/frame plus per-pixel `exp`, `length`, clamps. On GTX 1080 measured
composite ~0.7–1.0 ms; on phone tile GPUs at higher canvas resolutions it can
dominate fill/bandwidth.

**Change C1 (verified exact): early-out when bilinear `vis <= 0.001` after
`sample_radiance`.** 41.3% of pixels in the reference frame are pure black
(behind walls); they skip albedo + occ_at + 9-tap bloom (11 of 15 loads,
~50.6 MB/frame) and almost all ALU. Must preserve player overlay:
```
let rad = sample_radiance(sp / scene_dims);
let vis = clamp(rad.a, 0.0, 1.0);
if (vis <= 0.001) {
  // vis=0 => beam=0, emit_near=0, personal=0, em*vis=0, rad.rgb*vis=0
  // player overlay recomputes recv = 0.20 exactly.
  if (abs(sp.x-pp.x) <= 11.0 && abs(sp.y-pp.y) <= 17.0) {
    let edge = abs(sp.x-pp.x) > 8.0 || abs(sp.y-pp.y) > 14.0;
    let base = select(vec3f(0.86,0.96,1.08), vec3f(0.38,0.50,0.66), edge);
    return vec4f(base * 0.20, 1.0);
  }
  return vec4f(0.0, 0.0, 0.0, 1.0);
}
```
Measured: total 25.78 → 25.10 ms (-0.68 ms desktop), pixel diff **0**.
Effort S (~15 lines). Quality risk: none at this threshold; do not raise the
threshold much (player overlay and faint fade edges would deviate; if raising
above ~0.002, take the normal path inside the player bbox).

Further composite ideas (medium/high effort, only if phone profiling after
presets/early-out still shows composite bound):
- Precompute blurred emission (9 taps) once per frame (light-res or half-res
  compute pass) → composite reads 4 bilinear taps (or 1 with a sampler). Cuts
  9 loads/frag to 4 but fixed layout has no spare sampled binding and no
  sampler; would need layout/executor change + extra texture. Effort L.
- Add a linear sampler to the fixed layout: `sample_radiance` becomes 1
  `textureSample` instead of 4 `textureLoad`; requires `gpu_exec.c` + JS host
  layout change. Modest win (3 loads/frag = 67 MB/frame), medium effort.
- Bloom `offw = exp(...)` is uniform-only; hoisting is automatic inside the
  invocation, precompute in uniform if desired (minor).
- Canvas backing resolution presets are the dominant composite lever (fill
  scales linearly with out pixels).

---

## 2. CPU / WASM–JS boundary

Native per-frame `Passes.frame` calls: 512 × (`set_u32(step)` + `dispatch`) +
~12 uniform setters + project/visblur/draw/present + reload calls ≈ **1,040
`ge_*` FFI crossings/frame** (plus 2 × 11.14 MB `upload_tex` on dirty frames
only). `ge_dispatch` snapshots 256 B of the uniform shadow per call → 131 KB
memcpy + 131 KB queueWriteBuffer per frame; negligible bytes, but 512
`setBindGroup` (dynamic offset) + 512 `dispatchWorkgroups` encoded into one
compute pass.

Measured `--bench` CPU submit (no GPU wait): **1.13–1.18 ms** at 512 steps;
512→128 steps drops to 0.57–0.59 ms ⇒ **~1.5 µs per native dispatch encode**
(so ~0.77 ms for 512 dispatches is wgpu encoding, not Blood FFI). GPU wait is
separate (see §0).

Web host implications:
- WASM→JS crossing for 1,024 calls/frame: ~0.05–0.2 ms desktop, more on slow
  phone JS engines; not the main cost.
- The main web cost is **512 `setBindGroup` + `dispatchWorkgroups` calls per
  frame** in JS and the uniform-arena snapshot. Estimate ~0.5–2 µs per pair on
  desktop Chromium, 2–5× on phones ⇒ ~0.5–2 ms desktop, 1–10 ms mobile CPU
  besides GPU work. Plus any naive host doing `queue.writeBuffer` per dispatch
  would be far worse (hundreds of KB and 512 queue writes).
- Uniform shadow writes per call in JS should not allocate objects.

Recommended batching API (keeps the executor generic — no scene concepts):
1. C/JS `ge_sweep(ctx, pipe, bind_even, bind_odd, steps, gx, gy, gz, step_offset)`
   that loops `step=0..steps-1` inside the executor: write `step` into the
   uniform shadow at `step_offset`, snapshot 256 B, choose `bind_even/bind_odd`,
   push (`x,y,z` grid may also be passed or callback-free fixed). In Blood this
   is **one FFI call/frame** instead of 1,025; on web one WASM→JS import.
2. Optionally `ge_set_uniforms(ctx, slot, @ptr bytes, 256)` / `ge_upload_buf`
   once per frame for the 12 frame-constant fields, removing 12 more crosssings.
3. Web JS implementation of `ge_sweep`: build the entire 512×256 B uniform
   array in one `ArrayBuffer` (static fields filled once at configure; only
   `step` differs per slot) and upload with **one** `queue.writeBuffer` (128 KB)
   or keep a persistent buffer and patch only step words; create bind groups
   once (they are already cached slots 0..5); loop with
   `pass.setBindGroup(0, bg, [dynOffset])` + `pass.dispatchWorkgroups(...)`.
   Avoid per-dispatch JS object allocation.
4. Dispatch count is the hard floor for this algorithm (steps have a true
   sequential dependency through the ping-pong state). Reduce it via lower
   `light_w` presets: 512→256/192/128 cuts JS WebGPU calls by 50/62/75%.
   Splitting horizontal/vertical bins into separate loops would *increase*
   dispatch count (730), so keep the combined dispatch per step.
5. Native `reload_assets` reads 4 shader files + `gen_config.json` from disk
   every frame (`src/passes.blood:102-122`, `src/main.blood:351-366`).
   Measured 0.024 ms/frame native page cache (C harness), small but pointless;
   use mtime/periodic checks (e.g., every 30 frames) or build flag. Web
   should never fetch WGSL per frame (currently doesn't).
6. Fix/extend perf instrumentation: `run_window` currently times only
   `Passes.frame`; add GPU timestamps or a wait-for-idle path to see real GPU
   frame time.

---

## 3. Memory and bandwidth

Resident texture memory at defaults:
- albedo: 2560×1088×4 = 11.14 MB
- occ/emissive: 11.14 MB
- sweep A + B: 512×1880×8 = 7.70 MB each ⇒ 15.40 MB
  - state region: 512×136×8 = 557 KB (hot in L2)
  - saved region: 512×1744×8 = 7.14 MB (written once and read once per frame)
- radiance x2 (slots 4,5): 512×218×8 = 0.893 MB each ⇒ 1.79 MB
- total textures ≈ **39.5 MB** (+11.1 MB headless target; canvas/surface aside).
- One-time dirty upload: albedo + occ = **22.3 MB** (`dirty` flag already
  gates it correctly in native `Passes.frame` and web `passes_frame`).

Logical texture traffic per frame at native defaults:
- sweep: t0 state reads 114.3M×8 B = 914 MB + occ material 14.3M×4 B = 57 MB
  + state writes 121 MB + saved writes 7.1 MB ≈ **1.10 GB/frame** (note: 914
  MB of that is L2-hit reads from the 544 KB state region, but still L2
  bandwidth/latency; ~30 GB/s at 30 fps just for sweep L2 reads).
- project: saved reads 7.1 MB + occ visibility 90 MB raw (2 px) or ~7 MB (DDA)
  + radiance write 0.9 MB.
- visblur: 44.6 MB reads + 0.9 MB write (7+7 separable: ~13.4 MB + 1.8 MB).
- composite: 211.7 MB at full res, early-out saves ~50.6 MB.
- Total ~**1.45 GB/frame** logical ⇒ ~87 GB/s at 60 fps / 43 GB/s at 30 fps.
  Even with L2/L1 hits this is the main reason phones need lower light res,
  fewer dirs, and lower canvas backing resolution.
- Lowering to 256×109/d8: sweep texture height = 8×(9+109) = 944 rows, width
  256 ⇒ 1.93 MB per ping-pong (vs 7.70); state/saved bandwidth scales with
  pixels×dirs (~1/4 pixels × 1/2 dirs = ~1/8 sweep traffic). Combined with
  DDA, separator blur, early-out and finer canvas presets, mobile bandwidth
  becomes manageable.
- Tile-based GPU notes: composite is a single fullscreen triangle pass with
  no MSAA/depth and one color target — good. `loadOp = Clear` on a fully
  covered target is fine; no extra render passes for bloom currently. Avoid
  adding multiple full-res render targets on mobile; prefer compute at light
  res for post effects. rgba16float storage write is required by current
  bind layout for sweep/radiance; verify on target phones (WebGPU core lists
  rgba16float as writable storage, but some mobile drivers may have slow
  formats; test on device). Keep half-float for HDR state; do not drop to
  RGBA8 (banding/precision). `rgba16float` textures are filterable, but the
  shaders use manual `textureLoad` bilinear because the fixed layout has no
  sampler binding.

---

## 4. Mobile / web-specific recommendations

### Quality presets (canvas backing width, light grid, dirs/bins, blur)

Measured relative GPU cost from the config matrix (GTX 1080, C1+DDA+early
shaders; delta ms) is a useful proxy for scaling; phone absolute time will be
a multiple of this (estimate 3–6× GPU + fill, plus JS overhead).

| Tier | Canvas backing (max width) | Light grid | dirs / bins | visblur | Target | Measured proxy delta (512d16=9.94) | Notes |
|---|---|---|---:|---|---|---|---|
| Low (phone default) | 480 | 192×82 | 8 / 8 | off | 30 fps | 2.77 (0.28×) | 480/960 = 25% of High fill; blur off removes a pass + texture; LOS edges sharper |
| Medium | 640 | 256×109 | 8 / 8 | on | 30 fps | 3.26 (0.33×) | good default when Low is stable; 44% of High fill |
| High (phone hero) | 960 | 256×109 | 16 / 8 | on | 30 fps | 3.77 (0.38×) | safer than 512×218 on phones; 16 dirs restores angular smoothness |
| Ultra (desktop web / native) | 1280 web (2560 native) | 512×218 | 16 / 8 | on | 60 fps if stable | 9.94 | native baseline optimized; too heavy for mid phones |

Notes:
- The user-requested 512×218/d16 grid is fine as the native/Ultra tier; for
  phone High prefer 256×109/d16 (or 512×218/d8 = 6.45 delta, still ~1.7×
  High) rather than 512×218/d16. Optional Low-: bins=4 is valid (divisible by
  4, 2 horizontal + 2 vertical) and halves sweep work again; test angular
  quality.
- Canvas backing resolution only affects composite fill (~15 loads/frag) and
  framebuffer bandwidth, not sweep/project/blur (which are light-grid bound).
  Set `canvas.width = presetWidth`, `canvas.height = round(presetWidth * cssH/cssW)`
  (never use raw `devicePixelRatio` uncapped; cap at preset/1 or CSS*dpr
  clamped). CSS `width:100%; height:100%` upscales.
- Pure canvas size changes do **not** require `web_configure`/texture
  reallocation: `out_w/out_h` are uniforms updated every `passes_frame`; just
  resize canvas and ensure the JS draw target matches. Call `web_configure`
  only when light grid/dirs/blur changes (it reallocates textures + bind
  groups; destroy old GPUTextures/views in JS `ge_texture` to avoid leaks;
  skip realloc if only the blur flag changed). Shaders are uniform-driven, so
  no pipeline/shader recompile on quality change (good) — keep pipelines and
  6 bind groups cached; create all 4 shader modules/pipelines once at init
  (loading screen) so first frame doesn't hitch.
- Adaptive downgrade: measure rolling average frame time (e.g., 30 frames).
  Hysteresis: downgrade a tier if avg > 30 ms (or > 33 ms) for 2 consecutive
  windows; upgrade only if avg < 16–18 ms for 120 frames and cooldown 120
  frames / one-step upgrades, or never auto-upgrade beyond start tier.
  Reallocation causes a one-frame hitch; do it at a quiet moment. Preserve
  physics accumulator across changes.
- 30 fps cap + 60 Hz fixed physics: yes, keep fixed 1/60 s Box2D steps (current
  `step()` with `b2World_Step(..., 4)`); drive with an accumulator (max 4–5
  steps/frame; at 30 fps render that is 2 steps per rendered frame) and
  interpolate render position with `alpha`. Don't use render dt for physics.
  Box2D load is one dynamic body + static merged boxes; CPU cost is small.
  Reducing Box2D substeps 4→2 on Low is a possible CPU tweak if WASM profiling
  shows cost, but changes physics behavior slightly — test.
- Restart hitch: `regenerate()` runs `generate` + `build_physics` +
  `raster_world` synchronously inside `web_step`/native step on R. `raster_world`
  is a per-pixel 2.78M-iteration Blood loop with float/div/mod; likely tens of
  ms native and much larger in WASM (unverified estimate). Mitigate with a
  loading/deferred restart state or optimize raster (per-tile 32×32 templates
  / GPU compute). Also `web_configure` texture creation + 22 MB dirty upload
  after restart hitches; keep restart infrequent or budget it into a
  transition frame.

---

## 5. Ranked quick wins vs deep changes

Impact is measured on GTX 1080 scratch where noted; "phone est." is predicted,
not measured. Percentages are relative to baseline native delta (~17.9 ms).

| # | Change | Effort | Impact | Confidence | Quality risk / notes |
|---|---|---|---|---|---|
| 1 | Sweep branchless state reads + hoist `step==0` (S1: C1/C2) | S (~20 lines WGSL) | **-40% frame delta** measured (17.9→10.2 ms), pixel-identical | High | None; must mask diagonal boundary as described |
| 2 | Lower light res + dirs presets (S2/S3): 256×109/d8, 192×82/d8 | S–M (config + web already dynamic) | **-67% to -72%** delta combined with #1 (+DDA/early) measured (9.94→3.26/2.77 ms); cuts CPU submit 1.02→0.69 ms and texture mem ~4× | High | Medium: softer/coarser lighting + LOS, banding risk; blur footprint scales with light texel size |
| 3 | Project tile DDA visibility (P1) | M (~50 lines WGSL) | **-0.98 ms** measured (~-5.5% baseline delta; ~-10% after #1); 22.5M→1.8M loads, big phone bandwidth win | High | Negligible (max 4/255 fade edge); assumes 32 px tile-aligned occluders |
| 4 | Composite early-out `vis<=0.001` (C1) | S (~15 lines WGSL) | **-0.68 ms** measured (~-4% baseline delta; ~7% after #1); skips 41% of pixels' bloom/albedo/occ (50.6 MB/frame) | High | None verified pixel-identical; preserve player overlay |
| 5 | Web JS host batching cache: `ge_sweep` single call, one uniform writeBuffer/frame, cached bind groups, no per-frame pipeline/texture creation | M (JS host + C helper) | Est. **0.5–3 ms CPU/frame desktop, 2–10 ms mobile** JS/WebGPU call overhead avoided + fewer FFI crossings; dispatch count falls with #2 | Med (not browser-measured) | None if semantics preserved; watch old texture destruction & uniform arena ordering |
| 6 | Separable visblur 7+7 two-pass (B1) | S–M (temp slot 6 + bind) | **-70% visblur loads** (44.6→~13.4 MB/frame); desktop <0.4 ms noise, phone bandwidth win | High | Identical result; needs extra texture/dispatch; or 5×5 cheaper |
| 7 | Sweep workgroup-shared avg/material redesign (S5) | L | Est. **-20–35% further sweep** on phone/bandwidth-bound; desktop after #1 smaller | Med (not prototyped) | Identical; complex shared memory/barriers; probably skip unless phone still GPU-bound |
| 8 | Sweep material precompute light-res map (S6) | M | Desktop **~0.1 ms** measured after S1; phone est. 5–15% sweep | Low–Med | Identical; uses spare t2 binding |
| 9 | Slope/weight precompute/uniform tables (S7) | S–M | Desktop **~0 ms** measured; mobile SFU unknown | Low | Identical; must fix `passes.blood` uniform overflow (8 slots vs 16 loops) and web writer |
| 10 | Skip vertical no-op steps / shrink grid (S4) | M | **-0.95 ms** measured (16.4 vs 17.3 delta with original shaders) | High | Identical; only worthwhile at high res; 512 dispatch count unchanged |
| 11 | Misc: reload mtime/perf instrumentation; raster_world/restart defer; bloom precompute/sampler; | S–L | 0.02 ms disk native; big mobile UX hitch / fill gains if composite still bound | — | See sections |

Suggested order for this codebase/port: **#1 now** (tiny, pixel-exact, biggest
single win), **#2 presets** (already on web roadmap; biggest mobile lever),
**#3 DDA** and **#4 early-out** (small, verified), **#5 web batching/caching**
(needed before phone testing), then **#6 separable blur**. Deep #7–#10 only if
device profiling shows remaining headroom needed.

---

## 6. Observed web-port issues (reported, not edited)

- **`web/src/web_passes.blood` bind group 5 bug:** `b5 = [0, 4, 1, 0]` reads
  radiance slot **4**, but `visblur` writes slot **5**. When `blur=true`,
  composite reads the unblurred radiance and slot 5's blur result is unused
  (the blur dispatch is wasted). For blur use a bind group reading slot 5;
  keep slot 4 bind for `blur=false`. (Native uses b3 `[0,5,1,0]`.)
- `passes_configure` returns `1` for both "unchanged" and "changed" and
  reallocates all 4 light textures even if only `blur` flipped; `web_api`
  checks `==0`, so it never surfaces failure. Not correctness-critical, but
  combine with texture destruction/caching in the JS `ge_texture`/`ge_bind`.
- `web_passes.blood` sweep loop uses `max(light_w, light_h)` steps and grid
  `ceil(max/64)`; ensure JS host's presets keep `light_w >= light_h` and the
  shader's `light_h`/bin logic matches (native `Passes.frame` hardcodes
  `LIGHT_W` and `ceil(LIGHT_W/64)`).
- Web `set_defaults` writes only 8 slope/weight entries; shader ignores them
  today. If switching sweep to uniform tables with dirs=16, both native and
  web writers need updating and the native 16-entry overflow fixed.
- The web shader files are byte-identical to native as of this audit.

---

## 7. Correctness traps checklist

1. **Bins:** keep `bins <= 8` (`shift[8]`) and divisible by 4; `bins=4` works
   (2 vertical/2 horizontal), `bins=2` breaks `is_vertical` (half=1 → all
   vertical). `bins=6` breaks vertical/reverse symmetry.
2. **Dirs:** shader uses runtime `u.dirs_per_bin` (offset 20) and dispatch
   `y = dirs+1`; `bin_average` loops `dpb`. Uniform slope/weight slots are
   only 8; `passes.blood` currently overflows when `DIRS=16` (slopes 8..15
   overwrite weights 0..7 at 176–204; weights 8..15 overwrite
   step/frame/view/out at 208–236, masked only because frame rewrites
   208–236 and shaders ignore tables). Fix before using uniform tables.
3. **Light resolution:** update `LIGHT_W/H`, sweep texture height
   `bins*(dirs+1) + bins*light_h`, radiance/blur sizes, sweep step loop and
   grid `x=ceil(light_w/64)`, project grid, and keep approx aspect
   (2560/1088 ≈ 2.353; 512/218, 256/109, 192/82, 128/55). Web currently uses
   `max(lw,lh)`; keep `light_w >= light_h`.
4. **Sweep C1:** step 0 must store zero saved average and zero state average;
   direction state at step 0 equals `material_at(pixel).rgb` (original
   `filter` of zeros + `here.rgb + here.a*0`). Mask diagonal loads at row
   boundaries before clamping: horizontal bins have `extent=light_h=218` but
   texture width 512, so row 218 is in-bounds and would read another bin's
   state.
5. **Visblur radius scales with resolution:** 7×7 light texels = 35 scene px
   at 512 wide, ~70 scene px at 256, ~93 px at 192. Vis edges get 2×/2.7×
   softer when lowering the grid unless kernel/light grid is adjusted.
6. **DDA:** valid only while occluders are full 32 px `TILE_SOLID` tiles in
   occ (platforms/crates/emissives aren't occluders today). Match edge clamp
   semantics; guard zero direction; `first_entry` at tile entry shifts fade
   by ≤2 px (max 4/255 observed). Keep a step cap.
7. **Composite early-out:** threshold tiny (≤0.001); preserve player overlay
   exactly (`base*0.20` when vis=0) and check bbox before early-return if
   threshold ever raised; beam/personal/emit_near/em all multiply by `vis` so
   they are zero at vis=0. Flashlight/cursor core `em*vis*core_gain` also
   zero. If future effects don't scale with vis, they'd be lost behind walls.
8. **Player overlay/visibility:** `visibility_at` returns `1.0` within 2 px of
   player and for `dist <= first_entry + wall_depth`; DDA must preserve that
   (wall_depth=32, wall_fade=12 set in `passes.blood:248-252`), including
   player inside fade-free zone.
9. **Web blur bind:** see §6 — blur=true must sample slot 5 (blurred), not 4;
   blur=false samples 4 (radiance from project). Destroy/recreate correctly
   when preset changes; `dirs` changes texture height.
10. **Physics at 30 fps:** fixed 60 Hz accumulator + interpolation; don't
    integrate with render dt; cap physics steps/frame; keep input edge
    detection (`prev_input`) in the 60 Hz step, not per render frame.
11. **Uniform arena/batching:** `ge_dispatch` snapshots the 256 B shadow at
    dispatch time; `ge_sweep` must update the step field before each snapshot
    and alternate bind groups by step parity. JS host: queue one writeBuffer
    before the compute pass; do not mutate already-snapshotted CPU buffer
    while encoding. Arena stride must equal alignment (`256` here; native
    computes from device limit).
12. **Perf measurement:** `run_window`'s ms/frame excludes GPU completion;
    don't use it to judge vsync vs GPU bound without timestamps/readback.

---

## 8. Scratch artifacts (for reproduction)

Everything under `/tmp/opencode/perf-audit-scratch/` (disposable):
- `proj/` copy built with `blood build --dev`, with scratch-only `--benchgpu`
  added to `src/main.blood` and `run_benchgpu` in that copy.
- Shader variants: `sweep.{orig,c1,c2,...}`, `project.{orig,dda}`, `composite.{orig,early}`,
  `visblur.{orig,sep}`, reference frame `ref.ppm`.
- No files outside the scratch dir and this report were modified.
