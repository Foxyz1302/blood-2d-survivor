# Modding design notes (2026-12-29)

**Status:** current design proposal — speculative, not scheduled or implemented. Blood pin at time of writing: 0.0.26.

Detailed evidence, code citations and URL indexes live in the external research library
`/mnt/torrents/Projects/blood/research-2026-12-28/reports/` (see its `README.md`):
`moddable-game-designs.md`, `blood-wasm-modding-feasibility.md`, `novel-modding-architectures.md`,
`bitey-datadriven-audit.md`, `deep-blood-tools.md`, `bandage-and-gaps.md`.

## The core trade-off (plain language)

The more a mod is allowed to change, the more the game itself must be built around a
fixed contract, and the more easily updates break mods. No surveyed approach escapes
this; successful games move the API boundary *down* to a large catalog of orthogonal,
composable primitives and make that boundary typed, versioned and lifecycle-safe.

Three rungs:

1. **Data mods** — mods fill in content tables (layers, enemies, hazards, palettes,
   numbers); the game owns all rules. Stable across updates, cheap, but no new mechanics.
2. **Logic mods through an official API** — the game emits named events and accepts
   named commands (`on_tick`, `on_tile_break`, `spawn`, `set_tile`, `add_emissive`).
   The game must be written to route through that contract, and mods can only change
   what the contract exposes. This is the real cost of a mod API.
3. **Patch/inject mods** — mods rewrite the game's own code at runtime (RoR2's
   BepInEx + Harmony). Anything is possible, including total conversions, but every
   game update can break mods. Blood has no .NET IL/JIT/reflection, so this is not
   available off the shelf.

Data-driven alone does **not** equal modding: Bitey's "mods" are asset-override
folders (`mods://`, last-layer-wins), with no manifest, load order, scripting VM,
sandbox or gameplay extension. All behavior is compiled Blood.

## Verified facts about modding in Blood 0.0.26

- **No built-in WASM host**: no `pkg/wasm`, no `std.wasm`, no wasmtime/wasm3/WAMR
  binding. Upstream `docs/guide/ffi.md` covers *emitting* wasm, not hosting it.
- **Runtime WASM is feasible but self-built** (measured by compiling/running on 0.0.26):
  C FFI to wasm3 (MIT, C99) loaded a Blood-compiled `.wasm` cdylib mod (388 KB,
  ~0.85 ms); pure-Blood `evacchi/bloody-wasm` loaded the same module with
  `env.host_tick` bound (353 KB, ~1.12 ms, no fuel metering, 4 GiB memory cap).
  Extism offers manifests, capability grants, fuel and wall-clock timeout via C FFI,
  but its "hot reload" is instantiate-new/free-old and wall-clock timeout is
  non-deterministic. A Blood cdylib mod is ~2.7–2.9 KB MVP + 17 memory pages (~1 MiB)
  and exports `memory`, `blood_alloc`, `blood_free`, `__wasm_call_ctors` + `@export`s.
- **First-party `pkg/lua`** ships in v0.0.26: pure Blood, `caps: []`, zero FFI,
  step/depth/memory limits, deterministic `Vm.set_seed`, `lua.Host` callback service,
  and builds to a 455 KB zero-FFI wasm module. Good for orchestration/scripted logic;
  not a per-frame entity-simulation engine or a total-conversion host.
- **Blood's `needs`/`provide`/`caps`** are compile-time service injection and package
  authority gating, *not* a sandbox for untrusted mods (compiler guide notes `caps`
  doesn't limit caller-passed access).
- **Our stack's constraints for any mod host**: 56 MiB `albedo`+`occ` world textures
  vs guest memory caps, Box2D 3.2 generational handles and full-world rebuild on
  collision-class tile edits, byte-exact 256-byte uniform layout and 32 px cell
  alignment, and `web/build.sh` syncing shared core to wasm means two separate mod
  hosts (native + JS WebAssembly.instantiate) if web mods are required.

## If/when we do it: chosen direction

**OpenRA/Factorio-shaped two-tier over our existing ECS**, without building a WASM
host:

- **Tier 1 (data, primary):** typed JSON prototypes (`Catalog<T>` /
  `Drafts.resolved` inheritance + deep merge + `abstract`, JSON-path patch ops,
  namespaced IDs, namespaced asset overrides). OpenRA gets conversion-scale mods
  (Dune 2000 in-repo, Red Alert 2 community conversion) from hundreds of composable
  MiniYaml traits + `RequiresCondition` expressions over a stable engine — genuinely
  new *traits* still need compiled code. Factorio uses staged settings/data/control
  lifecycles, ordered merge rounds (`-updates`/`-final-fixes`), once-only migrations,
  and `LuaRandomGenerator` per-generator deterministic PRNGs.
- **Tier 2 (narrow logic hooks, optional later):** fixed versioned hook ABI over
  read-only snapshots + a deterministic command queue draining into existing
  `set_tile_live` / `add_emissive` / `move_emissive` / spawn primitives, fuel-bounded
  `pkg/lua` or hostless WASM, per-mod PRNG streams and save state.
- **Tier 3 (full plugins / runtime patching):** deferred; version-pinned and
  experimental if ever offered. Skip WASM Component Model/WIT and Extism until a
  large stable host API actually exists; ABI versioning doesn't help before then.

## Cheap insurance to do as the game grows (no mod system required yet)

- `schema_version` and `game_api_version` on every JSON root; `gen_version` in saves
  (already in `docs/notes/archive/2026-12-25-world-arch.md`).
- Namespaced string IDs and `Catalog<T>` inheritance (`LayerDef`, `EnemyDef`,
  `HazardDef`) when `world-arch.md` phase 5 starts.
- Generational entity IDs in `src/ecs.blood` — current free-list reuse is unsafe for
  persisted references.
- Named PRNG streams (deterministic across native/wasm and replays).
- Internal `GameEvent` / `GameCommand` enums so simulation can later be routed
  through hooks without a rewrite.
- `mod.json` manifest with dependencies, topological load order and provenance;
  save migrations; golden-tick / save-load determinism tests.

## Verified vs unverified

- **Verified**: Blood 0.0.26 has no WASM host; wasm3 and `evacchi/bloody-wasm` loaded
  a Blood cdylib; `pkg/lua` exists first-party; Bitey's mod layers are asset overrides
  only; OpenRA/Factorio lifecycle details; API trade-off holds across all surveyed
  designs (RimWorld, Skyrim, RoR2, Factorio, Starbound, tModLoader, Luanti, Noita).
- **Unverified / speculation**: whether ECS query-schema/behavior-tree composition
  can carry a conversion-scale game without any script/plugin layer (no documented
  example); performance of our exact world under a Lua or WASM host; long-term
  feasibility of a stable hook ABI for a pre-alpha game.
