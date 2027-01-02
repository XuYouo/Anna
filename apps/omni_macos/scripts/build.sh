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
PACKAGE_DMG=1
EXTRA_ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --debug) MODE="debug"; shift ;;
    --release) MODE="release"; shift ;;
    --profile) MODE="profile"; shift ;;
    --skip-sidecar) SKIP_SIDECAR=1; shift ;;
    --app-only) PACKAGE_DMG=0; shift ;;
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

TARGET_ARGS=(-t "${OMNI_ENTRYPOINT:-lib/main.dart}")

# Synchronize build-name / build-number with app/build.gradle.kts so Android
# and macOS ship with the same version string (supports 4-part versions like 0.0.0.1).
APP_VERSION_NAME="$(sed -n 's/^[[:space:]]*versionName[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$REPO_ROOT/app/build.gradle.kts" | head -n 1)"
APP_VERSION_CODE="$(sed -n 's/^[[:space:]]*versionCode[[:space:]]*=[[:space:]]*\([0-9][0-9]*\).*/\1/p' "$REPO_ROOT/app/build.gradle.kts" | head -n 1)"
VERSION_ARGS=()
if [ -n "$APP_VERSION_NAME" ]; then
  VERSION_ARGS+=(--build-name="$APP_VERSION_NAME")
fi
if [ -n "$APP_VERSION_CODE" ]; then
  VERSION_ARGS+=(--build-number="$APP_VERSION_CODE")
fi

(cd "$HOST_DIR" && "$FLUTTER" build macos "--$MODE" "${TARGET_ARGS[@]}" ${VERSION_ARGS[@]+"${VERSION_ARGS[@]}"} ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"})

if [ "$MODE" = "profile" ]; then
  CONFIG="Release"
else
  CONFIG="$(tr '[:lower:]' '[:upper:]' <<< "${MODE:0:1}")${MODE:1}"
fi
APP_BUNDLE="$HOST_DIR/build/macos/Build/Products/$CONFIG/Anna.app"

if [ ! -d "$APP_BUNDLE" ]; then
  echo "error: expected app bundle not found: $APP_BUNDLE" >&2
  exit 1
fi

if [ -n "$APP_VERSION_NAME" ]; then
  BUNDLED_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_BUNDLE/Contents/Info.plist" 2>/dev/null || true)"
  if [ "$BUNDLED_VERSION" != "$APP_VERSION_NAME" ]; then
    echo "error: macOS bundle version ($BUNDLED_VERSION) does not match app/build.gradle.kts ($APP_VERSION_NAME); update macos/Runner/Configs/AppInfo.xcconfig" >&2
    exit 1
  fi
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

AGENTS="$APP_BUNDLE/Contents/Resources/agents"
for tool in codex-acp claude-agent-acp omnibot-pi-acp; do
  if [ ! -x "$AGENTS/bin/$tool" ]; then
    echo "error: embedded agent launcher missing: $tool" >&2
    exit 1
  fi
done
for path in package-lock.json pi/package-lock.json pi/LICENSE pi/dist/index.js \
            node_modules/@agentclientprotocol/{codex-acp,claude-agent-acp}/{dist/index.js,LICENSE}; do
  if [ ! -s "$AGENTS/$path" ]; then
    echo "error: incomplete agent package: $path" >&2
    exit 1
  fi
done
if [ -e "$APP_BUNDLE/Contents/Helpers/node" ]; then
  echo 'error: obsolete Node.js binary found in app bundle' >&2
  exit 1
fi
OMNI_AGENT_NODE="$(command -v node)" "$AGENTS/bin/omnibot-pi-acp" --health
bash "$SCRIPT_DIR/verify_macos_binaries.sh" "$APP_BUNDLE"
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"
echo "[build] Built and verified $APP_BUNDLE"

if [[ "$MODE" = release && "$PACKAGE_DMG" = 1 && "$SKIP_SIDECAR" != 1 &&
      "${OMNI_ENTRYPOINT:-lib/main.dart}" = lib/main.dart ]]; then
  bash "$SCRIPT_DIR/package_dmg.sh" "$APP_BUNDLE"
fi
