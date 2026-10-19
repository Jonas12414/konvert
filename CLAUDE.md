# Konvert

Native macOS menu-bar file converter (Tangerine-class): hold ⇧ while dragging files → format wheel → drop.
Plan, phases, decisions: `docs/PLAN.md`. Repo: `Jonas12414/konvert` (private).

## Build / run / test (no Xcode, SwiftPM only)
```bash
Scripts/test.sh                 # Swift Testing suite
Scripts/run.sh                  # package build/Konvert.app (ad-hoc signed) + relaunch
Scripts/install.sh              # package + install to /Applications + relaunch (needed for open-at-login)
Scripts/make_icon.sh            # regenerate Resources/AppIcon.icns (drawn by Scripts/make_icon.swift)
Scripts/swift.sh build -c release --product konvert-cli
$(Scripts/swift.sh build -c release --show-bin-path)/konvert-cli matrix <file>   # every offered format, pass/fail + timing
$(Scripts/swift.sh build -c release --show-bin-path)/konvert-cli promised <file> --to jpg --out <dir>   # simulated Photos/Mail drop
Scripts/matrix.sh [--per-type 3] [--timeout 60]   # real-file matrix from Spotlight samples → sprint outputs/t17/matrix.md
log stream --predicate 'subsystem == "online.jonasjancke.konvert"'              # gesture/convert logs
```
Always use `Scripts/swift.sh`, never bare `swift`. This Mac's CLT 26.2 install contains stale 2023/24 files
(`module.modulemap`, `*.private.swiftinterface`) that break builds. The wrapper runs an APFS clone of the CLT
with them removed. `Scripts/swift.sh --list-stale` shows them; the header of `Scripts/swift.sh` has the
permanent sudo fix. `Scripts/test.sh` also disables cross-import overlays, because `_Testing_Foundation.framework`
ships without module files here.

## Layout
- `Sources/KonvertCore`: UI-free engine. `Format` (catalog + wheel order), `Converter` protocol,
  `ConversionEngine` (format lookup, temp-then-move, Finder-style ` 2` naming, `convertAll` batches),
  `FilePromise` + `PromisedDrop` (Photos/Mail/Safari file promises → private temp folder → ~/Downloads), `Tools` (helper CLIs:
  bundled `Contents/Resources/Tools` first, then Homebrew), `Imaging` (ImageIO/CG plumbing),
  `Converters/DocumentConverter` (AppKit importers, SVG; Word/ODT → PDF via LibreOffice when installed, TextKit as fallback),
  `Converters/PDFConverter` (pages → images, text,
  smaller), `Converters/OfficeConverter` (PPTX/PPT/ODP → PDF, PNG per slide; XLSX/XLS/ODS → PDF, CSV via headless LibreOffice, offered only when `/Applications/LibreOffice.app` exists; private profile, 120 s timeout; `KONVERT_SOFFICE=/missing` pretends it isn't installed), `Converters/MediaConverter` (ffmpeg + ffprobe `Probe`; rewrap before re-encode), `PagedText` (TextKit 1 → paginated PDF, see the
  pagination-hang notes in docs/PLAN.md), `Markdown` (presentation intents → styled text, NSTextTable tables).
- `ChildConversion.swift`: document/PDF conversions (AppKit/TextKit/PDFKit can hang or crash) run in the bundled
  `Contents/MacOS/konvert-cli` child via `Tools.run/capture(timeout:)`, 60 s, killed on timeout; toast
  "Couldn't convert X (took too long)". Images and media stay in-process. `convert|combine --json` is the child protocol.
- `Sources/Konvert`: app. `DragMonitor` (global mouse monitors + `NSPasteboard(name: .drag)` changeCount),
  `Wheel.swift` (non-activating panel + `WheelView` drop targets; release detected by polling mouse buttons),
  `AppModel` (runs conversions, 4 in parallel), `Toast`, `Settings` (`Prefs` keys).
- `Sources/konvert-cli`, `Tests/KonvertCoreTests`.

## Rules
- Every new conversion: converter in Core + CLI-reachable + test (synthetic fixture) + `matrix` run on a real file.
- Swift 6 strict concurrency. App classes are explicitly `@MainActor`, Core is nonisolated and Sendable.
- Never overwrite user files. Output goes next to the original unless a directory is passed.
- Never name or style it like Tangerine.
