#!/usr/bin/env bash
# Verify each architecture, including native assets built outside Xcode.
set -euo pipefail
contents="${1:?Usage: verify_macos_binaries.sh path/to/OmniBot.app}/Contents"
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

check_macos_binary "$main"
for framework in "$contents"/Frameworks/*.framework; do
  check_macos_binary "$framework/$(basename "$framework" .framework)"
done
if [ -e "$contents/Helpers/omni-tailnet" ]; then
  check_macos_binary "$contents/Helpers/omni-tailnet"
fi
