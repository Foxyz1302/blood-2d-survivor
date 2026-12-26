#!/bin/sh
# Sync the shared Blood modules from ../src and build the WebAssembly module.
set -eu
cd "$(dirname "$0")"
BLOOD="${BLOOD:-/nix/store/g1zmjy64bkxw4x0d1iggxzrgzqqj14cp-blood-0.0.22/bin/blood}"
for f in gpu_exec ecs worldgen box2d char_controller game_core passes_core; do
    cp "../src/$f.blood" "src/$f.blood"
done
"$BLOOD" build game_web --emit cdylib --target wasm32-unknown-unknown -o game.wasm
