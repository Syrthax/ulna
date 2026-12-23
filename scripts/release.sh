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
SIGN_ARGS=(CODE_SIGN_IDENTITY="$IDENTITY" ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO)
if [ "$IDENTITY" != "-" ]; then SIGN_ARGS+=(OTHER_CODE_SIGN_FLAGS="--timestamp"); fi
xcodebuild -scheme Ulna -configuration Release -derivedDataPath "$BUILD" "${SIGN_ARGS[@]}" build | tail -n 5
APP="$BUILD/Build/Products/Release/Ulna.app"
test -d "$APP" || { echo "error: build failed" >&2; exit 1; }

# Sparkle ships signed by its authors. The hardened runtime only loads a framework signed by the same team as the app
# (or not at all), so every nested piece is re-signed with the app's own identity, ad-hoc builds included.
echo "==> Re-signing nested code ($IDENTITY)"
TIMESTAMP="--timestamp"
[ "$IDENTITY" = "-" ] && TIMESTAMP="--timestamp=none"
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
sign() { codesign --force --options runtime $TIMESTAMP --sign "$IDENTITY" "$@"; }
for item in "$SPARKLE"/XPCServices/*.xpc "$SPARKLE/Autoupdate" "$SPARKLE/Updater.app"; do
  [ -e "$item" ] && sign "$item"
done
sign "$APP/Contents/Frameworks/Sparkle.framework"
# V8 needs the JIT entitlements; the entitlements file is the same one fetch-node.sh signs with.
sign --entitlements "$ROOT/scripts/node.entitlements" "$APP/Contents/Resources/node"
if [ "$IDENTITY" = "-" ]; then
  sign --preserve-metadata=identifier,flags --entitlements "$ROOT/scripts/app-adhoc.entitlements" "$APP"
else
  sign --preserve-metadata=identifier,entitlements,flags "$APP"
fi

echo "==> Verifying signature"
codesign --verify --deep --strict --verbose=1 "$APP"
"$APP/Contents/Resources/node" --version >/dev/null || { echo "error: bundled node does not run" >&2; exit 1; }

# Without the public key the app would never accept an update, and nothing would say so.
for key in SUPublicEDKey SUFeedURL; do
  plutil -extract "$key" raw "$APP/Contents/Info.plist" >/dev/null 2>&1 || { echo "error: $key missing from the app's Info.plist" >&2; exit 1; }
done

echo "==> Launch check"
"$APP/Contents/MacOS/Ulna" >"$BUILD/launch.log" 2>&1 &
LAUNCHED=$!
sleep 6
if ! kill -0 "$LAUNCHED" 2>/dev/null; then
  echo "error: the release build exits on launch:" >&2; tail -5 "$BUILD/launch.log" >&2; exit 1
fi
kill -9 "$LAUNCHED" 2>/dev/null || true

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
DMG="$DIST/Ulna-$VERSION.dmg"
"$ROOT/scripts/make-dmg.sh" "$APP" "$DMG" "$VERSION"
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
  "$TOOLS" ${KEY_ARGS[@]+"${KEY_ARGS[@]}"} --download-url-prefix "$TAG_PREFIX/v$VERSION/" "$APPCAST_DIR" >/dev/null 2>&1 || true
  # generate_appcast can fail to reach the keychain from a script, so sign the archive with sign_update and put the
  # signature in the feed ourselves. Sparkle refuses an update whose signature is missing.
  if ! grep -q "sparkle:edSignature" "$APPCAST_DIR/appcast.xml"; then
    SIGNATURE="$("$(dirname "$TOOLS")/sign_update" ${KEY_ARGS[@]+"${KEY_ARGS[@]}"} "$ZIP")"
    case "$SIGNATURE" in *edSignature*) ;; *) echo "error: could not sign the update archive" >&2; exit 1 ;; esac
    sed -i '' -E "s|length=\"[0-9]+\"|$SIGNATURE|" "$APPCAST_DIR/appcast.xml"
  fi
  # Release notes: docs/release-notes/<version>.html goes into the appcast entry (Sparkle's dialog and Ulna's bell show it).
  # NOTES_SINCE=<last released version>: every version after it, newest first (for releases that skip versions).
  NOTES="$ROOT/docs/release-notes/$VERSION.html"
  if [ -f "$NOTES" ]; then
    python3 - "$APPCAST_DIR/appcast.xml" "$ROOT/docs/release-notes" "$VERSION" "${NOTES_SINCE:-}" <<'PY'
import os, sys
path, folder, current, since = sys.argv[1:5]
def key(version): return tuple(int(part) for part in version.split("."))
versions = [name[:-5] for name in os.listdir(folder) if name.endswith(".html")]
if since:
    chosen = sorted((v for v in versions if key(since) < key(v) <= key(current)), key=key, reverse=True)
else:
    chosen = [current]
notes = "\n".join(open(os.path.join(folder, v + ".html")).read() for v in chosen).replace("]]>", "]]]]><![CDATA[>")
xml = open(path).read()
if "<description>" not in xml:
    xml = xml.replace("<enclosure", "<description><![CDATA[%s]]></description>\n            <enclosure" % notes, 1)
open(path, "w").write(xml)
PY
  fi
  cp "$APPCAST_DIR/appcast.xml" "$DIST/appcast.xml"
else
  echo "warning: Sparkle's generate_appcast not found; no appcast written" >&2
fi

( cd "$DIST" && shasum -a 256 *.dmg *.zip > SHA256SUMS )
echo "==> Done"
ls -lh "$DIST"
