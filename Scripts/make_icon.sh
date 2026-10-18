#!/usr/bin/env bash
# Regenerates Resources/AppIcon.icns from Scripts/make_icon.swift (PNG → ICNS via konvert-cli).
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

CLT=/Library/Developer/CommandLineTools
SWIFTC=swiftc
[[ -x "$HOME/Library/Caches/konvert-toolchain/usr/bin/swiftc" && -f "$CLT/usr/include/swift/module.modulemap" ]] \
  && SWIFTC="$HOME/Library/Caches/konvert-toolchain/usr/bin/swiftc"
SDKROOT=$(xcrun --show-sdk-path) "$SWIFTC" "$ROOT/Scripts/make_icon.swift" -o "$WORK/make_icon"
"$WORK/make_icon" "$WORK/AppIcon.png"

"$ROOT/Scripts/swift.sh" build -c release --product konvert-cli
CLI="$("$ROOT/Scripts/swift.sh" build -c release --show-bin-path)/konvert-cli"
mkdir -p "$ROOT/Resources"
"$CLI" convert "$WORK/AppIcon.png" --to icns --out "$WORK" >/dev/null
mv -f "$WORK/AppIcon.icns" "$ROOT/Resources/AppIcon.icns"
cp "$WORK/AppIcon.png" "$ROOT/Resources/AppIcon.png"
echo "Resources/AppIcon.icns updated"
