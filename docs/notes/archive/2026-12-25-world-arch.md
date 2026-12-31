# World architecture: units, streaming, destruction, layers

**Status:** superseded — consolidated into `../2026-12-29-world-plan.md`. Archived; text below preserved.

Proposal for the Blood 2D Survivor POC. Baseline: fixed 128×56 tiles at 32 px, Box2D metres via `SCALE=50`, whole-world textures and radiance sweep, light cells at 8–16 px.

## 1. Units and coordinate system

**Take this: 1 unit = 1 nominal metre = 1 tile, 32 render pixels per unit, x right, y up.** Gameplay, worldgen, AI, physics, lighting logic and saves work in units and y-up; only the renderer/GPU and UI use pixels/texels. PPU is 32 and tiles, chunks and Box2D coordinates are integer-friendly.

| Model | Tile | Trade-off |
|---|---|---|
| **Tile = 1 u, 32 px/u** | 1 u | No unit conversions; PPU 32; rooms 6–14 u. One-time rebase and retune. |
| 1 m = 1 u, 50 px/u (current) | 0.64 u | Keeps physics numbers, but tiles, chunks, light cells and save keys become fractional. |
| 1 m = 1 u, 16 px/u | 2 u | ~2.1-u player, but even-sized tiles and half the PPU; no architectural gain. |
| Pixel world | 32 px | Direct for art; f32 collapses at scale and Box2D still needs conversion. |

The metre is nominal (Box2D/Unity ergonomics), not realism. The current player is 22×34 px = 0.69×1.06 tiles; keep that proportion. Rebase from 50 px/m to 32 px/u by dividing lengths and sizes by 32, multiplying speeds, gravity and jump velocities by 50/32 and flipping y once: player half-extents 0.344×0.531 u, run 8.125 u/s, jump 12.5–19.375 u/s, gravity −46.875 u/s², view width 40 u, light cells 0.25/0.5 u (8/16 px). Put these in a units/tuning module. If the fiction later needs a 1.8-u hero, scale content — never add another unit layer.

**API boundaries**

- **Gameplay/worldgen/AI/physics/saves:** y-up units, one `WorldPos`/`Vec2` meaning. No `_px` variables outside rendering.
- **Identity and storage:** integers only. `ChunkKey { world_id: u32, layer_id: u16, cx: i32, cy: i32 }`, chunk-local tiles `(lx, ly)` in 0..15, 64-bit seeds. Global tile = `(layer, cx*16+lx, cy*16+ly)`; never a float-keyed map.
- **Renderer/GPU:** converts window-local units to pixels (`×32`) or light-cell indices before uniforms; WGSL never sees absolute world coordinates. The camera converts screen input to units before gameplay.
- **Lighting:** cells 0.25/0.5/1 u, world-anchored by snapping window origins to 16-u chunks; logic uses units and radii, GPU uses cell indices.

**Precision.** f32 ulp at 1,000,000 u is 0.0625 u (2 px), so infinite worlds cannot use absolute f32 positions.

- Persistent location: layer + integer chunk + local offset (f64 absolute only for bookkeeping).
- Active simulation: `world − sim_origin`, chunk-aligned; keep Box2D bodies within ~±160 u and rebase when the player is more than ~128 u from the origin.
- Render/lighting: `world − window_origin`, also chunk-aligned and never sent to the GPU. Whole-chunk origins make rebasing exact.
- Never persist a `b2BodyId`; map stable entity IDs to active body handles.

## 2. World representation, streaming, persistence

**Chunks.** 16×16 tiles (16 u, 512 px). A loaded chunk holds dense tiles, metadata and sparse entity/emissive lists. Bounded layers report "outside" past their bounds; infinite layers generate on demand.

**Active window first.** An 8×4-chunk window (128×64 u, 4096×2048 px) is close to today's GPU footprint. It is the render, lighting and initial physics window. It slides by whole chunks when the camera leaves an inner safe rectangle; scene textures, views and light grids are window-local.

- **Rendering:** keep one albedo and one occluder window texture initially. Scroll by GPU-copying the overlap and uploading only the entering chunk strip. A full re-upload is a correctness fallback, not the finish line: two 4096×2048 RGBA textures are ~67 MB and hitch on phones. Per-chunk textures wait for memory measurements.
- **Lighting:** sweep the active window, not the world. Presets become 128×64, 256×128 and 512×256 cells (the largest is about today's 512×224-class). Keep at least useful light reach (~20 u) between view and window edge so the sweep boundary is never visible. Chunk-aligned origins keep cells globally aligned. No per-chunk lightmaps or seam blending now; layer palettes replace hardcoded uniforms.
- **Physics:** load static colliders only for chunks near the window plus one chunk margin: greedy rectangles/platform strips within each chunk, never merged across seams. Destroy them on unload; a tile edit rebuilds only that chunk's colliders. One Box2D world rebased around the player, dynamic bodies near the player only. The current `build_physics` full-world rebuild must go.
- **Determinism:** `generate_chunk(layer_def, layer_seed, cx, cy)` is pure; no shared sequential RNG. Multi-chunk rooms, shafts and gates come from coarse feature cells (e.g. 64×64 u); each chunk stamps overlapping features, so order never matters. Initially generate the existing 22-room world once as a bounded layer and slice it into chunks — streaming lands before the new generator.
- **Persistence:** save seed, layer/config hash, `gen_version`, player anchor and per-layer diffs from the procedural baseline (unmodified chunks store nothing). Diffs are RLE rows or sparse tile edits, or a full modified-chunk snapshot when smaller; replay after base regeneration. Autosave dirty chunks on unload and at checkpoints. A `gen_version` mismatch must migrate or reject.
- **Loading:** base chunk → apply diff → build tiles, colliders, emissives, hazards, spawns. LRU cache; pin modified chunks until saved. Generate near chunks synchronously first; background generation is an optimization.

## 3. Destructible geometry

| Option | Box2D fit | Lighting / LOS | Scale and edits | Verdict |
|---|---|---|---|---|
| **Tile blocks** | Greedy rects per chunk; rebuild one chunk | Cells divide a 1-u tile; LOS stays a 32-px DDA | Cheap RLE edits, exact identity; blocky, slopes need special tiles | **Build first** |
| Marching squares | Per-chunk chains/polygons; shared border samples, ghost vertices | Solidity per light cell; LOS moves to finer occupancy/SDF raycast (≈4× steps at 0.25 u) | Smooth craters/slopes; more cells, seam rules, collision tuning | Timeboxed spike only |
| SDF / pixels | Tiny noisy edges; expensive and jittery | Still needs a solidity grid | Arbitrary holes; worst edit/save/perf cost | Reject for v1 |
| Hybrid | Two collider models | Fine via a common solidity grid | Best visuals, highest authoring/bug cost | Defer behind interface |

**Build destructible 32-px tiles first.** Add 16-px subtiles only if craters feel too coarse. Hide terrain behind a small chunk interface: solidity query, rasterize albedo/occ, build colliders, apply edit. Tiles satisfy lighting directly; a later marching-squares layer can supply occupancy at light-cell resolution without changing the sweep. A 0.5-u field is only 32×32 cells per chunk plus a shared border, but it changes collision, LOS and seams at once.

**Edit pipeline:** raycast → edit chunk overlay → mark the render tile, its 2×2/4×4 light cells, chunk collider and save diff dirty → upload only those rects. Track emissives per chunk/window; never repaint all lights. `set_tile_live` rebuilds one chunk and keeps player velocity. Smooth terrain later swaps only the edit and collider backend.

## 4. Layers, biomes, data-driven configs

A layer is the unit of biome and descent, inspired by vertical worlds where each band changes ecology, danger and light. **A palette swap is not a layer: ship a different generator and hazard.**

| Layer | Generation | Hazard / interaction | Lighting palette |
|---|---|---|---|
| 0 Surface Ruins (first) | Current rooms/corridors + platforms | Crates, basic combat; no ambient hazard | Warm amber key, cool shade |
| 1 Fungal Hollow (first slice) | Terraced multi-level caves, trunks, large rooms | Spore clouds (damage-over-time volumes), breakable/bouncy caps | Teal-green bioluminescence, low ambient |
| 2 Drowned Vaults (later) | Noise caverns + basins | Water: drag/buoyancy, currents | Cyan-violet, dark ambient |
| 3 Windward Shafts (later) | Tall shafts, sparse ledges | Updrafts, falling debris | Cold white, ember accents |
| 4 Abyssal Core (later) | Sparse mega-caverns, ruin blocks | Darkness/heat pressure | Near-black, red-orange emissives |

**Config.** One `LayerDef` per layer/biome: generator kind/params, lighting palette (ambient, key, scatter/tint, emissive tint/cycle, exposure), hazards, tileset, spawn/loot tables, gate/audio IDs. Generator and hazard kinds are code enums; numbers, colours and tables are validated JSON under `assets/layers/`. Sub-biome tables selected by low-frequency noise are a later refinement.

```text
layer_seed   = hash64(world_seed, world_variant, layer_id, gen_version)
feature_seed = hash64(layer_seed, coarse_cx, coarse_cy, feature_slot)
chunk_seed   = hash64(layer_seed, cx, cy)
```

**Transitions and worlds.** Layers are separate chunk planes. A gate chunk sits deterministically near each entry (later gates from coarse feature cells). Entering saves the source position, loads the target layer, spawns at its paired gate, rebases origins and swaps palette/hazards/spawns. Start with adjacent-layer descent; add backtracking if needed. Alternate worlds use a new `world_id`/seed namespace, save and active window, with the same machinery.

## 5. Phased roadmap from the current POC

| Phase | Work | Effort | Risk / done gate |
|---|---|---|---|
| 0. Units and naming | Units module, y-up, PPU 32, retune; remove `SCALE`/`to_m`/`to_px` from gameplay; direct Box2D units. | 1–2 d | Camera/aim/jump regressions. Gate: visual parity; no raw 32/50 outside units/render. |
| 1. Bounded chunks + active window | Wrap old generator in a chunk store; 8×4 window; window-local GPU/light coords; copy-scroll + strip upload; window sweep at three presets. | 3–5 d | Recenter hitch, shader coordinates, phone memory. Gate: traverse the old world in every direction, no visible seams, measured shift cost. |
| 2. Chunk physics + edit plumbing | Per-chunk greedy colliders; one-chunk rebuild on edit; chunk dirty pixel/cell uploads; window emissive list. Remove global rebuild/all-light repaint. | 1–2 d | Handle lifetime, seam contacts. Gate: edit at chunk seams while moving; cost independent of world size. |
| 3. Tile destruction gameplay | Tile health/material/drop, hit raycast, persisted edit overlay, one edit primitive. | 1–2 d | Base-building scope creep. Gate: destroy → unload → reload reproduces it. |
| 4. Infinite generator + save diffs | Pure chunk generator, coarse features, gates, RLE/sparse diffs, save/load, `gen_version`; order-independence tests. | 3–5 d | Cross-chunk rooms/gates, generator quality. Gate: infinite walk, deterministic replay, edits survive reload. |
| 5. Layers vertical slice | `LayerDef` data/validation, palette uniforms, gate transition, layer 1 generator and spore hazard. | 3–5 d | Content explosion or reskinned layers. Gate: descend 0→1; generator, hazard and light all change; save/reload. |
| 6. Optional marching-squares spike | One layer, 0.5-u field, chunk chains, light-cell occupancy, finer LOS; timeboxed go/no-go. | 3–5 d | Seams, collider snag/jitter, LOS cost. Skip unless tiles block the design. |

Roughly **12–21 developer-days** through phase 5 for a two-layer vertical slice; Blood/WebGPU uncertainties dominate, and extra layers add ~2–4 d each once the framework exists.

Order matters: finish units, window streaming and per-chunk physics before authoring layers or destruction, or every feature inherits the fixed-world assumptions. Attack the window scroll upload, shader/camera coordinates and Box2D lifetime first — not marching squares.
