# Bounce / GI for dynamic Blood 2D lighting — options & recommendation

**Status:** historical — 2026-12-25 research; bounce shipped instead as temporal albedo bounce/coupling (`../2026-12-29-flash-bounce.md`), not a second sweep. Archived; text below preserved.

**Bottom line:** ship **A, an optional sequential one-bounce sweep**, at **256×112** (bounce with 8 dirs, direct 8 or 16). It should land at **~5–6 ms** on the GTX 1080, inside the ~8 ms budget. A full second sweep at **512×224** does not fit; keep 512×224 as direct-only (or coarse bounce at 128×56). Do **not** build Radiance Cascades/HRC for this feature: high implementation cost, more memory, artifacts, and published HRC does not give reflective wall bounce for free. Use ambient/irradiance blur as the fallback.

*Caveat:* `src/passes.blood` currently declares `LIGHT_W=1024, LIGHT_H=448, DIRS=16`; confirm the live preset constants. Numbers below are interpolations of the 2026-12-25 audit (512×218 / 256×109, C1+DDA+early-out); they are planning estimates, not new measurements. The audit's `run_window` time excludes GPU completion — verify with GPU timestamps.

## A. Two-pass (N-pass) bounce sweep — recommended

### Why it fits the existing sweep
`sweep.wgsl` already has the key property: `bin_average()` averages **incoming** state before multiplying by local transmission. At a solid wall cell, outgoing state stays zero (transmission 0), so the cell blocks light, **but its saved bin averages still contain the incident radiance arriving from each bin**. A second sweep can therefore treat the wall as a secondary, isotropic emitter derived from the first sweep's saved bins — no extra ray march needed.

- Bin directions: `0:+x+y, 1:+x-y, 2:+y-x, 3:+y+x, 4:-x-y, 5:-x+y, 6:-y+x, 7:-y-x`.
- Add a light-resolution `wallMat` (RGBA16F, rebuilt only when walls/albedo change): RGB = average solid-cell albedo; A = `solid ? 1 + openMask : 0`, mask bits `L=1,R=2,U=4,D=8` (same center-sampling solid rule as `material.wgsl`). New `wallmat.wgsl` binding scene albedo + occ.
- Add `bouncesrc.wgsl` (one thread per light cell) reading the direct sweep's state pair + `wallMat`, writing a light-res RGBA16F source map `bounceSrc`: open cells `(0,0,0,1)`, interior solid `(0,0,0,0)`, wall cells `(reflectedRGB,0)`.

```wgsl
// saved(p,b, directDirs): same parity rule as project.wgsl
// step = vertical(b) ? (rev(b)? lh-1-p.y : p.y)
//                    : (rev(b)? lw-1-p.x : p.x)
// tex  = (step & 1)==0 ? directStateB : directStateA
// return textureLoad(tex, vec2i(p.x, bins*(directDirs+1) + b*lh + p.y), 0).rgb

face(a,b) = 0.5 * (a + b);
// Lambertian 2D cosine integral over a 90° face hemisphere is ~sqrt(2);
// with 1/pi BRDF -> ~0.45. Tune bounceGain at art level.
if (!solid(p)) return vec4f(0,0,0,1);
if (mask == 0) return vec4f(0,0,0,0);
var r = vec3f(0);
if (mask & 1) r += face(saved(p,0), saved(p,1)); // left neighbor open: +x bins hit wall's left face
if (mask & 2) r += face(saved(p,4), saved(p,5)); // right
if (mask & 4) r += face(saved(p,2), saved(p,3)); // up
if (mask & 8) r += face(saved(p,6), saved(p,7)); // down
return vec4f(min(albedo(p) * r * 0.45 * bounceGain, vec3f(clampMax)), 0);
```

- Run bounce sweep with the **unchanged** `sweep.wgsl`, binding `bounceSrc` as `t1`, setting `emission_scale=1.0` for this pass (direct material uses 2.2), and `dirs_per_bin` to the bounce dirs. A=1 open cells transmit; A=0 wall cells emit `bounceSrc.rgb` isotropically and block. Running N sweeps simply repeats the wall-source extraction; one extra sweep is the sweet spot.

### Dispatch order, textures, bindings
```
material (occ -> mat, every frame)
direct sweep (mat, state A/B ping-pong)
bouncesrc (direct state A/B + wallMat -> bounceSrc)
project direct (direct state A/B + occ -> radA)
bounce sweep (bounceSrc, REUSE state A/B)   // after all reads of direct state
project bounce (bounce state A/B + occ -> radB)
merge (radA + radB, preserve A=vis) -> visblur -> composite
```

- **No extra bind-group layout entries are required** with sequential state reuse: every new pass fits the existing 3 sampled textures + uniform + 1 storage RGBA16F layout. You do need extra **bind groups, shader modules/pipelines, and textures** (`wallMat`, `bounceSrc`, bounce radiance/merge; roughly 4 light-res RGBA16F textures = ~0.9 MB at 256×112, ~3.5 MB at 512×224). Reusing state slots 2/3 avoids an extra 4–15 MB state pair. Keeping a separate bounce state pair (or a half-res bounce grid) is simpler in scheduling but adds those textures and needs a separate `dirs`/`state_rows` layout.
- Update `Passes.reload`, native context setup, and `web/` pipeline/bind setup for the extra shaders; fix the existing `passes.blood` slope/weight table overflow (audit §7.2) before switching `dirs_per_bin` per pass. `bouncesrc` reads direct state with direct `state_rows`; bounce sweep/project must use bounce `dirs_per_bin`.
- **Player/occluders:** leave the player out of the sweep, exactly as direct lighting does. Both `project` passes apply the same player gain/blocking and wall visibility; `composite` keeps its overlay. Bounce can leak through the player's cell in the sweep because the player is not in `material` (same limitation as direct) — acceptable initially; optionally mask bounce near the player later.
- **Dynamic world:** run `material` every frame (moving lamps/fruit emission), keep albedo/occ uploads gated by dirty flags, and rebuild `wallMat` only when wall geometry/albedo changes. If destructibles change `occ`, `wallMat` and the project DDA visibility follow automatically. Current DDA visibility assumes 32 px tile-aligned occluders; keep destructible occluders tile-aligned or replace visibility stepping.
- **Quality/limits:** colored diffuse bounce, room fill, and soft occlusion around corners; no specular/caustics; axis-aligned tile faces only, corner cells sum open faces (possible corner leak), and thin sub-cell walls leak. Clamp `bounceSrc`; start `bounceGain≈0.5–1.0` and keep albedo <1. A third pass adds ~one sweep for little perceptual gain — skip it.

### Rough GTX 1080 cost (interpolated audit proxies)
| Mode | Direct-only | + one-bounce | @ ~8 ms |
|---|---:|---:|---|
| 256×112, d8 | ~3.3 ms | **~5.0–5.5 ms** (same-res, d8) | fits |
| 256×112, d16 | ~3.8 ms | **~5.7–6.3 ms** (bounce d8) | fits |
| 512×224, d8 | ~6.5 ms | ~11–12 ms (same-res) | no; 128×56 bounce ~+0.7–0.9 ms → ~7.2–7.5 ms |
| 512×224, d16 | ~10 ms | ~18–19 ms | no (direct already over) |

This excludes per-frame dynamic material (~+0.1–0.3 ms) and roughly +0.3–0.5 ms for `bouncesrc`, second `project`, and merge. A second sweep also doubles the sweep dispatch count (the `W+H` sequential dispatches per sweep): batch dispatches (audit §2) and cache bind groups on web.

## B. True 2D Radiance Cascades / Holographic Radiance Cascades

- **Requirements:** replace the sweep transport with a probe hierarchy: probe spacing grows ~2ⁿ (standard 2D RC quarters probes per level; HRC halves them along one axis per quadrant), angular samples per probe grow 2× per HRC level (4× in standard 2D RC), and intervals cover `[0,1]`, `[1,4]`, `[4,16]`… light cells (~4× distance per level). Work per level is roughly constant, so total is O(W·H·levels). Typically **5–6 levels** cover 512 cells (full HRC uses `log₂(width)≈9`). Needs occupancy/emission grid + DDA, 4 quadrants (HRC), `T` acceleration layers merged up, `R` layers merged down, and final cross-blur. Published HRC computes one-shot **irradiance/fluence from emitters**; diffuse wall reflection still needs albedo/normals and another transport/iteration, so bounce is not included for free.
- **Memory/cost:** HRC paper reports 0.55 ms (256²), 1.85 ms (512²), 7.67 ms (1024²) on an RTX 3080 Laptop, single-shot without reflectance/denoise; GTX 1080 is roughly 1.5–2× slower. Planning for our RGB + bounce + fixed 5-binding executor: ~1–3 ms at 256×112, ~3–7 ms at 512×224 if well tuned, plus multiple passes/textures. Memory is O(N·W·H): roughly 5–10 MiB at 256×112 and 20–40 MiB at 512×224 for `T` layers (TypeGPU: 512² ≈38 MiB scalar; RGB larger). It needs extra storage passes and likely more sampled bindings than the fixed layout allows.
- **Artifacts:** halo/ringing around small lights, HRC checkerboard/moiré, light leaks through thin occluders, over-blur, and popping/flicker as moving lights/walls change ray coverage. Canonical HRC is deterministic/noiseless, so it needs no stochastic denoise; but temporal filtering/reprojection for flicker conflicts with destructibles/moving worlds. World-grid HRC avoids screen-space reprojection/denoise, at fixed world cost; view-local RC would be cheaper per frame but needs denoise/history and flickers under camera/destruction.
- **Verdict:** only worth it if replacing the sweep wholesale and directional GI becomes a core feature. High WGSL/executor complexity; not justified for adding bounce now.

## C. Cheaper approximations — when they are enough

1. **Ambient + low-res radiance blur (do it as fallback):** blur the direct radiance/saved bins spatially at light resolution, mask walls, add `alb * bounceGain * blurredRGB` in project/composite. ~0.1–0.2 ms, no extra sweep; lifts shadows with lamp tint but leaks through walls and lacks directional wall occlusion. Enough for moody scenes where glow/fill is the goal.
2. **Irradiance diffusion:** 4–8 Jacobi blur passes on the 256×112 grid over open cells, injecting direct irradiance and wall-adjacent samples. ~0.2–0.4 ms; soft room fill, no accurate bounce shadows or wall colors. Good interim if second-sweep budget is tight.
3. **Few-light analytic bounce:** for the 3–8 dominant lamps/fruit, trace one tile-DDA ray to the nearest wall and add a small colored point fill at the hit point. ~0.05–0.1 ms; captures the important lamp-spill moments, ignores distributed emissives and needs nearest-light selection to avoid popping.
4. **Screen-space blur/SSGI-lite:** not recommended here — view-dependent, leaks across walls, costs full-res; existing bloom already covers glow.

## Recommendation & incremental plan

1. **Instrument first:** add GPU timestamps; measure dynamic-material baseline at 256×112 d8/d16 and 512×224 d8, and verify the live `LIGHT_W/H` constants.
2. **Prepare dynamic material + dirty split:** run `material.wgsl` every frame; separate emissive updates from albedo/occ changes; add cached `wallMat` prepass + shader reload/host plumbing. Add the ambient/blur fallback behind one `bounce_mode` knob.
3. **Ship one-bounce (A):** implement `wallmat.wgsl`, `bouncesrc.wgsl`, merge (reuse existing `sweep`/`project`), sequential state-slot reuse, fixed-layout bind groups. Start with **256×112, bounce 8 dirs**, `bounceGain≈0.5`. Gate merge order on all direct-state reads finishing before bounce overwrites slots 2/3.
4. **Presets:** bounce on = 256×112 direct d8/d16 + bounce d8 (~5–6 ms target); 512×224 = direct-only d8, with optional 128×56 coarse bounce; 512×224 d16 not viable at 8 ms. Confirm moving-fruit/destructible frames stay under budget with timestamps before enabling in higher tiers.
5. **Only if needed:** add coarse-grid bounce for 512×224, then evaluate multi-bounce/RC as a separate transport project. Ship the optional one-bounce path first.
