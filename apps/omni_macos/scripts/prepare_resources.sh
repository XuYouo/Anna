#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOST_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$HOST_DIR/../.." && pwd)"
UI_DIR="${OMNI_UI_DIR:-$REPO_ROOT/ui}"

for name in assets shaders; do
  src="$UI_DIR/$name"
  if [ ! -d "$src" ]; then
    echo "error: ui resource directory not found: $src" >&2
    exit 1
  fi
  target="$HOST_DIR/$name"
  if [ -L "$target" ] || [ ! -e "$target" ]; then
    ln -sfn "../../ui/$name" "$target"
  fi
  if [ ! -d "$target" ]; then
    echo "error: unable to expose $src at $target (existing non-directory file in the way?)" >&2
    exit 1
  fi
done
