#!/usr/bin/env bash
# Builds the installer DMG from a packaged app: the app, an Applications symlink, a drawn background
# (Scripts/make_dmg_background.swift, 1x + 2x in one TIFF) and the Finder icon layout.
#
#   Scripts/make_dmg.sh [path/to/App.app] [--no-layout] [--out-dir DIR]
#
#   default app      build/Konvert.app (Scripts/package_app.sh)
#   output           <out-dir>/<Name>-<version>.dmg, default build/; overwritten (hdiutil -ov)
#   --no-layout      skip Finder: no window layout, no Automation prompt (also KONVERT_DMG_NO_FINDER=1).
#                    Background folder and Applications symlink are still in the image.
#
# The layout step attaches the image visibly and asks Finder (AppleScript) to arrange the window, which needs
# Automation permission for Finder the first time (macOS asks). Run it on the release Mac at the terminal.
#
# UNSIGNED BY DESIGN until Jonas's Apple Developer enrolment: this script never runs codesign, notarytool or
# stapler. It prints the exact commands for a signed release at the end, with TEAM_ID / APPLE_ID placeholders.
# No `rm` anywhere: scratch lives in a mktemp -d folder that is left behind (the system cleans $TMPDIR).
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

APP="$ROOT/build/Konvert.app"
OUT_DIR="$ROOT/build"
LAYOUT=1
[[ "${KONVERT_DMG_NO_FINDER:-}" == "1" ]] && LAYOUT=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-layout) LAYOUT=0 ;;
    --out-dir) OUT_DIR=${2:?--out-dir needs a folder}; shift ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
    -*) echo "unknown option: $1" >&2; exit 2 ;;
    *) APP=$1 ;;
  esac
  shift
done

APP=${APP%/}
[[ -d "$APP/Contents" ]] || { echo "no app bundle at $APP (run Scripts/package_app.sh first)" >&2; exit 1; }
PLIST="$APP/Contents/Info.plist"
[[ -f "$PLIST" ]] || { echo "no Info.plist in $APP" >&2; exit 1; }

plist_value() { /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST" 2>/dev/null || true; }
NAME=$(plist_value CFBundleName)
VERSION=$(plist_value CFBundleShortVersionString)
BUILD=$(plist_value CFBundleVersion)
[[ -n "$NAME" ]] || NAME=$(basename "$APP" .app)
[[ -n "$VERSION" ]] || { echo "CFBundleShortVersionString missing in $PLIST" >&2; exit 1; }
SOURCE_OFFER=$(plist_value KonvertSourceOfferURL)

mkdir -p "$OUT_DIR"
OUT_DIR=$(cd "$OUT_DIR" && pwd)
DMG="$OUT_DIR/${NAME}-${VERSION}.dmg"
VOLNAME="$NAME $VERSION"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/make_dmg.XXXXXX")
STAGE="$WORK/stage"
mkdir -p "$STAGE/.background"
echo "Staging $NAME $VERSION ($BUILD) in $WORK"

ditto "$APP" "$STAGE/$NAME.app"
ln -s /Applications "$STAGE/Applications"

# Background: drawn per run (so a renamed app gets its own name in the text), 1x + 2x joined into one TIFF.
"$ROOT/Scripts/swift.sh" "$ROOT/Scripts/make_dmg_background.swift" \
  "$WORK/background.png" "$WORK/background@2x.png" "$NAME"
tiffutil -cathidpicheck "$WORK/background.png" "$WORK/background@2x.png" -out "$STAGE/.background/background.tiff"

# Finder layout. Coordinates match make_dmg_background.swift: window 660 × 400 content, app at {165, 200},
# Applications at {495, 200}, 128 pt icons. Bounds are {left, top, right, bottom} incl. the title bar.
layout_script() {
  cat <<APPLESCRIPT
on run argv
  set volumeName to item 1 of argv
  set appName to item 2 of argv
  tell application "Finder"
    tell disk volumeName
      open
      set current view of container window to icon view
      set toolbar visible of container window to false
      set statusbar visible of container window to false
      set the bounds of container window to {200, 120, 860, 548}
      set viewOptions to the icon view options of container window
      set arrangement of viewOptions to not arranged
      set icon size of viewOptions to 128
      set text size of viewOptions to 13
      set background picture of viewOptions to file ".background:background.tiff"
      set position of item (appName & ".app") of container window to {165, 200}
      set position of item "Applications" of container window to {495, 200}
      close
      open
      update without registering applications
      delay 2
      close
    end tell
  end tell
end run
APPLESCRIPT
}

if [[ "$LAYOUT" == "1" ]]; then
  RW="$WORK/rw.dmg"
  # Finder finds the disk by name: another mounted "<Name> <version>" would get the layout instead.
  [[ ! -e "/Volumes/$VOLNAME" ]] || { echo "/Volumes/$VOLNAME is already mounted; eject it first" >&2; exit 1; }
  # Headroom for Finder's .DS_Store and HFS+ overhead.
  SIZE_MB=$(( $(du -sm "$STAGE" | cut -f1) + 20 ))
  hdiutil create -srcfolder "$STAGE" -volname "$VOLNAME" -fs HFS+ -format UDRW -size "${SIZE_MB}m" -ov "$RW" >/dev/null
  # Mounted where Finder can see it (no -nobrowse) under /Volumes/<volname>, which `tell disk` needs.
  ATTACH=$(hdiutil attach "$RW" -readwrite -noverify -noautoopen)
  DEVICE=$(echo "$ATTACH" | awk '/Apple_HFS/ {print $1; exit}')
  [[ -n "$DEVICE" ]] || { echo "attach failed:"; echo "$ATTACH"; exit 1; } >&2
  echo "Arranging the window in Finder (asks for Automation permission the first time)…"
  if ! layout_script | osascript - "$VOLNAME" "$NAME"; then
    echo "Finder layout failed; detaching. Re-run with --no-layout to build without it." >&2
    hdiutil detach "$DEVICE" >/dev/null || hdiutil detach "$DEVICE" -force >/dev/null || true
    exit 1
  fi
  sync
  if ! hdiutil detach "$DEVICE" >/dev/null; then
    sleep 2
    hdiutil detach "$DEVICE" -force >/dev/null
  fi
  hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -ov -o "$DMG" >/dev/null
else
  echo "Skipping the Finder layout (--no-layout): Finder shows its default window for this image."
  hdiutil create -srcfolder "$STAGE" -volname "$VOLNAME" -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov "$DMG" >/dev/null
fi

hdiutil verify "$DMG" 2>&1 | tail -1
SIZE=$(du -h "$DMG" | cut -f1 | tr -d ' ')
echo "Created $DMG ($SIZE)"

# Readiness: what still stands between this DMG and a release.
WARNINGS=()
[[ -d "$APP/Contents/_CodeSignature" ]] || WARNINGS+=("the app is not signed (no Contents/_CodeSignature): Gatekeeper will block it")
case "$SOURCE_OFFER" in
  "") WARNINGS+=("Info.plist has no KonvertSourceOfferURL: the About window has no LGPL source offer link") ;;
  *example.invalid*) WARNINGS+=("KonvertSourceOfferURL is still the placeholder ($SOURCE_OFFER): set SOURCE_OFFER_URL for package_app.sh") ;;
esac
[[ -x "$APP/Contents/Resources/Tools/ffmpeg" ]] || WARNINGS+=("no bundled Contents/Resources/Tools/ffmpeg: video/audio need Homebrew's ffmpeg on the user's Mac")
if [[ ${#WARNINGS[@]} -gt 0 ]]; then
  echo
  echo "Not release-ready:"
  for warning in "${WARNINGS[@]}"; do echo "  - $warning"; done
fi

cat <<EOF

Signed release (needs the Apple Developer Program; NOT run by this script). Replace TEAM_ID, APPLE_ID and the name:
  APP_IDENTITY="Developer ID Application: <Name> (TEAM_ID)" Scripts/package_app.sh
  Scripts/make_dmg.sh
  codesign --force --timestamp --sign "Developer ID Application: <Name> (TEAM_ID)" "$DMG"
  xcrun notarytool submit "$DMG" --apple-id APPLE_ID --team-id TEAM_ID --password "@keychain:AC_PASSWORD" --wait
    (or, after \`xcrun notarytool store-credentials KONVERT_NOTARY --apple-id APPLE_ID --team-id TEAM_ID\`:
     xcrun notarytool submit "$DMG" --keychain-profile KONVERT_NOTARY --wait)
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
  spctl -a -t open --context context:primary-signature -vv "$DMG"
EOF
