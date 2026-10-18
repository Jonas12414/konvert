#!/usr/bin/env bash
# Runs `swift` from the Command Line Tools. This Mac's CLT 26.2 install still carries
# files from a 2023/24 CLT that break builds:
#   usr/include/swift/module.modulemap          -> "redefinition of module 'SwiftBridging'"
#   usr/lib/swift/pm/*/*.private.swiftinterface -> old PackageDescription API, manifest link errors
# While they exist, this runs an APFS clone of the CLT with them removed (instant, no extra disk).
# Permanent fix (then this script just execs swift):
#   sudo mkdir -p /Library/Developer/CommandLineTools-stale
#   Scripts/swift.sh --list-stale | while read f; do sudo mv "/Library/Developer/CommandLineTools/$f" /Library/Developer/CommandLineTools-stale/; done
set -euo pipefail

CLT=/Library/Developer/CommandLineTools

stale_files() {
  if [[ -f "$CLT/usr/include/swift/module.modulemap" && -f "$CLT/usr/include/swift/bridging.modulemap" ]]; then
    echo "usr/include/swift/module.modulemap"
  fi
  local f
  for f in "$CLT"/usr/lib/swift/pm/*/*.swiftmodule/*.private.swiftinterface; do
    if [[ -f "$f" && "$f" -ot "${f%.private.swiftinterface}.swiftinterface" ]]; then
      echo "${f#"$CLT"/}"
    fi
  done
}

STALE=$(stale_files)
if [[ "${1:-}" == "--list-stale" ]]; then
  [[ -n "$STALE" ]] && echo "$STALE"
  exit 0
fi

if [[ -n "$STALE" ]]; then
  CLONE="$HOME/Library/Caches/konvert-toolchain"
  if [[ ! -x "$CLONE/usr/bin/swift" || "$CLONE/usr/bin/swift" -ot "$CLT/usr/bin/swift" || ! -f "$CLONE/.cleaned" ]]; then
    rm -rf "$CLONE"
    mkdir -p "$CLONE"
    cp -cR "$CLT/usr" "$CLT/Library" "$CLONE/"
    ln -s "$CLT/SDKs" "$CLONE/SDKs"
    while IFS= read -r f; do rm -f "$CLONE/$f"; done <<<"$STALE"
    touch "$CLONE/.cleaned"
  fi
  export SDKROOT="${SDKROOT:-$(xcrun --show-sdk-path)}"
  exec "$CLONE/usr/bin/swift" "$@"
fi

exec swift "$@"
