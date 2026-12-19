# Konvert

Native macOS menu-bar file converter (Tangerine-class): hold ⇧ while dragging files or folders → format wheel → drop.
Hold ⇧⌥ instead → tools wheel (compress, smaller PNG, resize, rotate, strip metadata, trim borders, read QR, OCR: copy
text / text / searchable PDF, Scans → searchable PDF; for PDFs also split pages, rotate 180°, remove blank pages, reverse
pages, extract images).
Ways in without the gesture (T17l): Finder right-click → Services ("Convert with Konvert…", "Konvert Tools…", "Konvert: Copy
Text (OCR)") and files dropped on the menu-bar icon open the same wheel in click mode (click, arrows + Return, 1–9/0, Esc).
Every run is logged (T17n, `~/Library/Application Support/Konvert/history.jsonl`, last 200): the done toast offers Undo (also
⌘Z while it's up), which moves the run's outputs to the Trash, and the menu bar's Recent submenu lists the last 10 runs
with Reveal in Finder, Undo and (failed runs) Retry.
Folder rules (T17o, opt-in, none by default): Settings → Rules watches folders Jonas picks (FSEvents) and runs a format or
tool on each new file that matches, with a toast (Undo button), history and "Rules: N active · Pause all" in the menu bar.
Trim… and Speed (T17p): ⇧⌥ on one video/audio file → "Trim…" opens a trim window (filmstrip/waveform, in/out handles,
frame keys, fast keyframe copy or exact re-encode) → `<name> (trimmed).<ext>`; "Speed 0.5×/1.5×/2×" retimes with pitch kept.
PDF page tools (T17q): ⇧⌥ on a PDF → Split pages (`<name> pages/`), Rotate 180°, Remove blank pages (toast "removed N of
M pages"), Reverse pages, Extract images (`<name> images/`, JPEG streams as-is, else PNG; no images → pages at 300 dpi).
Rename… (T17s): ⇧⌥ on any selection → one window with a live preview (template `{date:yyyy-MM-dd} Lisbon {n:2}`, find &
replace with regex, case; extension keep/lowercase/change); conflicts and invalid names in red block Rename until fixed
or numbered " 2"; never overwrites; the batch is one history entry whose Undo renames everything back. Also
`konvert-cli rename` and a folder-rule action ("Scan {date} {n:2}").
Scans → searchable PDF (T17v): ⇧⌥ on photos and/or PDFs → one `<first> (scan).pdf`: ordered (natural name sort, or EXIF
time for camera names), upright (EXIF, then Vision's text direction), cropped + straightened (document segmentation +
perspective correction, Settings toggle, default on), A4 width JPEG 0.8, blank pages dropped, OCR text layer; toast
"4 pages · 1 blank removed · searchable", one Undo. Also for one photo, in folder rules (one PDF per batch) and the CLI.
Fit for… (T17y): ⇧⌥ on a photo, PDF or MOV/MP4/M4V → "WhatsApp 16 MB" / "Mail 20 MB" (only while the file is bigger)
or "Fit to size…" (a prompt for the size, remembered in `Prefs.fitCustomSize`) → `<name> (WhatsApp).mp4|.jpg|.pdf` at
most that size; toast "14.8 MB ✓ fits", or the smallest result kept with "✗ still over … at the lowest quality".
Slideshow… (T17x): ⇧⌥ on two or more photos and/or MOV/MP4/M4V clips → a small window (order capture date/name, 2/3/5 s
per photo, cut or 0.5 s crossfade, Ken Burns, 1080p/720p/square 1080, MP4 or GIF) → one `<first> (slideshow).mp4|.gif`
(H.264 VideoToolbox 30 fps, or GIF palettegen 15 fps) as a job with progress, Cancel, history and one Undo. Not for one
file, promised files or folder rules. Also `konvert-cli slideshow`.
Settings → Wheel (T17t): per kind of file (PDFs separate from documents), the formats and the tools wheel can be
reordered (drag), thinned out (untick) and pinned (★ = inner ring when there are two), with a live preview, "Reset to
defaults" and "Use my most-used" (from the history, a button, never automatic). The CLI and folder rules list everything.
Welcome and How to use (T17u): a three-page welcome opens once per version family (`WelcomeGate`, UserDefaults
`welcomeSeenFamily`; menu → "Show Welcome Again…"): an animated gesture demo drawn with the real `WheelView`, the other ways
in, "make it yours". Menu → "How to use Konvert…" is a cheat sheet generated from the catalogs (`CheatSheet`). The gesture
needs no privacy permission (`GesturePermissions.required` is empty); the welcome and Settings → General → Permissions
say so, and would explain a missing one with a button that only opens its System Settings pane.
User-facing how-to: `README.md`.
Release kit (T17w, unsigned): version from the `v<x.y.z>` git tag (else `VERSION`), build = commit count; menu → "About
Konvert" (version, build, describe line, credits, `LICENSES/` notices with the LGPL source offer); "What's new" once after
an update from the bundled `CHANGELOG.md` (`Scripts/changelog.sh`); `Scripts/make_dmg.sh` builds `build/Konvert-<version>.dmg`
and prints the signing/notarization commands without running them.
Plan, phases, decisions: `docs/PLAN.md`. Repo: `Jonas12414/konvert` (private).

## Build / run / test (no Xcode, SwiftPM only)
```bash
Scripts/test.sh                 # Swift Testing suite
KONVERT_PERF=1 Scripts/test.sh  # the same plus the speed budgets (quiet Mac only)
Scripts/run.sh                  # package build/Konvert.app (ad-hoc signed) + relaunch
Scripts/install.sh              # package + install to /Applications + relaunch (needed for open-at-login)
Scripts/make_icon.sh            # regenerate Resources/AppIcon.icns (drawn by Scripts/make_icon.swift)
Scripts/changelog.sh [--version 0.3.0] [--include-commits] [--write]   # T17w: CHANGELOG section from merged PR titles since the last tag (git only)
Scripts/make_dmg.sh [build/Konvert.app] [--no-layout] [--out-dir DIR]  # T17w: build/<Name>-<version>.dmg; unsigned, prints the codesign/notarytool/stapler steps
#   The default (layout) mode attaches the image visibly and drives Finder by AppleScript (Automation prompt the first
#   time): Jonas at the terminal only. Workers: --no-layout on a fake bundle (Info.plist + the debug binary in a mktemp
#   dir), never package_app.sh. The background is drawn per run by Scripts/make_dmg_background.swift via Scripts/swift.sh.
$(Scripts/swift.sh build --show-bin-path)/konvert-cli version --describe "$(git describe --tags --long --dirty --match 'v[0-9]*')" --count "$(git rev-list --count HEAD)" --fallback VERSION
$(Scripts/swift.sh build --show-bin-path)/konvert-cli licenses LICENSES [--check Vendor/Tools]   # notices as text; --check fails on an uncovered tool
KONVERT_UI_SNAPSHOT=<dir> KONVERT_UI_SNAPSHOT_ONLY=release $(Scripts/swift.sh build --show-bin-path)/Konvert   # T17w: about*.png, whats-new*.png, about.txt only
KONVERT_UI_SNAPSHOT=<dir> KONVERT_UI_SNAPSHOT_ONLY=slideshow $(Scripts/swift.sh build --show-bin-path)/Konvert # T17x: slideshow-*.png only
Scripts/swift.sh build -c release --product konvert-cli
$(Scripts/swift.sh build -c release --show-bin-path)/konvert-cli matrix <file>   # every offered format + tool, pass/skip/fail + timing
$(Scripts/swift.sh build -c release --show-bin-path)/konvert-cli tools <file>    # ⇧⌥ wheel ids; `tool <id> <file> --out <dir>` runs one
$(Scripts/swift.sh build -c release --show-bin-path)/konvert-cli promised <file> --to jpg --out <dir>   # simulated Photos/Mail drop (or --tool <id>)
$(Scripts/swift.sh build -c release --show-bin-path)/konvert-cli convert a.pdf Folder b.jpg --to zip   # several items → one Archive.zip
$(Scripts/swift.sh build -c release --show-bin-path)/konvert-cli convert x.rar --to extract          # also zip|7z|tar.gz|tar.xz between archives
Scripts/matrix.sh [--per-type 3] [--timeout 60]   # real-file matrix from Spotlight samples → sprint outputs/t17/matrix.md
log stream --predicate 'subsystem == "online.jonasjancke.konvert"'              # gesture/convert logs
KONVERT_UI_SNAPSHOT=<dir> build/Konvert.app/Contents/MacOS/Konvert              # wheel + toast PNGs, no gesture needed
#   T17n: toast-*-undo.png, menu-recent-*.png (drawn: AppKit menus can't be captured off screen), recent-menu.txt,
#   toast-clicks.txt (synthetic clicks on the toast's Undo button and text, the ⌘Z key code of the current layout)
KONVERT_HISTORY_FILE=<file> build/Konvert.app/Contents/MacOS/Konvert             # dev run with its own history file
KONVERT_RULES_FILE=<file> build/Konvert.app/Contents/MacOS/Konvert               # T17o: dev run with its own rules.json
$(Scripts/swift.sh build --show-bin-path)/konvert-cli watch <temp folder> --to jpg --ext heic --seconds 20 --verbose
#   T17o: one folder rule in the CLI (same watcher, settle, loop guard, runner; no history; --trash-into <dir> instead of
#   the Trash). Refuses ~/Downloads, ~/Desktop, ~/Documents: test folders only.
#   The snapshot also draws settings-rules-*.png, rule-editor-*.png, menu-rules-*.png, toast-rule-*.png, rules.txt.
#   Snapshots run fine from the unpackaged $(Scripts/swift.sh build --show-bin-path)/Konvert (no Launch Services
#   registration). Never use Scripts/run.sh in a worker: its pkill matches /Applications/Konvert.app too.
KONVERT_OCR_SAMPLES=<dir> Scripts/test.sh --filter writesSamplesWhenAsked        # synthetic letter JPG, 10-page scan, mixed PDF
KONVERT_SMALLER_SAMPLES=<dir> Scripts/test.sh --filter writesSmallerSamplesWhenAsked  # T17m: 3 screenshots, gradient, margins PNG/PDF, landscape JPG
KONVERT_PDFTOOLS_SAMPLES=<dir> Scripts/test.sh --filter writesPDFToolSamplesWhenAsked   # T17q: duplex scan with blanks, JPEG PDF, catalog, letter
$(Scripts/swift.sh build -c release --show-bin-path)/konvert-cli tool remove-blank scan.pdf   # T17q; also split-pages, rotate-180,
#   reverse-pages, extract-images. Tools with a note print it after the path ("removed 4 of 10 pages"); --json adds "note".
$(Scripts/swift.sh build -c release --show-bin-path)/konvert-cli tool compress shot.png   # lossy PNG; also: tool trim, --to avif|webm|mkv|mp4-sdr
$(Scripts/swift.sh build --show-bin-path)/konvert-cli tool scan-pdf IMG_*.jpg scan.pdf [--no-cleanup]   # T17v: all → one
#   "<first> (scan).pdf" with its note ("3 pages · 1 blank removed · searchable"); --json = the child protocol
$(Scripts/swift.sh build --show-bin-path)/konvert-cli slideshow a.jpg b.heic c.mov [--seconds 3] [--size 1080p|720p|square] [--gif]
#   [--crossfade] [--ken-burns] [--order date|name] [--out <dir>] [--json]   # T17x; `tool slideshow <files>` = the defaults
KONVERT_SCAN_SAMPLES=<dir> Scripts/test.sh --filter writesScanSamplesWhenAsked   # T17v: Brief 1/2/3/10.jpg (letter,
#   blank, upside down, photographed at an angle), camera/IMG_010x.jpg (EXIF times out of name order), Post.pdf
#   The snapshot also draws 32-tools-4-photos-scan-pdf-armed.png, 33-tools-photo-scan-pdf-armed.png, toast-scan-pdf-undo.png.
$(Scripts/swift.sh build --show-bin-path)/konvert-cli tool fit-whatsapp clip.mov   # T17y; also fit-mail, and
#   fit-custom <file> --target 5MB|200KB|1.5GB (decimal units, a bare number = MB). Prints "<path>  (14.8 MB ✓ fits)".
KONVERT_UI_SNAPSHOT=<dir> KONVERT_UI_SNAPSHOT_ONLY=fit $(Scripts/swift.sh build --show-bin-path)/Konvert   # T17y: fit-video-*.png, toast-fit-*.png, fit-wheel.txt
$(Scripts/swift.sh build --show-bin-path)/konvert-cli rename *.jpg --template '{date} Lisbon {n:2}' --sort date --dry-run
#   T17s: the preview table (old → new, date + source, ✗ taken/invalid); without --dry-run it renames (exit 1 while
#   anything is red; --number-conflicts adds " 2"). --find/--replace [--regex] [--case-sensitive], --case lower|upper|
#   title|sentence [--trim] [--underscores], --ext keep|lower|<ext>, --start, --locale, --json. `watch <dir> --rename '<t>'`.
KONVERT_RENAME_SAMPLES=<dir> Scripts/test.sh --filter writesRenameSamplesWhenAsked   # T17s: EXIF photos, dated scans
#   T17t: the snapshot also draws settings-wheel-*.png + wheel-*.png (photo tools as shipped / 2 hidden → one ring, PDF
#   tools 4 pinned, photo formats after "Use my most-used") and wheel-settings.txt (slices per ring); made-up settings.
#   T17u: welcome-1-gesture.png, welcome-2-ways-in.png, welcome-3-make-it-yours.png, gesture-demo-*.png (each demo
#   step), cheat-sheet.png + cheat-sheet.txt, welcome.txt (permission state, version family) and two *-made-up.png
#   with a missing permission (fake state: the snapshot never asks macOS).
#   The snapshot also draws rename-*.png (template with a taken name, numbered, regex, case, invalid, two folders),
#   rule-editor-rename.png, and writes rename-preview.txt + rename-undo.txt (a real rename + Undo in a temp folder).
$(Scripts/swift.sh build --show-bin-path)/konvert-cli trim clip.mov --in 1.2 --out 8.5 [--exact]   # T17p: prints the result
#   and where it really starts (fast: the keyframe at or before --in); `tool speed-0.5x|speed-1.5x|speed-2x clip.mov`
#   The snapshot also draws trim-video-fast.png, trim-video-exact.png, trim-audio.png (generated clips) and writes
#   trim-keys.txt (keys through the session, then key-down events through NSApp into an off-screen trim window).
plutil -p build/Konvert.app/Contents/Info.plist                                  # NSServices entries of the packaged app
/System/Library/CoreServices/pbs -read_bundle build/Konvert.app                  # how macOS parses them (registers nothing)
/System/Library/CoreServices/pbs -dump | grep -A3 NSBundlePath | grep -i konvert # which Konvert.app Finder's services point at
```
Services registration: a packaged `build/Konvert.app` gets registered with Launch Services, and pbs picks up its services by
itself (seen 2026-10-20, without launching it). In a worker worktree, undo that when done:
`lsregister -u <worktree>/build/Konvert.app && /System/Library/CoreServices/pbs -update`
(`lsregister` = `/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister`).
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
  pagination-hang notes in docs/PLAN.md), `Markdown` (presentation intents → styled text, NSTextTable tables),
  `MediaProbeCache` (has audio/video via ffprobe, cached per file version; greys out slices), `FileSize`,
  `OutputLocation` (the done toast's "in Documents › KAS" / "in Downloads" / "in 3 folders", Finder's display names).
  T17k, nothing installed: `Converters/ArchiveConverter` (extract ZIP/7z/TAR(.gz/.bz2/.xz)/RAR via `/usr/bin/tar`; pack
  files/folders into ZIP via `/usr/bin/ditto`, 7z/TAR.GZ/TAR.XZ via tar; archive ↔ archive = guarded extract + pack;
  `ConversionEngine.packFormats/pack/packsTogether`: any selection that isn't only archives → one archive),
  `Converters/SafeExtraction` (bsdtar only re-encodes the archive as a pax stream on stdout, `TarStreamWriter` writes
  every file: traversal, absolute-path, symlink-escape and expansion guards, see docs/PLAN.md "Archives and data notes"),
  `Converters/DataConverter` (CSV/TSV ↔ JSON ↔ XLSX through `Data/`: `CSV` + `Table`, `JSONTable` (ordered, numbers kept
  as written), `XLSX` (own OOXML writer/reader), `Zip` (deflate via Compression, CRC-32, for XLSX only)),
  `Converters/SubtitleConverter` (SRT ↔ VTT).
  T17m, smaller files: `FFmpegCapabilities` (`ffmpeg -encoders`/`-filters` once per process via posix_spawn, never GCD;
  hides WebM/AVIF/MKV/SDR MP4 slices whose encoder is missing; `ToneMapping` = `scale_vt` VideoToolbox, else zscale),
  `Converters/AVIF` (SVT-AV1 stills from ImageIO pixels, animated GIF → AVIS; no alpha: white), `MediaConverter` WebM
  (VP9 CRF 32 + Opus), MKV (remux, else H.264/AAC; mov_text → SRT), SDR MP4 (HLG/PQ only, `MediaStreams.isHDR`; WebM and
  GIF from HDR are tone-mapped too). `FileTools/LossyPNG` (+ `PaletteQuantizer`, `IndexedPNG`, `ImageQuality` = SSIM,
  `RGBABitmap`): Compress on a PNG and `SmallerPNGTool` (TIFF/BMP), refused below SSIM 0.95. `FileTools/TrimTool`
  (+ `BorderTrim`): PNG/TIFF/BMP crop, PDF CropBox. See docs/PLAN.md "Smaller files notes".
- `Wheel/`: UI-free wheel logic, unit-tested: `WheelLayout` (one or two rings, hit-testing; the click wheel hits only the
  drawn wheel, `margin: 0`), `SliceArming` (dwell before a slice is the drop target), `WheelPicker` (click mode: the slice
  under the mouse is selected at once, click picks, arrows/Tab walk in wheel order skipping greyed slices, Return picks,
  1–9/0 pick directly, Esc / hole / outside cancels; `Key(keyCode:characters:shift:)`), `GestureModifier` (⇧ or ⇧⌃,
  + ⌥ = tools), `WheelFilter` (Settings → Wheel after the type filter: hide/order/pin per `WheelKind` for formats and
  tools → `WheelArrangement` (items + pinned count); the archive slices ZIP/7z/TAR.GZ only while the wheel stays one
  ring, TAR.XZ only for folders and archives). T17t `WheelConfig.swift`: `WheelKind` (image, pdf, video, audio,
  document, data, archive; `sampleType` for the preview), `WheelSlicePrefs` (order/hidden/pinned by id: `listed`,
  `arranged`, `move`, `setPinned`, `usingMostUsed`), `WheelConfig` (versioned JSON in UserDefaults `wheelConfig`, takes
  over the old `hiddenFormats`; `load(from:)`/`save(to:)` take the UserDefaults, tests pass a throwaway suite),
  `WheelUsage` (picks per wheel/kind/id from `HistoryEntry`s: one per batch, no rule or cancelled runs).
  `WheelConfig.essentials` (2026-11-01): the wheels as they ship, `essentialsHidden` per kind = the long-tail formats
  unticked (never a kind's only way out: SRT ↔ VTT, Extract stay); `load` falls back to it when nothing is stored or the
  JSON is unreadable; once anything is stored that wins as is. Settings: "Reset to defaults" = essentials, "Show all"
  clears the kind's hidden set. `WheelFilter()` with no config still shows everything (the snapshot and tests use it).
  `WheelLayout(sliceCount:pinned:)`: pinned slices = the inner ring (3–8, ≤ 14 outside); catalogs per kind:
  `ConversionEngine.catalog(for: WheelKind)` / `sampleWheel(for:)`, `ToolRegistry.catalog(for:)` / `sampleWheel(for:)`.
- `FinderService.swift`: `KonvertService` (the three Finder services: `NSMessage`, menu title, `NSSendFileTypes`; must match
  the `NSServices` block in `Scripts/package_app.sh`, `FinderServiceTests` parses the script's plist and checks) and
  `ServicePasteboard` (service/drop pasteboard → file URLs: `public.file-url` items + legacy `NSFilenamesPboardType`, order
  kept, deduplicated, reference URLs resolved, missing files dropped, promises never called in).
- `Tool.swift` + `FileTools/`: the ⇧⌥ tools. `Tool` protocol (`applies(to: ToolInput)` by type, so promised files get
  tools too; `run` → file or text), `ToolRegistry` (wheel order, `run` places `<name><nameSuffix>.<ext>` without
  overwriting, `runIsolated` puts PDFs in the `konvert-cli tool --json` child, `runAll` batches; "nothing to gain"
  → `BatchResult.skipped`, not an error). `CompressTool`, `ResizeTool` (50 %, 2048/1080 px, 1080p/720p), `RotateTool`,
  `StripMetadataTool`, `ReadQRTool` (Vision; text → clipboard in the app); recipes in `ImageOps` (ImageIO) and
  `MediaOps` (ffmpeg, VideoToolbox; HEVC stays HEVC incl. 10-bit HLG).
  OCR (T17j, Vision on-device): `OCRTools` (`CopyTextTool` → clipboard, `OCRTextTool` → `<name>.txt`, `SearchablePDFTool` →
  `<name> (OCR).pdf`; `CopiedText` = clipboard text + toast), `OCR` (`VNRecognizeTextRequest` .accurate, de-DE/en-US +
  auto-detect + language correction; PDF pages at 300 dpi grey on up to 4 cores, pages with a text layer read instead),
  `ReadingOrder` (lines → blocks → XY cut, column-aware), `SearchablePDF` (invisible text, render mode 3, on the line boxes;
  recognized pages redrawn, others kept). See docs/PLAN.md "OCR notes".
- `ChildConversion.swift`: document/PDF conversions (AppKit/TextKit/PDFKit can hang or crash) run in the bundled
  `Contents/MacOS/konvert-cli` child via `Tools.run(timeout:)`, 60 s without output, killed on timeout; toast
  "Couldn't convert X (took too long)". Images and media stay in-process. `convert|combine|tool --json` is the child
  protocol: one result line, before it `{"progress":0.3}` lines (OCR, per page) that reach the toast and restart the clock.
- `Sources/Konvert`: app. `DragMonitor` (global mouse monitors + `NSPasteboard(name: .drag)` changeCount; the
  Settings gesture keys, ⌥ held at drag start = tools), `Wheel.swift` (non-activating panel + `WheelView`, which draws
  `WheelLayout` and is the drop target; release detected by polling mouse buttons, the same poll switches formats →
  tools once ⌥ goes down), `AppModel` (each drop is a cancellable job, 4 files in parallel), `Toast` (click: cancel /
  reveal in Finder), `EscapeKey` (Esc hot key only while a job runs or the click wheel is up), `Settings` (`Prefs` keys;
  "Ways in" toggles `entryGesture`/`entryServices`/`entryMenuBarDrop`, default on). See docs/PLAN.md "T17e".
  `WheelView.tile` draws each slice as a rounded tile (16 pt corners, clamped where narrow; straight sides half of a
  6 pt gap in from the slice's edges, so neighbours, rings and the centre are 6 pt apart); a ring's only slice is a
  plain ring. No plate: only the tiles and the centre. In the panel a `.hudWindow` `NSVisualEffectView` sits behind the
  view, masked to the tiles (`glassMask`, regenerated in `configure`); `WheelView.glass` says so. Frosted look
  (`paint`): an optional tint (armed = accent at 0.8, greyed = black 0.32, waiting = white 0.12, centre = black 0.16),
  then a milky white frost gradient and a 1.2 pt rim gradient, both lit from the top of the whole wheel; without the
  blur (Settings preview, welcome demo, snapshots) a dark see-through body goes under it. The shadow is drawn outside
  the tiles only. `WheelSound.tick` (`Prefs.wheelSound`, Settings → General → "Tick when a slice lights up") plays
  when a slice arms in a drag and when the click wheel's selection moves: a 75 ms tone synthesised in code (fixed-seed
  noise + partials + a 234 Hz body), matched to the hover tick Jonas recorded (WhatsApp audio, 2026-11-01): bright
  2–4 ms click mostly 7–10 kHz, -20 dB in 8 ms, 234 Hz body ~25 dB down. The behind-window blur can't be captured
  here (no screen-recording permission; a capture of Konvert's own windows shows the material's flat fallback grey):
  `KONVERT_UI_SNAPSHOT_ONLY=glass` approximates it (backdrop blurred + saturated + a grey veil, masked) under the real
  tiles → `glass-photo.png`, `glass-pdf-tools.png`. `KONVERT_UI_SNAPSHOT_ONLY=wheel` draws the shipped wheels, a few states and Settings → Wheel,
  and writes `wheel-shipped.txt` (every kind's catalog, hidden ones in brackets, and its sample wheel), the blur's
  mask (`glass-mask-photo.png`, must line up with `state-photo-waiting.png`) and `wheel-tick.wav`.
  Done toasts: the file and size, a second line from `OutputLocation`, a "Show in Finder" pill (the whole toast
  reveals; Undo's frame is the only exception) and Undo. `ToastClickView.resizeSubviews` keeps the content exactly the
  window's size: autoresizing added the window's change in size to the new content's, so a toast that grew (working →
  done with Undo) was cut off on the right (2026-11-01). `KONVERT_UI_SNAPSHOT_ONLY=toast` runs `ToastController.place`
  through working → done → info and writes `toast-resize.txt` ("fits" per step) and the PNGs.
  `KonvertApp`: `init` registers `NSStatusItem Preferred Position Item-0` = 420 pt from the right (a new status item
  goes leftmost = behind the notch on a full menu bar, hidden; a ⌘-drag saves the real one). Reopen (Finder, Spotlight,
  Launchpad while running) is an `kAEReopenApplication` handler in `AppDelegate` (SwiftUI never calls
  `applicationShouldHandleReopen` on the adaptor): no window up → "How to use Konvert". Test: `osascript -e 'tell
  application id "online.jonasjancke.konvert" to reopen'`.
  T17l: `ServiceProvider` (`NSApp.servicesProvider`, one `@objc <message>:userData:error:` per service, set at launch +
  `NSUpdateDynamicServices()`), `MenuBarDrop` (finds MenuBarExtra's status bar window by its `NSStatusBarButton`, registers
  it for file URLs and becomes its delegate, forwarding everything else to any previous delegate; ⌥ at the drop = tools),
  `WheelController.showForPicking` (click mode: `WheelPanel` can become key without activating Konvert, `.activeAlways`
  tracking area, outside clicks via global + local mouse monitors). See docs/PLAN.md "Ways in (T17l)".
- T17n history: `BatchResult.items` (`BatchItem`: inputs → outputs + status per input; "1 PDF"/packing = one item) is
  filled by `convertAll`, `runAll` and `PromisedDrop`. `History/`: `HistoryEntry` (one per item: id, time, batch, action,
  inputs, outputs with `FileIdentity` = size + device/inode + mtime, result ok/failed/cancelled, message, place, promised,
  undone) and `HistoryRun` (a batch: the Recent line "IMG_2041.HEIC → JPG · 2 min ago", status, canUndo/canRetry),
  `HistoryLog` (actor; append-only JSONL with "run" and "undone" lines, rotated past 2× 200 lines or 2 MB to the newest
  200, unreadable lines skipped, 0600), `Undo` (`TrashCan` protocol, `HistoryUndo.undo`: only outputs whose identity
  still matches, everything else skipped and named; `UndoReport.toast`; `PreImageStore` for in-place tools, which don't
  exist yet). App: `History.swift` (`WorkspaceTrash` = `NSWorkspace.recycle`, `RecentMenu`), `AppModel.finish` records
  each run off the main thread and hands the toast an Undo for that batch, `EscapeKey.swift` (`HotKeys`: one Carbon
  handler for Esc and `UndoKey` = ⌘Z by the layout's "z", registered only while an Undo toast is up), `Toast` (Undo
  button: `ToastView` reports its frame, `ToastClickView` routes the click), Settings → History. See docs/PLAN.md
  "History and Undo (T17n)".
- T17o folder rules, `Rules/` (Core, UI-free): `FolderRule` (folder (canonical, `realpath`: FSEvents reports `/private/…`;
  `resolvingSymlinksInPath`/`standardizedFileURL` strip `/private`), `RuleFilter` (kinds, extensions, comma-separated
  case-insensitive globs via `fnmatch`), action = `HistoryEntry.Action` (format or tool id), `RuleOutput` (next to the
  original / subfolder), on/off, only new files ("Date Added" ≥ creation), keep/trash original), `RuleActions` (formats
  from the wheel catalog minus "1 PDF", tools minus the clipboard-only Read QR / Copy text), `RuleStore` (`rules.json`,
  `{"version":1,"rules":[…]}`, 0600, temp + rename; unreadable → `setAside`), `SettleDetector` (size + mtime unchanged
  2 s, not empty, no `.download/.crdownload/.part/…`, no dotfiles, not Finder's 1984-01-24 "copying" date; pure, fed
  observations), `LoopGuard` (Konvert's outputs by path and device + inode, from the history and each run),
  `RuleMatcher` (`RuleSkip`: not in folder / ignored / filter / madeByKonvert (guard or the tool's name suffix) /
  inOutputFolder / notApplicable / alreadyConverted (its output already exists) / olderThanRule; `existingFiles` for "Run
  on existing files now"), `RuleRunner` (`convertAll`/`runAll` into the output folder, then the originals of files that
  worked to `TrashCan`, recorded in `HistoryEntry.trashedInputs` + `rule`; `RuleRun.toast`), `RuleWatcher` (FSEvents on
  the enabled rules' folders, direct children only; settle → batch per folder (waits up to 5 s while others still
  arrive) → one batch at a time through an injected runner, whose outputs enter the loop guard before the next look; a
  file version runs once per rule; `hold` for power, `setRules([])` = watch nothing), `PowerPolicy`/`PowerState`
  (IOKit power sources + Low Power Mode). App: `Rules.swift` (`RulesController`: store, watcher, Pause all in
  `rulesPaused`, power poll every 60 s + `NSProcessInfoPowerStateDidChange`, counts; `RulesMenu`), `RulesSettings.swift`
  (`RulesSettingsView`, `RuleRow`, `RuleDraft`, `RuleEditor`), `AppModel.runRule`/`finishRule` (a job like a drop:
  progress, toast click cancels; no Esc hot key for rule jobs (`ruleJobs`); toast with an Undo button but no ⌘Z hot key, `Toast.show(undoShortcut:)`; history), Settings is a
  `TabView` (General = the old form, `GeneralSettingsView`; Rules). See docs/PLAN.md "Folder rules (T17o)".
- T17p Trim… and Speed: `FileTools/MediaTrim` (`TrimMode` fast/exact, `TrimSpec` (start, end, mode; reaches the tool as
  `ConversionOptions.trim`), `MediaTrim.keyframes` (ffprobe packet flags + integer pts and time base, rounded up to the
  µs, minus the format start), fast = `-ss <keyframe> -i … -t … -c copy` + the accurate-seek check (first packet a
  keyframe, video length within max(0.25 s, 4 frames), else exact), exact = `MediaOps.encode` with `-ss` (snapped up to
  the first kept frame so the video starts at 0) + `-t`, audio re-encoded too; lossless audio (PCM/FLAC/ALAC) is always
  "exact" (lossless, to the sample); `MediaTrimTool` "Trim…" (`isInteractive`: the app opens the window instead of
  running it; offered for one file only, never for promised files or folder rules; without `options.trim` it's "nothing
  to gain", so the matrix skips it), `FileTools/SpeedTool` (`speed-0.5x|1.5x|2x`: `setpts` + `fps` (source rate, ≤ 60)
  + `atempo`; audio files keep PCM/FLAC/ALAC, MP3/AAC re-encoded via `MediaOps.encodeAudio`). `Trim/TrimEditor` (UI-free,
  tested: handles clamped ≥ 0.1 s apart on the frame grid, playhead, ←/→ frame, ⇧←/→ 1 s, I/O (mark past the other point
  resets it), Space, Return (only when something is trimmed), Esc; `Key(keyCode:characters:shift:)`, `exportStart`,
  `modeNote`, `clock`). App: `TrimWindow.swift` (`TrimSession` (@Observable: editor, filmstrip via
  AVAssetImageGenerator, waveform via AVAssetReader 8 kHz peaks, AVPlayer + periodic observer that stops at the out
  point), `TrimWindowController` (one titled window, local key-down monitor while it's the window's event, ⌘ passes,
  `NSApp.deactivate()` on close when no other window), `TrimView`, `TrimTimeline` (dimmed outside, yellow frame + handles,
  fast-mode keyframe dashed, playhead; drag within 10 pt of a handle moves it, else scrubs), `PlayerLayerView`
  (AVPlayerLayer, no controls so no key handling)); `AppModel.run` → `openTrim` for interactive tools, `exportTrim` runs
  the tool through `registry.runAll` with `options.trim` (toast with Undo, history, Retry reopens the window). See
  docs/PLAN.md "Trim and Speed (T17p)".
- T17q PDF page tools (PDFKit/CoreGraphics only, all PDFs go through the isolated child like every PDF tool):
  `FileTools/PDFPageTools` (`PDFPages` (open unlocked, write, `number` = page number padded to the page count, ≥ 2
  digits), `SplitPagesTool` (`split-pages`: a page copy per `PDFDocument` into the work folder's `pages/`, placed as the
  folder `<name> pages`), `ReversePagesTool` (`reverse-pages`), `RemoveBlankPagesTool` (`remove-blank`, returns
  `.noted(file, "removed N of M pages")`) + `BlankPage` (no text layer, no annotation but links/popups, 72 dpi render
  ≥ 99.5 % within 24/255 of the per-channel median, and no ink cluster: no 12 px tile inside a 3 % edge margin with
  ≥ 8 % ink; `measure` for tests)), `RotateTool(.half)` (`rotate-180`, PDFs only, /Rotate += 180; `.right` unchanged),
  `FileTools/PDFImages` (`ExtractImagesTool` (`extract-images` → folder `<name> images`, `<name> p03-2.jpg`; no images →
  pages at 300 dpi PNG), `PDFImageExtractor` (CGPDF: page /Resources, inherited, /XObject, forms ≤ 8 deep, dedupe by
  stream address; `.jpegEncoded`/`.JPEG2000` copied byte for byte, `.raw` decoded via `PDFColorSpace` (gray/RGB/CMYK/
  ICCBased/Indexed/named), /Decode, ImageMask, /SMask → alpha → PNG)). `ToolOutcome.noted(URL, String)` (`file`, `note`)
  carries a note: `ChildResult.note`, `BatchResult.notes`, `BatchItem.note` → `HistoryEntry.message`, the app toast and
  `RuleRun.toast` (one file), the CLI and matrix. `RuleMatcher.outputExists` knows folder outputs. A PDF's ⇧⌥ wheel has
  15 slices since T17v's Scan → searchable PDF (two rings, page chores inside; Settings → Wheel (T17t) can hide or pin
them). See
  docs/PLAN.md "PDF page tools (T17q)".
- T17s Rename… (`Rename/`, Core, UI-free): `RenameSpec` (mode template/replace/case, sort, extension handling,
  `numberConflicts`; Codable) + `RenameText` (replace, case), `RenameTemplate` (tokens `{name} {n} {n:3} {date[:fmt]}
  {time[:fmt]} {ext} {folder}`, `{{ }}`; `Formatters`: Gregorian, injected locale/time zone), `CaptureDate` (EXIF →
  QuickTime → PDF /CreationDate → file creation), `RenamePlan` (`RenameItem` (folder/package aware base name and
  extension, date), `RenameValidation`, `RenameRow` (invalid / conflict), `make` with injected `exists`, APFS-style
  keys, chains/swaps/case-only free, " 2" numbering), `RenameBatch` (`apply`: `moveItem` only, blocked targets
  checked first, two phases via hidden temp names, rollback on failure; `entry` = one history entry with
  `HistoryEntry.renamed`) and `RenameTool` (`rename`: interactive, `opensForSelection`, `takesAnyFile`; new `Tool`
  requirements with defaults). `HistoryUndo` renames back (identity-checked, never the Trash); `UndoReport.renamedBack`.
  Rules: `RuleActions.rename` + `FolderRule.renameTemplate`, `RuleRunner.rename` (in place, next free `{n}`), `LoopGuard`
  remembers rule renames. App: `RenameWindow.swift` (`RenameSession` @Observable: items, spec, plan rebuilt on every
  change; `RenameWindowController`; `RenameView`, `RenamePreviewRow`), `AppModel.openRename`/`applyRename` (toast with
  Undo + ⌘Z, history), `Prefs.renameSpec`, rule editor "Rename with a template". See docs/PLAN.md "Rename (T17s)".
- T17u welcome, permissions, cheat sheet. Core `Guide/`: `WelcomeGate` (version family "0.2" / "1" / "dev", `shouldShow`,
  `markSeen`, `reset`; UserDefaults passed in), `PrivacyPermission` (Accessibility / Input Monitoring, `paneURL` =
  `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility|Privacy_ListenEvent`), `PermissionProbe`
  (preflight only), `PermissionState` (notNeeded / granted / missing → headline, explanation, `paneToOpen`),
  `GesturePermissions` (`required` = [] with the reasoning, `state(required:probe:)`), `CheatSheet` (`make(engine:registry:
  gesture:)`: per `WheelKind` the names from `ConversionEngine.catalog(for:)` and `ToolRegistry.catalog(for:)`, ways in
  from `KonvertService`, key rows with the presses the tests feed to `WheelPicker.Key`/`TrimEditor.Key` and rename tokens
  to `RenameTemplate`; `plainText`). App: `Welcome.swift` (`SystemPermissionProbe`: `AXIsProcessTrusted`,
  `IOHIDCheckAccess`, never a request; `GestureDemo` renders the HEIC wheels with `WheelView` into images once,
  `GestureDemoView` steps drag → wheel → armed → dropped → tools in a `.task` loop; `PermissionStatusView`; `WelcomeView`
  (pages, Try it, Skip/Back/Next/Done); `HelpWindows` (opens both windows, `showAtLaunch` (T17w `LaunchGuide`) at launch marks the
  family seen when it opens)), `CheatSheetWindow.swift` (`CheatSheetView`, fixed column widths). See docs/PLAN.md
  "Welcome and How to use (T17u)".
- T17v Scans → searchable PDF, `FileTools/ScanPDF.swift` (Vision + CoreImage only): `ScanPDFTool` (`scan-pdf`, label
  "Scan → searchable PDF" for one file via `Tool.label(for:)`), `ScanOrder` (camera-style names (`IMG_`, `DSC`, `PXL_`,
  `P1…`, `Photo …` + ≥ 3 digits) all with `CaptureDate.exif` → by time, else `localizedStandardCompare`),
  `ScanPipeline` (`make`: photos → `preparePhoto` (cleanup, upright, ≤ 2480 px, JPEG 0.8, 595.276 pt wide page), PDF pages
  copied (scanned + upside down → /Rotate += 180) → `BlankPage` drops blanks before OCR → `SearchablePDF.makeFromPDF`;
  `Report.note`), `TextOrientation` (accurate recognition, characters on lines running right→left vs left→right; the fast
  recognizer can't tell), `DocumentCleanup` (`VNDetectDocumentSegmentationRequest`, else `VNDetectRectanglesRequest`;
  plausible = ≥ 20 % of the photo, not the bare frame, brighter/darker than its surroundings by ≥ 0.12; then
  `CIPerspectiveCorrection` + `CIColorControls` contrast 1.12). New `Tool` requirements with defaults:
  `combinesSelection` (the whole selection in `ToolRequest.inputs`, one result, one `BatchItem` with every input: one
  history entry and Undo; `ToolRegistry.run/runIsolated(_:on: [URL])`, `runAll`, the CLI's `tool` command and folder
  rules all honour it), `ordered(_:)` (the first input names and places the result), `label(for:)` (the app's wheel and
  the snapshot). `ConversionOptions.scanCleanup` ← `Prefs.scanCleanup` (Settings → General → Output), `--no-cleanup`.
  The wheel's `drawLabel` breaks a label a second time when a half is still too wide ("Scans → / searchable / PDF").
  See docs/PLAN.md "Scans → searchable PDF (T17v)".
- T17x Slideshow…, `FileTools/Slideshow.swift`: `SlideshowSpec` (order, seconds, transition cut/crossfade 0.5 s,
  kenBurns, size 1080p/720p/square, output mp4/gif; Codable, the app remembers it in `Prefs.slideshowSpec`),
  `SlideshowTool` (`slideshow`, "Slideshow…", ` (slideshow)`; `combinesSelection`, `isInteractive` + `opensForSelection`,
  and the new `Tool.minimumSelection` = 2, which `tools(for:)`, `tools(forTypes:)`, `unavailableTools` and
  `RuleActions` honour; runs its own `spec`, so the CLI and `registry.run` need no window), `SlideshowOrder` (EXIF
  capture time when every file has one, else natural name order), `SlideshowRender` (photos drawn upright by
  ImageIO/CoreGraphics onto a black frame of the output size (fitted; Ken Burns: 2× and filling) as JPEG; clips scaled
  + letterboxed by ffmpeg; one ffmpeg run: `-loop 1 -t` per photo or `zoompan` (Ken Burns, alternating in/out, 1.0 ↔
  1.12), then `concat` or an `xfade` chain, then `h264_videotoolbox` at 0.08 bpp or `palettegen`/`paletteuse`; length
  = Σ seconds − fades; frames are the first 10 % of the progress). App: `SlideshowWindow.swift` (`SlideshowSession`,
  `SlideshowWindowController`, `SlideshowView`), `AppModel.openSlideshow`/`makeSlideshow` (a job like any tool: toast
  progress, cancel, history, Undo; Retry reopens the window). See docs/PLAN.md "Slideshow (T17x)".
- T17y Fit for…, `FileTools/FitTool.swift`: `FitTool` (presets `whatsapp` 16 000 000 / `mail` 20 000 000 / `custom`
  bytes, decimal like Finder; ids `fit-whatsapp|fit-mail|fit-custom`; suffix ` (WhatsApp)`, ` (Mail)`, ` (5 MB)`; the
  presets' `applies(to: url)` hides them while the file already fits (a stat), promised files get them by type; `custom`
  is `isInteractive` + `opensForSelection`: `AppModel.askFitSize` (NSAlert + text field) builds `FitTool(.custom, bytes:)`;
  `runIsolated` passes `--target <bytes>` to the PDF child; `parseSize`; `.noted(file, "14.8 MB ✓ fits")`, already fits =
  `nothingToGain`, never fits = the smallest attempt with "✗ still over …"). `FitImage` (JPEG via ImageIO thumbnails,
  upright, alpha on white; sides 2560/1920/1280/960/640, binary search of quality 0.5…0.92 per side, 0.1 on the last),
  `FitPDF` (PDFKit "Smaller" re-save, then `QuartzFilter` plists at 150/110/72/50 dpi, JPEG 0.6…0.25, through
  `PDFDocument.write` option "QuartzFilter": text, links, outline kept), `FitVideo` (`plans`: rate = (limit × 8 × 0.96)/s −
  96 kbit/s audio, source size while ≥ 0.05 bpp, else the first of 720/480/360/240 that is (≤ 30 fps), smaller sizes as
  fallbacks; up to 3 `h264_videotoolbox` passes per size (6 in all, each reports 0…100 %) with `-maxrate`/`-bufsize`, `nextBitRate` corrects by the miss
  with size ∝ rate^k (k = 0.7, then measured), floor 50 kbit/s; AAC 96 kbit/s `aac_at`; HDR tone-mapped; MP4 faststart).
  The app's toast drops the trailing size for fit tools (the note is the size) and is `.info` for "✗". See docs/PLAN.md
  "Fit for… (T17y)".
- T17w release kit. Core `Release/`: `ReleaseVersion` (`parseDescribe` reads `git describe --tags --long --dirty` from
  the right, `marketingVersion(fromTag:)` = 1–3 integers, `resolve(describe:commitCount:fallbackFile:)` tag → else the
  `VERSION` file → else 0.0.0, build = commit count; `shellAssignments` for `eval` in `package_app.sh` via `konvert-cli
  version --env`; `compare`), `Changelog` (`sections`/`section(for:)`: `## 0.3.0 — date`, `## [0.3.0] - date`, `## v0.3.0
  (date)`, `### groups`, notes; `userFacing` drops "T17u: " and "(#20)"), `LaunchGuide.atLaunch` (first install → welcome;
  newer version with a changelog section → What's new once, offering the welcome when the family changed (and marking
  it seen); records `lastLaunchedVersion` before anything opens; dev binary never), `LicenseNotices` (`LICENSES/*.txt`:
  `Key: value` header (Component, License, Applies-To, URL, Notice…, Order) + `---` + full text; `{SOURCE_OFFER_URL}` ←
  Info.plist `KonvertSourceOfferURL`; `uncovered(tools:)` = bundled tools without a notice, `package_app.sh` refuses
  then). App: `About.swift` (`AppInfo` from Info.plist, `AboutView`, `WhatsNewView`, `HelpWindows.showAtLaunch`/
  `showAbout`/`showWhatsNew`). `package_app.sh` writes `CFBundleShortVersionString`/`CFBundleVersion`,
  `KonvertGitDescribe`, `KonvertSourceOfferURL` (env `SOURCE_OFFER_URL`, placeholder `example.invalid`),
  `NSHumanReadableCopyright`, and bundles `CHANGELOG.md` + `LICENSES/`. See docs/PLAN.md "Release kit (T17w)".
- `Sources/konvert-cli`, `Tests/KonvertCoreTests`.

## Rules
- Every new conversion or tool: in Core + CLI-reachable + test (synthetic fixture) + `matrix` run on a real file.
- Tests that encode video go in a `.serialized` suite: parallel ffmpeg runs starve the timing tests (promise
  timeouts, isolation kills) of CPU. A new media suite hangs off an existing serialized one (T17p's
  `MediaToolTests.TrimAndSpeedTests`): as a suite of its own it broke `partialDeliveryConvertsWhatArrived` 3 runs of 3. Keep synchronous fixture generation cheap for the same reason. The archive and
  data suites are serialized too (dozens of tar/ditto/qlmanage/LibreOffice runs at once made
  `partialDeliveryConvertsWhatArrived` miss its 2 s). T17m's suites hang off one serialized `SmallerFilesTests` with the
  lossy PNG tests last: seconds of debug-build quantizing at the start of a run broke that test every time.
  T17q's `PDFPageToolTests` hang off the serialized `ToolRegistryTests` (`extension ToolRegistryTests`).
  T17s's `RenameTests` is its own `.serialized` suite: it renames files on disk but never encodes media.
  T17v's `ScanPDFTests` hang off the serialized `OCRTests` (`extension OCRTests`): Vision recognition is the heavy part.
  T17x's `SlideshowRenderTests` hang off the serialized `MediaToolTests` (`extension MediaToolTests`); the pure rules
  (`SlideshowRuleTests`) run in parallel. T17y's `FitTests.swift`: `FitRuleTests` in parallel (no encoding), `FitImageTests`
  off `ImageToolTests`, `FitPDFTests` off `ToolRegistryTests`, `FitVideoTests` off `MediaToolTests` (2 s 640×480 clips,
  small limits like 250 KB; never a 16 MB fixture).
- Rename (T17s) never overwrites and never deletes: `FileManager.moveItem` within the file's folder only, through
  `RenameBatch`; Undo renames back, it doesn't use the Trash.
- No test races a wall clock (T17r): a loaded Mac misses any budget now and then, and the red runs hid real failures.
  Wait for the event instead (`PromisedDrop.Deadline` that passes on the fixture's delivery, `CancelOnFirstProgress`
  cancels inside the first progress report), poll with a generous bound, or make the slow path last minutes and put a
  `.timeLimit` on the test (`exec sleep 600` fakes: `exec`, so the kill leaves no orphan). Count what happened (pages,
  clip progress), not seconds. Speed budgets (10 MB CSV → PDF < 30 s, ffmpeg killed < 4 s after a cancel) only run with
  `KONVERT_PERF=1 Scripts/test.sh` (`Fixture.checksPerformance`). Every test that runs LibreOffice hangs off the
  serialized `OfficeConverterTests` (seven soffice runs side by side starved each other past 600 s) and uses
  `ConversionEngine.patientOffice` (900 s per soffice run instead of the app's 120 s hang guard). Test fakes deliver
  on a queue of their own, never `DispatchQueue.global()`: the parallel suite leaves that pool without a thread for
  seconds.
- New ffmpeg outputs are gated by `FFmpegCapabilities` (hidden when the encoder is missing) and tested with an injected
  list. Never block on GCD inside a `static let` initializer: other threads wait on it.
- Swift 6 strict concurrency. App classes are explicitly `@MainActor`, Core is nonisolated and Sendable.
- Never overwrite user files. Output goes next to the original unless a directory is passed.
- Undo never deletes: it moves files to the Trash through `TrashCan` and only touches what still matches its
  `FileIdentity`. The real Trash (`WorkspaceTrash`) lives in the app; tests use `FolderTrash`, a folder of their own.
  Only the app writes the history file; `konvert-cli`, its isolated children and the tests never do (tests pass a temp
  path to `HistoryLog`).
- Folder rules: no default rules, ever; never suggest Jonas's Desktop `0 Inbox` or `A`–`H` folders (the downloads
  sorter owns them). Tests and manual runs watch temp folders only (`Fixture.directory()`, `konvert-cli watch`), with
  `RuleStore`/`HistoryLog` on injected paths and `FolderTrash` for the Trash. Rules only take a folder's own files.
- Never name it like Tangerine or copy its icon or colours. The rounded tiles of the wheel (2026-11-01) were Jonas's
  call ("more like Tangerine, more rounded corners"); that's as far as the likeness goes.
- Release kit (T17w): never run codesign, notarytool or stapler from a script or a worker; `make_dmg.sh` only prints
  them. Every executable in `Vendor/Tools` needs a `LICENSES/*.txt` with it in `Applies-To` (`package_app.sh` checks via
  `konvert-cli licenses --check`). The What's new and welcome tests use a throwaway UserDefaults suite in the temp folder.
  Release flow: bump `VERSION` → `Scripts/changelog.sh --write` → edit the wording → commit → `git tag v<version>` →
  `Scripts/package_app.sh` → `Scripts/make_dmg.sh`.
- Konvert never requests a privacy permission (no `AXIsProcessTrustedWithOptions` prompt, `IOHIDRequestAccess`,
  `CGRequestListenEventAccess`): it preflights, explains, and a button opens the pane. Tests use a fake `PermissionProbe`;
  the welcome flag tests use a throwaway UserDefaults suite in the temp folder, like the wheel settings (T17u).
- Settings → Wheel (T17t) only changes what the app's wheels show. Tests never touch the real defaults
  (`online.jonasjancke.konvert`): `WheelConfig.load(from:)`/`save(to:)` get a throwaway `UserDefaults(suiteName:)`.
- A new or renamed Finder service changes `KonvertService`, `ServiceProvider` and the `NSServices` block in
  `Scripts/package_app.sh` together (`FinderServiceTests` and the snapshot's `services.txt` check them).
- Archives: never let bsdtar or ditto extract onto disk directly; everything goes through `SafeExtraction`. No `rm` in
  code paths: scratch lives in the engine's work folder, which the engine deletes (temp-then-move).
- No installs and no network: archives and data use only what macOS ships (`/usr/bin/tar`, `/usr/bin/ditto`,
  Foundation, Compression). LibreOffice stays optional (XLSX → PDF only).
