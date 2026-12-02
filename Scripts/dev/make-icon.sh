#!/bin/zsh
# Draws Lintel's icon with the app's own code (AppIconRenderer, on LintelMark's grid) into
# Scripts/Lintel.icns and docs/images/icon.png, so the Finder icon matches the one the app draws.
# Needs a bundled app: run Scripts/bundle.sh first. Usage: Scripts/dev/make-icon.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
APP="build/Lintel.app/Contents/MacOS/Lintel"
[[ -x "$APP" ]] || { echo "No $APP: run Scripts/bundle.sh first." >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
PLINTH_STORAGE="$work/profile" PLINTH_WELCOME=0 PLINTH_BACKGROUND=1 \
    PLINTH_STEPS="wait 1; exporticon $work/out; quit" "$APP" | grep '^\[steps\] exporticon'
[[ -d "$work/out/Lintel.iconset" ]] || { echo "The app didn't write the icon." >&2; exit 1; }

iconutil -c icns "$work/out/Lintel.iconset" -o Scripts/Lintel.icns
cp "$work/out/Lintel.iconset/icon_128x128@2x.png" docs/images/icon.png
echo Scripts/Lintel.icns
echo docs/images/icon.png
