# Project docs map

This project keeps three separate tiers of documentation so current facts,
history, and external research do not mix.

## 1. Current truth (update in place; timeless facts only)

| File | Purpose |
|---|---|
| `../AGENTS.md` | Canonical current project facts: commands, structure, architecture, uniform layout, gotchas. No dates or measurement logs. |
| `../README.md` | Concise user-facing overview: what the POC does, quick build/run, docs pointers. |
| `../skills/blood2d/SKILL.md` | Agent working guide: workflow, Blood idioms, where to change what, pitfalls. Defers to `AGENTS.md` for shared facts. |

Rules: keep only current, timeless rules/facts here; remove or replace stale
claims instead of appending corrections; never paste research reports or dated
measurement strata into `AGENTS.md`. If a fact is already owned by a manifest
(`package.blood` pin, `assets/tileset.json`, `tuning.json`) or a single source
file, point at it rather than duplicating values.

## 2. Project history and notes (`docs/notes/`)

Dated notes record implementation experiments, measurements, decisions and
design proposals. Naming convention: `YYYY-MM-DD-<topic>.md`.

Every note starts with a status line immediately after its title:

- `**Status:** current — ...` — still matches code/design; useful reference.
- `**Status:** current design proposal — ...` — not implemented yet.
- `**Status:** historical — ...` — dated evidence/context; may not match code.
- `**Status:** superseded — superseded by ...` — kept for the record only.

Superseded notes are moved to `docs/notes/archive/` without deleting or
rewriting their body (only the status line is added). Don't delete evidence;
when updating a current note that later changes, add a new dated note and mark
the old one superseded. One note per branch/experiment or topic per date.

### Current notes

| Note | Status | Topic |
|---|---|---|
| `notes/2026-12-29-analytic-flashlight.md` | current | Analytic direct flashlight in `vis_raw.wgsl` B + `composite.wgsl` |
| `notes/2026-12-29-circle-vision.md` | current | Radius-14 viewer-disk visibility (center + two perpendicular origins) |
| `notes/2026-12-29-config-fixes.md` | current | Live tuning overwrite, preset reset, emissive-on-solid fixes |
| `notes/2026-12-29-controller2-camera-props.md` | current | Controller merge, uniform slot 192/196, camera smoothing, prop lighting |
| `notes/2026-12-29-flash-bounce.md` | current | Bounded flashlight-to-bounce coupling (`flash_bounce_gain`) |
| `notes/2026-12-29-live-tuning.md` | current | `tuning.json` dials and uniform offsets |
| `notes/2026-12-29-mask-res.md` | current | Visibility mask 640 → 1280 |
| `notes/2026-12-29-modding-design.md` | design proposal | Modding architecture trade-offs; speculative, not implemented |
| `notes/2026-12-29-prop-vision-toggle.md` | current | Prop vision classification and live `props_block_vision` toggle |
| `notes/2026-12-29-world-plan.md` | design proposal | Consolidated world-expansion plan; no streaming code yet |
| `notes/2026-12-30-normal-maps.md` | current | Normal map slot 9 + light-direction field slot 10 + specular |
| `notes/2026-12-30-tileset-textures.md` | current | Generated 32 px tileset atlas, autotiling, AO, biome families |
| `notes/2026-12-31-bgpu-host.md` | current | Blood-native bgpu v0.1.5 host/renderer port (headless/X11 parity, timestamps) |
| `notes/2026-12-31-bgpu-host-fullscreen-debugui.md` | current | Fullscreen toggle, debug UI/logo port onto bgpu host |
| `notes/2026-12-31-bgpufix2-resize-present.md` | current | Smooth live resize, Fifo default present mode, FPS cap |
| `notes/2026-12-31-ui-foundation.md` | current | Global game UI foundation: bgpu UI pass, fonts/atlas, DPI scaling, widgets/virtual list/cells, demo |
| `notes/2026-12-31-inventory-ui.md` | current | Inventory/container/ground/quickbar UI on GPU foundation + item/inventory logic: controls, env, tests, perf, caveats |

### Archived notes (`docs/notes/archive/`)

| Note | Superseded by / status |
|---|---|
| `notes/archive/2026-12-25-bounce-report.md` | historical — pre-implementation GI/bounce research |
| `notes/archive/2026-12-25-contract-v2.md` | historical — initial Blood 0.0.22 V2 contract |
| `notes/archive/2026-12-25-lighting-research.md` | historical — sweep vs RC/HRC research |
| `notes/archive/2026-12-25-perf-audit.md` | historical — old-pipeline performance audit |
| `notes/archive/2026-12-25-uniform.md` | historical — old uniform/pass layout |
| `notes/archive/2026-12-25-world-arch.md` | superseded by `notes/2026-12-29-world-plan.md` |
| `notes/archive/2026-12-29-bounce-flashlight.md` | superseded by `notes/2026-12-29-analytic-flashlight.md` + `notes/2026-12-29-flash-bounce.md` |
| `notes/archive/2026-12-29-prop-vision.md` | superseded by `notes/2026-12-29-prop-vision-toggle.md` |
| `notes/archive/2026-12-29-vision-tuned.md` | superseded by `notes/archive/2026-12-29-vision-tuned2.md` → `notes/2026-12-29-circle-vision.md`/`notes/2026-12-29-mask-res.md` |
| `notes/archive/2026-12-29-vision-tuned2.md` | superseded by `notes/2026-12-29-circle-vision.md` + `notes/2026-12-29-mask-res.md` |
| `notes/archive/agent-skill-borrowing.md` | historical — original skill rationale (pre-0.0.28, web era) |

## 3. External research library (outside git)

Path: `/mnt/torrents/Projects/blood/research-2026-12-28/`

- `README.md` — index with topics, dates, one-line summaries and status.
- `reports/` — curated reports and topic dossiers (`ui-dossier.md`,
  `lighting-rendering.md`, `worldgen.md`, `inventory-items.md`, `ai.md`,
  `physics.md`, `ecosystem-dossier.md`).
- `reports/archive/` — superseded older reports, kept with status headers.
- `raw/` — unindexed source material: awesome-list scrapes, README dumps,
  upstream skill/release snapshots, `x-posts.md`, baseline screenshots.

Rules for agent output: research reports and scrapes go to the external
library, not into git; project notes may summarize/link them. Cite the report
filename in the external library rather than pasting large excerpts into the
repo. Do not delete old reports; archive superseded ones or mark status.
