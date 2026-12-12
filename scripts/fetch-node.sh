#!/bin/bash
# Builds a universal (arm64 + x86_64) Node.js binary from the official nodejs.org releases, verifies the
# SHA-256 of every download, signs it for the hardened runtime (V8 needs the JIT entitlements), and prints its path.
# Cached under .cache/, so it downloads once. Used by the Release build to bundle Node inside Ulna.app.
set -euo pipefail

VERSION="${NODE_VERSION:-v26.15.0}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CACHE="${1:-$ROOT/.cache}/node-$VERSION"
OUT="$CACHE/node"

if [ -x "$OUT" ] && "$OUT" --version >/dev/null 2>&1; then echo "$OUT"; exit 0; fi

mkdir -p "$CACHE"
BASE="https://nodejs.org/dist/$VERSION"
curl -fsSL "$BASE/SHASUMS256.txt" -o "$CACHE/SHASUMS256.txt"

for arch in arm64 x64; do
  name="node-$VERSION-darwin-$arch.tar.gz"
  if [ ! -f "$CACHE/$name" ]; then curl -fsSL "$BASE/$name" -o "$CACHE/$name"; fi
  expected="$(grep " $name\$" "$CACHE/SHASUMS256.txt" | cut -d' ' -f1)"
  actual="$(shasum -a 256 "$CACHE/$name" | cut -d' ' -f1)"
  if [ -z "$expected" ] || [ "$expected" != "$actual" ]; then
    echo "error: checksum mismatch for $name" >&2; rm -f "$CACHE/$name"; exit 1
  fi
  tar -xzf "$CACHE/$name" -C "$CACHE" --strip-components=2 "node-$VERSION-darwin-$arch/bin/node"
  mv "$CACHE/node" "$CACHE/node-$arch"
done

lipo -create "$CACHE/node-arm64" "$CACHE/node-x64" -output "$OUT"
rm -f "$CACHE/node-arm64" "$CACHE/node-x64"
codesign --force --sign - --options runtime --entitlements "$ROOT/scripts/node.entitlements" "$OUT"
"$OUT" --version >/dev/null
echo "$OUT"
