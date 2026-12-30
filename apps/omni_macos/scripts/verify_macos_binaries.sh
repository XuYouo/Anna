#!/usr/bin/env bash
# Verify each architecture, including native assets built outside Xcode.
set -euo pipefail
contents="${1:?Usage: verify_macos_binaries.sh path/to/Anna.app}/Contents"
plist="$contents/Info.plist"
minimum="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$plist")"
main="$contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist")"
architectures="$(lipo -archs "$main")"
echo "[build] Checking macOS $minimum and $architectures"

check_macos_binary() {
  local binary="$1" arch supported
  supported=" $(lipo -archs "$binary") "
  for arch in $architectures; do
    if [[ "$supported" != *" $arch "* ]]; then
      echo "error: missing $arch in $binary" >&2
      exit 1
    fi
    otool -arch "$arch" -l "$binary" | awk -v minimum="$minimum" -v file="$binary ($arch)" '
      function number(version, parts) {
        split(version, parts, /[.]/)
        return 1000000 * parts[1] + 1000 * parts[2] + parts[3]
      }
      $1 == "cmd" { legacy = ($2 == "LC_VERSION_MIN_MACOSX") }
      $1 == "minos" || (legacy && $1 == "version") {
        found = 1
        if (number($2) > number(minimum)) {
          print "error: " file " needs macOS " $2 " but the bundle declares " minimum
          failed = 1
        }
      }
      END {
        if (!found) print "error: missing minimum macOS version in " file
        exit (!found || failed)
      }
    ' >&2
  done
}

# The file picker checks this on the signed app before opening a native panel.
entitlements="$(mktemp)"
trap 'rm -f "$entitlements"' EXIT
for arch in $architectures; do
  codesign -d --arch "$arch" --entitlements :- "$1" > "$entitlements" 2>/dev/null
  if [[ "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.files.user-selected.read-write' "$entitlements" 2>/dev/null)" != "true" ]]; then
    echo "error: missing user-selected file access in $1 ($arch)" >&2
    exit 1
  fi
done

for key in CFBundleDisplayName CFBundleName CFBundleExecutable; do
  if [[ "$(/usr/libexec/PlistBuddy -c "Print :$key" "$plist")" != Anna ]]; then
    echo "error: $key must be Anna" >&2
    exit 1
  fi
done
for icon in AppIcon AppIcons/{cobalt,camellia,paper,mint,orbit}; do
  resource="$contents/Resources/$icon.icns"
  if [[ ! -s "$resource" ]] || ! sips -g pixelWidth "$resource" 2>/dev/null | grep -Eq 'pixelWidth: [1-9][0-9]*'; then
    echo "error: missing or unreadable app icon $resource" >&2
    exit 1
  fi
done

check_macos_binary "$main"
for framework in "$contents"/Frameworks/*.framework; do
  check_macos_binary "$framework/$(basename "$framework" .framework)"
done
check_macos_binary "$contents/Helpers/omni-mcp-stdio"
if [ -e "$contents/Helpers/omni-tailnet" ]; then
  check_macos_binary "$contents/Helpers/omni-tailnet"
fi
