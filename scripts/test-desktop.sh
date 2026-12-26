#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
: "${GODOT:=godot}"
mkdir -p "$root/build/test-local"
export XDG_DATA_HOME="$root/build/test-local"
"$GODOT" --headless --path "$root/godot" --editor --import
"$GODOT" --headless --path "$root/godot" --script res://tests/regression.gd
"$GODOT" --headless --path "$root/godot" --quit-after 8
