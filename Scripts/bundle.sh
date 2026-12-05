#!/bin/zsh
# Builds Lintel and assembles a runnable, ad-hoc signed app bundle:
#   build/Lintel.app (or $OUT_DIR/Lintel.app)
#     Contents/MacOS/Lintel
#     Contents/Frameworks/Chromium Embedded Framework.framework
#     Contents/Frameworks/Lintel Helper{, (GPU), (Renderer), (Plugin), (Alerts)}.app
# Usage: Scripts/bundle.sh [debug|release] [--sign "<identity>" [--profile <file.provisionprofile>] [--hardened]]
#   (default: debug, signed ad hoc)
# ARCH=arm64|x86_64 builds for Apple silicon or Intel (default: this Mac's processor). The other one is
#   cross-compiled, with CEF for that processor; it can be bundled and signed here but not run.
#
# Ad hoc (the default) runs on this Mac but has no iCloud: Settings says "iCloud needs a signed build".
# --sign signs with a certificate from your keychain ("Apple Development: …" or "Developer ID Application: …").
# --profile embeds that provisioning profile and signs with Signing/PlinthChromium.entitlements, the iCloud
#   (CloudKit) entitlements for iCloud.io.github.emadabdelhamied.Lintel, with the team taken from the profile. The
#   profile must be for the App ID io.github.emadabdelhamied.lintel with iCloud on. See docs/icloud-sync.md.
# --hardened turns on the hardened runtime (needed for notarization), with Signing/Helper.entitlements
#   for Chromium's helpers.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
CONFIG="debug"
IDENTITY="-"
PROFILE=""
HARDENED=0
while (( $# )); do
  case "$1" in
    debug|release) CONFIG="$1" ;;
    --sign) IDENTITY="${2:?--sign needs a signing identity}"; shift ;;
    --profile) PROFILE="${2:?--profile needs a .provisionprofile file}"; shift ;;
    --hardened) HARDENED=1 ;;
    *) echo "Unknown option: $1" >&2; exit 64 ;;
  esac
  shift
done
if [[ -n "$PROFILE" && "$IDENTITY" == "-" ]]; then
  echo "--profile needs --sign: a provisioning profile only works with a real signing identity." >&2
  exit 64
fi
NAME="Lintel"
# A test copy can take its own ID, so it never stands in for the installed app (SKIP_REGISTER=1 too).
BUNDLE_ID="${BUNDLE_ID:-io.github.emadabdelhamied.lintel}"
VERSION="${VERSION:-0.1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
# Where the app goes (release builds use build/release, so a copy you're running in build/ is left alone).
OUT_DIR="${OUT_DIR:-build}"
# Auto-updates: both set for releases (Scripts/release.sh); without them the app never checks.
SPARKLE_PUBLIC_KEY="${SPARKLE_PUBLIC_KEY:-}"
SPARKLE_FEED_URL="${SPARKLE_FEED_URL:-}"

# The processor to build for. A native build passes no --arch, so it is built exactly as before.
ARCH="${ARCH:-$(uname -m)}"
case "$ARCH" in
  arm64|x86_64) ;;
  *) echo "Unknown ARCH '$ARCH': use arm64 (Apple silicon) or x86_64 (Intel)." >&2; exit 64 ;;
esac
arch_flags=()
[[ "$ARCH" != "$(uname -m)" ]] && arch_flags=(--arch "$ARCH")

CEF_ARCH="$ARCH" Scripts/fetch-cef.sh >/dev/null
Scripts/fetch-ublock.sh >/dev/null
swift build -c "$CONFIG" "${arch_flags[@]}" ${=SWIFT_BUILD_FLAGS:-} --product PlinthChromium
swift build -c "$CONFIG" "${arch_flags[@]}" ${=SWIFT_BUILD_FLAGS:-} --product PlinthChromiumHelper
BIN="$(swift build -c "$CONFIG" "${arch_flags[@]}" --show-bin-path)"

mkdir -p "$OUT_DIR"
APP="$OUT_DIR/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN/PlinthChromium" "$APP/Contents/MacOS/$NAME"
for bundle in "$BIN"/*.bundle(N); do cp -R "$bundle" "$APP/Contents/Resources/"; done
[[ -f Scripts/Lintel.icns ]] && cp Scripts/Lintel.icns "$APP/Contents/Resources/Lintel.icns"
ditto "Vendor/cef/Release/Chromium Embedded Framework.framework" \
      "$APP/Contents/Frameworks/Chromium Embedded Framework.framework"
ditto "$BIN/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
# The built-in ad blocker (BuiltInBlocker.swift), loaded as an unpacked extension.
ditto Vendor/ublock "$APP/Contents/Resources/ublock"

plist() {   # plist <path> <executable> <identifier> <is-helper>
  local agent="" types="" updates="" transport=""
  [[ "$4" == "1" ]] && agent="<key>LSUIElement</key><true/>"
  # The sidebar's drag payloads (sites, pages, pins). macOS drops drags of undeclared types.
  # The Toolbox's Request tool sends to any address, plain http included, like the pages do.
  [[ "$4" == "0" ]] && transport="<key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/></dict>"
  [[ "$4" == "0" ]] && types="<key>UTExportedTypeDeclarations</key><array>
    <dict><key>UTTypeIdentifier</key><string>io.github.emadabdelhamied.lintel.site</string>
      <key>UTTypeDescription</key><string>Lintel page</string>
      <key>UTTypeConformsTo</key><array><string>public.data</string></array></dict>
    <dict><key>UTTypeIdentifier</key><string>io.github.emadabdelhamied.lintel.pin</string>
      <key>UTTypeDescription</key><string>Lintel pin</string>
      <key>UTTypeConformsTo</key><array><string>public.data</string></array></dict>
  </array>"
  if [[ "$4" == "0" && -n "$SPARKLE_PUBLIC_KEY" && -n "$SPARKLE_FEED_URL" ]]; then
    updates="<key>SUPublicEDKey</key><string>$SPARKLE_PUBLIC_KEY</string>
  <key>SUFeedURL</key><string>$SPARKLE_FEED_URL</string>
  <key>SUEnableAutomaticChecks</key><true/>"
  fi
  cat > "$1" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>$2</string>
  <key>CFBundleIdentifier</key><string>$3</string>
  <key>CFBundleName</key><string>$2</string>
  <key>CFBundleDisplayName</key><string>$2</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>CFBundleIconFile</key><string>Lintel</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSPrincipalClass</key><string>PCEFApplication</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
  <key>NSCameraUsageDescription</key><string>Websites you allow can use the camera.</string>
  <key>NSMicrophoneUsageDescription</key><string>Websites you allow can use the microphone.</string>
  <key>NSLocationUsageDescription</key><string>Websites you allow can use your location.</string>
  <key>NSLocationWhenInUseUsageDescription</key><string>Websites you allow can use your location.</string>
  <key>NSBluetoothAlwaysUsageDescription</key><string>Lintel uses Bluetooth to sign in with a passkey from your phone or another nearby device, and for websites you allow to use Bluetooth devices.</string>
  <key>NSBluetoothPeripheralUsageDescription</key><string>Lintel uses Bluetooth to sign in with a passkey from your phone or another nearby device.</string>
  <key>NSLocalNetworkUsageDescription</key><string>Websites you allow, and casting to devices, can reach your local network.</string>
  <key>NSAudioCaptureUsageDescription</key><string>Websites you allow can record audio.</string>
  <key>CFBundleURLTypes</key><array><dict>
    <key>CFBundleURLName</key><string>Web site URL</string>
    <key>CFBundleURLSchemes</key><array><string>http</string><string>https</string></array>
  </dict></array>
  $agent
  $transport
  $types
  $updates
</dict></plist>
PLIST
}

plist "$APP/Contents/Info.plist" "$NAME" "$BUNDLE_ID" 0
# The app is the only executable that may run the PCEFApplication class; helpers ignore it.
for suffix in "" " (GPU)" " (Renderer)" " (Plugin)" " (Alerts)"; do
  helper="$NAME Helper$suffix"
  dir="$APP/Contents/Frameworks/$helper.app/Contents"
  mkdir -p "$dir/MacOS"
  cp "$BIN/PlinthChromiumHelper" "$dir/MacOS/$helper"
  id_suffix="${${suffix//[ ()]/}:l}"
  plist "$dir/Info.plist" "$helper" "$BUNDLE_ID.helper${id_suffix:+.$id_suffix}" 1
done

# Sign inside out: the framework, the helpers, then the app.
if [[ "$IDENTITY" == "-" ]]; then
  codesign --force --sign - "$APP/Contents/Frameworks/Chromium Embedded Framework.framework" >/dev/null 2>&1
  codesign --force --deep --sign - "$APP/Contents/Frameworks/Sparkle.framework" >/dev/null 2>&1
  for helper in "$APP"/Contents/Frameworks/*Helper*.app(N); do codesign --force --sign - "$helper" >/dev/null 2>&1; done
  codesign --force --sign - "$APP" >/dev/null 2>&1
else
  runtime=()
  helper_entitlements=()
  if (( HARDENED )); then
    runtime=(--options runtime --timestamp)
    helper_entitlements=(--entitlements Signing/Helper.entitlements)
  fi
  app_entitlements=()
  # Under the hardened runtime macOS gives the camera, microphone and location only to an app entitled to them.
  (( HARDENED )) && app_entitlements=(--entitlements Signing/App.entitlements)
  if [[ -n "$PROFILE" ]]; then
    decoded="$OUT_DIR/profile.plist"
    security cms -D -i "$PROFILE" > "$decoded"
    pb() { /usr/libexec/PlistBuddy -c "Print :$1" "$decoded" 2>/dev/null; }
    TEAM_ID="$(pb TeamIdentifier:0)"
    APP_ID="$(pb Entitlements:com.apple.application-identifier || pb Entitlements:application-identifier)"
    if [[ "$APP_ID" != "$TEAM_ID.$BUNDLE_ID" ]]; then
      echo "The profile is for $APP_ID, not $TEAM_ID.$BUNDLE_ID." >&2
      exit 65
    fi
    if ! pb Entitlements:com.apple.developer.icloud-container-identifiers | grep -q "iCloud.io.github.emadabdelhamied.Lintel"; then
      echo "The profile doesn't include the iCloud container iCloud.io.github.emadabdelhamied.Lintel." >&2
      exit 65
    fi
    entitlements="$OUT_DIR/PlinthChromium.entitlements"
    sed "s/TEAM_ID/$TEAM_ID/g" Signing/PlinthChromium.entitlements > "$entitlements"
    (( HARDENED )) && /usr/libexec/PlistBuddy -c "Merge Signing/App.entitlements" "$entitlements" >/dev/null
    # A Developer ID (distribution) profile talks to CloudKit's Production environment; a development one
    # (it allows a debugger) to Development.
    if [[ "$(pb Entitlements:get-task-allow || echo false)" != "true" ]]; then
      /usr/libexec/PlistBuddy -c "Add :com.apple.developer.icloud-container-environment string Production" "$entitlements"
    fi
    cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"
    rm -f "$decoded"
    app_entitlements=(--entitlements "$entitlements")
    echo "Signing with iCloud for team $TEAM_ID."
  else
    echo "Signing without a provisioning profile: this build has no iCloud." >&2
  fi
  # The framework's own libraries (GL, Vulkan, the sandbox) are signed one by one first; notarization
  # rejects any that keep CEF's signature.
  for lib in "$APP/Contents/Frameworks/Chromium Embedded Framework.framework/Libraries"/*.dylib(N); do
    codesign --force --sign "$IDENTITY" "${runtime[@]}" "$lib"
  done
  codesign --force --sign "$IDENTITY" "${runtime[@]}" "$APP/Contents/Frameworks/Chromium Embedded Framework.framework"
  # Sparkle's own pieces first, as its docs say (the Downloader keeps its entitlements).
  sparkle="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
  codesign --force --sign "$IDENTITY" "${runtime[@]}" "$sparkle/XPCServices/Installer.xpc"
  codesign --force --sign "$IDENTITY" "${runtime[@]}" --preserve-metadata=entitlements "$sparkle/XPCServices/Downloader.xpc"
  codesign --force --sign "$IDENTITY" "${runtime[@]}" "$sparkle/Autoupdate"
  codesign --force --sign "$IDENTITY" "${runtime[@]}" "$sparkle/Updater.app"
  codesign --force --sign "$IDENTITY" "${runtime[@]}" "$APP/Contents/Frameworks/Sparkle.framework"
  for helper in "$APP"/Contents/Frameworks/*Helper*.app(N); do
    codesign --force --sign "$IDENTITY" "${runtime[@]}" "${helper_entitlements[@]}" "$helper"
  done
  codesign --force --sign "$IDENTITY" "${runtime[@]}" "${app_entitlements[@]}" "$APP"
  codesign --verify --strict "$APP"
fi
# Register the build so macOS knows its drag types straight away.
if [[ "${SKIP_REGISTER:-0}" != 1 ]]; then
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" >/dev/null 2>&1 || true
fi
echo "$APP"
