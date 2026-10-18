#!/usr/bin/env bash
# Dev loop: quit the running app, package, relaunch, verify it stays up.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
APP_NAME=${APP_NAME:-Konvert}
PROCESS="${APP_NAME}.app/Contents/MacOS/${APP_NAME}"

pkill -f "$PROCESS" 2>/dev/null || true
"$ROOT/Scripts/package_app.sh" release
open "$ROOT/build/${APP_NAME}.app"

for _ in {1..15}; do
  if pgrep -f "$PROCESS" >/dev/null; then
    echo "OK: ${APP_NAME} is running (menu bar)."
    exit 0
  fi
  sleep 0.4
done
echo "ERROR: ${APP_NAME} exited immediately. Check Console.app → Crash Reports." >&2
exit 1
