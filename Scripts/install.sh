#!/usr/bin/env bash
# Builds Konvert and installs it to /Applications (needed for "Open at login"), then relaunches it.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
DEST=/Applications/Konvert.app

pkill -f "Konvert.app/Contents/MacOS/Konvert" 2>/dev/null || true
"$ROOT/Scripts/package_app.sh" release
rm -rf "$DEST"
ditto "$ROOT/build/Konvert.app" "$DEST"
open "$DEST"

for _ in {1..15}; do
  if pgrep -f "$DEST/Contents/MacOS/Konvert" >/dev/null; then
    echo "OK: installed $DEST and running."
    exit 0
  fi
  sleep 0.4
done
echo "ERROR: Konvert didn't start from $DEST" >&2
exit 1
