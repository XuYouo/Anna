#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOST_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$HOST_DIR/../.." && pwd)"

resolve_flutter() {
  if [ -n "${FLUTTER_BIN:-}" ]; then
    echo "$FLUTTER_BIN"
    return
  fi
  local props_flutter="$HOST_DIR/local.properties"
  local props_root="$REPO_ROOT/local.properties"
  local sdk_dir=""
  if [ -f "$props_flutter" ]; then
    sdk_dir="$(sed -n 's/^flutter\.sdk=//p' "$props_flutter" | tail -1)"
  elif [ -f "$props_root" ]; then
    sdk_dir="$(sed -n 's/^flutter\.sdk=//p' "$props_root" | tail -1)"
  fi
  if [ -n "$sdk_dir" ] && [ -x "$sdk_dir/bin/flutter" ]; then
    echo "$sdk_dir/bin/flutter"
    return
  fi
  if [ -x "$HOME/.local/share/flutter/bin/flutter" ]; then
    echo "$HOME/.local/share/flutter/bin/flutter"
    return
  fi
  command -v flutter
}

FLUTTER="$(resolve_flutter)"
if [ -z "$FLUTTER" ] || [ ! -x "$FLUTTER" ]; then
  echo "error: Flutter SDK not found; set FLUTTER_BIN=/path/to/flutter" >&2
  exit 1
fi

MODE="release"
SKIP_SIDECAR=0
EXTRA_ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --debug) MODE="debug"; shift ;;
    --release) MODE="release"; shift ;;
    --profile) MODE="profile"; shift ;;
    --skip-sidecar) SKIP_SIDECAR=1; shift ;;
    *) EXTRA_ARGS+=("$1"); shift ;;
  esac
done

mkdir -p "$HOST_DIR/build"
SKIP_MARKER="$HOST_DIR/build/.omni_tailnet_skip"
cleanup() { rm -f "$SKIP_MARKER"; }
trap cleanup EXIT
if [ "$SKIP_SIDECAR" = "1" ]; then
  touch "$SKIP_MARKER"
  export OMNI_TAILNET_SKIP=1
else
  rm -f "$SKIP_MARKER"
fi

bash "$SCRIPT_DIR/prepare_resources.sh"
(cd "$HOST_DIR" && "$FLUTTER" pub get)

TARGET_ARGS=()
if [ -n "${OMNI_ENTRYPOINT:-}" ]; then
  TARGET_ARGS=(-t "$OMNI_ENTRYPOINT")
fi

(cd "$HOST_DIR" && "$FLUTTER" build macos "--$MODE" "${TARGET_ARGS[@]}" ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"})

if [ "$MODE" = "profile" ]; then
  CONFIG="Release"
else
  CONFIG="$(tr '[:lower:]' '[:upper:]' <<< "${MODE:0:1}")${MODE:1}"
fi
APP_BUNDLE="$HOST_DIR/build/macos/Build/Products/$CONFIG/OmniBot.app"

if [ ! -d "$APP_BUNDLE" ]; then
  echo "error: expected app bundle not found: $APP_BUNDLE" >&2
  exit 1
fi

if [ "$SKIP_SIDECAR" != "1" ]; then
  HELPER="$APP_BUNDLE/Contents/Helpers/omni-tailnet"
  LICENSE_DEST="$APP_BUNDLE/Contents/Resources/THIRD_PARTY_LICENSES.txt"
  if [ ! -x "$HELPER" ]; then
    echo "error: sidecar missing or not executable: $HELPER" >&2
    exit 1
  fi
  if [ ! -s "$LICENSE_DEST" ]; then
    echo "error: embedded sidecar licenses missing or empty: $LICENSE_DEST" >&2
    exit 1
  fi
  codesign --verify --strict "$HELPER"
else
  echo "[build] Warning: built with --skip-sidecar; $APP_BUNDLE has no embedded Go sidecar." >&2
fi

codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"
echo "[build] Built and verified $APP_BUNDLE"
