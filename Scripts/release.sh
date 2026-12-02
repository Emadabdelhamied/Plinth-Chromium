#!/bin/zsh
# Builds a release of Plinth Chromium for one processor: Developer ID signing with the hardened runtime →
# DMG → notarization → Sparkle appcast. The DMGs and feeds are published in the public releases repo
# (RELEASES_REPO, by default brandonzalcman/plinth-chromium-releases), which holds only releases and feeds.
#
#   Scripts/release.sh 0.1.0                 (this Mac's processor)
#   ARCH=x86_64 Scripts/release.sh 0.1.0     (Intel; ARCH=arm64 for Apple silicon)
#
# Output, in build/release:
#   Apple silicon: Plinth-Chromium-<version>.dmg and appcast.xml
#   Intel:         Plinth-Chromium-<version>-Intel.dmg and appcast-intel.xml
# Each processor's app checks its own feed, so an Intel Mac is never offered an Apple silicon build.
# Run it once per processor (one run leaves the other's files alone) and upload all four files to the
# same release, v<version>.
#
# Needs, once:
#   - a "Developer ID Application" certificate in your keychain
#   - a notary profile: xcrun notarytool store-credentials plinth-notary …  (NOTARY_PROFILE to use another)
#   - Sparkle's EdDSA private key in your login keychain (the Mac app's; generate_keys put it there)
# Optional:
#   BUILD_NUMBER    defaults to the number of commits, which always increases
#   RELEASE_NOTES   a Markdown or HTML file whose text goes in the appcast item (shown in the update window)
#   SKIP_NOTARIZE=1 a signed but not notarized dry run (no appcast signature check by Gatekeeper)
#   ARCH            arm64 or x86_64 (default: this Mac's processor)
#   RELEASES_REPO   the GitHub repo ("owner/name") whose releases hold the DMGs and feeds
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

VERSION="${1:?usage: Scripts/release.sh <version, e.g. 0.1.0>}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || { echo "Bad version '$VERSION'" >&2; exit 64; }
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD)}"
NOTARY_PROFILE="${NOTARY_PROFILE:-plinth-notary}"
ARCH="${ARCH:-$(uname -m)}"
# Apple silicon keeps the names every earlier release used (installed apps check appcast.xml); Intel
# has its own DMG name and feed.
case "$ARCH" in
    arm64)  DMG_NAME="Plinth-Chromium-$VERSION.dmg";       FEED_NAME="appcast.xml";       VOLUME="Plinth Chromium $VERSION" ;;
    x86_64) DMG_NAME="Plinth-Chromium-$VERSION-Intel.dmg"; FEED_NAME="appcast-intel.xml"; VOLUME="Plinth Chromium $VERSION (Intel)" ;;
    *) echo "Unknown ARCH '$ARCH': use arm64 (Apple silicon) or x86_64 (Intel)." >&2; exit 64 ;;
esac
RELEASES_REPO="${RELEASES_REPO:-brandonzalcman/plinth-chromium-releases}"
RELEASES="https://github.com/$RELEASES_REPO/releases"
FEED_URL="$RELEASES/latest/download/$FEED_NAME"
OUT="build/release"
# This processor's app and working files, apart from the other processor's.
WORK="$OUT/$ARCH"
NAME="Plinth Chromium"
DMG="$OUT/$DMG_NAME"
FEED="$OUT/$FEED_NAME"

step() { print -P "%F{blue}==>%f $1"; }
fail() { print -P "%F{red}error:%f $1" >&2; exit 1; }

IDENTITY="$(security find-identity -v -p codesigning | grep 'Developer ID Application' | head -1 | awk '{print $2}')"
[[ -n "$IDENTITY" ]] || fail "no Developer ID Application certificate in your keychain"

# Sparkle's tools come with the package (swift build resolves it).
swift package resolve >/dev/null
SPARKLE_BIN=".build/artifacts/sparkle/Sparkle/bin"
[[ -x "$SPARKLE_BIN/sign_update" ]] || fail "Sparkle's tools are missing from $SPARKLE_BIN"
PUBLIC_KEY="$("$SPARKLE_BIN/generate_keys" -p 2>/dev/null)" || fail "no Sparkle key in your login keychain"

if [[ "${SKIP_NOTARIZE:-0}" != 1 ]]; then
    xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 \
        || fail "no notary profile '$NOTARY_PROFILE' (xcrun notarytool store-credentials $NOTARY_PROFILE …)"
fi

rm -rf "$WORK" "$DMG" "$FEED"
mkdir -p "$WORK"

step "Building and signing Plinth Chromium $VERSION ($BUILD_NUMBER) for $ARCH"
OUT_DIR="$WORK" ARCH="$ARCH" VERSION="$VERSION" BUILD_NUMBER="$BUILD_NUMBER" \
    SPARKLE_PUBLIC_KEY="$PUBLIC_KEY" SPARKLE_FEED_URL="$FEED_URL" \
    Scripts/bundle.sh release --sign "$IDENTITY" --hardened >/dev/null
APP="$WORK/$NAME.app"
codesign --verify --deep --strict "$APP" || fail "the app's signature doesn't verify"
[[ "$(lipo -archs "$APP/Contents/MacOS/$NAME")" == "$ARCH" ]] || fail "the app isn't built for $ARCH"

step "Making the disk image"
STAGE="$WORK/dmg"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/$NAME.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "$VOLUME" -srcfolder "$STAGE" -fs APFS -format ULFO "$DMG"
rm -rf "$STAGE"
codesign --force --sign "$IDENTITY" --timestamp "$DMG"

if [[ "${SKIP_NOTARIZE:-0}" != 1 ]]; then
    step "Notarizing (a few minutes)"
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait | tee "$WORK/notary.log"
    grep -q "status: Accepted" "$WORK/notary.log" || fail "notarization wasn't accepted (see $WORK/notary.log)"
    xcrun stapler staple "$DMG"
    spctl -a -t open --context context:primary-signature -vv "$DMG" 2>&1 | grep -q accepted || fail "Gatekeeper rejects the DMG"
fi

step "Writing the update feed"
SIGNATURE="$("$SPARKLE_BIN/sign_update" "$DMG")"   # sparkle:edSignature="…" length="…"
NOTES=""
if [[ -n "${RELEASE_NOTES:-}" && -f "$RELEASE_NOTES" ]]; then
    # The update window shows HTML: paragraphs, bullet lists and **bold** are enough for the notes.
    HTML="$(python3 - "$RELEASE_NOTES" <<'PY'
import html, re, sys
out, items = [], []
def flush():
    if items: out.append("<ul>" + "".join(f"<li>{i}</li>" for i in items) + "</ul>"); items.clear()
for line in open(sys.argv[1]).read().splitlines():
    text = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", html.escape(line.strip()))
    if line.startswith("- "): items.append(text[2:])
    else:
        flush()
        if text: out.append(f"<p>{text}</p>")
flush()
print("".join(out))
PY
)"
    NOTES="<description><![CDATA[$HTML]]></description>"
fi
cat > "$FEED" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Plinth Chromium</title>
    <item>
      <title>Plinth Chromium $VERSION</title>
      <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <sparkle:version>$BUILD_NUMBER</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
      $NOTES
      <enclosure url="$RELEASES/download/v$VERSION/$DMG_NAME" type="application/octet-stream" $SIGNATURE/>
    </item>
  </channel>
</rss>
XML

step "Done"
echo "$DMG"
echo "$FEED"
