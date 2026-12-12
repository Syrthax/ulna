#!/bin/bash
# Builds a release of Ulna: signed app, DMG, Sparkle update zip and appcast. Optionally notarizes.
#
#   scripts/release.sh                 ad-hoc signed (runs on this Mac; other Macs need "Open Anyway")
#   ULNA_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" scripts/release.sh
#   ... plus NOTARY_PROFILE=<keychain profile made with `xcrun notarytool store-credentials`> to notarize + staple
#
# Output goes to dist/: Ulna-<version>.dmg, Ulna-<version>-macOS.zip (what Sparkle downloads), appcast.xml, SHA256SUMS.
# The appcast is signed with the EdDSA key in the login keychain (made by Sparkle's generate_keys) or the key file
# named in SPARKLE_KEY_FILE.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
IDENTITY="${ULNA_SIGN_IDENTITY:--}"
TAG_PREFIX="${ULNA_DOWNLOAD_PREFIX:-https://github.com/Syrthax/ulna/releases/download}"
BUILD="$ROOT/build/release"
DIST="$ROOT/dist"
export PATH="/opt/homebrew/bin:$PATH"

command -v xcodegen >/dev/null || { echo "error: brew install xcodegen" >&2; exit 1; }

echo "==> Generating project"
xcodegen generate >/dev/null
VERSION="$(awk -F'"' '/MARKETING_VERSION/ {print $2; exit}' project.yml)"
echo "==> Building Ulna $VERSION (signing: $IDENTITY)"

rm -rf "$BUILD" "$DIST"
mkdir -p "$DIST"
SIGN_ARGS=(CODE_SIGN_IDENTITY="$IDENTITY")
if [ "$IDENTITY" != "-" ]; then SIGN_ARGS+=(OTHER_CODE_SIGN_FLAGS="--timestamp"); fi
xcodebuild -scheme Ulna -configuration Release -derivedDataPath "$BUILD" "${SIGN_ARGS[@]}" build | tail -n 5
APP="$BUILD/Build/Products/Release/Ulna.app"
test -d "$APP" || { echo "error: build failed" >&2; exit 1; }

if [ "$IDENTITY" != "-" ]; then
  echo "==> Re-signing nested code (hardened runtime + timestamp)"
  SPARKLE="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
  sign() { codesign --force --options runtime --timestamp --sign "$IDENTITY" "$@"; }
  for item in "$SPARKLE"/XPCServices/*.xpc "$SPARKLE/Autoupdate" "$SPARKLE/Updater.app"; do
    [ -e "$item" ] && sign "$item"
  done
  sign "$APP/Contents/Frameworks/Sparkle.framework"
  # V8 needs the JIT entitlements; the entitlements file is the same one fetch-node.sh signs with.
  sign --entitlements "$ROOT/scripts/node.entitlements" "$APP/Contents/Resources/node"
  sign --preserve-metadata=entitlements "$APP"
fi

echo "==> Verifying signature"
codesign --verify --deep --strict --verbose=1 "$APP"
"$APP/Contents/Resources/node" --version >/dev/null || { echo "error: bundled node does not run" >&2; exit 1; }

notarize() {
  local file="$1"
  echo "==> Notarizing $(basename "$file") (this takes a few minutes)"
  xcrun notarytool submit "$file" --keychain-profile "$NOTARY_PROFILE" --wait
}

if [ -n "${NOTARY_PROFILE:-}" ]; then
  [ "$IDENTITY" != "-" ] || { echo "error: notarization needs a Developer ID identity" >&2; exit 1; }
  ditto -c -k --keepParent "$APP" "$BUILD/notarize.zip"
  notarize "$BUILD/notarize.zip"
  xcrun stapler staple "$APP"
fi

echo "==> Update archive"
ZIP="$DIST/Ulna-$VERSION-macOS.zip"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

echo "==> DMG"
STAGE="$BUILD/dmg"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
DMG="$DIST/Ulna-$VERSION.dmg"
hdiutil create -volname "Ulna $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
if [ "$IDENTITY" != "-" ]; then codesign --force --timestamp --sign "$IDENTITY" "$DMG"; fi
if [ -n "${NOTARY_PROFILE:-}" ]; then notarize "$DMG"; xcrun stapler staple "$DMG"; fi

echo "==> Appcast"
TOOLS="$(find "$BUILD/SourcePackages/artifacts" -name generate_appcast -type f 2>/dev/null | head -1)"
if [ -n "$TOOLS" ]; then
  APPCAST_DIR="$BUILD/appcast"
  mkdir -p "$APPCAST_DIR"
  cp "$ZIP" "$APPCAST_DIR/"
  KEY_ARGS=()
  [ -n "${SPARKLE_KEY_FILE:-}" ] && KEY_ARGS=(--ed-key-file "$SPARKLE_KEY_FILE")
  "$TOOLS" "${KEY_ARGS[@]}" --download-url-prefix "$TAG_PREFIX/v$VERSION/" "$APPCAST_DIR" >/dev/null
  cp "$APPCAST_DIR/appcast.xml" "$DIST/appcast.xml"
else
  echo "warning: Sparkle's generate_appcast not found; no appcast written" >&2
fi

( cd "$DIST" && shasum -a 256 *.dmg *.zip > SHA256SUMS )
echo "==> Done"
ls -lh "$DIST"
