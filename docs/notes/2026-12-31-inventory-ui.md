# 2026-12-31 — Inventory, containers, ground items and quickbar UI (`exp/invui2`)

**Status:** current — playable non-blocking inventory/container/ground/quickbar
screen on the GPU game-UI foundation + real item/inventory/crafting definitions.

Worktree `/mnt/torrents/Projects/blood/exp-invui2`, branch `exp/invui2`, from
`main` @ `15803b1` (Blood 0.0.28). Built on the global `ui_*` modules, Taffy,
real Liberation Sans glyph atlas and dedicated bgpu UI pass from
`2026-12-31-ui-foundation.md`; debug overlay (F1/F2/F3, slot 11 bit 31) and the
F4 "UI Foundation" demo are untouched. The old `exp/invui` CPU-canvas
experiment was read for interaction ideas only; no code or canvas reused.

## Files / structure

| File | Role |
|---|---|
| `src/quickbar.blood` | Pure `QuickBar` model: 4 quick slots + 2 hand slots (`hands[0]` main hand / `[1]` off-hand), each a `QuickSlot { def_idx, pinned, locked }` def-link (non-stackables pin an instance; stackables do not). `item_action` routes by tags (`medical` → Consume, `blueprint` → Read, `wearable` → Wear, else Wield). Deterministic resolution prefers valid pinned instance, then discovers carried items in Wielded → Hands → Body → Belt → Back subtree order. `view`, `bind_item`, `bind_def`, `unbind`, `clear`, `sync`, `use`; count sums all carried stacks of the def; ground-only copies show unavailable while preserving the binding; `is_held` for main/off-hand + held quick slot. |
| `src/inv_ops.blood` | Atomic inventory transactions: `inv_swap_wield` (unwield old and stow; rollback if old would hit ground), `inv_equip_slot` (wear/wield swap with rollback on stow failure), `inv_stow` (equip/hands → pack), `inv_use_item` (Consume/Read/Wear/Wield routing; blueprint unlock via `KnownRecipes`), `inv_player_to_hands`, and snapshot-rollback cross-inventory ops (`inv_player_to_container`, `inv_container_to_player`, `inv_ground_to_container`, `inv_ground_to_player`, `inv_player_to_ground`, `inv_container_to_ground`) plus raw subtree copy preserving durability/charges/nested pocket contents. All failures restore both inventories. |
| `src/inv_world.blood` | Game-facing world glue: `WorldContainer { inv, anchor, def_idx, x, y, opened, panel_x/y, … }`, `GroundMarker { item_id, x, y }`, `WorldCtx` + `world_to_ui`/`ui_to_world`, open-tile search `inv_find_open_near`, clamped drop point `inv_drop_point` (`DROP_MAX_RADIUS=110`), marker add/remove/cleanup/ensure, proximity radii (`CONTAINER_OPEN_RADIUS=190`, `KEEP_RADIUS=280`, `SHOW_RADIUS=620`), rich `inv_tooltip` (stats/tags/qualities/materials/pockets/description/quick hint). |
| `src/inv_ui.blood` | `InvUi` state + pure row/filter/sort model + demo seed + `invui_refresh_rows` + Taffy-free state helpers. Grouped rows use fixed height `INV_ROW_H=28` (headers + items, nested container pockets indented); `invui_grid_items` flattens carried items for grid mode; filtering matches case-insensitive substring across name/id/description/tags/materials + chips All/Tools/Gear/Use/Mats; sort Name/Weight (desc)/Type; collapse map keyed by stable group zone (`invui_group_zone(space, owner, pocket)`). Nearby ground group is appended as `space=2` rows; ground rows are virtualized with the same list. |
| `src/inv_ui_ops.blood` | Interaction wrappers (`invui_use_item_at`, `invui_stow_item`, shift transfers, container/ground moves, `invui_equip`, `invui_bind_quick`, `invui_quick_use`, `invui_hotkey`), drag state (`DragOrigin.Player/Container/Ground`, count/total/half, pointer vs keyboard), zone ID map + `invui_zone_item_id`, drop validity via cloned simulation checks (`invui_drop_valid`), `invui_apply_drop`, dynamic context menu build/pick (`invui_open_ctx`/`invui_ctx_pick`), place/close helpers, container proximity/drag clamp, and `invui_layout` (Taffy flex panel + fixed quickbar slots/container rect). |
| `src/inv_ui_draw.blood` | Immediate-mode renderer on `ui.Frame`: world crate/ground markers + tooltips, bottom quickbar dock/HUD, character card (worn slots, main/off-hand, weight/encumbrance/speed/volume bars, shortcut hints), pack card (list/grid toggle, sort button, filter field, chips, virtualized rows/cells, scrollbar), footer/status, draggable container panel with capacity bars + list, context menu, tooltips, drag ghost, world drop reticle. Handles pointer click/double-click/modifier shortcuts, drag start/drop/cancel, right-click menus, keyboard pick/drop, group collapse. |
| `src/ui_icons.blood` (extended) | Atlas grew from 256×128 (8 tiles) to **256×512 / 32 tiles**: 0..7 existing UI icons, 8..27 20 distinct procedural icons for all sample items (branch, stick, plank, log, fiber, cordage, rag, bandage, rope, resin, chunk, flake, knife, hammer, axe, torch, pouch, backpack, crate, blueprint), 28 fallback box, 29 fallback bag. `item_icon_for_def`/`item_icon_for` map by def ID; undefined IDs fall back to bag for containers/wearables else box. `DrawList.icon` clamps to `ICON_TILES`. |
| `src/ui_demo.blood` (extended) | `GameUi` now owns `inv: game.InvUi` alongside `demo`. `game_ui_load` loads fonts/icons and seeds the inventory demo; `game_ui_visible = demo.open \|\| inv.hud_on`; `game_ui_frame` builds demo or inventory. New `game_ui_inv_*` APIs: place world at first open, world context, toggle panel, hotkeys, text-focus/gameplay-block helpers, world-click suppression, Esc precedence helper, `game_ui_inv_scenario` tokens. |
| `src/inv_ops_tests.blood` (5) | Quickbar def links/pin fallback/availability/counts, action routing + main/off-hand toggles, swap-wield/equip rollback, atomic cross-inventory nested-content transfer + rollback, auto-stow + ground drop/pickup. |
| `src/inv_ui_tests.blood` (9) | Icon atlas/fallback coverage, filter/sort/collapse/grid rows, layout at 6 logical sizes incl. small viewport, drag/drop valid/invalid/container/ground/split/rollback, click/shortcut/quickbar/context/proximity + frame auto-close, keyboard drag/drop, tooltip text, headless scenarios + closed-layer state, Esc precedence/toggles. |
| `src/main.blood` | I toggles inventory; Q/E/Z/X/C/F quickbar hotkeys; F4 demo; key/pointer routing (arrow keys UI-only while panel open, A/D/Space/V/R still gameplay; text focus/context menu block gameplay; quickbar hotkeys work HUD-only/closed; Esc chain; world click suppression only while panels/container/context open or pointer over quickbar); `B2D_INV_UI` env; per-frame world context/placement; bench/capture wiring. |

## Demo content and APIs for later gameplay

`invui_load_demo` loads the real `assets/items/*.json` via `load_item_data_default`,
seeds a wearer (Canvas backpack on back, Small pouch on belt), 14 carried
stacks (branch 3, stick 5, fiber 12, rag 4, bandage 2→belt pouch, resin 6,
stone chunk 3, flake, knife, hammer, axe, torch→hands pocket, rope,
blueprint→backpack side pocket), 4 quick links (Q axe, E bandage, Z torch,
X blueprint), main/off-hand links (C axe, F torch), 4 ground stacks (branch 2,
chunk 2, fiber 5, rag 1) and a nearby `WorldContainer` crate anchored on a
`base:wooden_crate` item (7 stacks, 6.1/20 L, 5.3/15 kg). `invui_place_demo`
places markers/crate on open tiles relative to the player on first UI open
(closed boot/game baseline stays untouched). `invui_add_unknown_demo` (only via
scenario token `unknown`) appends two synthetic undefined defs to demonstrate
fallback box/bag icons.

Clean extension points for physics/world items later: keep `GroundMarker`
positions in sync with future Item bodies (marker list + `inv.ground` ids are
authoritative; `inv_ops` cross-inventory functions work on any two
`Inventory` values); replace `WorldContainer` placeholder coordinates/open
logic with a world entity body while keeping `invui_open_container` /
`invui_close_container`/proximity API; item IDs stay session-local, so saves
must persist namespaced def IDs + quickbar def links (pins only for
non-stackables via stable UIDs later).

## Controls

| Input | Action |
|---|---|
| `I` | Toggle inventory panel (first activation also places demo world items and shows quickbar HUD). |
| `Q` / `E` / `Z` / `X` | Use quick slots 1–4 (Wield/Consume/Read/Wear by tags); works panel open, HUD-only, or from closed gameplay. |
| `C` | Main-hand slot: toggle wield/stow the bound def. |
| `F` | Off-hand slot: toggle hold/stow in the built-in hands pocket. |
| `Esc` | Cancel drag/context menu (consumed by frame) → close container panel → close inventory panel (quickbar HUD persists) → hide HUD → close F4 demo/context/carry → close debug menu → quit. |
| Click item/slot | Quick slots use; ground marker/row picks up; other single click selects/no-op. |
| Shift-click | Pack item: send to open crate, else drop near player. Equip slots: stow to pack. |
| Ctrl-click / double-click | Pack item: use/equip/wield/read/stow by action. Equip slot item: stow. Container item: take to pack. |
| Right-click | Context menu (dynamic actions: use/wield, move to off-hand, drop, send/take crate, bind quick Q/E/Z/X, take/pick, unbind quick slot, cancel). |
| Drag & drop | Items between pack list/grid, worn/hand slots, quick slots, crate panel, ground list/markers, or empty world (drop reticle). Ghost + count; valid cyan / invalid red highlight; source dims. Ctrl+drag splits half (`ceil(total/2)`) for stacks. Drop on a nestable container row stores into its first pocket. |
| Keyboard | Tab/Shift+Tab cycles focusable zones (world markers, quickbar slots, controls, equip slots, rows/markers); arrows spatial-move; Enter/Space activate/pick/drop (item rows/equip slots start keyboard carry, Enter on target applies); Esc cancels; typing in focused search field edits text (`i` inserts instead of toggling); Ctrl+A/C/X/V internal clipboard; arrows/PageUp/PageDown/Home/End in focused list; text focus or context menu temporarily blocks gameplay keys. |
| Hover | Tooltips after 0.15 s: items (full stats/tags/qualities/durability/pockets/description), quick slots (key/action/binding rules), crate marker (distance/capacity/open state). |

Non-blocking model: inventory is a Window layer (no dim); A/D/Space/V/R still
drive the player while browsing. Arrow keys are reserved for UI focus while the
panel is open. Text-field focus or an open context menu blocks gameplay keys so
typing/search never moves the player. World clicks are suppressed while the
panel/container/context menu is open or pointer is over quickbar slots; with
HUD-only and pointer over world, clicks pass to gameplay. `F4` remains the
separate UI-foundation demo (opening it closes the inventory layer; opening
inventory closes the demo).

## Environment / scenarios

`B2D_INV_UI=<comma tokens>` (empty/off/none = closed) drives headless captures
and live startup via `game_ui_inv_scenario`:
`open`, `grid`, `container`, `drag` (implies container + valid drag),
`draginvalid`, `dragsplit`, `grounddrop`/`dropdrag`, `tooltip`, `tooltipbox`
(with container), `quicktip`, `context`, `search:<text>` (plus `searchfocus`),
`hud`/`quickbar`, `unknown`, filter chips `tools|gear|use|mats`, sorts
`weight|type`, `focus`, `off`. `B2D_UI=<demo tokens>` unchanged. `B2D_SIZE`,
`B2D_UI_SCALE`, `B2D_DPI_SCALE` as foundation.

## Verification

- `$BLOOD check` — ok.
- `$BLOOD test bloodrc2` — **149/149** (135 existing + 14 new; all existing
  `ui_tests`/demo tests kept passing).
- `$BLOOD build --release -o v2` — ok.
- `./v2 --phystest` — 7/7 PASS; `./v2 --jumptest` unchanged (tap apex
  378.513, held 327.407, jumps=2).
- Closed baseline `B2D_SIZE=1280x544 B2D_SHOT=90` md5
  `9338ff414d3c71a52f7d0a60a7c2066e`; debug `B2D_DEBUG_UI=all` md5
  `482d492ecbe3688fc30ced3cb010e0a8`; F4 demo `B2D_UI=open` md5
  `04b0bfb3b52f197b8772d98e92de1d37` (matches earlier foundation capture).
- Headless captures (all required sizes/scales + 1280×544 scenarios), live
  Xvfb interaction shots (14 files) and README:
  `/mnt/torrents/Projects/blood/reference-shots/2026-12-31-invui2/`.
- Visual iteration during capture review: panel left-docked and capped so
  player/markers stay visible; encumbrance permille percent fix; footer hint
  clipping; ground-row meta/distance overlap; crate label moved under icon;
  reticle/ghost overlap; fallback box/bag distinct; 1.5×/2× crisp at 2560×1080
  and 4096×1792; large layouts grow panel to 960×760 and container to 480 tall.
- Live Xvfb: window open, I open, crate marker click opens panel, Q wields
  axe (held highlights), drag pack→crate (ghost/source dim/valid highlight),
  shift-click stacks into crate, drag crate→world drop + reticle, click ground
  marker pickup, search text filter (with `i` insertion), context menu + Esc
  cancel, container panel header drag (clamped), non-blocking A/D movement,
  world click suppression/pass-through rules, Esc chain (box → panel → HUD →
  closed → quit), HUD-only hotkey toast, no stray click sounds.
- Perf `./v2 --bench 20` (4096×1792 target, 1 GPU sample): off 3.29 ms/frame;
  inventory open 3.87 ms/frame (build 0.204 ms, prepare 0.573 ms, 1053
  instances, GPU UI p50 0.16 ms); container 3.73 ms/frame (build 0.238,
  prepare 0.540, 1259 instances, UI p50 0.19 ms); grid 3.30 ms/frame
  (build 0.127, prepare 0.277, 624 instances). No dropped instances; closed
  cost unchanged.

## Caps / caveats / next steps

- Ground items/containers are placeholder world entities (item ids + markers
  in `InvUi`/`WorldContainer`); no Box2D bodies, pickup radius physics or
  tile-collision clamp on live drops (`inv_drop_point` accepts a tiles slice
  but UI drops pass empty; demo placement does use open tiles). Next branch:
  physics item bodies + spawn/despawn hooks using the existing ground/container
  APIs.
- Container panel is draggable (header) and clamped, not resizable; one demo
  crate with one pocket. Multi-pocket container UI works from pocket defs, but
  drop-on-container always auto-places through `Inventory` (first fitting
  pocket).
- Quick slots bind any carried item; no "usable-only" restriction toggle /
  auto-fill (not auto-filling is intentional), no lock UI (field exists), no
  building/place-block action yet (action enum has Wield/Consume/Read/Wear;
  tags classify sample items; an explicit `use_action` schema field remains a
  later data extension). Quickbar saves only as def links (not implemented).
- Inventory grid shows carried pack items only (ground items/groups appear in
  list mode and as world markers); virtual list is fixed-row height (headers
  and items both 28 px). Collapsed map is session-only.
- Split is Ctrl+drag half (`ceil(total/2)`) only; no numeric split dialog.
  Nested container drop targets its first pocket. Auto-placement order is
  Inventory's (Back→Belt→Body→Wielded→Hands), not drag-position-specific except
  worn/quick/hands/container/nested-row targets.
- Gamepad nav hooks are not wired in `main` (keyboard+mouse focus only; spatial
  nav/activation already work in `Frame`). ASCII-only text input/internal
  clipboard (foundation limitation), no IME; text focus suppresses gameplay
  keys while active. `F4` demo and inventory screens are exclusive; no modal
  inventory toggle (non-blocking Window by default). Tooltips/menus single
  level.
- Very small logical viewports (<~420 px tall) remain usable but cramped
  (panel min height 140; cards clip content below that); the target range
  1280×544 logical and larger at 1×/1.5×/2× is verified.
- Crafting/building/journal screens not built; `crafting` logic and recipe
  unlocks (blueprint read) are ready to surface next. Item icons are
  procedural placeholders, not final art; atlas has 2 spare tiles at 32.
- Perf numbers are single-sample GPU timestamps on the dev Vulkan GPU; CPU
  build/prepare are averaged over 20 bench frames.
