#!/usr/bin/env bash
# Renders every iconset size from scripts/icon/make_icon.swift (crisp at each size, no
# downscaling) and packs Resources/AppIcon.icns.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CONCEPT="${1:-a}"
WORK="$(mktemp -d)"
SET="$WORK/AppIcon.iconset"
mkdir -p "$SET" "$ROOT/Resources"
swiftc -O -o "$WORK/make_icon" "$ROOT/scripts/icon/make_icon.swift"
for base in 16 32 128 256 512; do
    "$WORK/make_icon" "$CONCEPT" "$SET/icon_${base}x${base}.png" "$base"
    "$WORK/make_icon" "$CONCEPT" "$SET/icon_${base}x${base}@2x.png" "$((base * 2))"
done
iconutil -c icns "$SET" -o "$ROOT/Resources/AppIcon.icns"
"$WORK/make_icon" "$CONCEPT" "$ROOT/Resources/AppIcon.png" 512
rm -rf "$WORK"
echo "wrote Resources/AppIcon.icns and Resources/AppIcon.png"
