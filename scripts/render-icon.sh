#!/usr/bin/env bash
# Redraws the app icon, Resources/AppIcon.icon, from Packages/FrostCore/Sources/FrostCore/AppIconDrawing.swift, and the
# picture of it in docs/icon.png. Run it after changing the drawing. bundle.sh compiles the icon itself.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

xcrun swiftc -O -o "$WORK/render-icon" scripts/icon/main.swift \
  Packages/FrostCore/Sources/FrostCore/AppIconDrawing.swift
"$WORK/render-icon" "$PWD/Resources/AppIcon.icon"

# The picture, drawn by Icon Composer's own renderer with the system's glass.
ICTOOL="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"
if [[ -x "$ICTOOL" ]]; then
  "$ICTOOL" "$PWD/Resources/AppIcon.icon" --export-image --output-file "$PWD/docs/icon.png" \
    --platform macOS --rendition Default --width 256 --height 256 --scale 2 >/dev/null
  echo "Drew docs/icon.png"
else
  echo "warning: Icon Composer's ictool is not in this Xcode, so docs/icon.png is unchanged" >&2
fi
