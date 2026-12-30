#!/usr/bin/env bash
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:${HOME:-/tmp}/go/bin:${PATH:-}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOST_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
MACOS_DIR="${SRCROOT:-$HOST_DIR/macos}"
REPO_ROOT="${OMNI_REPO_ROOT:-$(cd "$MACOS_DIR/../../.." && pwd)}"
SIDECAR_BUILD_SH="${OMNI_TAILNET_BUILD_SH:-$REPO_ROOT/tools/omni-tailnet/build.sh}"

SKIP_FLAG="${OMNI_TAILNET_SKIP:-0}"
if [ -f "$HOST_DIR/build/.omni_tailnet_skip" ]; then
  SKIP_FLAG=1
fi

APP_BUNDLE="${OMNI_APP_BUNDLE:-${TARGET_BUILD_DIR:-$HOST_DIR/build/macos/Build/Products/Release}/${PRODUCT_NAME:-Anna}.app}"
if [ "${FULL_PRODUCT_NAME:-}" != "" ] && [ "${TARGET_BUILD_DIR:-}" != "" ] && [ -z "${OMNI_APP_BUNDLE:-}" ]; then
  APP_BUNDLE="$TARGET_BUILD_DIR/$FULL_PRODUCT_NAME"
fi

if [ "$SKIP_FLAG" = "1" ]; then
  echo "[omni-tailnet] OMNI_TAILNET_SKIP=1: skipping Go sidecar build/embed (host-only verification)."
  exit 0
fi

if [ ! -f "$SIDECAR_BUILD_SH" ]; then
  echo "error: sidecar build script not found: $SIDECAR_BUILD_SH" >&2
  echo "       Pass OMNI_TAILNET_SKIP=1 only for temporary host-only verification." >&2
  exit 1
fi

WORK_DIR="${TARGET_TEMP_DIR:-$HOST_DIR/build/sidecar}/omni-tailnet"
mkdir -p "$WORK_DIR"
WORK_DIR="$(cd "$WORK_DIR" && pwd)"
OUT_BIN="$WORK_DIR/omni-tailnet"
rm -f "$OUT_BIN"

echo "[omni-tailnet] Building Go sidecar via $SIDECAR_BUILD_SH macos $OUT_BIN"
bash "$SIDECAR_BUILD_SH" macos "$OUT_BIN"

if [ ! -f "$OUT_BIN" ]; then
  echo "error: sidecar build.sh succeeded but did not produce $OUT_BIN" >&2
  exit 1
fi
chmod 0755 "$OUT_BIN"

LICENSE_SRC="${OMNI_TAILNET_LICENSES_FILE:-$REPO_ROOT/tools/omni-tailnet/THIRD_PARTY_LICENSES.txt}"
if [ ! -s "$LICENSE_SRC" ]; then
  echo "error: sidecar third-party licenses file not found or empty: $LICENSE_SRC" >&2
  exit 1
fi

HELPERS_DIR="$APP_BUNDLE/Contents/Helpers"
DEST="$HELPERS_DIR/omni-tailnet"
mkdir -p "$HELPERS_DIR"
rm -f "$DEST"
cp "$OUT_BIN" "$DEST"
chmod 0755 "$DEST"

# Embed sidecar third-party notices into Resources before any code signing below.
RESOURCES_DIR="$APP_BUNDLE/Contents/Resources"
LICENSE_DEST="$RESOURCES_DIR/THIRD_PARTY_LICENSES.txt"
mkdir -p "$RESOURCES_DIR"
rm -f "$LICENSE_DEST"
cp "$LICENSE_SRC" "$LICENSE_DEST"

SIGN_IDENTITY="${OMNI_CODE_SIGN_IDENTITY:-${EXPANDED_CODE_SIGN_IDENTITY:-}}"
if [ -z "$SIGN_IDENTITY" ] || [ "$SIGN_IDENTITY" = "" ]; then
  SIGN_IDENTITY="${CODE_SIGN_IDENTITY:--}"
fi
if [ -z "$SIGN_IDENTITY" ]; then
  SIGN_IDENTITY="-"
fi

if [ "$SIGN_IDENTITY" = "-" ]; then
  codesign --force --sign - --timestamp=none "$DEST"
else
  codesign --force --sign "$SIGN_IDENTITY" --timestamp=none "$DEST"
fi
codesign --verify --strict "$DEST"

# The test target creates its plug-in directory before compiling its executable.
# Only Xcode can seal the test host once that nested bundle is complete.
if [[ -n "${XCODE_VERSION_ACTUAL:-}" && -d "$APP_BUNDLE/Contents/PlugIns/RunnerTests.xctest" ]]; then
  echo "[omni-tailnet] Signed sidecar. Xcode will sign the test host."
  exit 0
fi

# Xcode's CodeSign ordering relative to custom Run Script phases varies between
# clean and incremental builds:
# - If the outer bundle is not signed yet, leave it to Xcode's CodeSign phase,
#   which signs nested items (e.g. __preview.dylib) and seals Helpers/ together.
# - If the outer bundle is already signed (incremental build), reseal it now with
#   its existing entitlements so the newly added Helpers entry is covered.
ENT_TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/omni-tailnet-ent.XXXXXX")"
trap 'rm -rf "$ENT_TMP_DIR"' EXIT
ENT_PLIST="$ENT_TMP_DIR/entitlements.plist"
if codesign -d --entitlements :- "$APP_BUNDLE" > "$ENT_PLIST" 2>/dev/null && [ -s "$ENT_PLIST" ] && plutil -lint "$ENT_PLIST" >/dev/null; then
  if [ "$SIGN_IDENTITY" = "-" ]; then
    codesign --force --sign - --timestamp=none --entitlements "$ENT_PLIST" "$APP_BUNDLE"
  else
    codesign --force --sign "$SIGN_IDENTITY" --timestamp=none --entitlements "$ENT_PLIST" "$APP_BUNDLE"
  fi
  codesign --verify --deep --strict "$APP_BUNDLE"
else
  echo "[omni-tailnet] Outer bundle not yet signed; leaving outer CodeSign to Xcode."
fi

echo "[omni-tailnet] Embedded signed sidecar at $DEST (identity: $SIGN_IDENTITY); outer app signature verified"
