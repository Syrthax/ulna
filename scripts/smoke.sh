#!/bin/bash
# End-to-end smoke test of a Debug build of Ulna, using the app's own -UlnaDebugSnapshot hook (XCUITest is not
# usable on every machine). It launches the real app on a throwaway project and checks:
#   1. launch      the window draws and the editor shows the opened file
#   2. gutter      a git-modified file shows change markers (look at the PNG)
#   3. conflicts   a file with conflict markers shows the Accept links (look at the PNG)
#   4. large file  a 60,000-line file opens and renders without hanging
#   5. crash       unsaved typing survives `kill -9` and comes back after relaunch (session restore)
# Needs: Accessibility permission for the terminal (step 5 types with System Events), git, a built Debug app.
#
#   scripts/smoke.sh [path/to/Ulna.app]      PNGs and text dumps are kept in $SMOKE_OUT (default: a temp folder)
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:-$ROOT/build/dd/Build/Products/Debug/Ulna.app}"
BIN="$APP/Contents/MacOS/Ulna"
OUT="${SMOKE_OUT:-$(mktemp -d /tmp/ulna-smoke.XXXXXX)}"
PROJECT="$(mktemp -d /tmp/ulna-smoke-project.XXXXXX)"
mkdir -p "$OUT"
FAILED=0
PID=""

[ -x "$BIN" ] || { echo "error: no app at $APP (build the Debug scheme first)"; exit 2; }

pass() { echo "  PASS  $1"; }
fail() { echo "  FAIL  $1"; FAILED=1; }

stop_app() {
  [ -n "$PID" ] && kill -9 "$PID" 2>/dev/null
  PID=""
  sleep 0.5
}
cleanup() {
  stop_app
  # Forget the session this run saved for the throwaway folder.
  for file in "$HOME"/Library/Application\ Support/Ulna/Sessions/*/session.json; do
    [ -f "$file" ] && grep -q "$PROJECT" "$file" && rm -rf "$(dirname "$file")"
  done
  rm -rf "$PROJECT"
}
trap cleanup EXIT

# --- fixture project -----------------------------------------------------------------------------------------
cd "$PROJECT"
git init -q -b main .
git config user.email smoke@example.com; git config user.name smoke
cat > main.c <<'C'
#include <stdio.h>

int add(int a, int b) { return a + b; }

int main(void) {
    printf("%d\n", add(1, 2));
    return 0;
}
C
printf 'one\ntwo\nthree\nfour\nfive\n' > notes.txt
git add -A && git commit -q -m init
# Uncommitted edits: a changed line, an added line, a removed line.
sed -i '' 's/add(1, 2)/add(3, 4)/' main.c
printf '    puts("extra");\n' >> main.c
sed -i '' '2d' notes.txt
cat > conflict.txt <<'C'
before
<<<<<<< HEAD
our change
=======
their change
>>>>>>> feature
after
C
awk 'BEGIN { for (i = 1; i <= 60000; i++) printf "    let value%d = compute(%d, \"text\")\n", i, i }' > big.swift
cd "$ROOT"

# launch NAME DELAY [args...]: starts the app with a snapshot after DELAY seconds, waits for the files to appear.
launch() {
  local name="$1" delay="$2"; shift 2
  rm -f "$OUT/$name.png" "$OUT/$name.txt"
  "$BIN" -UlnaDebugSnapshot "$OUT/$name" -UlnaDebugSnapshotDelay "$delay" -ApplePersistenceIgnoreState YES "$@" >"$OUT/$name.log" 2>&1 &
  PID=$!
  local waited=0
  while [ ! -s "$OUT/$name.txt" ] && [ "$waited" -lt $((delay + 25)) ]; do sleep 1; waited=$((waited + 1)); done
  sleep 0.5
}
editor_length() { grep -o 'len=[0-9]*' "$OUT/$1.txt" 2>/dev/null | head -1 | cut -d= -f2; }
check_snapshot() {
  local name="$1"
  [ -s "$OUT/$name.png" ] && pass "$name: window image written" || fail "$name: no window image"
  kill -0 "$PID" 2>/dev/null && pass "$name: app still running" || fail "$name: app exited"
}

echo "Smoke test: $APP"
echo "Output: $OUT"

echo "1. launch"
launch launch 4 -UlnaOpenFolder "$PROJECT" -UlnaOpenFile "$PROJECT/main.c"
check_snapshot launch
EXPECT=$(wc -c < "$PROJECT/main.c" | tr -d ' ')
[ "$(editor_length launch)" = "$EXPECT" ] && pass "launch: editor holds main.c ($EXPECT chars)" || fail "launch: editor length $(editor_length launch), expected $EXPECT"
stop_app

echo "2. gutter markers"
launch gutter 6 -UlnaOpenFolder "$PROJECT" -UlnaOpenFile "$PROJECT/notes.txt"
check_snapshot gutter
echo "  INFO  inspect $OUT/gutter.png: a red notch where line 2 was removed"
stop_app

echo "3. merge conflict"
launch conflict 4 -UlnaOpenFolder "$PROJECT" -UlnaOpenFile "$PROJECT/conflict.txt"
check_snapshot conflict
echo "  INFO  inspect $OUT/conflict.png: tinted bands and Accept Current | Incoming | Both"
stop_app

echo "4. large file"
START=$(date +%s)
launch large 8 -UlnaOpenFolder "$PROJECT" -UlnaOpenFile "$PROJECT/big.swift"
check_snapshot large
EXPECT=$(wc -c < "$PROJECT/big.swift" | tr -d ' ')
[ "$(editor_length large)" = "$EXPECT" ] && pass "large: editor holds all $EXPECT chars" || fail "large: editor length $(editor_length large), expected $EXPECT"
echo "  INFO  took $(( $(date +%s) - START ))s including the 8s snapshot delay"
stop_app

echo "5. crash recovery (kill -9 with unsaved text)"
"$BIN" -UlnaOpenFolder "$PROJECT" -UlnaOpenFile "$PROJECT/notes.txt" -ApplePersistenceIgnoreState YES >"$OUT/crash-1.log" 2>&1 &
PID=$!
sleep 5
MARKER="UNSAVED_MARKER"
if osascript >/dev/null 2>&1 <<OSA
tell application "System Events"
  set frontmost of (first process whose unix id is $PID) to true
  delay 0.5
  tell (first process whose unix id is $PID)
    keystroke "$MARKER"
  end tell
end tell
OSA
then
  sleep 3   # the session is saved a second after the last edit
  stop_app  # kill -9: no chance to save anything on the way out
  ORIGINAL=$(wc -c < "$PROJECT/notes.txt" | tr -d ' ')
  launch restored 4 -UlnaOpenFolder "$PROJECT"
  check_snapshot restored
  WANT=$((ORIGINAL + ${#MARKER}))
  [ "$(editor_length restored)" = "$WANT" ] \
    && pass "restored: tab and unsaved text came back ($WANT chars)" \
    || fail "restored: editor length $(editor_length restored), expected $WANT (file has $ORIGINAL)"
  grep -q "$MARKER" "$PROJECT/notes.txt" && fail "restored: the file on disk was modified" || pass "restored: file on disk untouched"
else
  echo "  SKIP  could not type into the app (grant Accessibility access to this terminal)"
fi
stop_app

echo
[ "$FAILED" = 0 ] && echo "Smoke test passed." || echo "Smoke test FAILED. See $OUT"
exit "$FAILED"
