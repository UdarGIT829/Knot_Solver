#!/usr/bin/env bash
# Build the compiled rope solver (native/ -> bin/libknotsolver.*).
#
#   tools/native/build_solver.sh              # desktop (Linux) debug build: what the editor loads
#   tools/native/build_solver.sh release      # desktop release build (for exported games)
#   tools/native/build_solver.sh web          # browser build (needs Emscripten: source emsdk_env.sh first)
#
# Fetches godot-cpp (the C++ bindings, matching Godot 4.4) on first run.
# Without the compiled solver the game still works: RopeSim falls back to its
# GDScript solver, which gives bit-identical results, just ~20x slower.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT/native"
if [ ! -d godot-cpp ]; then
  git clone -q --depth 1 --branch godot-4.4-stable https://github.com/godotengine/godot-cpp godot-cpp
fi
SCONS=$(command -v scons || echo "$HOME/.local/bin/scons")
[ -x "$SCONS" ] || { echo "scons not found: python3 -m pip install --user scons" >&2; exit 1; }
case "${1:-debug}" in
  debug)   "$SCONS" -j"$(nproc)" ;;
  release) "$SCONS" -j"$(nproc)" target=template_release ;;
  web)     "$SCONS" -j"$(nproc)" platform=web threads=no target=template_release && \
           "$SCONS" -j"$(nproc)" platform=web threads=no target=template_debug ;;
  *) echo "usage: $0 [debug|release|web]" >&2; exit 2 ;;
esac
ls -la "$ROOT/bin"
