#!/usr/bin/env bash
# swift test via Scripts/swift.sh. Passes the CLT's Testing.framework path explicitly and
# disables cross-import overlays: this CLT ships _Testing_Foundation.framework without its
# module files, and nothing here needs the Foundation overlay.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

FW="$HOME/Library/Caches/konvert-toolchain/Library/Developer/Frameworks"
[[ -d "$FW" ]] || FW=/Library/Developer/CommandLineTools/Library/Developer/Frameworks

exec "$ROOT/Scripts/swift.sh" test \
  -Xswiftc -F -Xswiftc "$FW" \
  -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays \
  -Xlinker -F -Xlinker "$FW" -Xlinker -rpath -Xlinker "$FW" \
  "$@"
