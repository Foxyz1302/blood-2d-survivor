# Vendored Blood Browser text stack (from Hematite v0.3.2)

Only the pure-Blood text/raster packages are vendored, not the HTML/CSS
engine or Hematite itself:

- `base/`, `raster/`, `fonts/`, `unorm/` copied from
  `Morphexe/hematite` tag `v0.3.2` (commit
  `a215891f5fce51bd2d6ed7d216a25772f2429888`), which vendors Blood Browser
  commit `6a7821737678acbe876a596810fd1e178767238e/pkg`.
- Workspace members in `workspace.blood`; `fonts` depends on Blood's
  `brotli` package (pinned in `package.lock`).
- Local edit for Blood 0.0.28: `base/atoms.blood` `.to_owned()` on Copy
  `u32` -> `.clone()` (2 lines).
- Licenses: MIT for Hematite and Blood Browser (`HEMATITE-LICENSE.txt`,
  `LICENSE`); Unicode data terms (`UNICODE-LICENSE.txt`); built-in fallback
  font subset under SIL OFL 1.1 (`fonts/OFL.txt`). See
  `HEMATITE-THIRD-PARTY.md` for the upstream attribution list.
- `fonts/fallback_data.blood` is unused by the game UI runtime (the UI loads
  `assets/fonts/LiberationSans-*.ttf` directly) but ships with the package.
