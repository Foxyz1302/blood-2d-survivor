# World expansion plan (plain-language consolidation, 2026-12-29)

**Status:** current design proposal — no world-streaming code written yet; consolidates archived `docs/notes/archive/2026-12-25-world-arch.md` and research reports.

Sources combined: `docs/notes/archive/2026-12-25-world-arch.md`,
`/mnt/torrents/Projects/blood/research-2026-12-28/reports/world-scale-architecture.md`,
`/mnt/torrents/Projects/blood/research-2026-12-28/reports/archive/tiles-vs-smooth-terrain.md`.

## Current state (measured)
- World is fixed `128×56` tiles (`4096×1792` px); `room_count` is clamped `1..24`
  in `src/worldgen.blood` (so `room_count: 222` does nothing), all rooms/corridors/
  lamps are placed from one sequential RNG, and both GPU world textures
  (`albedo`, `occ`) are 28 MiB each for that full fixed world. Lighting sweeps
  the entire fixed world every frame.
- Everything else (player capsule controller, bounce/flashlight, vision disk,
  props, sound) already works on this fixed world.

## What the research agrees on
1. **Generate on demand in chunks; never pregenerate a whole huge world.**
   4096×4096 tiles is only 16 MiB of tile IDs, but as RGBA8 world textures it is
   128 GiB and 16× past WebGPU's guaranteed 8192 px texture limit. Terraria
   pregenerates but caps at 8400×2400; Starbound, Noita, Core Keeper all stream
   reactively.
2. **We do not need per-tile draw calls or virtual textures for the base world.**
   The renderer is a fullscreen compute pipeline over world-anchored textures.
   "Draw only on-screen" means keeping a fixed **chunk-anchored GPU window** of
   `albedo`/`occ` and sweeping that window. The camera already culls the display
   pass to the view rectangle.
3. **Chunk unit:** 16×16 tiles (512×512 px), dense tile bytes + per-chunk
   emissive/spawn lists + greedy collider list. **GPU window:** 8×4 chunks
   (128×64 tiles = 4096×2048 px) — about today's texture footprint (64 MiB for
   two RGBA8 textures). Slide by whole chunks: copy the overlapping region on
   the GPU and upload only the entering chunk strips (8–16 MiB), not the full
   window.
4. **Lighting must move from whole-world sweep to window sweep, and the old
   "~20 u padding" is not enough.** With our attenuation a lamp 20 tiles outside
   the window still has ~41% radiance left (visible seam). Fix: a 2–4 light-cell
   ghost apron **plus boundary-condition seeding** at the window edges (inject
   incoming radiance/coarse world light from outside lamps into step 0), rather
   than making the window huge. Shipped games do the same (Terraria pads by 28
   tiles and rescans the visible region; Starbound pads by the lighting spread
   radius; Anchorfall uses a padded GI window with larger wall buffer).
5. **Generation must become pure per-chunk and order-independent.**
   `generate_chunk(layer_seed, cx, cy)` with positional hashing, world-space
   noise for caves/terrain, and coarse feature cells (e.g. 64×64 tiles) that
   each overlapping chunk deterministically stamps (so multi-chunk rooms/
   corridors/shafts don't depend on generation order). The existing rooms +
   corridors generator becomes a bounded pregenerated layer/structure ("Surface
   Ruins") rather than the whole world. Cave biome regions come from a separate
   natural chunk generator.
6. **Saves store only diffs.** Save `(seed, layer_id, gen_version, layer config
   hash)` plus sparse/RLE edits from the procedural baseline; unmodified chunks
   store nothing (Starbound pattern). Unload unmodified chunks with LRU; pin
   edited ones until saved.
7. **Physics per chunk.** Greedy-merge solid rectangles within each chunk only
   (never across chunk borders); keep a list of body IDs; add `b2DestroyBody`
   for localized rebuild of edited/unloaded chunks (measured ~8 µs vs 132 µs
   full rebuild). One Box2D world rebased around the player when travelling far
   (float precision).
8. **Layers are separate chunk planes.** `(layer_id, cx, cy)` plus a `LayerDef`
   (generator, hazards, palette/ambient, spawn/loot tables); deterministic gate
   chunks connect layers. The 5-layer descent (Surface Ruins → Fungal Hollow →
   Drowned Vaults → Windward Shafts → Abyssal Core) is the direction; a palette
   swap alone is not a layer, each layer needs its own generator + hazard.
9. **Keep 32 px tiles as authoritative** for logic/collision/lighting; smooth
   visual edges are a later albedo-only pass; marching squares/SDF only as a
   timeboxed spike if tiles block the look. Lighting needs the cell size to
   divide 32 px; current 8 px cells work with a 4096×2048 window (512×256 grid).

## What to do, in order (smallest steps that keep the game playable)
1. **Wrap the existing generator as a bounded chunk layer.** Add the chunk
   store/`ChunkKey`; slice the current 128×56 world into 16×16 chunks (plus
   extra rooms to fill an 8×4-chunk window). No new generator yet, so streaming
   can be validated against known-good rooms.
2. **Make the GPU window real.** Add `window_x0/y0` uniforms; resize `albedo`/
   `occ` to the 4096×2048 window; translate world→window in material, sweep,
   vision and composite; on recenter copy-scroll overlap + upload entering
   strips. Verify rendering/lighting matches the old full-world output at the
   same camera view.
3. **Window lighting boundary seeding.** Ghost apron 2–4 cells + boundary
   radiance from outside lamps (or a coarse wider light grid). Walk across the
   old room bounds and compare seams against the current full-world sweep.
4. **Chunk-local physics + edit path.** Per-chunk greedy colliders, `b2DestroyBody`
   binding, body-list tracking; edits rebuild only intersecting rects. Verify
   no snag at chunk seams.
5. **Pure chunk generator.** Replace sequential `worldgen.generate` with
   deterministic `generate_chunk(layer_seed, cx, cy)` + noise caves + coarse
   feature cells; re-embed current rooms/corridors as a bounded ruins layer or
   structures inside caves. Test: generate chunks in two opposite orders and
   assert byte-identical tiles.
6. **Layer planes + gates.** `LayerDef` data, deterministic gate chunks, layer
   transition, then the vertical slice of layers (new generator/hazard/palette
   each).
7. **Later/conditional:** shared-memory 16-column sweep (big dispatch win once
   windowed), virtual-texture page cache only if 64 MiB window is too large,
   visual-only edge smoothing, marching-squares spike.

## Exploration motivation (open design question)
On-demand generation means distant goals don't exist until visited, so a huge
Minecraft-like world gives little reason to travel. Working idea to research:
make the world **contain discoverable stories** — e.g. log/rumor at spawn
pointing to a distant lab with a known rough direction/distance, a map fragment
or signal/observer revealing a landmark, deterministic set-piece structures
(pre-generated POIs stamped into chunks), layer gates as descent goals, etc.
This is being researched separately; design goals: pull the player outward
(curiosity/rumor/map/waypoint), make journeys risky-but-rewarding, give each
layer/region a reason to cross it, and keep the procedural world compatible
with deterministic placement and chunk streaming.

## Exploration design findings (2026-12-29 research)
Full report: `/mnt/torrents/Projects/blood/research-2026-12-28/reports/procedural-exploration-fun.md`.
Key principle: on-demand generation only breaks goals chosen *during*
generation; shipped games decide important places at world level (seeded
grids/rings/arcs) and stamp them deterministically when chunks load. The
clue → goal → landmark → reward → next-clue loop is the exploration game;
noise is connective tissue.
- Evidence: Minecraft structure sets/explorer maps/strongholds; Valheim 64x64
  zone locations + Vegvisir stones; Subnautica handcrafted set-pieces chained
  by radio/PDA (abandoned procedural terrain for authored areas); Core Keeper
  fixed boss arcs (dynamically rolled scenes caused searching frustration).
- Rewards: SDT autonomy/competence, curiosity = information gap, avoid
  checklist collectibles; No Man's Sky launch = cosmetic variety collapses.
- Wayfinding: BotW three-scale landmarks (big/medium/small), Elden Ring
  earned map fragments + guidance, diegetic cues beat permanent HUD arrows.
- Proposed MVP for this project: bounded Layer 0 (~1280x256 tiles = 20x4
  coarse 64x64 cells, 16x16 chunks); every POI fits one coarse cell so
  `generate_chunk` stamps order-independently. Chain: Camp log → Relay tower
  (3-4 cells, first upgrade + reveals lab) → Far Lab (7-9 cells east, gate key
  + major upgrade + next log) → Layer Gate (3-4 cells west, needs key) → Layer 1;
  plus 2 optional secrets and one small procedural feature per coarse cell.
  Systems: pure site placement + `PoiTable`, 4 hand-authored ASCII templates
  (<=64x64 tiles) with emissive beacons/loot/log anchors, journal waypoint
  states (rumored → visited → resolved) + map pins/fog reveal, temporary edge
  arrow for selected waypoint, sound ping within ~2 cells, fast-travel
  waystone at main POIs. Bluntly avoid: infinite empty layers, pure random
  POI scatter, dynamically rolled unique goals, permanent breadcrumb arrows,
  fake non-interactive landmarks, palette-swap layers, token collectibles.
  Prerequisite: a minimal capability reward loop (2-3 flags like jump/hover,
  light radius, gate key) since the game currently has no combat/inventory.
