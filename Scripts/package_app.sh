#!/usr/bin/env bash
# Builds Konvert.app: release binary, Info.plist, bundled helper tools, codesign.
# Ad-hoc signed by default; set APP_IDENTITY="Developer ID Application: ..." for releases.
# Version (T17w): CFBundleShortVersionString from the newest v<x.y.z> tag (git describe), else the VERSION file;
# CFBundleVersion = commit count. Bundles CHANGELOG.md (What's new) and LICENSES/ (About window). The LGPL source offer
# URL comes from SOURCE_OFFER_URL (placeholder until the release domain exists; Scripts/make_dmg.sh warns about it).
set -euo pipefail

CONF=${1:-release}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

APP_NAME=${APP_NAME:-Konvert}
BUNDLE_ID=${BUNDLE_ID:-online.jonasjancke.konvert}
MACOS_MIN_VERSION=${MACOS_MIN_VERSION:-14.0}
APP_IDENTITY=${APP_IDENTITY:-}
SOURCE_OFFER_URL=${SOURCE_OFFER_URL:-https://example.invalid/konvert/source}

"$ROOT/Scripts/swift.sh" build -c "$CONF" --product "$APP_NAME"
"$ROOT/Scripts/swift.sh" build -c "$CONF" --product konvert-cli
BIN_DIR=$("$ROOT/Scripts/swift.sh" build -c "$CONF" --show-bin-path)

# MARKETING_VERSION, BUILD_NUMBER, GIT_DESCRIBE, IS_RELEASE (parsing: ReleaseVersion in KonvertCore, tested).
GIT_DESCRIBE_LINE=$(git describe --tags --long --dirty --match 'v[0-9]*' 2>/dev/null || true)
GIT_COMMIT_COUNT=$(git rev-list --count HEAD 2>/dev/null || true)
eval "$("$BIN_DIR/konvert-cli" version --env --describe "$GIT_DESCRIBE_LINE" --count "$GIT_COMMIT_COUNT" \
  --fallback "$ROOT/VERSION")"
# Every bundled helper needs a LICENSES/ notice (Applies-To), or there's nothing to package.
"$BIN_DIR/konvert-cli" licenses "$ROOT/LICENSES" --check "$ROOT/Vendor/Tools" >/dev/null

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
    <key>KonvertGitDescribe</key><string>${GIT_DESCRIBE}</string>
    <key>KonvertSourceOfferURL</key><string>${SOURCE_OFFER_URL}</string>
    <key>NSHumanReadableCopyright</key><string>© $(date +%Y) Jonas Jancke</string>
    <!-- Finder services (right-click files: Services, or Quick Actions on some macOS versions), answered by
         Sources/Konvert/ServiceProvider.swift. FinderServiceTests keeps them in step with KonvertService
         (Sources/KonvertCore/FinderService.swift). NSRequiredContext, even empty, switches a service on by default;
         NSShouldActivateForServiceRequest false keeps Finder in front while the click wheel takes the keys.
         Picked up when the app launches (NSUpdateDynamicServices) or by /System/Library/CoreServices/pbs -update. -->
    <key>NSServices</key>
    <array>
        <dict>
            <key>NSMenuItem</key><dict><key>default</key><string>Convert with Konvert…</string></dict>
            <key>NSMessage</key><string>convertFiles</string>
            <key>NSPortName</key><string>${APP_NAME}</string>
            <key>NSSendFileTypes</key><array><string>public.item</string></array>
            <key>NSRequiredContext</key><dict/>
            <key>NSIconName</key><string>NSRefreshTemplate</string>
            <key>NSShouldActivateForServiceRequest</key><false/>
        </dict>
        <dict>
            <key>NSMenuItem</key><dict><key>default</key><string>Konvert Tools…</string></dict>
            <key>NSMessage</key><string>showTools</string>
            <key>NSPortName</key><string>${APP_NAME}</string>
            <key>NSSendFileTypes</key><array>
                <string>public.image</string><string>com.adobe.pdf</string><string>public.movie</string><string>public.audio</string>
            </array>
            <key>NSRequiredContext</key><dict/>
            <key>NSIconName</key><string>NSActionTemplate</string>
            <key>NSShouldActivateForServiceRequest</key><false/>
        </dict>
        <dict>
            <key>NSMenuItem</key><dict><key>default</key><string>Konvert: Copy Text (OCR)</string></dict>
            <key>NSMessage</key><string>copyText</string>
            <key>NSPortName</key><string>${APP_NAME}</string>
            <key>NSSendFileTypes</key><array><string>public.image</string><string>com.adobe.pdf</string></array>
            <key>NSRequiredContext</key><dict/>
            <key>NSIconName</key><string>NSActionTemplate</string>
            <key>NSShouldActivateForServiceRequest</key><false/>
        </dict>
    </array>
</dict>
</plist>
PLIST

cp "$BIN_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
# Document/PDF conversions run in this child process (60 s timeout, killed on hang), see ChildConversion.swift.
cp "$BIN_DIR/konvert-cli" "$APP/Contents/MacOS/konvert-cli"
[[ -f "$ROOT/Resources/AppIcon.icns" ]] && cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
# T17w: What's new reads the running version's section; the About window lists LICENSES/*.txt.
cp "$ROOT/CHANGELOG.md" "$APP/Contents/Resources/CHANGELOG.md"
ditto "$ROOT/LICENSES" "$APP/Contents/Resources/LICENSES"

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

echo "Created $APP ($MARKETING_VERSION build $BUILD_NUMBER, $GIT_DESCRIBE)"
[[ "$IS_RELEASE" == 1 ]] || echo "note: not a release build (no clean v<x.y.z> tag on HEAD)"
