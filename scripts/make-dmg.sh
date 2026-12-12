#!/bin/bash
# Builds the installer disk image: scripts/make-dmg.sh <Ulna.app> <out.dmg> [version]
# A styled window: background art, app -> Applications, a Recommended Tools installer, the credit line.
# The window layout is written straight into the image with dmgbuild (no Finder scripting, so it works the same on a
# release Mac and on CI), then read back to prove the background really is set.
set -euo pipefail

APP="$1"
OUT="$2"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CACHE="$ROOT/.cache/dmgbuild-venv"
WORK="$(mktemp -d /tmp/ulna-dmg.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

[ -d "$APP" ] || { echo "error: no app at $APP" >&2; exit 1; }

if [ ! -x "$CACHE/bin/dmgbuild" ]; then
  echo "   installing dmgbuild (once)"
  python3 -m venv "$CACHE"
  "$CACHE/bin/pip" install -q dmgbuild
fi

echo "   background"
swift "$ROOT/scripts/dmg/background.swift" "$WORK/background.png" >/dev/null

cat > "$WORK/settings.py" <<PY
import os
app = os.environ["ULNA_APP"]
root = os.environ["ULNA_ROOT"]
icon = os.path.join(app, "Contents/Resources/AppIcon.icns")

format = "UDZO"
filesystem = "HFS+"
files = [
    app,
    os.path.join(root, "scripts/dmg/Recommended Tools.command"),
    os.path.join(root, "scripts/dmg/Copy Fix Command.command"),
]
symlinks = {"Applications": "/Applications"}
background = os.environ["ULNA_BACKGROUND"]
if os.path.exists(icon):
    icon = icon  # the disk shows Ulna's own icon

# Content size in points; the background is drawn at exactly this size.
window_rect = ((200, 120), (660, 560))
default_view = "icon-view"
show_icon_preview = False
include_icon_view_settings = True
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
icon_size = 80
text_size = 12
arrange_by = None
icon_locations = {
    "Ulna.app": (120, 165),
    "Applications": (290, 165),
    "Recommended Tools.command": (525, 165),
    "Copy Fix Command.command": (565, 458),
}
PY

echo "   building"
rm -f "$OUT"
ULNA_APP="$APP" ULNA_ROOT="$ROOT" ULNA_BACKGROUND="$WORK/background.png" \
  "$CACHE/bin/dmgbuild" -s "$WORK/settings.py" "Ulna" "$OUT" >/dev/null

echo "   checking the saved layout"
MOUNT="$WORK/mount"
mkdir -p "$MOUNT"
hdiutil attach "$OUT" -readonly -nobrowse -noautoopen -mountpoint "$MOUNT" -quiet
RESULT=0
"$CACHE/bin/python" - "$MOUNT" <<'PY' || RESULT=$?
import os, sys
from ds_store import DSStore
mount = sys.argv[1]
problems = []
with DSStore.open(os.path.join(mount, ".DS_Store"), "r") as store:
    entries = {(e.filename, e.code): e.value for e in store}
view = entries.get((".", b"icvp"), {})
if view.get("backgroundType") != 2:
    problems.append("background picture is not set (backgroundType=%r)" % view.get("backgroundType"))
if view.get("iconSize") != 80.0:
    problems.append("icon size is %r, expected 80" % view.get("iconSize"))
for name in ("Ulna.app", "Applications", "Recommended Tools.command", "Copy Fix Command.command"):
    if (name, b"Iloc") not in entries:
        problems.append("no position saved for " + name)
if not os.path.exists(os.path.join(mount, ".background.png")):
    problems.append("the background image is missing")
if problems:
    print("error: DMG layout is wrong:\n  " + "\n  ".join(problems), file=sys.stderr)
    sys.exit(1)
print("   layout ok: background set, icons placed")
PY
hdiutil detach "$MOUNT" -quiet || { sleep 2; hdiutil detach "$MOUNT" -quiet -force; }
exit "$RESULT"
