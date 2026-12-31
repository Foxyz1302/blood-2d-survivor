# Live tuning dials (2026-12-29)

**Status:** current — table below updated for `normal_strength`/`spec_gain` added in `2026-12-30-normal-maps.md`; web references are historical.

`tuning.json` at the project root holds the visual dials and is watched every
frame by `reload_assets` in `src/main.blood`:

| Key | Uniform offset | Meaning |
|---|---|---|
| `light_atten` | 144 | per-px sweep decay (lower = farther light reach) |
| `wall_depth` | 248 | visibility penetration past first wall entry |
| `wall_fade` | 252 | visibility fade length past `wall_depth` |
| `bounce_gain` | 172 | temporal albedo bounce strength (0..0.95) |
| `beam_penumbra` | 176 | flashlight shadow softness past first wall |
| `direct_beam_gain` | 180 | flashlight intensity (single scalar, area-independent) |
| `flash_bounce_gain` | 188 | bounded flashlight irradiance coupled into solid-cell bounce (0..2.5) |
| `mask_aa_strength` | 184 | wide mask blur / AA blend |
| `beam_fade` | 84 | flashlight distance fade length |
| `beam_atten` | 140 | flashlight distance attenuation |
| `props_block_vision` | 200 | prop vision rule: 0 = walls only, 1 = classified natural occluders (occ.r 192), 2 = all solid props (occ.r 128/192) |
| `normal_strength` | 204 | normal-map xy strength (0..2) |
| `spec_gain` | 240 | Blinn-Phong specular gain (0..2) |

Edit `tuning.json` while `./v2` is running: changes apply on the next frame with
no rebuild (`tuning: applied tuning.json` printed to stderr). Values are clamped
to safe ranges in `apply_tuning` (`src/passes.blood`). Malformed JSON is ignored.
WGSL shader files (`shaders/*.wgsl`) also hot-reload live via `Passes.reload`;
only changes to Blood source (`src/*.blood`) or C (`gpu_exec.c`) require
`$BLOOD build --release -o v2` and a restart.
