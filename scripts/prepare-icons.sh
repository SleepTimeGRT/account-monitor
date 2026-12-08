#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
iconset_dir="$PWD/.build/icon-artwork/AppIcon.iconset"
mkdir -p "$iconset_dir"
for icon_size in 16 32 128 256 512; do
    /usr/bin/sips -z "$icon_size" "$icon_size" Resources/IconSources/AppIcon.png --out "$iconset_dir/icon_${icon_size}x${icon_size}.png" >/dev/null
    retina_size=$((icon_size * 2))
    /usr/bin/sips -z "$retina_size" "$retina_size" Resources/IconSources/AppIcon.png --out "$iconset_dir/icon_${icon_size}x${icon_size}@2x.png" >/dev/null
done
/usr/bin/iconutil -c icns "$iconset_dir" -o Resources/AppIcon.icns
/usr/bin/sips -z 18 18 Resources/IconSources/StatusBarIcon.png --out Resources/StatusBarIcon.png >/dev/null
/usr/bin/sips -z 36 36 Resources/IconSources/StatusBarIcon.png --out Resources/StatusBarIcon@2x.png >/dev/null
