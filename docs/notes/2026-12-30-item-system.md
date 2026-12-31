# Item / Inventory / Crafting Foundation (M0–M2)

**Date:** 2026-12-30
**Worktree:** `exp-items` (branch `exp/items`, based on `main` @ `d04dd4a`)
**Scope:** Pure Blood data/logic foundation for items, inventory, and crafting.
No UI, rendering, worldgen, loot, or gameplay wiring. CDDA is the inspiration,
not a literal port.

## Files

- `src/item_defs.blood` — raw JSON DTOs, integer-unit runtime tables, lookups,
  loader/validator, structured diagnostics.
- `src/inventory.blood` — item instance pool, worn/wielded/hands slots, nested
  container pockets, insert/transfer/equip/ground operations, weight/capacity/
  encumbrance queries, tool lookup.
- `src/crafting.blood` — known recipe set, recipe planning/matching, missing
  requirement diagnostics, atomic instant crafting.
- `src/item_defs_tests.blood` (11 tests) — real data load, ID rules, invalid
  JSON/fields/refs/numbers/pockets/recipes/cross-refs.
- `src/inventory_tests.blood` (10 tests) — stacks, capacity boundaries,
  rigid/non-rigid volume, opening/length/tag restrictions, nesting/cycles,
  equip/wield, split/merge/transfer, pickup/drop, tool lookup, error paths.
- `src/crafting_tests.blood` (7 tests) — known/blueprint/craft-known modes,
  tag substitution (branch vs stick), tool thresholds/wear/reuse, batch,
  missing diagnostics, non-consuming inputs, atomic output failures, custom
  fixture diagnostics, deterministic planning.
- `assets/items/tags.json`, `qualities.json`, `materials.json`, `items.json`,
  `recipes.json` — committed sample cave-survival content.

## Units and ID conventions

- Integers only: weight in grams (`weight_g`), volume in millilitres
  (`volume_ml`), length in millimetres (`length_mm`), time in 60 Hz ticks
  (`time_ticks`; `TICKS_PER_SECOND = 60`). Runtime does no unit conversion.
- Item and recipe IDs are namespaced `pack:snake_case` (`base:stone_axe`).
  Tags, tool qualities, pocket IDs, and materials are lowercase snake_case
  tokens (`stick`, `cut`, `main`, `wood`).
- All item fields describe **one unit**; a stack's weight/volume is unit ×
  count. Every JSON object uses `@std.Json(deny_unknown_fields)`.

## JSON schema (sample data: 20 items, 13 recipes, 25 tags, 8 qualities, 6 materials)

### Item fields (`items.json`)

Required: `id`, `name`, `weight_g > 0`, `volume_ml > 0`, `length_mm > 0`.
Optional/defaults: `description = ""`, `tags = []`, `materials = []` (must be
non-empty after validation), `max_stack = 1` (>1 means stackable),
`durability_max = 0` (0 = no wear), `charges_max = 0`, `wear_slots = []`
(`back`/`belt`/`body`), `qualities = []` (`{id, level}` with level 1..5),
`pockets = []`, `teaches_recipe` (recipe ID).

`pockets` entry: required `id` (token, unique per item), `max_volume_ml > 0`,
`max_weight_g > 0`, `max_item_length_mm > 0`; optional
`max_item_volume_ml = 0` (0 = no separate opening cap; if set must be <=
`max_volume_ml`), `rigid = false`, `watertight = false`,
`allowed_tags = []`, `denied_tags = []` (OR within a list; denied wins;
overlapping entries rejected).

Validation rules include: unique valid IDs; known vocabulary refs; stackable
items cannot have durability/charges/wear slots/qualities/pockets/teaches;
positive dimensions; max_stack >= 1; quality levels 1..5 and unique per item;
valid wear slots; pocket numeric bounds and tag refs; `teaches_recipe` exists.

### Recipe fields (`recipes.json`)

Required: `id`, `outputs` (non-empty array of `{item, count=1}`),
`inputs` (non-empty array of groups), `time_ticks > 0`.
Optional/defaults: `tools = []`, `known = "start"` (`start` | `blueprint` |
`craft`).

- `inputs`: outer array = AND groups; each group = OR alternatives. An
  alternative sets exactly one of `item` or `tag`, plus `count = 1` (>0) and
  `consume = true`. Each group must have at least one alternative with at least
  one matching item in the data; two input groups may not overlap on a candidate
  item.
- `tools`: outer array = AND groups; each group = OR alternatives
  `{quality, level=1, wear=0}`. Each group must have at least one item provider
  with the quality at >= level and enough `durability_max` (or
  `durability_max == 0`). A single item may satisfy multiple tool groups; its
  wear adds per group and is multiplied by batch.
- Output count must not exceed the output item's `max_stack`; count > 0.
  Recipe `base:make_stone_axe` is `known: "blueprint"`;
  `base:stone_axe_blueprint` has `teaches_recipe` pointing at it.

### Loader/error API (`item_defs`)

- `load_item_data(dir) -> ItemData fails { DataError }`,
  `load_item_data_default()`, `decode_item_data(tags, qualities, materials,
  items, recipes) -> ItemData fails { DataError }`.
- `ItemData` holds `tags`, `qualities`, `materials`, `items`, `recipes` plus
  `item_index`, `recipe_index`, `tag_index`, `quality_index`, `material_index`.
- `ItemDef` helpers: `is_stackable`, `is_container`, `is_wearable`, `has_tag`,
  `has_material`, `quality_level`, `pocket_index`, `can_wear_slot`.
- `DataError` has `diagnostics: Vec<DataDiagnostic>` where each diagnostic
  carries `kind` (`Io`/`Json`/`Schema`), `file`, `path`, `message`;
  `format()`, `has_kind()`, `contains()`.

## Inventory model (`inventory`)

- `ItemInstance`: `def: u32`, `count`, `durability`, `charges`,
  `pocket_contents: Vec<Vec<u32>>` (one item-ID list per pocket def), `loc`,
  `alive`. IDs are pool indices and are never reused in-session.
- `ItemLoc`: `Ground`, `Back`, `Belt`, `Body`, `Wielded`, `Hands`, or
  `Pocket(owner, pocket)`. `Inventory` stores the flat pool plus `back`, `belt`,
  `body`, `wielded: Option<u32>`, `hands: Vec<u32>`, `ground: Vec<u32>`,
  `carry_capacity_g`, and `max_pickup_ratio_permille`.
- Built-in hands pocket: 750 mL, 1500 g, 750 mL per-item volume, 350 mm max
  item length. Default carry capacity 15,000 g; pickup hard cap defaults to
  2× capacity (configurable via fields).
- Effective metrics (recursive, cycle-free):
  - weight = unit weight × count + all nested contents' effective weights
    (no weight reduction);
  - volume = unit volume × count + contents of non-rigid pockets only (rigid
    pocket contents do not inflate the outer item);
  - length = max(base length, nested effective lengths).
- Insertion checks return specific `InvError` variants: invalid target/pocket,
  denied/not-allowed tags, per-unit opening volume, effective length, remaining
  pocket volume/weight, max nesting depth 4, and container cycle. `rigid`
  affects effective volume; `watertight` is stored/validated for future liquids
  but not enforced yet.
- Auto-placement (`add_item`, pickup) tries worn containers in order back,
  belt, body, then wielded container pockets, then hands. It merges existing
  stacks, splits new stacks by `max_stack`, and is atomic on failure. Nested
  containers remain reachable for queries, tool lookup, removal, and explicit
  `transfer_to_pocket`/`hand` operations, but auto-placement does not descend
  into nested pockets.
- Operations: `add_item`, `spawn_ground`, `pickup_ground` (partial allowed),
  `drop_item`, `remove_units`, `remove_by_def`, `remove_by_tag` (consume),
  `transfer_to_pocket`, `transfer_to_hands`, `wear`, `wield`, `unwield`,
  `remove_worn`; queries `find_item`, `find_item_by_tag`, `find_tool`,
  `tool_level`, `tool_durability`, `collect_carried_ids`, `count_def`,
  `count_tag`, `is_carried`, `item_loc`, `item_depth`, `max_fit_count`,
  `pocket_used_volume_ml`, `pocket_used_weight_g`, `hands_used_*`,
  `effective_weight/volume/length`, `carried_weight_g`, `carried_volume_ml`,
  `overweight`, `encumbrance_permille`, `speed_factor_permille`.
- Overweight slowdown: `1000 - min(500, 250 * excess / capacity)` permille
  (linear 25% per capacity of excess, capped at −50%). Pickup/equip refuses
  beyond `max_pickup_weight_g = capacity × ratio`.
- Broken tools (`durability_max > 0 && durability == 0`) report quality level
  0 and are not chosen by `find_tool`. Consuming/destroying a container spills
  its contents to ground; dropping a container keeps contents nested. Partial
  stack transfers merge into an existing destination stack or split/create a
  new stack instance.

## Crafting model (`crafting`)

- `KnownRecipes { ids: Vec<u32> }` sorted recipe indices; `new(data)` includes
  all `known: "start"` recipes; `unlock`, `unlock_id`, `unlock_blueprint`,
  `contains`, `has_id`, `len`. Unlock is by recipe ID, not output item.
- `plan_recipe(data, inv, recipe, batch) -> CraftPlan fails { CraftError }`:
  deterministic bounded matcher (`MAX_SEARCH_NODES = 4096`, `TooComplex`).
  Tool groups resolved first by candidate order (quality level desc, durability
  desc, def ascending, item ID ascending; alternatives in JSON order; deduped
  by item) with backtracking; a tool may satisfy several groups with summed
  wear; tools and components never share an item unit. Component groups then
  allocate units from sorted carried candidates, consuming each tool-reserved
  item fully, honoring `consume` flags, alternatives, and batch scaling.
  Broken tools have no quality; tools with `durability_max == 0` accept wear
  without changing durability; otherwise plan rejects wear > remaining
  durability.
- `CraftPlan`: `recipe`, `batch`, `inputs: Vec<InputUse { item, count, consume }>`,
  `tools: Vec<ToolUse { item, wear }>`, `outputs: Vec<RecipeOutput>` (scaled by
  batch), `time_ticks` (per-unit time × batch).
- `diagnose_recipe(data, inv, recipe, batch) -> Vec<MissingReq>` gives
  per-group `Input`/`Tool` diagnostics with `need`, `have`, and reason
  (`NoItems`, `NotEnough`, `NoTool`, `QualityTooLow`, `ToolWear`, or
  `Contention` for no-double-use conflicts). `recipe_can_craft` and
  `craftable_known_recipes(data, inv, known)` return availability lists.
- `craft_recipe(data, mut inv, recipe, batch) -> CraftPlan fails { CraftError }`
  is atomic and instantaneous: plans, then on a cloned inventory removes
  consumed inputs (non-consuming inputs remain), applies tool wear, checks
  output placement/weight with `add_item`, and only replaces the original
  inventory if everything succeeds. Failure returns `CraftError { kind,
  missing, cause }` with original inventory unchanged. `craft_known_recipe`
  additionally enforces known recipes and auto-unlocks `known: "craft"` recipes
  on success; blueprint recipes are unlocked explicitly via
  `KnownRecipes.unlock_blueprint`.
- Recipe validation already rejects overlapping input groups and dead tool/tag
  groups; runtime search is still bounded and deterministic.

## Deferred / intentionally not implemented

- Timed craft jobs, reservations, progress tick, cancel/refund (instant atomic
  crafting only; explicitly deferred).
- Station requirements, recipes learned from nearby workbenches, blueprint item
  consumption/read action (blueprint unlock helper is exposed instead).
- UI, world pickup entities, loot tables, harvest nodes, crate loot, torch
  lighting integration, save/load (save should use namespaced string IDs).
- Liquids/watertight enforcement, soft items, rot/temperature, food/medical use.
- Skills/proficiencies, crafting failure/defect rolls, crafted grade, tool
  quality speed modifiers, charge drain in crafting (charges are stored and
  initialized but crafting uses durability wear only), item repair/salvage,
  body-part encumbrance/layers, weight reduction, item mods, mod packs /
  `copy-from` / patches / migrations.

## Assumptions

- `base` is the only content namespace in sample data; recipes loaded in file
  order define runtime indices; saves must use string IDs.
- Hands pocket dimensions and carry capacity defaults are tunable constants in
  `inventory.blood`; no starting loadout is created here.
- Stackable items cannot have durability, charges, qualities, pockets, wear
  slots, or `teaches_recipe`; non-stackable items cannot be added with count > 1.
- Recycling stack instances during partial merges/transfers is acceptable for
  MVP; dead pool slots are not reused in-session.

## Verification

Run from the project root (`assets/items/` is cwd-relative):

- `$BLOOD check` — ok.
- `$BLOOD test` — 102 passed (74 existing + 28 new: 11 item_defs, 10
  inventory, 7 crafting).
- `$BLOOD build --release -o v2` — ok.
- `./v2 --phystest` — all PASS; `./v2 --jumptest` — pass; `./v2 --bench 20` —
  ~2.96 ms/frame on the test GPU; `B2D_SHOT=90:out.png ./v2` — wrote PNG.
