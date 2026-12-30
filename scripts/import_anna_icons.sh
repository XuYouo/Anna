#!/usr/bin/env bash
# Import the supplied full-bleed portraits and the exported macOS tiles.
# The slot names are persisted Android components and Flutter preferences.
set -euo pipefail
cd "$(dirname "$0")/.."
src="${1:-output/imagegen/Omni-Mac-Icons}"
runner=apps/omni_macos/macos/Runner
res=app/src/main/res
common=ui/assets/common
default="$src/B1-Ink/AppIcon.appiconset"
icons=(B1-Ink B2-Cobalt B3-Camellia A1-Paper A2-Mint A3-Orbit)
slots=(ink cobalt camellia paper mint orbit)

for icon in "${icons[@]}"; do
  test -s "$src/$icon/Original.png" && test -s "$src/$icon/Omni-$icon.icns" || {
    echo "Missing icon source in $src/$icon" >&2
    exit 1
  }
done
mkdir -p "$runner/AppIcons"
cp "$default"/{Contents.json,app_icon_*.png} "$runner/Assets.xcassets/AppIcon.appiconset/"
cp "$default/app_icon_64.png" ui/web/favicon.png

for i in "${!icons[@]}"; do
  icon="${icons[i]}"
  slot="${slots[i]}"
  target="$common/app_icon_$slot.png"
  sips -z 432 432 "$src/$icon/Original.png" --out "$target" >/dev/null
  if [[ "$slot" = ink ]]; then
    cp "$target" "$res/drawable-nodpi/launcher_logo.png"
  else
    cp "$target" "$res/drawable-nodpi/launcher_logo_$slot.png"
    cp "$src/$icon/Omni-$icon.icns" "$runner/AppIcons/$slot.icns"
  fi
done

# Android 10+ uses adaptive icons. Also update the default density fallbacks
# used by launchers or tools that load a bitmap directly.
for density in mdpi:48 hdpi:72 xhdpi:96 xxhdpi:144 xxxhdpi:192; do
  size="${density#*:}"
  dir="$res/mipmap-${density%:*}"
  sips -z "$size" "$size" "$src/B1-Ink/Original.png" --out "$dir/ic_launcher.png" >/dev/null
  cp "$dir/ic_launcher.png" "$dir/ic_launcher_round.png"
done
