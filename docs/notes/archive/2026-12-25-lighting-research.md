# 2D Lighting & GI Research — Radiance Cascades / HRC vs. the World-Anchored Sweep

**Status:** historical — 2026-12-25 research; sweep architecture retained and later optimized; current architecture in `../../../AGENTS.md`. Archived; text below preserved.

**For:** Blood 2D Survivor POC (WGSL + wgpu-native / WebGPU, GTX 1080 target, 60 fps, ~50% GPU budget)
**Date:** 2026-12-25
**Scope:** online research plus a read-only inspection of `/tmp/opencode/blood-game-v2` (`shaders/*.wgsl`, `src/passes_core.blood`, `web/app.js`). No project files were modified and no GPU benchmarks were run here. All timings below are third-party published numbers, not measurements of Blood.

---

## 0. Bottom line

1. **Do not replace the sweep with Radiance Cascades (RC) or Holographic Radiance Cascades (HRC) now.** The sweep is already a deterministic, noiseless, world-anchored transport solver that handles 8 px-radius emissive discs and destructible tiles in the same frame. RC/HRC is a different sampling of the same radiance field, not a free quality upgrade: its published artifacts (ringing/leaks, checkerboard, small-light Moiré, over-blur) overlap the problems you want to remove, and **HRC does not provide wall bounce for free**.
2. **The most promising performance lever is probably dispatch topology, not the transport algorithm.** At 512×224, d16, the sweep issues **512 + 224 = 736 dependent compute dispatches per frame**, each on a small grid. WebGPU dispatch overhead is commonly ~10–35 µs in recent measurements. A mathematically identical **temporally blocked sweep** (K steps per dispatch, small row halo) could cut that to roughly 46–184 dispatches. This should be tested before any RC rewrite.
3. **Cheapest visible quality wins:** edge-aware (joint bilateral) reconstruction of the 8 px radiance grid, exact/sub-cell emitter coverage and a static/dynamic material split, and separating viewer visibility from light shadows (ideally replacing per-pixel tile DDA with an SDF or a second-level DDA).
4. **If bounce is the missing feature, add a coarse sequential bounce sweep, not RC/HRC.** The sweep already saves incident bin averages at walls; a second, coarser sweep (128×56 or 256×112) driven by wall albedo × incident radiance is a much smaller project than a new transport, and it keeps colored, directional bounce.
5. **Where RC could still be worth a bounded spike:** a *screen-space* HRC/R-HRC at 1 px probes (a 16 px-diameter lamp is 16× the base probe spacing rather than only 2×), or a low-resolution indirect-only solve fed by wall radiance. The closest published WebGPU number is a new direct-only R-HRC implementation: **2.3–3.0 ms and 69 MiB at 512² f16 on an Apple M4 Pro**, with 4·log₂N dispatches; 512×224 is not native (R-HRC requires a square power-of-two domain). Whether that beats a dispatch-fused sweep on a GTX 1080 is unmeasured.

A one-line verdict on the user’s question: **RC/HRC is worth *augmenting* with later for coarse indirect/screen-space GI if that becomes an art priority; it is not worth *replacing* the 512×224 world sweep today, and it is unlikely to be a strict “same quality, faster” swap on GTX 1080.**

---

## 1. What the current pipeline already is

| Pass | What it does | Relevant facts |
|---|---|---|
| `material.wgsl` | One texel per 8 px world cell; 4×4 area samples emission; A = transmission incl. player absorption | 512×224 = 114,688 cells at Ultra; 16 texture loads per cell every frame |
| `sweep.wgsl` | 8 bins × 16 dirs (+1 averaging lane); horizontal then vertical linear sweeps | **736 dispatches/frame** (512 horizontal steps + 224 vertical steps); two ping-pong state textures of 512×1928 RGBA16F ≈ 7.5 MiB each |
| `project.wgsl` | Reconstructs per-cell radiance for the visible window from saved bin averages | Display grid is world-anchored |
| `composite.wgsl` | Bilinear 4-tap sample of display radiance, per-pixel 32 px-tile DDA `visibility_at`, flashlight, player light, bloom | `vis` is **viewer visibility from the player**, not per-light shadowing |

The sweep is best understood as a **discrete-ordinates / method-of-characteristics transport sweep**: incoming radiance from a straight and one diagonal predecessor is mixed by `tan(angle)`, emission is added, and transmission multiplies it. It computes direct emission + absorption through the world in a single frame. Solids have emission 0 and transmission 0, so there is no reflection/indirect term.

Two consequences matter for this report:

- **Lamp shadows and penumbrae come from the sweep**, at 8 px cell resolution and finite angular resolution. `visibility_at()` in composite does **not** shape lamp shadows; it gates everything by line-of-sight from the player (and gates the flashlight). Making `visibility_at` softer will soften the player-centered veil/flashlight, not lamp shadows.
- **The sweep is stronger than RC/HRC here for small emitters:** an 8 px-radius lamp is only two 8 px cells wide. Every cell sees every source with full 128-direction angular transport, so small emitters are not “unresolved probes.” Conversely, the sweep has no multi-bounce, its scalar reconstruction blurs 8 px cells, and its cost is paid for the whole 512×224 world even though composite only reads the visible window (~160×90 cells for a 1280×720 view at 8 px/cell, ≈12.5%).

This aligns with the repo’s earlier `2026-12-25-bounce-report.md` on preferring a sequential coarse bounce over RC; the research below adds the small-light scaling argument, current WebGPU HRC numbers, and the dispatch-fusion direction.

---

## 2. Radiance Cascades and Holographic Radiance Cascades

### 2.1 Origin and shipping use

- **Radiance Cascades** was introduced by Alexander Sannikov (Grinding Gear Games) in 2023 [1][2]. The core idea (“penumbra hypothesis”): near light needs high spatial resolution and few angles; far light needs low spatial resolution and many angles. Each cascade level lowers probe density and raises angular resolution, and intervals lengthen exponentially. All cascades together cost roughly the same as the finest one, giving **scene-independent, noiseless** transport with no temporal accumulation.
- In **Path of Exile 2**, RC is a **screen-space** hierarchy populated by screen-space ray marching. Sannikov’s paper reports ~3 ms on a GTX 1050 using a specialized scheme that marches four rays together and stores occlusion as a 128-bit mask per cascade texel [1]. At ExileCon 2026 he described the shipped implementation as **1–2 ms depending on hardware, converging in one frame, no temporal accumulation** [9][10].
- **Core Keeper** replaced its lighting with a custom pipeline in the Feb 2023 “Quality of Love” update: rewritten rendering, reworked **indirect (bounce) lighting** with surface color, per-light object shadows, emissive surfaces [19]. In a July 2025 interview, technical director Fredrik Präntare said they implemented **Radiance Cascades** right after the ExileCon 2023 talk, that it is extremely efficient, and that they even run global illumination on Switch [21]. Core Keeper 1.0 (Aug 2024) shipped another indirect-lighting rewrite described as “more accurate, faster and nicer looking” [20]. Their next game, **Kyora**, reuses the same lighting/rendering stack [21].
- **Sandustry** added RC in December 2026 as an **experimental opt-in** engine, explicitly noting it is “more taxing on the GPU” than its old lighting and that existing lights were tuned for the old engine [22]. This is a useful counterweight to demo timings: shipping RC alongside a game’s existing content still needs art/tuning and a fallback.
- The July 2026 **Split Radiance Cascades** paper (Freeman & Sannikov) cites RC as state of the art for 2D “as can be seen in games such as Core Keeper and Kyora,” while extending it to sparse 3D probes with hardware ray tracing [11]. Sannikov’s ExileCon 2026 talk showed a **world-space sparse RC** demo at ~5 ms (RTX 4090 Laptop in his earlier video), but it depends on hardware ray tracing and is **not shipped** because maintaining acceleration structures for particles/skinned meshes is a blocker [9][10].

### 2.2 Holographic Radiance Cascades (HRC)

Freeman, Sannikov & Margel, arXiv:2505.02041, submitted **2025-05-04** [4].

- Standard RC halves probe density in both axes and quadruples angular resolution per level. Its weakness is a distant small light occluded mid-way: the cascade that resolves the occluder has probe spacing ~√X·A, so if that exceeds the light size, penumbrae alias badly.
- HRC keeps high spatial resolution **perpendicular to the probe’s facing direction** and lowers resolution only along that facing direction; at level n probes sit at `(x·2ⁿ, y)` and angular resolution doubles per level. It splits the arriving fluence into four quadrants and combines them, producing four directional sectors.
- It adds an acceleration structure `T_n` of ray intervals; short rays (levels 0–2, up to 4√2 cells) are traced directly and longer rays are merged from shorter ones. For a 1024² grid this is 19 directly traced rays per base probe, with an unaccelerated merge hierarchy on top. It works for detailed volumetrics at constant cost.
- Shading is single-bounce/direct: output fluence is `R₀`; a **1 px cross blur (1-4-1 kernel, opacity-aware)** is required to suppress checkerboard artifacts. Multiple diffuse bounces are done by **feeding output fluence back as new emission and running HRC again** (optionally temporally); their Cornell-box bounce figure needed 6 bounces accumulated over time. The output has only 4 directions, so specular/glossy use needs extra queries or higher cascades [4].

**Published HRC core timings** (Rust/LuisaCompute/CUDA, NVIDIA RTX 3080 Laptop; equal-resolution fluence grid; full four-quadrant lighting, no multi-bounce, no integration overhead) [4]:

| Grid | Merge up | Merge down | Total |
|---|---:|---:|---:|
| 256² | 0.30 ms | 0.25 ms | **0.55 ms** |
| 512² | 1.00 ms | 0.85 ms | **1.85 ms** |
| 1024² | 4.10 ms | 3.57 ms | **7.67 ms** |
| 2048² | 18.1 ms | 15.8 ms | **33.9 ms** |

On their 512² occluder/penumbra scene, HRC scored RMSE 0.0184 in 1.85 ms vs RC 0.0354 in 1.96 ms; HRC still **over-blurs the shadow by ~4 px** [4]. On the 1024² multi-emitter scene, HRC at 52 spp (7.67 ms) beat naive path tracing at 52 spp (98.6 ms, RMSE 0.0667) and was much cleaner; that is a comparison against noisy brute force, not against a tuned deterministic sweep.

**Cost model and memory** [4]:

- Time `O(X² log X)` for an X×X grid; memory for the retained acceleration layers is `≈ N · 4ᴺ · (Vr + Vt)` for N=log₂X cascades, i.e. **`O(X² log X)` bytes**, dominated by the acceleration structure (radiance/transmittance layers, not the output).
- The paper suggests an actual renderer would output probes at lower resolution and upsample 2×/4×, merging with extra traced rays to avoid leaks, but did not benchmark that.

**Artifacts reported by the HRC paper** [4]:

- Checkerboard pattern near shadows without the cross blur; reduced by the blur.
- Moiré-like aliasing with small lights from fixed ray segments. “It generally ceases to be a concern for sources larger than 8 times the base probe resolution.” A 2×2-pixel light on 512² shows visible X-shaped error; a 10 px light on 1 px probes is 10× spacing.
- Shadow over-blur (~4 px at 512² on a 14 px occluder / 10 px light).
- Memory/HDR limits: radiance/transmittance stored as 16-bit float vectors; dim/high-dynamic-range scenes lose precision.

### 2.3 Independent WebGPU / engine implementations and practical numbers

These are the most useful data for Blood because they include real engines, dispatch overhead, and memory. They are not directly comparable to one another.

| Implementation / source | Date | Hardware / config | Reported result | Notes |
|---|---|---|---|---|
| **rhrc-ts** (Reciprocal HRC, WGSL/WebGPU) [8] | repo created 2026-12-21 | Apple M4 Pro, 512², f16 | **3.0 ms**, **69 MiB**; 2.3 ms in Chrome back-to-back solves | Direct light only; square power-of-two domain; 4·log₂N dispatches (36 at 512²); 1.1 ms / 30 MiB at 256² (f16); 13.7 ms / 290 MiB at 1024²; 61.8 ms / 1.2 GiB at 2048². optional `tent` filter removes spoke artifacts but raises mean error 20–50 %. Very new independent project; not peer-reviewed. |
| **rhrc-ts outside shapes** [8] | same | Apple M4 Pro, 512², f16 | none 3.4 ms; 8 shapes 4.2 ms; 32 shapes **6.1 ms**; 128 shapes **14.9 ms** | Offscreen lamps/walls passed as analytic shapes beyond the square domain; shader cost grows with visible shapes. |
| **@typegpu/radiance-cascades** (WGSL/WebGPU HRC) [6][7] | v0.11.3 / v0.12 (2026-08-12 blog) | memory only | 256² **9 MiB**, 512² **38 MiB**, 1024² **160 MiB**, 2048² **672 MiB** (scalar transmission, no source) | RGB transmission costs 1.5×; source adds 8 B/px and one dispatch per iteration. Supports rectangular grids; `tracedLevels=3` default; output RGBA16F + 4 sector layers. Limitations: black finite exterior, isotropic emission, no reflection/refraction, f16 range/precision. |
| **2D Radiance Cascades** Unity URP package docs [5] | accessed 2026-12-25 | VRAM guidance | Ray-extension structure ≈ **0.5 GB at FullHD** lightmap, **2 GB at 3840p**, **8 GB at 8K**; scales ~linearly with pixels | Default lightmap scale 0.5. HRC recommended variant; true-trace threshold default 3; filters: bilinear (not recommended for HRC), Kawase default, cross. Tiny lights cause artifacts; sharp directional lights show “hairy” edges; analytical lights preferable to sprite lights; mixing types slower. |
| **bakje** RC (C++/Vulkan, bilinear fix + Morton dirs) [12] | 2026 | RTX 3070, 1024², 6 cascades | **~6 ms**, ~88 M ray intervals/frame | Hardware bilinear averaging of 2×2 child dirs cut 16→4 fetches per texel, ~2 ms saved; Nsight-tuned 16×8 workgroups. |
| **ErwinTerpstra** Unity RC [16] | repo Jul 2025 | RTX 3060 Laptop, 1920×1080 | **~14 ms** at 16 spp/cascade; **~8 ms** at 4 spp/cascade | Shows engine/integration overhead can dwarf raw algorithm timings. |
| **Petaf Cascade GI 2D** (Godot 4.4–4.7) [17] | 2026 | RTX 3070 Ti, full 1080p | **1.5–2.0 ms** at 1080p, 0.6–1.1 ms at 1152×648 | Vendor claim; screen size matters far more than light count (1–32 lights). |
| **Mytino** RC demo [18] | 2023-11-08 | GTX 970 | **~0.3 ms** | Minimal demo, no engine overhead or integration; useful only as a best-case floor. |
| **Path of Exile 2** screen-space RC [1][9][10] | 2023 / 2026 | GTX 1050 (paper), current hardware (2026) | ~3 ms (2023); **1–2 ms** (2026) | Constant cost, no temporal accumulation; screenspace, no offscreen contribution unless separately handled; 128-bit occlusion masks in shipped version. |

**Interpreting the numbers for a GTX 1080:** the closest WebGPU proxy (rhrc-ts) costs **2.3–3.0 ms and 69 MiB at 512² direct-only on an M4 Pro**. A 512×224 world does not fit R-HRC’s square-domain design without padding to 512² (56% of the square unused), and there is no GTX 1080 measurement of this code. Treat the M4 Pro figure as a proxy, not a prediction; a realistic ported HRC with border handling and bounce could plausibly land in the same general range as a tuned sweep rather than trounce it by 5×. The `@typegpu` rectangular HRC memory for 512×224 would be about 17 MiB scalar / ~25 MiB RGB by area scaling, so memory is not the main blocker on an 8 GB card; engineering, artifact tuning, and small-emitter resolution are.

### 2.4 RC/HRC artifacts and implementation caveats (consolidated)

- **Ringing / light leaks at cascade merges** in vanilla RC. The **bilinear fix** (Osborne & Sannikov 2024, Appendix A [3]) reprojects each lower-cascade ray to the starts of the four upper probes; it removes most ringing/occlusion discontinuity at **4× ray cost** [14]. The **nearest fix** is cheaper but creates 2×2 pixelation blocks. `jason.today/rc` demonstrates visible ringing with single-pixel lights even with linear-space handling [15].
- **Memory/lookup optimizations**: pre-averaging (cast four rays into the scene, store one averaged result) cuts merge lookups from 16 to 4 and memory by 75% in the GM Shaders demo [13]; note the author’s later correction that the claimed “direction-first” speedup was a GameMaker measurement artifact, though the layout is easier to debug [13].
- **Checkerboard** in HRC: probes with odd/even y do not interact at lower cascades; requires cross blur or Kawase filter [4][5]. rhrc-ts adds an optional **tent** average for spoke artifacts at slopes ½, ¼, ⅛, but its own tests show 20–50% higher mean error with tent on [8].
- **Small lights**: HRC paper’s “8× base probe spacing” figure is decisive for a world grid. At 8 px/cell, the code’s 8 px-radius (16 px-diameter) lamp is **2×** the probe spacing, still far below the 8× guideline (which would require a 64 px-diameter source). At 1 px/probe in screen space it is **16×**, comfortably above it. RCDocs warns tiny lights are artifact-prone [5]; split-RC notes features below base probe spacing are missed [11].
- **Hard shadows/penumbra vs over-blur**: HRC improves hard-shadow resolution over vanilla RC, yet still blurs the paper’s test shadow by ~4 px at 512² [4]. It is not an anti-aliased ground truth.
- **Acceleration structure dominates memory**: O(X² log X); 69 MiB at 512² in rhrc-ts f16; O(N² log N) in TypeGPU; RCDocs ray-extension buffers reach 0.5 GB at FullHD lightmap resolution. GPU memory bandwidth is the limiter at 1024² (rhrc-ts says one solve ≈ copying its 290 MiB 3.6×) [8].
- **Direct light only**: both HRC and rhrc-ts compute emission → medium → receiver. Bounce requires another full solve fed by `albedo × incident` radiance (or HRC `source` with incident scalar), so a one-bounce HRC costs roughly 2× a direct solve and adds blur [4][6][8]. TypeGPU’s scattering source is isotropic and cannot do colored surface reflection.
- **Directional resolution**: final diffuse output is effectively 4 sectors (R-HRC has no sectors; TypeGPU exposes 4 layers [6]). Enough for soft normals; not enough for crisp normal-mapped relief at grazing angles — RCDocs explicitly warns about low light distance [5].
- **Screen-space vs world-space**: PoE2’s RC is screen-space [1][9]; Core Keeper’s custom implementation is less publicly documented. Screen-space RC is fast and constant-cost, but offscreen emitters/occluders need border capture or analytic shapes. RCDocs’ HRC has a separate border-light capture pass and notes artifacts from insufficient border capture are “very apparent in motion” [5]. rhrc-ts supports sky/suns/outside shapes; against its 3.4 ms no-shape 512² baseline, 8 outside shapes cost 4.2 ms (+24%), 32 cost 6.1 ms (+79%), and 128 cost 14.9 ms (+338%) [8].
- **Noise/denoising**: the value proposition of RC/HRC is being *deterministic and noise-free*; do not pair it conceptually with TAA/SVGF-style temporal denoisers. Temporal use is optional and mainly for bounces or amortization; it reintroduces ghosting/lag [4][9].

---

## 3. How other 2D games and engines do lighting/GI

| Approach | Examples / sources | How it works | Dynamic occluders / emitters | GI / bounce | Cost profile and fit for Blood |
|---|---|---|---|---|---|
| **Painted/baked light + additive sprites + normal maps** | Dead Cells (normal-mapped sprites lit by dynamic 3D-style lights since 2017 [32]); Unity 2D hybrid baking (bake static torches to a world texture, add Unity 2D lights for player/enemies) [28]; Unreal Paper2D lit sprites (DefaultLitSpriteMaterial) often with baked plane-mesh backgrounds since Paper2D does not support lightmaps [25] | Art-directed baked lighting plus a few dynamic lights | Emitters yes; baked occluders no | Painterly AO/bounce in textures | Cheapest runtime; fails if layout/lighting changes everywhere. Useful pattern: bake static rooms, keep dynamic lights only for moving objects/lamps. |
| **Per-light visibility polygons / shadow meshes** | Box2D Lights [26], Red Blob visibility tutorial [27], Godot 2D PointLight2D shadow polygons [24], Unity URP 2D Shadow Caster 2D [23] | Raycast occluders from each light, build visibility mesh, draw light texture masked by it, blur | Fully dynamic | None (only direct) | CPU raycasts per light + GPU fill/overdraw. Box2D Lights recommends 5–128 rays, default quarter-res FBO, blur passes can be heavy, static/xray flags skip raycasts; Unity requires shadow casters drawn once per light and recommends minimizing shadow-casting lights and fill area. Good for a handful of lights; scales with lights × screen fill, not with world size. |
| **Engine 2D light/shadow render textures** | Unity URP 2D Renderer [23]; Godot 2D renderer [24] | Render light shapes into light textures at render scale (Unity default 0.5×), shadows into shadow textures, composite per sprite; optional normal maps | Dynamic via render textures; sorting-layer batches | None built in | Unity docs: blend styles and normal maps are expensive, light batching matters, 2D lighting is not physically based. Godot renders 2D lights in a single pass; 2D SDF is generated on demand from LightOccluder2D, enabling custom 2D GI shaders; no built-in 2D GI. |
| **Engine “GI” nearest relatives** | Godot SDFGI [24]; Godot 2D SDF + custom shaders | SDFGI: cascaded SDF voxel probes in 3D, semi-real-time | **SDFGI supports dynamic lights but not dynamic occluders or dynamic emissive surfaces; static emissives need a cascade re-entry to rebake; ~30-frame convergence; 3D Forward+ only** | Yes in 3D | Not a 2D solution. Godot’s 2D SDF is a building block for custom GI, not GI by itself. |
| **SDF ray-marched GI / irradiance probes** | Bevy Magic Light 2D [29]; Sam Bigos Godot 2D GI [30]; Godot 2D SDF soft-shadow shaders [35] | JFA/SDF texture; each probe/pixel marches rays, gathers emission; probes sparsely placed and filtered | Dynamic if SDF rebuilt; probes temporal | Approximate bounce via previous-frame irradiance / feedback | Bevy Magic Light: probes at 1/64 pixel count (8×8), direct + secondary bounce from probes, blends previous 8 frames, edge-aware filter; experimental, no occluder color transfer, and emissive-material support is still an open TODO. Sam Bigos: per-pixel jittered rays, previous-frame feedback for one bounce; noisy and too heavy at 1080p without a low-res buffer. Good for indirect fill, not small lights/hard shadows. |
| **Grid transport / propagation** | **This project’s sweep**; **Terraria** [31] | Terraria Color mode: per-tile light colors propagated via tile light scanning + decay + blur; tile modes cheaper and blockier | Dynamic tiles and lights | No real bounce (blur + decay) | Terraria’s decompiled 1.4.0.5 `LightingEngine` cycles MinimapUpdate → ExportMetrics → Scan → Blur+Present across calls, scanning only the active area with padding and swapping light maps on Present; Color mode is rated “High” performance impact vs “Low” for Retro [31]. It shows cost can be amortized across frames and cropped to the view. Blood’s sweep is a more principled angular transport at comparable world-grid scale. |
| **Radiance Cascades / HRC** | PoE2 [1][9], Core Keeper/Kyora [11][21], Sandustry [22], Unity packages [5][16], TypeGPU [6], rhrc-ts [8] | Hierarchical probe/interval radiance transport | Dynamic every frame, no temporal needed (direct) | Direct only unless re-run with feedback; Core Keeper adds custom bounce | Constant cost vs scene/light count, noiseless, excellent for multi-scale soft GI. Requires careful merge fixes, filters, memory, and small-feature handling. |

**Takeaway:** Most 2D games ship either (a) baked/art lighting + a few dynamic lights, or (b) per-light shadow meshes / engine light textures with no GI. Full dynamic 2D GI at runtime is rare; the notable shipping exception is RC in PoE2/Core Keeper/Kyora, and even there Core Keeper’s pipeline is heavily customized and Sandustry’s first RC integration is experimental and heavier than its prior lighting. Blood’s sweep is already more capable than the common approaches for many dynamic lights + destructible walls + world-anchored consistent soft light; its gaps are bounce, grid finesse, and cost.

---

## 4. Optimizations applicable to the sweep

### 4.1 Dispatch topology and occupancy — highest-leverage experiment

Current sweep, d16, 512×224:

- 512 horizontal steps + 224 vertical steps = **736 dispatches/frame**, strictly dependent through the state texture.
- ~15.6 M active invocations/frame and ~261k workgroups/frame; each dispatch only has 272–544 workgroups of 64 threads. That is small-to-moderate per launch and incurs launch, barrier, and tail costs hundreds of times.
- Recent WebGPU/WebGPU-like measurements: **~12 µs/dispatch** on Apple M3 native wgpu with 23→550 dispatches (1.96→8.15 ms, ~1.7 ms fixed) [36]; **24–36 µs/dispatch** sequential on Vulkan/Metal in an LLM inference study where cutting 876→564 dispatches improved throughput 53% at batch size 1 [37]; rhrc-ts notes **~35 µs fixed cost per dispatch in Deno**, making small-size fusion worthwhile [8]. These are different workloads/hardware, but all point the same way.

**Proposal — temporally blocked sweep (exact same math):**

- A workgroup owns a strip of `R` rows (cross-axis), one bin, all 16 dirs plus one averaging lane. At the start of a chunk it loads previous-step state for `R + K` rows from the current state texture: `R` owned rows plus `K` halo rows in the diagonal-shift direction. Only one-sided halo is needed because each bin has a fixed diagonal shift.
- The workgroup advances `K` sweep steps in shared memory with `workgroupBarrier`, applying the same straight/diagonal mix, angular filter, emission/transmission, bin average, and saved-bin stores. Halo work is redundant but produces identical values; it becomes valid state for the next chunk. Ping-pong state textures per chunk, not per step.
- Sizing example at d16: `R=11, K=4` → 15 rows × 17 lanes = **255 threads**, double-buffered shared state ≈ 6 KiB (fits WebGPU’s default 16 KiB), **~184 dispatches/frame** instead of 736, at ~36% redundant halo arithmetic. `R=13, K=2` → 15 rows × 17, ~15% extra arithmetic, **~368 dispatches**. At d8 the lane count per row drops to 9, allowing larger chunks (`R=20, K=8` → 28 rows × 9 ≈ 252 threads, ~92 dispatches, 40% extra arithmetic).
- This preserves output exactly (same operations/order for owned rows), so it is a pure performance experiment. The trade is dispatch/launch reduction vs redundant halo math; if the sweep is latency/launch-bound, the larger-K variants should win; if purely ALU/bandwidth-bound, pick smaller K or abandon.

**Smaller exact wins in the same pass:**

- Angular filtering (`filter_direction`, strength 0.16 in `passes_core`) samples 3 directions × 2 incoming loads = **6 texture loads per direction per cell**, versus 2 for the unfiltered incoming sample, even though the default blend is only 16%. A branch/compile variant for `filter_strength == 0`, or moving smoothing into a cheaper post step, is worth an A/B.
- Every direction thread re-loads `material_at(pixel)`; across 8 bins each cell’s material is loaded up to 128 times/frame. In a fused workgroup, load emission/transmission once per cell per step into shared memory and broadcast. L1 helps, but it is still extra instructions.
- Fold material/display/composite into as few dispatches/render passes as possible; batch bind groups; do not submit per-step uniform updates. (The existing `ge_sweep` batches encoding, which reduces CPU overhead, but the GPU still executes 736 dependent launches.)

### 4.2 Reduce the problem: view-window, coarse-to-fine, and fewer directions

- **View-local sweep + guard band.** Composite only reads the visible window (~160×90 cells at 1280×720/8 px). A fine sweep over the view plus a 32–64 cell guard band is ~30–63k cells instead of 114.7k, a 1.8–3.8× area reduction; all 8 bins still sweep the full world if cropped naively, so the saving is in rows × extent: cropping the sweep window to the guard-banded rectangle cuts invocations proportionally. **Problem:** the current sweep has infinite range; dropping outside emitters/bins changes brightness near the window border. Mitigations: coarse 128×56 whole-world sweep for far-field ambient + fine view sweep, or finite-range extinction + guard band ≥ max range. This is the same idea as screen-space RC and Terraria’s active-area scanning, but must be designed to avoid scrolling boundary pops.
- **Coarse-to-fine world:** keep the 128×56 or 256×112 world sweep for long-range fill and run the 512×224 (or finer, if ever needed) sweep only near the camera/player. This also enables an optional 4 px near-field grid without paying 4× for the whole 4096×1792 world.
- **Fewer directions at high resolution:** test 512×224 with d8 instead of d16. The work scales nearly linearly with `dirs_per_bin` (16→8 halves direction lanes and filter loads). Existing presets already use d8 at 128×56; whether 512×224 d8 looks better overall than 256×112 d16 at similar cost is an empirical A/B. (It likely trades angular banding for spatial crispness.)
- **Adaptive directions by distance/visibility:** 16 dirs near the view, 8 for off-window bins; more complex, deferred.

### 4.3 Temporal reuse, hysteresis, and amortization

The sweep is already world-anchored, so **camera motion needs no reprojection at all**—a major advantage over screen-space GI. History is invalidated only by destructible tiles, moving lamps/fruit, or player absorption:

- **Do not use global exponential history on the lit field.** A moving lamp or broken wall would leave trails/lag for several frames, violating the property that dynamic lighting reacts immediately (the property PoE2 advertises against denoisers [9]). The composite’s own visibility/shadow edges also need immediate updates.
- **Two-frame/4-frame amortization** is viable for *clean* cells only: e.g., alternate horizontal/vertical bins or update half the bins each frame, tag dirty cells from `dirty_rects` and recompute them immediately. `radiance-cascades.com` exposes “Reduce Demand (Calculate over 2 frames)” [41]; Terraria pipelines scan and present across frames [31]. Sandustry’s RC is still experimental, so treat amortized RC as an option, not a solved default.
- **Validation heuristics** from temporal GI caches are transferable: compare reprojected/previous radiance/per-cell value against current at a sparse set of cells and scale down history when relative difference is large (GPU Zen 3’s clipmap validation converts relative difference via `smoothstep(0.1, 0.6, diff)` into a validity factor and scales the sample count accordingly, and validates previous paths) [33]. For Blood, a simpler analogue: every frame re-evaluate a checkerboard subset of untouched cells without history; if difference exceeds a threshold, discard history for that region (and mark neighboring tiles for refresh next frame).
- **Static/dynamic split is more robust:** cache world static transport only if emitters and occluders are static; dynamic lamps/fruit and destructibles still run the full sweep or get analytic direct light. Because the sweep is linear in emission, a static cached field plus a sweep of emission deltas is mathematically valid when transmission is unchanged; a destructible tile changes transmission, so invalidate globally (or at least the connected region). This is promising for future optimization but not a quick patch.

### 4.4 Reconstruction, upsampling, and blur

- **Joint bilateral upsampling (JBU)** [34]: reconstruct the low-res radiance at full-res pixels using a spatial Gaussian over low-res samples × a range weight from high-res guidance. For Blood, guidance = solid/open mask from `occ` (and optionally player/edge masks): a pixel should not accept radiance from a cell separated by a solid tile. This directly targets bilinear corner leaks and 8 px cell softening at ~4–9 taps. JBU’s range kernel is applied to the guidance image, not the radiance itself; low-res solutions can be computed at coarse resolution and upsampled at output-resolution cost.
- **Mild grid smoothing:** the HRC paper’s opacity-aware 1-4-1 cross blur and RCDocs’ Kawase/cross lightmap filters [4][5] reduce probe/cell patterns before bilinear sampling. Blood can test a 5-tap cross filter on the 512×224 display grid, weighted to avoid mixing open and solid cells. This is cheap but uniformly softens; prefer JBU first.
- **Do not blur to hide blockiness in composite without fixing the source.** Blurring the final screen softens HUD/player/albedo too and cannot remove leaks that come from sampling across walls.
- **Linear-space reconstruction:** keep all filtering in linear HDR (`rgba16float`); sRGB-space filtering of lights exaggerates rings and alters brightness [15].
- **Use the directional data you already pay for:** `project.wgsl` sums all 8 bin averages into one scalar. Retaining a subset of bin radiance (e.g., 4 or 8 sectors) per displayed cell allows normal-mapped entity lighting, directional rim fill, or “lit from the nearest lamp” shading without any transport change. This is roughly what TypeGPU exposes with 4 sector layers [6], but your sweep already has 8 sectors at 8 px. Memory cost: 4–8× the 0.9 MiB display texture, negligible.

### 4.5 GPU / WGSL / WebGPU specifics

- **Limits to respect for portability** (WebGPU defaults, Nov 2026 spec/MDN) [38]: `maxComputeWorkgroupStorageSize` **16,384 B**, `maxComputeInvocationsPerWorkgroup` **256**, `maxStorageTexturesPerShaderStage` **4**, `maxSampledTexturesPerShaderStage` **16**, `maxComputeWorkgroupsPerDimension` 65,535. Your 5-binding layout (3 sampled + 1 uniform + 1 storage) fits. A temporal-blocked WGSL sweep must keep shared arrays under 16 KiB and total invocations ≤256; otherwise it needs optional adapter limits (hurts web portability).
- **Workgroup sizing:** 64 threads in x for 2D rows is fine but small. Prefer multiples of 32/64; 128–256 threads often improve latency hiding on memory-bound kernels, but register pressure and shared memory matter. rhrc-ts found that working sets competing for cache made “both orientations per dispatch” slower at ≥512², while dispatch fusion won at ≤256² [8]. Measure, don’t assume.
- **Texture formats:** `rgba16float` is core-WebGPU storage- and filter-friendly (8 B/texel) and is the right default for state/radiance. `rgba32float` doubles bandwidth/cache footprint and is not filterable without an optional feature. `rgba16float` state ensures HDR headroom; watch f16 range (65,504 max, ~1e-4 precision floor) for dim scenes/very bright emission—scale units or clamp before f16 stores [6][8]. f16 *arithmetic* (`enable f16`) is an optional feature; bandwidth savings come from 16-bit storage regardless, and arithmetic f16 is not guaranteed across WebGPU devices [39].
- **Texture loads vs samplers:** `textureLoad` on `rgba16float` avoids sampler setup and is deterministic for state. The composite manually bilinear-samples display radiance in 4 `textureLoad`s because storage textures cannot be sampled directly; if you convert display to a sampled color texture, hardware bilinear can replace 4 loads with 1 sample. Saved-bin storage remains `textureLoad`.
- **Per-pixel composite cost:** composite runs up to 128 DDA iterations + 4 radiance loads + 9 bloom loads + flashlight math per pixel. At 1280×720 (~0.92 M px) this can be a meaningful part of the 6–9 ms. If GPU timestamps show composite >1–1.5 ms, compute viewer visibility at 8 px or 16 px cells (or via an SDF texture) and reconstruct with edge-aware sampling, rather than tracing every pixel. If composite is not hot, leave it.
- **SDF via Jump Flooding:** a full JFA SDF costs O(log N) passes per rebuild (TypeGPU exposes `createJumpFlood` [40]); on a tile-grid world, only dirty tiles need local updates, or compute a small-radius exact tile-coverage distance per 8 px cell. It enables soft shadows/AA/AO and leak-aware upsampling weights, but is a larger change than JBU.

---

## 5. Quality issues mapped to the current pipeline

| Symptom | Actual cause in Blood | Best fix / experiment | What not to expect |
|---|---|---|---|
| **Blocky/blurry light at 8 px cells** | Transport and display are 8 px world cells, bilinear sampled in composite; angular filter only 0.16 | Joint bilateral reconstruction guided by walls; optional opacity-aware 8 px cross filter; view-local finer grid if needed | HRC/RC does not automatically remove blockiness; HRC cross-blur softens by design and small-light artifacts worsen at 8 px probes |
| **Light leaks around corners** | Bilinear sampling mixes cells on opposite sides of a wall/corner; straight/diagonal sweep interpolation; `vis` only gates by player LOS | Edge-aware/bilateral reconstruction that rejects samples across solid cells; SDF-based AO/visibility weights; conservative min where unsure | Turning off blur does not fix it; increasing gamma/contrast hides it |
| **Moving lamp snap / shimmer** | `paint_emissive` rasterizes lamp discs into 8 px cells; the 4×4 area weighting changes in steps as the disc crosses cells; saved-bin sweep gives discrete shadow shifts | Exact analytic disc-cell coverage and emission first moment; sub-cell emitter position in dynamic material; optionally keep moving lamps in a small analytic direct-light layer; near-camera finer grid | Temporal smoothing across frames will lag/sway lights and fight destructibles |
| **Shadow crawling on moving characters/lamps** | 8 px cell transport + finite angular directions; player absorption applied at cell granularity in material | Finer near-field grid or analytic moving occluders; bilateral upsample; do not globally blur | RC has its own moving-light aliasing/Moiré and checkerboard; screen-space RC needs border capture |
| **No finite-range attenuation / lamps feel too global** | Sweep has no distance falloff or extinction; radiance only stops at walls, so a bright lamp fills every connected open region | If gameplay wants cutoff: add small absorption (transmittance <1) in open cells or restrict emission influence to a radius; finite-domain transport; or artist fade on ambient | HRC has a hard finite domain (black exterior) and continuous extinction, but no “range knob” without adding absorption; 2D radiance itself does not fall as 1/r² in free space, finite angular size is what makes fluence fall off |
| **Lamp shadow penumbra too hard/soft** | Emitter discs are rasterized/area-averaged into 8 px cells, so their shape and finite extent are quantized by the grid; finite 128-dir transport also smears shadows over 8 px cells | To get genuinely softer shadows, model larger emitting areas explicitly (multiple cells / sampled disc), or jitter source positions within the disc; for a few hero lamps use analytic SDF soft-shadow; SDF soft shadow is a plausible-looking heuristic, not physical penumbra [35] | Softening `visibility_at` affects only player-centered gating/flashlight; it does not soften sweep shadows |
| **Jagged viewer visibility / flashlight edge** | `visibility_at` shoots one ray per pixel through 32 px tile centers, binary first-hit plus 12 px `smooth01` fade behind the wall; pixel aliasing and hard contact edge | 2×2 rotated-grid supersample of visibility only; or 8–16 px SDF-based viewer visibility with smoothstep width; or sample multiple points around the player body (player is 22×34 px, not a point) | This is **viewer visibility/Occlusion gating**, not light transport; if hard fog-of-war is the design, keep it and style it deliberately |
| **No bounce / flat room fill** | Solids have transmittance 0 and emission 0; no reflection term | Coarse sequential bounce sweep using saved incident bin averages at wall cells × wall albedo (see §6); optional one extra iteration; ambient fill is a fallback | HRC does not include bounce; each bounce is another full solve (paper’s Cornell box needed 6 accumulated bounces [4]) |
| **Flashlight does not cast independent object shadows** | Beam is analytic cone multiplied by `vis` from player, not from flashlight or occluder geometry inside the cone | If needed, make flashlight an analytic 2D light with its own tile-DDA/SDF occlusion and penumbra, separate from sweep; or include its cone in transport | Adding it to the global sweep would require directional emission in material and would still be 8 px-resolved |
| **Uniform blur/grid halo after post-filtering** | Attempted fix for cell artifacts | Keep reconstruction edge-aware; filter radiance with wall-aware weights; avoid blurring albedo/UI | More blur trades detail for smoothness, never restores accuracy |

---

## 6. Concrete recommendations, ranked by effort/impact

“Effort” is implementation effort inside Blood, not research availability. Cost figures are estimates to be verified with GPU timestamps.

### Tier 0 — measure first (hours)

1. **Add GPU timestamp breakdowns** for material, sweep (horizontal vs vertical), display, composite. The 6–9 ms total could be dominated by 736 dispatches, sweep texture traffic, or composite DDA; each implies a different priority. Check whether 6–9 ms is already GPU-completion time and how it varies between 256×112 and 512×224, d8 vs d16.

### Tier 1 — best value now

| Rank | Action | Effort | Expected impact | Risk / notes |
|---:|---|---|---|---|
| 1 | **Temporally blocked sweep**: K steps per dispatch with row halo in shared memory, preserving exact recurrence; target ~92–184 dispatches instead of 736 | Medium (WGSL kernel + shared-memory synchronization + host binding) | Potentially large perf if dispatch/launch or tail-bound; no visual change by construction | Needs correctness tests against current sweep; shared memory must fit 16 KiB for WebGL/WebGPU default path; halo adds 15–40% arithmetic depending K/R; might win little if pure bandwidth-bound |
| 2 | **Edge-aware reconstruction** in composite: joint bilateral weights from `occ` wall mask, reject samples across solid cells; optionally opacity-aware 5-tap cross filter on display grid | Low–medium | Directly reduces corner leaks and 8 px blockiness; small cost (~4–9 extra taps) | Must guide with high-res wall mask, not radiance (range weights on radiance blur edge lights); A/B against current look because it changes brightness near walls |
| 3 | **Split material into static albedo/emission base + dynamic emitters/player cells**; compute exact disc-cell coverage / subcell emission moment instead of 4×4 center samples; only rebuild cells affected by moved lamps/player | Medium | Fixes lamp snapping to 8 px cells and reduces material work; improves moving-fruit quality | The transport grid still limits shadow resolution; pair with analytic direct contribution if moving lamps must be razor-crisp |
| 4 | **Treat viewer visibility as its own feature**: decide whether hard player LOS is gameplay or lighting. If visual, supersample visibility or use an 8–16 px SDF of tile emptiness for smooth/AA edges and a soft body footprint around the player; if the flashlight should be shadowed, give it its own occlusion | Low–medium | Removes jagged silhouette/flashlight edges; fixes mismatch between point-player visibility and 22×34 px body | Do not claim this improves lamp penumbrae; it does not touch transport |
| 5 | **Profile & test direction/scale knobs**: 512×224 d8 vs d16; `filter_strength=0` compile variant; 256×112 d16 vs 512×224 d8 | Low | Can free 30–50% sweep time for little visible change; clarifies whether the cost is angular lanes or filter loads | Visual A/B required; d8 may band in some scenes |

### Tier 2 — structural improvements

| Rank | Action | Effort | Expected impact | Risk / notes |
|---:|---|---|---|---|
| 6 | **Coarse sequential one-bounce sweep**: read saved incident bin averages at wall cells from direct sweep, form wall source `albedo × incident × gain` (one-bounce), run the existing sweep on a coarser grid, merge direct + bounce radiance | Medium | Adds colored room fill, bounce around corners, wall-tinted shadows — the main thing RC/HRC would not give you for free | One extra sweep at 128×56 or 256×112; estimate ~+0.7–2 ms depending resolution; needs wall albedo/open-face masks; use saved bins before state slots are overwritten; clamp energy gain |
| 7 | **View-window fine sweep + coarse world fill** (or cropped fine sweep with finite range + guard band) | Medium–high | Largest structural perf win if successful: fine transport for visible 12–25% of world instead of all of it, still world-anchored within the window | Border continuity is the hard part; need boundary coupling/fade tests while camera moves; more dispatches/two transport scales |
| 8 | **SDF-based visibility / AO** from tile occupancy (JFA or local exact tile distance, dirty-region updates) | Medium | Smooth viewer shadows, contact darkening, better upsampling guides, possible 2D analytic soft shadows for flashlight/hero lights | Rebuild/temporal cost for destructibles; SDF soft shadows are heuristic and can band/leak with inexact distances; memory/passes must fit fixed bindings |
| 9 | **Temporal amortization only for stable cells** (dirty-rect immediate refresh + checkerboard validation, or static-base caching) | Medium | Could reduce average sweep rate/work by 2× for static stretches | Ghosting/lag around moving emitters and destructibles; validation must be conservative; likely not worth it if Tier 1 already reaches budget |

### Tier 3 — research bets (only if the above leaves a real gap or GI becomes a headline feature)

| Rank | Action | Effort | Expected impact | Risk / notes |
|---:|---|---|---|---|
| 10 | **Bounded HRC/R-HRC prototype as a separate transport**, not a drop-in replacement: (a) screen-space 256²/512² at 1 px/probe, or (b) coarse 128²/256² indirect-only fed by wall radiance | High (weeks) | Potentially high-quality noiseless GI/soft shadows, constant cost; R-HRC direct-only at 512² is ~2.3–3.0 ms / 69 MiB on M4 Pro, 256² ~1.1 ms / 30 MiB | World-grid HRC at 8 px/probe fails the 8× small-light condition for 16 px-diameter lamps (only 2× spacing); screen-space at 1 px/probe clears it (16×) but needs border capture/analytic shapes (shape cost grows quickly) and is view-dependent; bounces multiply solves; HRC artifacts/filters/tuning; wgpu-native + Blood executor integration; GTX 1080 performance unmeasured |
| 11 | **World-space sparse RC with hardware ray tracing** | Very high | Removes screen-space limits; 5 ms RTX 4090 laptop demo, not shipped | Requires RT acceleration-structure maintenance for destructible tiles/dynamic emitters; no evidence it is viable on GTX 1080 at 60 fps; out of scope |

### RC/HRC verdict for this exact project

- **Replace the sweep with world-space RC/HRC at 512×224 (8 px cells): not recommended.** The grid resolution puts 16 px-diameter lamps at 2× base probe spacing, far below HRC’s own 8× small-light threshold (64 px diameter at 8 px probes); you would need ~2 px probes near every lamp (impractical for the whole 4096×1792 world) or treat lamps analytically. HRC/RC would also replace a proven exact-in-its-discretization, world-anchored, destructible-friendly method with one whose artifacts (checkerboard, small-light Moiré, leak/blur) overlap the symptoms you want fixed, and would still need extra solves for bounce.
- **Replace with screen-space HRC at ~1 px/probe (e.g. half-res viewport; 16× small-light ratio): plausible research spike, not an obvious win at 50% GPU budget.** Raw R-HRC direct-only is ~2.3–3.0 ms at 512² on an M4 Pro; our view at 1280×720 is 0.92 M px, so even at 0.5× (640×360) it is close to 512² cost, before border capture/offscreen shapes, 4-sector reconstruction, and composite. PoE2 gets 1–2 ms through a highly specialized screen-space RC (4 rays per march, 128-bit occlusion masks), not an off-the-shelf HRC. Core Keeper needed a bespoke pipeline; Sandustry’s first RC integration is experimental and heavier than its old engine.
- **Augment with RC/HRC later if bounce and directional GI become essential and the sequential bounce sweep is insufficient.** The most sensible augmentation is a coarse (128² or 256²) indirect-only solve where wall radiance, not tiny lamps, is the source — avoiding the small-light failure mode. Even then, compare against a second sequential sweep first; it is materially less work and reuses your current bins, walls, and dynamic-update path.

---

## 7. Assumptions and limits of this report

- No GPU benchmarks were executed for this report; third-party timings come from different GPUs, scenes, resolutions, APIs (CUDA/LuisaCompute, Vulkan, Unity, WebGPU/Dawn/Metal/Deno), and inclusion boundaries. They are directional evidence, not GTX 1080 predictions.
- The temporal-blocked sweep sizing (R, K, shared memory, 184 dispatches) is an engineering proposal derived from the current shader, not a published RC technique. It must be implemented and compared against the existing sweep for numerical identity before budgeting on it.
- The 1280×720 view-fraction estimate uses 8 px cells (160×90 = 14,400 cells, 12.5% of 114,688); actual view can differ with camera zoom/aspect.
- Platform notes are as of 2026-12-25. WebGPU/WebGPU ecosystem details (TypeGPU HRC, rhrc-ts, WGSL limits) are recent and may change; R-HRC/rhrc-ts is a days-old, unverified independent project.
- The repo’s README is stale in places (it still describes a bake-on-load mode in one paragraph, while AGENTS/shaders/passes are runtime per-frame); this report relies on the current shaders and `passes_core.blood`, not the stale README line.

---

## 8. Sources (accessed 2026-12-25)

*Dates are publication/repo creation dates as shown by the source; “accessed” means documentation checked on 2026-12-25.*

**Radiance Cascades / HRC / shipping implementations**

1. Alexander Sannikov, *Radiance Cascades: A Novel Approach to Calculating Global Illumination* (WIP paper, 2023), GitHub — https://github.com/Raikiri/RadianceCascadesPaper (full TeX; PoE2 ~3 ms GTX 1050; 128-bit occlusion bitmask; Radiant 2D ~30 ms GTX 3060; screen-space limitations).
2. *ExileCon 2023 — Rendering Path of Exile 2*, YouTube, 2023-11-01 — https://www.youtube.com/watch?v=TrHHTQqmAaM (Sannikov talk; RC reveal; constant cost; screenspace vs worldspace discussion).
3. C. M. J. Osborne & A. Sannikov, “Radiance cascades: a novel high-resolution formal solution for multidimensional non-LTE radiative transfer,” *RAS Techniques and Instruments*, published 2024-12-19 — https://doi.org/10.1093/rasti/rzae062 (bilinear fix, Appendix A; arXiv:2408.14425).
4. Rouli Freeman, Alexander Sannikov, Adrian Margel, *Holographic Radiance Cascades for 2D Global Illumination*, arXiv:2505.02041, 2025-05-04 — https://arxiv.org/abs/2505.02041 (method, Table 1 timings, memory analysis, artifacts, 8× small-light limit, bounce via feedback).
5. *2D Radiance Cascades* Unity package documentation (accessed 2026-12-25) — https://rcdocs.dim0v.com/ ; quality settings: https://rcdocs.dim0v.com/quality-settings.html ; usage: https://rcdocs.dim0v.com/usage-guide.html ; concepts: https://rcdocs.dim0v.com/concepts.html (lightmap scale, HRC ray extension VRAM, filters, tiny-light and directional-light artifacts, light configuration tips).
6. *@typegpu/radiance-cascades* documentation, Software Mansion (accessed 2026-12-25) — https://docs.swmansion.com/TypeGPU/ecosystem/typegpu-radiance-cascades/ (four-sector HRC, memory table, tracedLevels, limitations, sector output).
7. TypeGPU blog, *TypeGPU 0.12*, 2026-08-12 — https://docs.swmansion.com/TypeGPU/blog/typegpu-012/ (HRC package/examples); release v0.11.3 — https://github.com/software-mansion/TypeGPU/releases/tag/v0.11.3 .
8. donpark, *rhrc-ts — Reciprocal Holographic Radiance Cascades for WebGPU*, repo created 2026-12-21 — https://github.com/donpark/rhrc-ts and algorithm notes https://github.com/donpark/rhrc-ts/blob/main/docs/algorithm.md (f16/f32 timings & memory, Chrome vs Deno, dispatches, outside-shape costs, limitations, tent error increase).
9. *ExileCon 2026 Day 2 — Alexander Sannikov (Lead Engine Programmer)*, YouTube, 2026-11-08 — https://www.youtube.com/watch?v=2OeT5jKtyvQ (transcript: 1–2 ms shipped RC, no temporal accumulation; sparse world-space RC ~5 ms, RT-dependent, not shipping; cone-tracing research).
10. Steven Mills, “Path of Exile 2’s lighting algorithm ended up in a solar physics paper,” Output Lag, 2026-11-09 — https://outputlag.com/news/path-of-exile-2s-lighting-algorithm-ended-up-in-a-solar-physics-paper/ (coverage of ExileCon 2026; shipped 1–2 ms; sparse RC ~5 ms; HWRT blocker).
11. R. H. Freeman & A. Sannikov, *Split Radiance Cascades: Real-Time Global Illumination via Sparse Radiance Probes*, arXiv:2607.20384, 2026-07-22 — https://arxiv.org/abs/2607.20384 (cites Core Keeper/Kyora/PoE2 as RC use; 13.2 ms Split RC single-frame 3D on RTX 3080 Laptop; small-probe light-leak limitations).
12. Quinten Bubberman (bakje), *Radiance Cascades: 2D Global Illumination* — https://bakje.dev/projects/radiancecascades and *Bilinear Fix and Bilinear Fetches*, Nov 2026 — https://bakje.dev/pages/bilinear.html (6 ms RTX 3070 at 1024², 88 M ray intervals, Morton layout saves ~2 ms).
13. Alex (Yaazarai) & Xor, *GM Shaders Guest: Radiance Cascades 2 — Optimizations & Code Deep Dive*, 2024-07-13 — https://mini.gmshaders.com/p/radiance-cascades2 (pre-averaging 75% memory reduction, 16→4 merge samples; correction update that direction-first layout was not faster in that test).
14. Radiance Cascades Wiki, *Bilinear Fix* / *Nearest Fix* / *Direction-First Probes* / *Pre-Averaging*, 2026 — https://radiance.wiki/techniques/bilinear-fix and related pages (concise fix tradeoffs; pointer to Osborne & Sannikov 2024 Appendix A).
15. Jason McGhee, *Radiance Cascades: Building Real-Time Global Illumination*, 2024-08-30 — https://jason.today/rc (interactive build; sRGB/linear lighting reveals ringing with single-pixel lights; edge clamping to prevent merge leaks).
16. Erwin Terpstra, *Radiance Cascades* (Unity SRP Render Graph), repo created 2025-07-05 — https://github.com/ErwinTerpstra/RadianceCascades (14 ms / 8 ms on RTX 3060 Laptop at 1920×1080 with 16 / 4 samples per pixel per cascade).
17. Petaf, *Cascade GI 2D — Real-time 2D Global Illumination for Godot 4*, itch.io, 2026 — https://petaf.itch.io/cascade-gi-2d (0.6–1.1 ms at 1152×648, 1.5–2.0 ms at 1920×1080 on RTX 3070 Ti; 63 automated tests; vendor claims).
18. Mytino, *2D global illumination with radiance cascades at ~0.3 ms per frame*, YouTube, 2023-11-08 — https://www.youtube.com/watch?v=6O9-BUDk_-c (GTX 970 minimal demo; no engine overhead).

**Commercial games / industry evidence**

19. Pugstorm, *Core Keeper — Quality of Love Patch Notes 0.5.2*, Steam News, 2023-02-08 — https://store.steampowered.com/news/app/1621690/view/3654142923840906927 (new custom rendering pipeline; reworked indirect bounce with surface color; per-light object shadows; emissive surfaces).
20. Pugstorm, *Core Keeper 1.0.0 Full Launch Patch Notes*, Steam News, 2024-08-27 — https://store.steampowered.com/news/app/1621690/view/4247544173389770568 (new indirect lighting solution, “more accurate, faster and nicer looking”).
21. Fredrik Präntare interview, *How He Sold Millions Of Copies…*, 2025-07-04 — https://gameindustrylibrary.com/documents/fredrik-pr-ntare-how-he-sold-millions-of-copies-solo-dev-vs-team-3-years-on-1-game-ep-048 (transcript: Core Keeper uses RC implemented after ExileCon 2023 talk; even on Switch; Kyora reuses lighting/rendering; custom pipeline).
22. *Sandustry* Steam announcement, Update #7 Radiance Cascades, 2026-12-16 — https://steamcommunity.com/app/2764460 ; coverage: GamingOnLinux, 2026-12-22 — https://www.gamingonlinux.com/2026/12/impressive-automation-game-sandustry-adds-an-experimental-lighting-engine/ (RC opt-in, “still very much a work in progress and more taxing on the GPU”; existing lights tuned for old engine).
23. Unity Manual — *Optimize 2D lights* (Unity 6000.4, accessed 2026-12-25) https://docs.unity3d.com/6000.4/Documentation/Manual/urp/2d-lights-optimize-methods.html ; *Introduction to 2D lighting in URP* https://docs.unity3d.com/Manual/urp/Lights-2D-intro.html ; *Add shadows from 2D lights* https://docs.unity3d.com/Manual/urp/2DShadows.html ; *Light 2D component reference* https://docs.unity.com/en-us/engine/7000.0/manual/unity2d/2d-urp/2d-index/2dlight-properties ; *2D light and shadow techniques with URP*, Unity Discussions, 2025-05-12 https://discussions.unity.com/t/2d-light-and-shadow-techniques-with-the-universal-render-pipeline/1641848 (default 0.5× light RT; blend styles; normal maps expensive; shadow casters per light; 2D lighting not physically based).
24. Godot Engine documentation (accessed 2026-12-25): *2D lights and shadows* https://docs.godotengine.org/en/stable/tutorials/2d/2d_lights_and_shadows.html ; *Internal rendering architecture* https://docs.godotengine.org/en/stable/engine_details/architecture/internal_rendering_architecture.html ; *Signed distance field global illumination (SDFGI)* https://docs.godotengine.org/en/latest/tutorials/3d/global_illumination/using_sdfgi.html (single-pass 2D lights; SDF generated on demand; SDFGI 3D Forward+ only, no dynamic occluders, 30-frame convergence).
25. Epic Games, *Paper 2D Sprite Material* (UE 5.9 docs, accessed 2026-12-25) — https://dev.epicgames.com/documentation/unreal-engine/paper-2d-sprite-material-in-unreal-engine ; *Backbone — Working with 2D Pixel Art in a 3D World*, Unreal Indie Dev Days 2019, YouTube — https://www.youtube.com/watch?v=9ksrN0g9Oig (Paper2D default unlit; DefaultLitSpriteMaterial; Paper2D has no lightmaps/volumetric lightmaps; static sprite light baked on plane meshes).
26. Santo Pfingsten, *Box2D Lights performance tuning* (typescript port docs; original libGDX Box2D Lights guidance) — https://lusito.github.io/box2d.ts/lights/performance-tuning.html ; libgdx/box2dlights — https://github.com/libgdx/box2dlights (CPU ray casts per light, 5–128 rays, FBO quarter-res, blur costs, static/xray flags, culling).
27. Amit Patel, *2D Visibility*, Red Blob Games, 2012 (updated 2018/2020) — https://www.redblobgames.com/articles/visibility/ (visibility polygon by ray casting/angular sweep; hard shadows require post-process; per-light bitmap/raycast CPU/GPU tradeoffs).
28. Starcube Labs, *Baking 2D Lighting in Unity* (undated, Unity 2021.3/URP era) — https://www.starcubelabs.com/baking-2d-lighting/ (bake static torches via orthographic camera to world texture in coroutines; dynamic Unity 2D lights added separately; HDR render texture; ignores dynamic shadow casters in baked layer).
29. zaycev, *Bevy Magic Light 2D* README (v0.10 for Bevy 0.16, accessed 2026-12-25) — https://github.com/zaycev/bevy-magic-light-2d (SDF + screen-space irradiance probes at 1/64 pixels, direct + bounce, previous 8 frames, edge-aware filter; experimental).
30. Sam Bigos, *2DGI #1 — Global Illumination in Godot*, 2020-10-28 — https://samuelbigos.github.io/posts/2dgi1-2d-global-illumination-in-godot.html (JFA distance field, per-pixel random rays, previous-frame feedback for bounce; raymarch loops/cost).
31. Terraria Wiki, *Lighting mode* (accessed 2026-12-25) — https://terraria.wiki.gg/wiki/Lighting_mode (“Color” high performance impact, per-pixel-cluster smooth lighting; “Retro” low, blocky); decompiled 1.4.0.5 `LightingEngine` via community mirror — https://github.com/alicesavard/terarria1405/blob/master/Graphics/Light/LightingEngine.cs (4-state MinimapUpdate/ExportMetrics/Scan/Blur+Present pipeline, active area + 28 px inflation; unofficial decompile, not current source).
32. 80.lv, *Interview With the Developers of Dead Cells*, 2017-06-08 — https://80.lv/articles/interview-with-the-developers-of-dead-cells (backgrounds redrawn in normal maps for dynamic 3D-style lighting, not GI).

**Optimization / graphics techniques**

33. *GPU Zen 3: Rendering Techniques*, chapter “Diffuse Global Illumination” (ReSTIR GI/clipmap validation excerpts) — https://traverse.nl/assets/publications/gpu-zen-3-diffuse-global-illumination.pdf (validation of history samples using relative contribution difference, sample-count scaling, rejection heuristics).
34. Johannes Kopf, Michael F. Cohen, Dani Lischinski, Matt Uyttendaele, *Joint Bilateral Upsampling*, ACM TOG / SIGGRAPH 2007 — https://johanneskopf.de/publications/jbu/ (low-res solution upsampled with spatial kernel + range kernel from high-res guidance; output-size cost).
35. Inigo Quilez, *Soft shadows in raymarched SDFs* — https://iquilezles.org/articles/rmshadows/ ; Ryan Kaplan, *Ray Marching Soft Shadows in 2D*, 2020-09-23 — https://www.rykap.com/2020/09/23/distance-fields/ ; Ronja, *2D SDF Shadows*, 2018-12-01 — https://www.ronja-tutorials.com/post/037-2d-shadows/ (h/t penumbra estimates; banding, jitter/grain, not physically exact penumbra).
36. Jelly48, *When the GPU Is 99% Overhead: WebGPU Dispatch Costs*, 2026-06-10 — https://jelly48.com/blog/webgpu-dispatch-overhead (Apple M3 native wgpu, full GPU completion timing; 23→550 dispatches: 1.96→8.15 ms, ~12 µs/dispatch, 1.7 ms fixed).
37. *Measuring and Reducing WebGPU Dispatch Overhead for LLM Inference*, arXiv:2608.08730, 2026-08-11 — https://arxiv.org/html/2608.08730v2 (24–36 µs per dispatch sequential Vulkan/Metal; 876→564 dispatches improves throughput 53% at batch size 1; different workload, direction-only evidence).
38. MDN, *GPUSupportedLimits*, updated 2026-11-02 — https://developer.mozilla.org/en-US/docs/Web/API/GPUSupportedLimits ; W3C WebGPU spec, 2026-11-16 — https://www.w3.org/TR/webgpu/ (16,384 B default workgroup storage; 256 invocations/workgroup; 4 storage textures/stage; 16 sampled textures/stage; 65,535 workgroups/dimension).
39. gpuweb discussion #4122, *Does it worth to use f16 instead of f32?*, 2023-05 — https://github.com/gpuweb/gpuweb/discussions/4122 (f16 halves memory traffic, optional feature, may improve register pressure/ALU rate).
40. TypeGPU, *@typegpu/sdf* documentation (accessed 2026-12-25) — https://docs.swmansion.com/TypeGPU/ecosystem/typegpu-sdf/ (Jump Flooding via `createJumpFlood`, SDF helpers; used for drawn-image → radiance cascades).
41. Radiance Cascades playground, *Disable Mips / Non-Linear Accumulation / Reduce Demand (Calculate over 2 frames)* (accessed 2026-12-25) — https://radiance-cascades.com/ (example of optional two-frame demand reduction).
