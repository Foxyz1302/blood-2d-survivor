# Agent skill note — `skills/blood2d/SKILL.md`

**Status:** historical — original skill-borrowing rationale; references the dropped web target and pre-0.0.28 API. Superseded by `../../../skills/blood2d/SKILL.md` + `../../../AGENTS.md`. Archived; text below preserved.

`skills/blood2d/SKILL.md` follows the shape and tone of `b2d`'s
`skills/b2d/SKILL.md` (MIT, `github.com/bjarneo/b2d` v0.12.0): short plain-language
sections, a small code-shaped rules section, a capture/test recipe, a speed
section, and a "look up names, do not guess" pointer. Borrowed specifically:

- Frontmatter with `name` + trigger `description`, agent-facing imperative voice.
- `provide` in `main` / `needs` on every function that uses a service.
- Explicit `mut` parameter passing (`f(mut g)`), plain service calls, `f32` literals.
- Deterministic env capture idea (`B2D_SHOT`, `B2D_FILM`) and the rule that you
  inspect a rendered frame rather than guessing what the window looks like.
- Performance discipline: measure with release builds, keep draw/submission
  counts low, group state that breaks ordering.

Where it differs from `b2d`:

- **No b2d API.** There is no `b2d.Host`, `b2d.open`, `while g.next()`, `g.dt()`,
  `g.stats()`, `g.frame_rate`, `b2d.World`, packs or `blood run`. Services are
  `Sdl`, `GpuExec`, `GpuSweep`, `GpuUpload`, `Box2d`, `std.sys.Host`.
- **Loop and pipeline.** Simulation is shared `step(mut g, input, DT)` at fixed
  1/60 s with an accumulator; rendering is `Passes.frame(...)` driving six WGSL
  shaders through a 256-byte uniform blob, with `ge_sweep` batching the
  radiance sweeps. Native and web share `src/game_core.blood` /
  `src/passes_core.blood`; thin shells live in `src/main.blood` and `web/src/`.
- **Commands and capture.** Build with `$BLOOD check|test|build --release -o v2`,
  `cd web && ./build.sh` (committed `game.wasm`), Node tests and `web/serve.py`.
  Capture is `--headless FRAMES OUT.ppm` plus env-driven PNG (`B2D_SHOT`,
  `B2D_FILM`, `B2D_EVERY`) using our own readback encoder, not `Game.screenshot`;
  there is no `B2D_SIZE`, `B2D_PACK` or `blood pkg lock` step.
- **Speed and ordering.** b2d's `quads`/`draws`, `clip`/`shader`/`begin_canvas`
  and blend-mode ordering do not apply. Cost is dominated by sweep dispatches
  and full-vs-region texture uploads; ordering is broken by uniform-shadow
  snapshots at dispatch time, `bin_set`/`cell_x0` sequencing, even/odd bind
  parity and the vision mask chain. Profiling uses native `P`/`--bench` and web
  `P`/`__bloodWeb.getProfile()`, not `g.stats()`.
- **Reference lookup.** b2d points at generated `docs/api.md`; here the
  equivalent is `$BLOOD map --sig` plus `src/game_core.blood`,
  `src/passes_core.blood`, `src/main.blood` and `AGENTS.md`.
