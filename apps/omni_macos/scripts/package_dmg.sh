#!/usr/bin/env bash
# Package an already signed app. Only the user, by dragging in Finder, installs it.
set -euo pipefail

scripts="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
host="$(cd "$scripts/.." && pwd)"
app="${1:-$host/build/macos/Build/Products/Release/Anna.app}"
out="${2:-$host/build/releases}"
if [[ "$(basename "$app")" != Anna.app || ! -x "$app/Contents/MacOS/Anna" ||
      ! -x "$app/Contents/Helpers/omni-tailnet" ]]; then
  echo "error: expected a complete Anna.app, including the pairing helper" >&2
  exit 1
fi
app="$(cd "$app" && pwd)"
codesign --verify --deep --strict "$app"
archs="$(lipo -archs "$app/Contents/MacOS/Anna")"
case "$archs" in
  "x86_64 arm64"|"arm64 x86_64") platform=universal ;;
  arm64|x86_64) platform="$archs" ;;
  *) echo "error: unexpected architectures: $archs" >&2; exit 1 ;;
esac
name="Anna-macOS-$platform.dmg"
mkdir -p "$out" "$host/build"
out="$(cd "$out" && pwd)"
# Keep staging on the output filesystem for an atomic rename after verification.
work="$(mktemp -d "$out/.package.XXXXXX")"
# Avoid project watchers traversing the signed app while it is mounted.
# Spotlight may briefly retain the volume even after codesign exits.
mount=""
mounted=0
detach_installer() {
  local delay
  for delay in 0 0.25 0.5 1 2; do
    if [[ "$delay" != 0 ]]; then sleep "$delay"; fi
    if hdiutil detach -quiet "$mount"; then
      mounted=0
      return 0
    fi
  done
  echo "error: unable to detach installer at $mount" >&2
  return 1
}
cleanup() {
  if [[ "$mounted" = 1 ]]; then detach_installer || return 1; fi
  if [[ -n "$mount" && -d "$mount" ]]; then rmdir "$mount"; fi
  rm -rf "$work"
}
trap cleanup EXIT

# Use a private, cached build environment. No Python tools ship in the image.
venv="$host/build/dmg-venv"
python="$venv/bin/python"
if [[ ! -x "$python" ]]; then
  "${PYTHON_BIN:-python3}" -m venv "$venv"
fi
if ! "$python" -c 'import sys; sys.exit(sys.version_info < (3, 11))'; then
  echo "error: DMG packaging requires Python 3.11+; set PYTHON_BIN and recreate build/dmg-venv" >&2
  exit 1
fi
# Newer hosts ship diskutil image, older ones use hdiutil.
version=1.6.7
if diskutil image --help >/dev/null 2>&1; then version=2.0.0; fi
requirements=("dmgbuild==$version" ds_store==1.3.4 mac_alias==2.2.4)
if ! "$python" - "${requirements[@]}" <<'PY'
import importlib.metadata as packages
import sys
try:
    for requirement in sys.argv[1:]:
        name, version = requirement.split("==")
        if packages.version(name) != version:
            sys.exit(1)
except packages.PackageNotFoundError:
    sys.exit(1)
PY
then
  "$python" -m pip --disable-pip-version-check install --only-binary=:all: "${requirements[@]}"
fi

xcrun swift "$scripts/dmg_background.swift" "$work"
"$venv/bin/dmgbuild" -s "$scripts/dmg_settings.py" \
  -D "app=$app" -D "background=$work/background.png" Anna "$work/$name"

hdiutil verify -quiet "$work/$name"
mount="$(mktemp -d "${TMPDIR:-/tmp}/anna-dmg.XXXXXX")"
hdiutil attach -readonly -nobrowse -noautoopen -quiet -mountpoint "$mount" "$work/$name"
mounted=1
if [[ ! -L "$mount/Applications" || "$(readlink "$mount/Applications")" != /Applications ]]; then
  echo "error: the installer must link to /Applications" >&2
  exit 1
fi
codesign --verify --deep --strict "$mount/Anna.app"
"$python" - "$mount" "$scripts/dmg_settings.py" <<'PY'
import pathlib
import runpy
import sys
from ds_store import DSStore

mount = pathlib.Path(sys.argv[1])
settings = runpy.run_path(sys.argv[2], init_globals={
    "defines": {"app": str(mount / "Anna.app"), "background": ""}
})
with DSStore.open(str(mount / ".DS_Store"), "r") as finder:
    if finder["."]["icvl"][1] != b"icnv" or not finder["."]["icvp"]["backgroundImageAlias"]:
        sys.exit("error: missing installer background or icon view")
    for name, point in settings["icon_locations"].items():
        if not (mount / name).exists() or finder[name]["Iloc"] != point:
            sys.exit(f"error: missing or misplaced {name}")
PY
detach_installer
(cd "$work" && shasum -a 256 "$name" > "$name.sha256")
mv -f "$work/$name" "$out/$name"
mv -f "$work/$name.sha256" "$out/$name.sha256"
echo "[build] Verified drag installer: $out/$name"
