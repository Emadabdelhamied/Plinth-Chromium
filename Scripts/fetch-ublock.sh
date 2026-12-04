#!/bin/zsh
# Downloads uBlock Origin Lite, the ad and tracker blocker Lintel ships, into Vendor/ublock (not checked in).
# bundle.sh copies it into the app. It is GPLv3, like Lintel: https://github.com/uBlockOrigin/uBOL-home
# Usage: Scripts/fetch-ublock.sh
set -euo pipefail
cd "$(dirname "$0")/.."

UBOL_VERSION="2026.1127.1828"
# A public key of Lintel's own, added to the manifest so the extension keeps one id
# (oibdldjnnfjjlkhjnmaaabfdcgokcanh, BuiltInBlocker.extensionID) wherever the app is. Nothing is signed with it.
UBOL_KEY="MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAlkzJGgbVL5sjZNqq8qQMmoKSeYJ431nbvCksee3FCM9d2Ib5l13vpynlrKA9JBfPiQMYooP8Y0C5zzrkunSs1dorJM9kOycuA9/tKYOZ0ufc3Qa++7AUGlei6e6dlj90Pgd3rMO10DtzFbIl8UuZ6Lra/BcF93CH10AVUvCOj31fPoL+3kWPaAVYKTFPecawDrB4RPoWEMMTUqb5dj2t9VslqcVt/Dr5I27WJaHXBUAs4DBy3jB0enQEblU1xiJPOeiPTi5Zy05klnnDw/BOzJaP239bcNv96/hqcLKOo4aVTwuZ4h+U0lNlbNPPqbZQdkaorCUAkg8XZzBy3UqXxwIDAQAB"
# The checksum GitHub publishes for the release file.
UBOL_SHA256="bb9a7ef1babbd981259ef59bd12015462edc32161e6caf05b3c35b42a33108ff"
NAME="uBOLite_${UBOL_VERSION}.chromium.zip"
URL="https://github.com/uBlockOrigin/uBOL-home/releases/download/${UBOL_VERSION}/${NAME}"
DEST="Vendor/ublock"

STAMP="$UBOL_VERSION ${UBOL_KEY:0:16}"
if [[ -f "Vendor/ublock.version" && "$(cat "Vendor/ublock.version")" == "$STAMP" ]]; then
  echo "uBlock Origin Lite $UBOL_VERSION already in $DEST"; exit 0
fi

mkdir -p Vendor/downloads
ARCHIVE="Vendor/downloads/$NAME"
if [[ ! -f "$ARCHIVE" ]]; then
  echo "Downloading $NAME"
  curl -fL -s -o "$ARCHIVE.part" "$URL"
  echo "$UBOL_SHA256  $ARCHIVE.part" | shasum -a 256 -c - >/dev/null
  mv "$ARCHIVE.part" "$ARCHIVE"
fi

UNPACK="Vendor/ublock.unpack"
rm -rf "$UNPACK" "$DEST"
mkdir -p "$UNPACK"
ditto -x -k "$ARCHIVE" "$UNPACK"
# The extension is the folder holding manifest.json: the archive's top level, or a single folder in it.
ROOT="$UNPACK"
if [[ ! -f "$ROOT/manifest.json" ]]; then
  ROOT="$(dirname "$(find "$UNPACK" -maxdepth 2 -name manifest.json | head -1)")"
fi
[[ -f "$ROOT/manifest.json" ]] || { echo "No manifest.json in $NAME" >&2; exit 1; }
mv "$ROOT" "$DEST"
python3 -I - "$DEST/manifest.json" "$UBOL_KEY" <<'PY'
import json, sys
path, key = sys.argv[1], sys.argv[2]
with open(path) as f: manifest = json.load(f)
manifest["key"] = key
with open(path, "w") as f: json.dump(manifest, f, indent=2)
PY
rm -rf "$UNPACK"
echo "$STAMP" > "Vendor/ublock.version"
echo "uBlock Origin Lite $UBOL_VERSION in $DEST"
