#!/bin/sh
# Sync the shared Blood modules from ../src and build the WebAssembly module.
set -eu
cd "$(dirname "$0")"
BLOOD="${BLOOD:-blood}"
for f in gpu_exec ecs worldgen box2d phys_controller char_controller game_core passes_core; do
    cp "../src/$f.blood" "src/$f.blood"
done
"$BLOOD" build game_web --emit cdylib --target wasm32-unknown-unknown -o game.wasm
