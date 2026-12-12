#!/bin/bash
# Builds the installer disk image: scripts/make-dmg.sh <Ulna.app> <out.dmg> [version]
# A styled window (background art, app -> Applications, a Recommended Tools installer, the credit line). The Finder
# styling is done with AppleScript; if that isn't possible (no Finder, no permission) the DMG is still produced, just plain.
set -euo pipefail

APP="$1"
OUT="$2"
VERSION="${3:-}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VOLUME="Ulna"
MOUNT="/Volumes/$VOLUME"
WORK="$(mktemp -d /tmp/ulna-dmg.XXXXXX)"
RW="$WORK/rw.dmg"

[ -d "$APP" ] || { echo "error: no app at $APP" >&2; exit 1; }
if [ -e "$MOUNT" ]; then echo "error: $MOUNT is already mounted; eject it first" >&2; exit 1; fi
cleanup() { hdiutil detach "$MOUNT" -quiet -force 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT

echo "   background"
swift "$ROOT/scripts/dmg/background.swift" "$WORK/background.png" >/dev/null

SIZE_MB=$(( $(du -sm "$APP" | cut -f1) + 60 ))
hdiutil create -size "${SIZE_MB}m" -fs HFS+ -volname "$VOLUME" -ov "$RW" >/dev/null
hdiutil attach "$RW" -readwrite -noverify -noautoopen -mountpoint "$MOUNT" >/dev/null

ditto "$APP" "$MOUNT/Ulna.app"
ln -s /Applications "$MOUNT/Applications"
cp "$ROOT/scripts/dmg/Recommended Tools.command" "$MOUNT/Recommended Tools.command"
chmod +x "$MOUNT/Recommended Tools.command"
mkdir "$MOUNT/.background"
cp "$WORK/background.png" "$MOUNT/.background/background.png"
# The disk shows Ulna's own icon.
if [ -f "$APP/Contents/Resources/AppIcon.icns" ]; then
  cp "$APP/Contents/Resources/AppIcon.icns" "$MOUNT/.VolumeIcon.icns"
  SetFile -a C "$MOUNT" 2>/dev/null || true
fi

echo "   window layout"
style() {
  osascript <<OSA
tell application "Finder"
  tell disk "$VOLUME"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 860, 678}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 100
    set text size of viewOptions to 13
    set background picture of viewOptions to file ".background:background.png"
    set position of item "Ulna.app" of container window to {170, 160}
    set position of item "Applications" of container window to {490, 160}
    set position of item "Recommended Tools.command" of container window to {560, 340}
    update without registering applications
    delay 2
    close
    open
    delay 2
  end tell
end tell
OSA
}
# Finder can sit on a permission prompt: give it a minute instead of hanging the release.
style >"$WORK/style.log" 2>&1 &
STYLE_PID=$!
for _ in $(seq 1 60); do kill -0 "$STYLE_PID" 2>/dev/null || break; sleep 1; done
if kill -0 "$STYLE_PID" 2>/dev/null; then kill "$STYLE_PID" 2>/dev/null; echo "warning: Finder styling timed out; the DMG will have a plain window" >&2
elif ! wait "$STYLE_PID"; then echo "warning: Finder styling failed ($(tail -1 "$WORK/style.log")); the DMG will have a plain window" >&2
fi
[ -f "$MOUNT/.DS_Store" ] && echo "   layout saved" || echo "warning: no .DS_Store was written" >&2
chflags hidden "$MOUNT/.background" 2>/dev/null || true
chmod -Rf go-w "$MOUNT" 2>/dev/null || true
sync
hdiutil detach "$MOUNT" -quiet || { sleep 3; hdiutil detach "$MOUNT" -quiet -force; }

echo "   compressing"
rm -f "$OUT"
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -o "$OUT" >/dev/null
