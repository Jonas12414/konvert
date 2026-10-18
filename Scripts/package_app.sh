#!/usr/bin/env bash
# Builds Konvert.app: release binary, Info.plist, bundled helper tools, codesign.
# Ad-hoc signed by default; set APP_IDENTITY="Developer ID Application: ..." for releases.
set -euo pipefail

CONF=${1:-release}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

APP_NAME=${APP_NAME:-Konvert}
BUNDLE_ID=${BUNDLE_ID:-online.jonasjancke.konvert}
MACOS_MIN_VERSION=${MACOS_MIN_VERSION:-14.0}
APP_IDENTITY=${APP_IDENTITY:-}
source "$ROOT/version.env"

"$ROOT/Scripts/swift.sh" build -c "$CONF" --product "$APP_NAME"
"$ROOT/Scripts/swift.sh" build -c "$CONF" --product konvert-cli
BIN_DIR=$("$ROOT/Scripts/swift.sh" build -c "$CONF" --show-bin-path)

APP="$ROOT/build/${APP_NAME}.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Tools"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key><string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundleExecutable</key><string>${APP_NAME}</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${MARKETING_VERSION}</string>
    <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key><string>${MACOS_MIN_VERSION}</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>LSUIElement</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>GitCommit</key><string>$(git rev-parse --short HEAD 2>/dev/null || echo unknown)</string>
</dict>
</plist>
PLIST

cp "$BIN_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
# Document/PDF conversions run in this child process (60 s timeout, killed on hang), see ChildConversion.swift.
cp "$BIN_DIR/konvert-cli" "$APP/Contents/MacOS/konvert-cli"
[[ -f "$ROOT/Resources/AppIcon.icns" ]] && cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

# Helper tools: Vendor/Tools/* (release builds, see docs/PLAN.md) override nothing at
# runtime in dev — Tools.path() falls back to Homebrew when a tool isn't bundled.
shopt -s nullglob
for tool in "$ROOT"/Vendor/Tools/*; do
  [[ -f "$tool" && -x "$tool" ]] && cp "$tool" "$APP/Contents/Resources/Tools/"
done
shopt -u nullglob

chmod -R u+w "$APP"
xattr -cr "$APP"

if [[ -z "$APP_IDENTITY" ]]; then
  SIGN=(--force --sign -)
else
  SIGN=(--force --timestamp --options runtime --sign "$APP_IDENTITY")
fi
for tool in "$APP"/Contents/Resources/Tools/*; do
  [[ -f "$tool" ]] && codesign "${SIGN[@]}" "$tool"
done
codesign "${SIGN[@]}" "$APP/Contents/MacOS/konvert-cli"
codesign "${SIGN[@]}" "$APP"

echo "Created $APP"
