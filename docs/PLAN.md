# Konvert: build plan

Goal: a Tangerine-class Mac file converter. Hold ⇧ while dragging files and a wheel of target
formats appears at the cursor. Drop on a slice and the converted file lands next to the original.
Fully offline and native. Tangerine is the benchmark: 188 conversions, 25 tools, €35 one-time
purchase after 20 free actions.

Name **Konvert**. Personal use only, not for sale (Jonas, 2026-10-25): no launch, rename, paywall or signing.
No citrus name, and no look-alike icon. The wheel's rounded glass tiles without a plate and the hover tick
(2026-11-01) were Jonas's call ("more like Tangerine": rounded, more transparent, no full circle, small noises on
hover); the tick is Konvert's own tone, and the icon, colours and name stay Konvert's own.

## What Tangerine is made of (from its app bundle, v2.0.2)
- Swift/SwiftUI menu-bar app (LSUIElement), macOS 13+, 5 MB binary, 117 MB bundle
- Apple frameworks: ImageIO, AVFoundation, PDFKit, Vision (QR), CoreImage, QuickLook, WebKit, JavaScriptCore
- Bundled: ffmpeg 22 MB (+LAME), cwebp, ExifTool, **jlink'd Java 21 + Apache POI 5.5 + PDFBox (92 MB)** for Office,
  OfficePreview.js / PagesWriter.js (JS in WebKit), cupertino-files (iWork)
- RevenueCat + StoreKit, one lifetime product `fullunlock` → Mac App Store, sandboxed

## Why not "everything → PDF" first
"→ PDF" mixes two very different jobs. Images, RTF, HTML, Markdown and TXT are trivial and take
minutes with Apple's frameworks. PPTX, XLSX and Keynote are the hardest fidelity problem in the
whole app. Doing it first would burn days on layout engines before anyone knows whether the wheel
gesture feels right. The wheel is the product, so it gets validated first on the conversions
people use most (HEIC→JPG, PNG↔JPG, WebP→PNG, MOV→MP4). PDF becomes the second column, with the
cheap formats first and Office last.

## Architecture
```
KonvertCore   UI-free engine: Format catalog, Converter protocol, ConversionEngine, Tools runner
Konvert       menu-bar app: DragMonitor → WheelController/WheelView → AppModel → Toast
konvert-cli   formats / convert / matrix: every conversion is testable headless
Tests         Swift Testing, synthetic fixtures; `konvert-cli matrix <real file>` for real files
```
Rules:
- Every converter is reachable from the CLI and covered by tests. Nothing ships that only works through the wheel.
- Engines in order of preference: Apple frameworks → small bundled CLIs (ffmpeg LGPL, cwebp) → heavy runtimes (Office).
- Output goes next to the original, never overwrites, and is written to temp first, then moved.

## Phases

| # | Phase | Contents | Done when | Status |
|---|---|---|---|---|
| 0 | Foundation | SwiftPM, no Xcode project; engine, CLI, tests, packaging scripts | `Scripts/test.sh` green | ✅ 2026-10-18 |
| 1 | Wheel + images | ⇧-drag detection, radial wheel, drop targets, toast, menu bar, settings. JPG PNG HEIC WebP TIFF GIF (animated) BMP ICO ICNS JP2, image→PDF | Jonas converts real files by gesture | 🟡 built, gesture untested |
| 2 | PDF column | ✅ DOCX/DOC/RTF/RTFD/ODT/HTML/webarchive/MD/TXT/code/data → PDF, doc ↔ doc, SVG → PDF/PNG/JPG, PDF → JPG/PNG (one image or a folder per page, 200 dpi, 4 cores), PDF → TXT, Smaller PDF, several files → 1 PDF | matrix green on real docs | ✅ 2026-10-18 |
| 3 | Audio + video | ✅ ffmpeg: MOV↔MP4 (lossless rewrap for H.264/HEVC+AAC, else VideoToolbox H.264), video → GIF/MP3/M4A/WAV, audio → MP3/M4A/WAV/AIFF/FLAC, % progress in the toast, cancel (Esc / toast click, T17e), slices greyed out for silent or audio-only files (T17e). ✅ T17m: WebM (VP9 + Opus), MKV (remux, else H.264), AVIF (stills + animated GIF, SVT-AV1), SDR MP4 (HLG/PQ tone-mapped via VideoToolbox), slices hidden when ffmpeg lacks the encoder | iPhone MOV → MP4 in < 0.1 s | ✅ 2026-10-20 (T17m) |
| 4 | ⇧⌥ tools wheel | ✅ compress, resize (50 %, 2048/1080 px, 1080p/720p), strip metadata (ImageIO/ffmpeg, no ExifTool), rotate 90° right, read QR (Vision → clipboard), all also for promised files (→ ~/Downloads). ✅ OCR (T17j, beyond Tangerine): Copy text → clipboard, Text (OCR) → TXT, Searchable PDF, for images and PDFs, Vision on-device, per-page progress + Esc. ✅ T17m: lossy PNG (pure-Swift palette quantization, in Compress for PNGs; Smaller PNG for TIFF/BMP), Trim borders (images + PDF CropBox). ✅ T17p: Trim… window for video/audio (in/out handles, frame keys, fast keyframe copy or exact re-encode), Speed 0.5×/1.5×/2× (pitch kept). ✅ T17q: PDF page tools (Split pages, Rotate 180°, Remove blank pages, Reverse pages, Extract images; PDFKit/CoreGraphics only). ✅ T17s: Rename… window for any selection (template / find & replace / case, live preview, conflict-safe, one Undo), `konvert-cli rename`, rename folder rules. ✅ T17v: Scans → searchable PDF (photos and scanned PDFs → one cleaned-up, searchable PDF without blanks, one Undo; Vision + CoreImage only). Open: manual crop, page ranges | each tool in CLI + wheel | 🟡 built 2026-10-19 (T17a), OCR 2026-10-20 (T17j), T17m 2026-10-20, T17p 2026-10-20, T17q 2026-10-20, T17s 2026-10-20, T17v 2026-10-20, gesture untested |
| 5 | Office, iWork, archives | PPTX/XLSX/DOCX/Pages/Keynote/Numbers → PDF (LibreOffice-if-installed for personal use; bundle choice for release). ✅ Archives (T17k, nothing installed): extract ZIP/7z/TAR/TAR.GZ/TBZ/TXZ/RAR (read-only) via `/usr/bin/tar` behind our own guards, pack files/folders → ZIP (ditto, Finder's format)/7z/TAR.GZ/TAR.XZ, several items → one archive, archive ↔ archive. ✅ CSV/TSV ↔ JSON ↔ XLSX with our own OOXML reader/writer (no LibreOffice), multi-sheet → folder. ✅ SRT ↔ VTT. Open: iWork, single-file .gz/.bz2/.xz, password-protected archives | matrix green on Jonas's real decks | Office + archives/data done in sprint T17 |
| 6 | Ship | ✅ icon, ✅ install to /Applications, ✅ open-at-login toggle, ✅ onboarding (T17u: first-run welcome, permission check, "How to use Konvert…" cheat sheet from the catalogs). ✅ T17w release kit (unsigned): version from git tags (`VERSION` fallback), About window with licences and the LGPL source offer, `CHANGELOG.md` + What's new once after an update, `Scripts/make_dmg.sh` (prints the signing steps). Dropped 2026-10-25 (personal use, not for sale): name, free-action counter + lifetime unlock, Developer ID signing + notarization, Sparkle, LGPL ffmpeg build bundled, landing page | `main` installed on Jonas's Mac | 🟡 |
| 6b | History + Undo | ✅ T17n: every run logged (last 200, local JSONL), toast Undo + ⌘Z → Trash (identity-checked, batch-wide), Recent submenu (Reveal, Undo, Retry, Clear) | Jonas undoes a wrong batch | 🟡 built 2026-10-20, untested by hand |
| 6d | Wheel settings | ✅ T17t: Settings → Wheel per kind (PDFs separate) for the formats and the tools wheel: drag to reorder, hide, ★ pin to the inner ring, reset, "Use my most-used" from the history; live preview; versioned store with the old hidden formats taken over | the photo tools wheel is one ring again | 🟡 built 2026-10-20, untested by hand |
| 6c | Folder rules | ✅ T17o: opt-in rules (no defaults) watch chosen folders via FSEvents and run any wheel format or tool on new files (filter by kind/extension/name, output next to the original or a subfolder, keep or trash the original), settle wait, loop guard, batched toast with Undo, history, run on existing files, Pause all, power pause | Jonas's HEIC downloads turn into JPGs by themselves | 🟡 built 2026-10-20, untested by hand |

Estimate: 4–6 weeks of sessions to Tangerine parity, with Jonas testing about an hour a day.

## Decisions taken
- **No Xcode project.** SwiftPM plus scripts (`Scripts/package_app.sh`). The full Xcode app is only needed later for icons and App Store upload.
- **macOS 14+**, Apple silicon first.
- **Distribution: none** (Jonas, 2026-10-25). Personal use only: built and installed locally by `Scripts/install.sh`,
  ad-hoc signed. No App Store, no Developer ID, no payments.
- **LibreOffice stays installed** (Jonas, 2026-10-25, sprint#84): Office → PDF depends on it.
- **ffmpeg ships as a separate executable** (like Tangerine), which keeps LGPL compliance simple. H.264/HEVC/AAC encode through Apple's VideoToolbox/AudioToolbox, so no codec patent exposure.
- **WebP encode via cwebp** (ImageIO only decodes WebP). **AVIF encode via ffmpeg + SVT-AV1** (T17m); ImageIO can't write it.
- **Lossy PNG in pure Swift** (T17m), no pngquant binary (GPL) and no libimagequant: median cut + k-means + edge-aware
  dithering, our own indexed-PNG writer on the Compression framework.

## Known gaps / risks
1. **The gesture is unproven.** Global mouse monitors plus the drag pasteboard should see Finder drags (Dropover-style). Needs Jonas's test.
   Fallbacks since T17l, so Konvert is usable even if the gesture never fires: **Finder right-click → Services**
   ("Convert with Konvert…", "Konvert Tools…", "Konvert: Copy Text (OCR)") and **files dropped on the menu-bar icon**, both
   opening the same wheel in click/keyboard mode. They need no Accessibility either. Still unproven by hand: whether
   Finder lists the services under Services or Quick Actions on Jonas's macOS, and whether the click wheel's panel gets
   the keys while Finder stays in front. See "Ways in (T17l)".
2. **File promises** (T17b). Photos, Mail and Safari drag file *promises*, not URLs. `DragMonitor` reads the promised
   types off the drag pasteboard (`FilePromise`: UTI, legacy extension / HFS code / MIME, else the suggested file name),
   the wheel is built from those types and also offers the own format ("JPG" saves a JPEG photo as-is). At the drop,
   `PromisedDrop` receives the files into a private temp folder (0700), converts them into **~/Downloads** (no "next to
   the original"), never overwrites, and deletes the temp copies. Gesture untested until Jonas tries Photos/Mail; a Live
   Photo may promise HEIC + MOV, which leaves no common format and no wheel. Legacy sources that list one type for
   several files only deliver the first one.
3. **Animated GIF → WebP** keeps the first frame only (cwebp). gif2webp comes in Phase 3. (GIF → AVIF keeps the
   animation since T17m.)
4. **Office fidelity** will never be pixel-perfect without MS Office/LibreOffice.
5. **The 188-conversion matrix** needs a real-file fixture set (`Tests/Fixtures/real/`, gitignored).

## Tools notes (T17a)
- **Gesture:** ⌥ held when the drag is first seen → tools wheel. Pressing ⌥ after the format wheel appeared switches
  it to tools; never back, so letting go of the keys before the drop can't swap the slices under the cursor.
- **Compress:** JPG/HEIC re-encode at 0.7 straight from the source (metadata and orientation tag untouched), WebP via
  cwebp at 0.7, PNG/TIFF stay lossless (PNG drops an alpha channel that is opaque everywhere; real PNGs: 0–35 %
  smaller, often "already as small as it gets"), PDF = "Smaller", video ≈ half the bit rate with VideoToolbox inside
  bits-per-pixel bounds (iPhone 1080p HEVC 33 MB → 9 MB). Under 5 % saved → `nothingToGain` (info toast, no file).
- **Strip metadata:** JPG = lossless copy keeping only the orientation tag. HEIC/PNG/TIFF/WebP are re-encoded from
  upright pixels (ImageIO keeps HEIC XMP on a copy), HEIC at ≥ 0.9, so the file can grow (iPhone HEIC 1.3 → 2.2 MB)
  and loses its HDR gain map. PDF: info dictionary emptied, Quartz re-stamps Producer and dates. Media: ffmpeg stream
  copy with `-map_metadata -1`; the display matrix (rotation) is picture geometry and stays.
- **Rotate:** JPG/HEIC/TIFF get a new orientation tag (lossless, same bytes of image data), PNG/BMP/WebP pixels are
  moved, PDF pages get `rotation + 90`, video gets a new display matrix (`-display_rotation`, stream copy, ffmpeg ≥ 7).
- **Resize video:** short side to 1080/720 after applying the rotation, so a portrait clip stays portrait; never upscales.

## Wheel and toast notes (T17e)
- **Geometry** lives in Core (`WheelLayout`, `SliceArming`), the view only draws it. Up to 10 slices: one ring (radius
  50–165). More: two rings, the first 6 slices (each converter lists its most used formats first) inside (50–125), the
  rest outside (129–205), at most 20. Slice 0 of each ring sits at 12 o'clock. The narrowest slice is never thinner than
  a full 10-slice wheel's (test `slicesStayWideEnoughToHit`).
- **Hit area:** everything outside the 50 px cancel hole and up to 45 px beyond the outer ring counts; the gap between
  the rings goes to the nearer ring. The panel is that big (420 / 490 px), transparent outside the drawn wheel.
- **Dwell:** a slice arms after 0.15 s under the cursor; until then the previously armed slice stays the drop target,
  so a drop that slips onto a neighbour on release still lands where the cursor rested. The hole disarms at once. A
  drop before anything armed is refused (the file slides back) with an info toast. Armed = accent colour, waiting =
  lighter grey.
- **Has audio/video:** the wheel shows every slice by type at once; `ConversionEngine.unavailableFormats` /
  `ToolRegistry.unavailableTools` then probe in the background (`MediaProbeCache`: ffprobe, 5 s timeout, cached per
  path + modification date + size, concurrent asks share a probe, failures not cached) and grey out what the content
  rules out: silent video → no MP3/M4A/WAV, audio-only MP4/MOV → no MP4/MOV/GIF and no video tools. Hovering a greyed
  slice says why in the centre. `konvert-cli formats|tools` print them as `unavailable: …`; `matrix` skips them.
- **Cancel:** every drop runs as a job. Esc (a Carbon hot key, registered only while a job runs: global key monitors
  would need Accessibility; it takes Esc from the front app meanwhile, Settings can turn it off), a click on the working
  toast or the menu cancel all jobs. `Tools` kills the tool on task cancellation (SIGTERM, SIGKILL after 2 s), work
  folders are deleted, a killed `konvert-cli` child also takes down helpers that name its scratch folder (LibreOffice),
  in-process converters check before placing a result. Finished files of a batch stay; the toast says
  "Cancelled · 2 done".
- **Done toast:** shows the output size (sum for several files, folder contents for page exports); a click reveals the
  files in Finder. The toast stays while the cursor is on it.
- **Settings:** gesture ⇧ or ⇧⌃ (tools = that + ⌥; ⇧⌃ lets Konvert run next to Tangerine), photo and video quality
  (video = MP4/MOV re-encodes), hidden formats per kind of dragged file (`WheelFilter`, stored as
  `hiddenFormats` = `{"image": ["ico", …]}`; since T17t replaced by Settings → Wheel, see "Wheel settings (T17t)").
- `Tools` now waits for stdout's end before finishing, so ffmpeg's last progress block isn't lost (it made
  `webmIsTranscodedToH264WithProgress` flaky).

## OCR notes (T17j)
- **Three tools** for images (anything ImageIO reads; multi-page TIFF = one page per frame, GIF = first frame) and PDFs,
  last on the ⇧⌥ wheel (a photo's wheel is then exactly 10 slices, one ring): **Copy text** (clipboard; toast
  "Copied 1.234 characters: <first line>"), **Text (OCR)** (`<name>.txt`), **Searchable PDF** (`<name> (OCR).pdf`).
  CLI ids `ocr-copy`, `ocr-txt`, `ocr-pdf`.
- **Recognition:** Vision `VNRecognizeTextRequest`, `.accurate`, languages de-DE then en-US, automatic language detection
  and language correction on, entirely on-device. PDF pages render at 300 dpi in greyscale (a quarter of the RGB
  memory), up to 4 pages at a time, each worker with its own `PDFDocument`. Images are recognized at their own pixels,
  upright (EXIF orientation applied).
- **Pages that already have text:** a PDF page whose text layer has ≥ 3 letters or digits is read (PDFKit), not
  recognized. A stray glyph or a lone page number on a scan doesn't count. Text keeps those pages' own text; the
  searchable PDF keeps them as they are. A PDF that has text on every page → "X is already searchable" (skip). No text
  anywhere → "No text found in X" (skip).
- **Reading order** (`ReadingOrder`): lines are deskewed by the median line angle (crooked photos), grouped into blocks
  (next line just below, overlapping horizontally, similar height; a line under two side-by-side blocks starts its own),
  blocks ordered by a recursive XY cut (horizontal bands first, then columns left to right, else top to bottom). Text:
  a block's lines one per line, a blank line between blocks, two one-line blocks on one row joined by a space (word gap)
  or a tab ("Total → 12,00 €"). Several pages: `--- page N ---` lines (readable, also when pasted into Claude).
  Known limit: table cells with tight rows stack into column blocks and read column by column, as in Tesseract.
- **Searchable PDF:** each recognized line is drawn as invisible Helvetica (text render mode 3) whose run is scaled to
  the line's box (size from the box height, width by horizontal scaling, turned with the box), so search hits and
  selections sit on the visible words. A recognized PDF page is redrawn into a one-page PDF (`drawPDFPage`: content
  streams and image data copied, nothing re-encoded) with the text on top, then swapped into the original
  `PDFDocument` (rotation, annotations moved over); every other page, the outline and the document info stay. An image
  becomes one page at Image → PDF's size (DPI from the file, else 1 px = 1 pt up to A4): an upright JPEG keeps its own
  bytes, PNG/TIFF/BMP/GIF their pixels, HEIC/WebP become a JPEG at ≥ 0.9.
- **Progress and cancel:** the PDF tools run in the `konvert-cli tool --json` child; it prints `{"progress":0.3}` after
  each page (flushed), the parent forwards them to the toast and restarts the 60 s timeout on each one, so a 200-page
  scan isn't killed while it moves and a page that hangs still is. Esc kills the child (T17e plumbing). In-process
  (images) the Vision request is cancelled with the task. `LineSplitter` now buffers bytes, so a UTF-8 character
  split across two pipe reads stays whole (long OCR result lines), and a last line without a newline still counts.
- **Numbers** (release CLI, M-series, synthetic 300 dpi fixtures): letter photo (JPG, 2480 × 3508) → text 1.0 s,
  → searchable PDF 1.0 s; 10-page image-only scan → searchable PDF 5.1 s (target 15 s), → text 4.9 s; mixed 4-page
  PDF (2 typed, 2 scanned) 1.4 s. Word recall 100 % on all of them; the in-test 200 dpi two-column image 98 % (Vision
  reads the proper noun "Müggelsee" as "Muggelsee" at 200 dpi, also with language detection off).

## Archives and data notes (T17k)
- **Nothing installed:** `/usr/bin/tar` (bsdtar 3.5.3, libarchive 3.7.4: reads ZIP, 7z, TAR + gz/bz2/xz, RAR 4/5; writes
  7z, TAR.GZ, TAR.XZ), `/usr/bin/ditto` (writes Finder's own ZIP), Foundation, Compression (deflate for XLSX). No
  network. Every tar run gets `LC_ALL=en_US.UTF-8`, else bsdtar can't translate umlaut names between formats.
- **Wheel:** an archive shows Extract + the other archive formats (one ring, all of them). Any other file or folder gets
  "→ ZIP / 7z / TAR.GZ" after its own formats, only while the wheel stays one ring (`WheelFilter`): a photo's ten
  formats keep the ring to themselves, a CSV gets XLSX · JSON · PDF · ZIP · 7z · TAR.GZ, a folder ZIP · 7z · TAR.GZ ·
  TAR.XZ (TAR.XZ only for folders and archives). Settings → Wheel lists them per kind ("Archives and folders",
  "Spreadsheets and data") to hide. Promised files (Photos/Mail) get no archive slices; a promised ZIP does get Extract.
- **Packing:** one item keeps its full name like Finder's Compress ("report.pdf.zip", "Photos.zip"); several items
  (not all archives) make one "Archive.zip" next to the first, "Archive 2.zip" if taken. A selection of only archives
  converts each instead. ZIP: `ditto -c -k --sequesterRsrc` (`--keepParent` for a folder, not for a file: it would add
  the file's parent folder). 7z/TAR: `tar -c` with a NUL-separated name list (`--null -T`, so "-C" or "@x" are just
  names) and `--no-mac-metadata --no-xattrs --no-acls --no-fflags` (clean archives for other systems). Items from
  several folders are cloned into one staging folder first (APFS clones, no space). 7z and TAR.XZ use LZMA at level 6,
  single-threaded: 50 MB CSV → 5.2 MB in ~30 s, ZIP/TAR.GZ 10 MB in ~1 s. Packing runs in-process (ditto/tar are
  children already), not in the 60 s `konvert-cli` child.
- **Extracting (`SafeExtraction`):** bsdtar never writes to disk. It only re-encodes the archive as a pax stream on
  stdout (`tar -c -P -f - --format pax @archive`, `-P` so names arrive as stored), and `TarStreamWriter` creates every
  file itself in the engine's work folder. Guards, each refusing the whole archive ("Didn't extract X: …"; the work
  folder is deleted, nothing reaches the user's folder): `..` components (traversal), a leading `/` (absolute), a
  symlink that is absolute or resolves outside (followed through other links on disk at the end, so `d/l1 -> ..` plus
  `l2 -> d/l1/..` is caught while a framework's `App -> Versions/Current/App` is fine), a file or folder written through
  a symlink (`O_NOFOLLOW`, every parent `lstat`ed), hard links to outside, more than 1,000,000 entries, and more bytes
  than the cap, counted as written (lying headers don't help). Cap: 100× the archive's size, at most 20 GB, **at least
  50 MB** (deviation from the issue's "20 GB or 100×, whichever is smaller": a 2 KB tar.gz of a 200 KB repetitive log is
  over 100:1, and 50 MB can't hurt anyone). Skipped: `__MACOSX/`, `._*`, devices, FIFOs. Modes keep owner rw(x) so the
  engine can always delete its work folder. bsdtar runs with a semaphore-awaited exit (`waitUntilExit()` spins on a
  worker thread and starved the test suite).
- **Naming:** like Archive Utility: one top-level item comes out as itself ("Photos" folder, or "Notiz.txt"), several go
  into a folder named after the archive; " 2" if taken. "x.tar.gz" etc. are recognised by name (the system types only
  see ".gz") and lose the whole double extension.
- **CSV:** delimiter `,` `;` or tab, the one that splits the first 30 lines into the same number of fields; UTF-8 with or
  without BOM, UTF-16 with BOM, else Windows-1252. Written as UTF-8 without BOM, `,`, LF, quotes only where needed, so
  CSV → XLSX → CSV and CSV → JSON → CSV give back the same bytes for plain data (tests, and 51.6 MB / 700k rows).
- **One number rule** (XLSX and JSON): `-?(0|[1-9]\d*)(\.\d+)?` with ≤ 15 digits is a number, written exactly as in the
  cell ("1.50" stays "1.50"); "007", "1e5", "+49", "3,14" and 16-digit IDs stay text. JSON adds `true`/`false`.
- **XLSX writer:** shared strings (deduplicated), numbers as `<v>`, ISO dates/date-times as real date serials with one
  style per spelling (`yyyy-mm-dd`, `… hh:mm`, `… hh:mm:ss`, with `T` or space) so they come back as written; CR as
  `&#13;`, control characters and literal `_xHHHH_` as OOXML escapes; leading/trailing spaces `xml:space="preserve"`.
  Max 1,048,576 rows / 16,384 columns (refused beyond). Checked: every part passes `xmllint`, `qlmanage -t` renders it
  (Quick Look hangs on a broken workbook, so the test's timeout is the failure), LibreOffice opens it (XLSX → PDF).
- **XLSX reader:** all worksheets in workbook order (one → a file, several → "<Book> CSV" folder with one file per sheet),
  shared/inline/rich strings (phonetic runs skipped), cached formula results, booleans TRUE/FALSE, errors as text,
  numbers at 15 significant digits ("0.30000000000000004" → "0.3"), dates by style (Excel's built-in 14–22/45–47 and
  custom codes with y/d/h/s) as ISO, 1904 workbooks. Rows padded to the sheet's width like spreadsheet exports. A fast
  byte scanner for sheets and shared strings (XMLParser for the small parts); any namespace prefix.
- **JSON:** our own parser/writer: keys in file order, numbers as written (JSONSerialization does neither). Array of
  objects → header = keys in first-seen order; array of arrays → rows; array of values → column "value"; one object →
  one row. Nested values become compact JSON text in their cell, null an empty cell. Output: one record per line.
- **SRT ↔ VTT:** `,` ↔ `.`, SRT numbers ↔ VTT cue ids (non-numeric ids renumbered), `<b>/<i>/<u>` kept, `<font>`, `{\an8}`,
  VTT classes, voices, ruby, inline timestamps, cue settings, NOTE/STYLE/REGION dropped, `&`/`<` escaped for VTT and
  decoded back. Windows-1252 SRTs are read.
- **Numbers** (release CLI, M-series, generated fixtures): 51.6 MB CSV (700k rows) → XLSX 5.1 s (27.6 MB; deflate is half of
  it), → JSON 1.3 s; XLSX → CSV 5.2 s (byte-equal); JSON → CSV 2.0 s (byte-equal); CSV → ZIP 1.0 s, ZIP → extract 0.1 s,
  → 7z 30 s (5.2 MB), 7z → extract 0.5 s. Full table in the PR.

## Ways in (T17l)
- **Why:** the ⇧-drag gesture (global mouse monitors + the drag pasteboard) is still unproven (gap 1). Two ways in that
  don't depend on it, both with no Accessibility permission, no app extension and no Xcode.
- **Finder services** (`NSServices` in the Info.plist from `Scripts/package_app.sh`, answered by `ServiceProvider` as
  `NSApp.servicesProvider`): "Convert with Konvert…" (`public.item`: files and folders) and "Konvert Tools…" (images, PDFs,
  movies, audio) open the format / tools wheel at the mouse; "Konvert: Copy Text (OCR)" (images, PDFs) runs Copy text
  straight away (clipboard + toast, same job as the wheel's). Each entry has an empty `NSRequiredContext` (a service
  without one starts switched off), `NSShouldActivateForServiceRequest` = false (Finder stays in front) and an
  `NSIconName` (system template images; Finder may use it if it lists the services under Quick Actions). They appear
  when the app launches (`NSUpdateDynamicServices()`), from /Applications or from `build/` alike; packaging alone
  already got the worktree build registered (Launch Services + pbs, no launch). Verified headless: `plutil -p`,
  `pbs -read_bundle build/Konvert.app` parses all three, the snapshot's `services.txt` checks the provider answers each
  `<message>:userData:error:`. The pasteboard → files part (`ServicePasteboard`) is unit-tested; problems go to the toast,
  never into the service's `error` (Finder would show an alert).
- **Menu-bar drop:** `MenuBarDrop` finds SwiftUI's status bar window by its `NSStatusBarButton` (MenuBarExtra hides the
  `NSStatusItem`), registers it for file URLs and becomes its delegate; AppKit sends a window's drag-destination messages
  to its delegate. Any previous delegate keeps getting the rest (`forwardingTarget`). The button highlights while files
  hover; ⌥ at the drop = tools. File URLs only: promised files (Photos/Mail) are handed over only during a drop on the
  wheel itself, so they need the gesture. Re-attached when the screens change.
- **Click mode** (`WheelPicker` in Core, `WheelController.showForPicking`): the wheel stays up without a drag. The slice
  under the mouse is selected at once (no dwell: a click is deliberate), and only crossing into another slice moves the
  selection, so a shaky hand doesn't undo the arrow keys. Click picks; arrows/Tab walk in wheel order (inner ring, then
  outer: the digits' order), wrapping and skipping greyed slices; Return/Space picks; 1–9 and 0 (tenth) pick at once
  (digits drawn on the slices; AZERTY by key position); Esc, the hole or a click outside the drawn wheel closes it (the
  45 px drop margin doesn't count for clicks). The panel (`WheelPanel`) can become key without activating Konvert;
  mouse moves come through an `.activeAlways` tracking area, clicks elsewhere through global + local monitors; Esc is
  also registered as the Carbon hot key while the wheel is up, in case the panel couldn't take the keys. The wheel opens
  centred on the mouse (services) or just below the icon (`visibleFrame`). A hint pill under the wheel says how to pick.
- **Settings → Ways in:** one switch per way in (`entryGesture`, `entryServices`, `entryMenuBarDrop`), all on. Finder keeps
  listing switched-off services (they're static in Info.plist); Konvert then answers with a toast, and the caption points
  to System Settings → Keyboard → Keyboard Shortcuts → Services to hide them. The menu lists the ways that are on.
- **Not done:** promised files on the icon; switching formats ↔ tools inside the click wheel; a keyboard shortcut for the
  services (users can set one in System Settings).

## Smaller files notes (T17m)
- **What and where:** ⇧ wheel: **AVIF** for images (after WebP; an image's wheel now has 11 slices, so two rings with
  JPG/PNG · HEIC · WebP · AVIF · PDF · TIFF inside; Settings → Wheel can hide JPEG 2000 or AVIF to get one ring back),
  **SDR MP4 · WebM · MKV** for videos (MP4, MOV, SDR MP4, WebM, GIF, MP3, M4A, WAV, MKV). ⇧⌥ wheel: **Compress** on a PNG
  is now lossy-with-a-floor, **Smaller PNG** for TIFF/BMP, **Trim borders** for PNG/TIFF/BMP and PDFs (after Strip
  metadata; a PNG over 2048 px then has 11 tools, two rings). CLI ids: `avif`, `webm`, `mkv`, `mp4-sdr`, tools
  `png-smaller`, `trim`.
- **Encoders probed once** (`FFmpegCapabilities`): `ffmpeg -encoders` and `-filters`, parsed, cached for the process
  (`static let`), asked only after a converter's type check (a `konvert-cli` child converting a PDF never runs it), warmed
  at app launch. WebM needs libvpx-vp9 + libopus, AVIF libsvtav1, MKV an H.264 encoder, SDR MP4 that plus `scale_vt` +
  `hwupload` (or zscale + tonemap). Missing → the slice is hidden, not greyed. The probe uses posix_spawn and a blocking
  `poll`/`read`, nothing from GCD: every thread that asks waits on the `static let`, and a GCD-based probe starved with
  them under load (20 s stall in the test suite). Tests inject `FFmpegCapabilities` (`MediaConverter(capabilities:)`,
  `ImageConverter(capabilities:)`); `.empty` = no ffmpeg.
- **Lossy PNG** (`LossyPNG`, `PaletteQuantizer`, `IndexedPNG`, `ImageQuality`, `RGBABitmap`): decode straight RGBA in the
  image's own colour space (vImage un-premultiplies); histogram with run-length counting (≤ 262,144 exact colours, else
  6/5-bit buckets with their means); median cut in libimagequant's weighted, alpha-premultiplied RGBA (A 0.625, R 0.5,
  G 1, B 0.45), splitting the box with the most error at the weighted median of its widest channel (256-bin histogram +
  in-place partition, no sort); histograms over 16,384 colours are merged to 5/4/3 bits for this; 3 k-means rounds; an
  entry that mostly stands for one colour snaps to it exactly (flat UI stays exact); nearest colour by a green-sorted
  search with early exit; ≤ 256 colours in the image → exact palette, lossless. **Quality floor:** SSIM ≥ 0.95
  (`ImageQuality.ssim` = ffmpeg's/x264's 8×8-on-4×4 integer SSIM, per R/G/B over white; a test checks it against
  ffmpeg's `ssim` within 0.01). Undithered first (cheap, and SSIM's best case: SSIM counts dither grain as lost
  structure); below the floor → no palette (photos, noisy skies), Compress falls back to the old lossless PNG or says
  "already as small as it gets". Above it, a serpentine Floyd–Steinberg remap whose strength fades to 0 where luma jumps
  6–24 levels to a neighbour (text and UI edges stay crisp, gradients and shadows don't band), carried error clamped to
  ±40; kept when it also passes the floor. Writer: colour type 3, 1/2/4/8-bit by palette size, translucent entries
  first so tRNS is short, filter 0 per row, zlib = Compression's raw DEFLATE + header + Adler-32, CRC-32 from `Zip`,
  sRGB chunk or the source's ICC profile (iCCP), pHYs DPI (Retina 144 stays). Other metadata (EXIF) is dropped. Not
  ≥ 5 % smaller → nothing written ("already as small"). Compression is Apple's zlib level 5, so files come out a few
  % larger than pngquant's level 9.
- **Trim borders** (`TrimTool`, `BorderTrim`): background = the four corner patches' median colour, and **all four must
  agree** within 16 levels per channel (so a title bar or a sidebar touching one edge is never a "border"; ECECEC vs white
  is 19); rows/columns are border while all but 0.2 % of their pixels match (a dust speck). Transparent pixels match
  each other. Images: lossless crop of the upright pixels, same format (PNG/TIFF/BMP); JPG/HEIC left out (re-encode,
  photos rarely have borders). PDFs: each page rendered at 100 dpi (≤ 12 MP) in its own unrotated space, the CropBox set
  to the content + 1 pt (PDFKit `setBounds(_:for: .cropBox)`), MediaBox, text and images untouched; blank pages keep
  theirs. Runs in the `konvert-cli` child like every PDF tool. No border anywhere → "No border to trim in X"; all border →
  "X is all border" (skips).
- **AVIF** (`AVIF`): stills decoded by ImageIO (upright, into sRGB, or kept Display P3 for iPhone photos), raw RGB to
  ffmpeg, SVT-AV1 all-intra (`-svtav1-params avif=1`, preset 6), CRF = 63 − 40 × photo quality (0.85 → 29), full-range
  BT.709 4:2:0, tagged with `setparams` (ffmpeg ignores `-color_primaries` once frames carry their own). Animated GIF:
  ffmpeg decodes the GIF (timing kept) → AV1 sequence (AVIS, preset 8, loops), transparent pixels flattened onto white
  (`drawbox` copy under an `overlay`). **No alpha:** ffmpeg's AVIF muxer wants a monochrome alpha stream, SVT-AV1 has no
  4:0:0, so transparency becomes white like JPG. `SVT_LOG=1` keeps SVT's banner out of error messages. Animated WebP/APNG
  → the first frame only.
- **WebM:** VP9 CRF 32 (`-b:v 0`, `-row-mt 1`, `-deadline good -cpu-used 4`), yuv420p, Opus 96 kb/s. Fixed CRF, the video
  quality setting doesn't apply. **MKV:** stream copy when video ∈ H.264/HEVC/AV1/VP8/VP9/MPEG-4/MPEG-2/ProRes/MJPEG and
  every audio stream ∈ AAC/MP3/Opus/Vorbis/FLAC/ALAC/AC-3/E-AC-3/DTS/PCM; else that part is re-encoded (H.264
  VideoToolbox / AAC). QuickTime text subtitles become SRT, SRT/ASS/WebVTT/DVD/PGS are copied, others dropped. The
  display matrix (rotation) survives the remux. MKV *input* isn't recognised yet (macOS declares no type for .mkv).
- **SDR MP4 / tone mapping:** offered for videos, greyed "not HDR" unless the probe sees HLG (`arib-std-b67`) or PQ
  (`smpte2084`): `MediaStreams.isHDR`. Software decode, then `format=p010le,hwupload,scale_vt=…` with BT.709 matrix,
  primaries and transfer (VTPixelTransferSession, Apple's own HDR → SDR tone mapping), then h264_videotoolbox at the
  video quality, BT.709 tags, AAC copied, faststart. Checked with grey patches: PQ code 0x80
  (~90 nits) comes out 0xB9, 0xE0 (~2,000 nits) 0xFD; HLG 0x80 → 0x61. WebM and GIF from an HDR source get the same
  chain with `hwdownload` (VP9/palette need software frames). Fallback when ffmpeg has zimg: zscale → tonemap (Hable).
  Neither → the slice is hidden. The rewrap MOV → MP4 stays a rewrap (HDR kept, 0.1 s); SDR is the separate slice.
- **Tests:** `SmallerFilesTests` (one serialized parent: media, then trim, then lossy PNG). Quantizing is seconds of
  CPU in a debug build; with the lossy PNG tests running at the start of a full run, `partialDeliveryConvertsWhatArrived`
  missed its 2 s GCD delivery in every run on a loaded Mac (load 30–60); with them last it passed 3 of 3 (and the hot
  loops use raw pointers: 1.5 s → 0.3 s for a 900 × 600 remap in debug). Fixtures are drawn in-test (CoreGraphics +
  CoreText screenshots, gradients, margins, a landscape; ffmpeg `testsrc2`/`color` clips, libx265 10-bit HLG/PQ).
  `KONVERT_SMALLER_SAMPLES=<dir> Scripts/test.sh --filter writesSmallerSamplesWhenAsked` writes the full-size fixtures.
- **Numbers** (release CLI, M-series, generated fixtures, Mac at load 20–30): Retina screenshot 2880 × 1800 880 KB → 326 KB
  (−63 %, 0.66 s, SSIM 0.994), window screenshot with shadow 1600 × 1100 251 → 96 KB (−62 %), 1440 × 900 274 → 97 KB
  (−64 %), smooth gradient 778 → 103 KB (−87 %, undithered, SSIM 0.975); 10 s 1080p30 H.264 14.6 MB → WebM 8.2 MB in
  7.6 s (SSIM 0.981), → MKV 0.16 s (copy); 10 s 1080p HLG HEVC 18.3 MB → SDR MP4 8.4 MB in 3.2 s; 12 MP landscape JPEG
  2.06 MB → AVIF 78 KB in 0.54 s (SSIM 0.968; HEIC 503 KB, WebP 240 KB); 3 s GIF 472 → 182 KB animated AVIF;
  trim 1200 × 1600 page → 900 × 1100 in 36 ms, A4 PDF CropBox in 0.06–0.4 s. Full table in the PR.

## History and Undo (T17n)
- **Why:** a wrong slice, or 40 photos converted to the wrong format, meant cleaning up in Finder by hand. Every run is now
  logged and reversible.
- **What is logged:** `BatchResult.items` gives each input's outcome (`convertAll`, `runAll`, `PromisedDrop` fill it; "1 PDF"
  and packing are one item for all inputs). `HistoryEntry.make` turns each item into an entry: id, time, batch (one drop),
  action (format or tool id + name), inputs, outputs with their `FileIdentity` (size; device + inode; content mtime in
  ns; a folder output counts its files' bytes and newest mtime), result ok/failed/cancelled (a "nothing to gain" skip is ok
  with its message), place ("Downloads"), promised (the inputs were temp copies). Identities are read off the main thread
  right after the run; text results (Read QR, Copy text) log no text.
- **The file:** `~/Library/Application Support/Konvert/history.jsonl`, 0600, only ever appended to: `{"type":"run",
  "entry":{…}}` per entry, `{"type":"undone","ids":[…],"time":…}` per Undo. Past 2 × 200 lines or 2 MB it's rotated:
  rewritten (temp file + `rename`) with the newest 200 entries, at most 1 MB, undo marks folded in. A line that doesn't
  parse (a write cut short) is skipped and the next write starts a new line. Only the app writes it (`HistoryLog` actor);
  `KONVERT_HISTORY_FILE` points a dev run elsewhere. Nothing is uploaded. Settings → History off = no logging, the file is
  emptied, Recent hidden (the toast's Undo still works from memory).
- **Undo** (`HistoryUndo.undo`): for each entry of the batch that isn't undone, every output whose `FileIdentity` still
  matches goes to the Trash in one `NSWorkspace.recycle` call (behind `TrashCan`; tests use a folder). A missing output is
  "moved or deleted since", a different one "changed since" (edited, even at the same size: the mtime; replaced by an
  atomic save: the inode); both are skipped and the toast names the first ("Moved 39 files to the Trash · left alone:
  IMG_2041.jpg (changed since)"). Never deletes. Entries are marked undone unless a move failed (then Undo can be tried
  again); "Already undone" afterwards.
- **In-place tools:** none exist. Rotate and Strip metadata write "(rotated)" / "(no metadata)" copies; every tool goes
  through `OutputNaming.place`. The path is ready and tested anyway: such a tool would copy the original into
  `PreImageStore` (`$TMPDIR/Konvert-preimages`, 0700, an APFS clone, emptied at app start) and report it in
  `BatchItem.replaced`; Undo then moves the changed file to the Trash and puts the copy back, unless the file changed
  again or the copy is gone (after a restart).
- **Toast:** a run that made files (done, partly failed, cancelled with some done) shows an **Undo ⌘Z** button and stays
  6 s. `ToastView` reports the button's frame (a preference), `ToastClickView` sends a click inside it to Undo, anywhere
  else to Reveal in Finder (checked headless in the snapshot's `toast-clicks.txt`). **⌘Z** is a Carbon hot key like Esc
  (no Accessibility), registered only while that toast is up, so it takes ⌘Z from the front app for those seconds. Its key
  is the one that types "z" in the current layout (`UCKeyTranslate`; key 16 on a German keyboard, not ANSI Z's 6). One
  Carbon handler (`HotKeys`) tells Esc and ⌘Z apart by id.
- **Recent submenu:** the last 10 runs (batches), newest first: "IMG_2041.HEIC → JPG · 2 min ago", "40 files → JPG",
  "Compress: shot.png", with "failed" / "1 of 4 failed" / "cancelled" / "undone" / "nothing to gain" before the time
  (refreshed every 30 s). Each opens Reveal in Finder (the outputs, else the inputs), Undo (while something is undoable),
  and for failed or cancelled runs the error and Retry (the same format or tool on those inputs if they still exist; not
  for promised files, whose copies are gone). Clear history at the bottom. The old in-memory list of outputs is gone.
- **Not done:** Undo for text results (nothing to undo), Redo, a history window or search, undo across a volume that has
  no Trash (NSWorkspace then reports the error in the toast).

## Folder rules (T17o)
- **Why:** the most common conversions repeat (iPhone HEIC → JPG, screenshots → smaller, scans → searchable). A rule does
  them as files arrive. Opt-in: Settings → Rules starts empty, there are no default rules, and the README's three
  suggestions are only suggestions.
- **Model** (`Rules/FolderRule.swift`): folder, filter (kinds, extensions, comma-separated globs on the name, any case),
  action (a format or tool id, the same `HistoryEntry.Action` the history logs), output (next to the original / a
  subfolder), on/off, only new files, keep/trash the original, created (whole seconds, as "Date Added"). Not offered as
  actions: "1 PDF" (a rule works file by file) and Read QR / Copy text (clipboard only). Pack formats run one file per
  archive. Stored in `~/Library/Application Support/Konvert/rules.json` (`KONVERT_RULES_FILE` for dev runs); an unreadable
  file is renamed "rules (unreadable …).json" before the next save instead of being overwritten.
- **Watching:** one FSEvents stream (file events, 0.3 s latency, since now) over the enabled rules' folders. Only events
  on a folder's own files count (created, renamed in, modified); subfolders never, so a rule's `Converted/` can't feed
  it. Dropped events (`MustScanSubDirs`) rescan the folder for files added since the stream started. No catch-up for
  files that arrived while Konvert wasn't running ("Run on existing files now" covers that).
- **Settling:** a file is taken once its size and mtime haven't changed for 2 s, it isn't empty, it isn't a partial
  download (`.download`, `.crdownload`, `.part`, `.partial`, `.opdownload`, `.tmp`) or hidden, and Finder isn't copying
  it (Finder dates a file in progress 1984-01-24). The finished download arrives under its real name by a rename, which
  is an event of its own. A file that never settles is dropped after 10 min.
- **Batching:** settled files of a folder wait while other files of that folder are still settling (up to 5 s), so a
  drop of 40 photos is one run and one toast. Batches run one at a time.
- **Loop protection:** (1) the history's outputs (path, and device + inode so a renamed output still counts) and every
  rule run's outputs, learned before the next batch is looked at; manual conversions feed it too, history on or off;
  (2) a name ending in the tool's suffix (" (compressed)", " (rotated) 2"); (3) a file that already is the target format
  isn't offered; (4) output subfolders and all subfolders are never watched; (5) a file version (device, inode, size,
  mtime) runs once per rule; (6) a file whose output already exists where the rule would put it is "already converted".
- **Running:** `RuleRunner.run` → `convertAll` / `runAll` (documents and PDFs in the isolated `konvert-cli` child, 4 at
  once, progress for a single file), into the output folder (made when needed). With "move the original to the Trash",
  only originals whose item made a file go, in one `TrashCan.recycle` (`NSWorkspace.recycle` in the app), after the run
  and only if it wasn't cancelled. In the app a rule batch is a job like a drop: working toast with progress, a click on it
  or the menu's Cancel stops it. It doesn't register the Esc hot key (a rule runs unasked; Esc belongs to the app in
  front), unless a drop of Jonas's own is running at the same time.
- **Undo:** the entries carry `rule` and `trashedInputs` (original path, Trash path, identity in the Trash); both are
  optional in the JSON, so older lines read as before. `HistoryUndo.undo` moves the outputs to the Trash as for any run
  and puts each trashed original back if it's still in the Trash as it was and its old place is free (else it's named
  and left in the Trash). The toast after a rule run has the Undo button but no ⌘Z hot key: it appears unasked, and
  ⌘Z should keep going to the app being typed in. Recent marks these runs "by a rule".
- **Toast:** "3 photos → JPG in Downloads", "Compress: 2 screenshots in Desktop · originals in the Trash",
  "Downloads rule: 2 done, 1 failed: …". A batch where every file had nothing to gain shows nothing. No sound, no Finder
  window.
- **Pausing:** the menu bar's "Rules: N active · Pause all" (shown while a rule exists) stops the stream; files that
  arrive meanwhile are left alone. Power: on battery below 20 % or in Low Power Mode (each switchable in Settings →
  Rules, both on) the watcher holds: files keep settling and run once power is back. Power is read every 60 s and on
  `NSProcessInfoPowerStateDidChange`.
- **Run on existing files now:** `RuleMatcher.existingFiles` (everything but "only new files" applies; files whose output
  exists are counted as already done) gives the count on the button; after a confirmation the files go through the same
  queue, checked again.
- **Tests** (`RuleTests`, serialized, temp folders, injected rules/history paths, `FolderTrash`): store round trip and
  unreadable file, canonical folder, filters, actions from the catalog, settle (simulated growth, partial/busy/empty/
  vanished, a real growing file on a simulated clock), loop guard (renamed output), every skip reason, power policy,
  runner + Trash + Undo putting originals back, the toasts, and the watcher on a temp folder: 3 HEIC dropped → 3 JPG in
  one batch with a second rule (JPG → Compress) that must not touch them; Rotate's PNG outputs matching its own filter;
  a file put into the output subfolder; holding on low battery; run now; paused = nothing watched.
- **Not done:** catch-up of files that arrived while Konvert was quit, re-watching a folder that appears later (an
  external drive mounted after launch; edit the rule or relaunch), rules on several folders at once (one rule = one
  folder), recursive rules, a per-rule history view, rule ordering/conflicts (two rules on the same file both run).

## Trim and Speed (T17p)

**Trim…** is the first tool with a window. `Tool.isInteractive` (default false) marks it: the wheel still shows it (one
file only), but `AppModel.run` opens the trim window instead of running it, and the window's Export runs the same tool
through `ToolRegistry.runAll` with `ConversionOptions.trim`, so the toast, Undo, the history and Retry (which reopens the
window) work unchanged. Promised files (Photos, Mail) don't get it: the file only exists during the drop. Folder rules
can't pick it (`RuleActions`). The matrix runs it without a range, which is a "nothing to gain" skip.

**Fast vs exact, the method.**
- *Fast (keyframe)* is a stream copy that starts on the keyframe at or before the in point. We find the keyframes
  ourselves (ffprobe packet flags, no decoding) and seek *exactly onto* one: `-ss <keyframe> -i in -t <out − keyframe>
  -c copy`. Seeking anywhere else makes ffmpeg carry the pre-roll from the previous keyframe and hide it behind an MP4
  edit list (we saw 8.64 s of video for a "7.3 s" cut, players disagreeing on where it starts), and `-avoid_negative_ts
  make_zero` shifted video against audio by ~0.1 s on a B-frame clip. Exactly on the keyframe there is no pre-roll:
  video and audio both start at 0. The seek time is the keyframe's integer pts × time base rounded *up* to the
  microsecond (ffprobe's six-decimal `pts_time` can round down, and ffmpeg would then land on the keyframe before).
  The out point needs no keyframe, so it's kept (B-frame reordering can add a frame or two).
  *Accurate-seek check:* after the copy, the first video packet must be a keyframe and the video must last
  (out − keyframe) within max(0.25 s, 4 frames); otherwise the segment is re-encoded (exact) and the result says so
  (`TrimResult.fellBack`, printed by `konvert-cli trim`).
- *Exact (re-encode)* re-encodes only the selection, not the whole clip: accurate input seek (frames before the in
  point are decoded and dropped) + `-t`, through `MediaOps.encode` (VideoToolbox; HEVC stays HEVC incl. 10-bit, else
  H.264) at the source bit rate, sound re-encoded to AAC so it starts on the same sample. The seek is snapped up to the
  first kept frame: between frames, VideoToolbox's 1/fps time base rounded the first frame to one frame in, 40 ms after
  the sound. Smart rendering (re-encode up to the first keyframe, copy the rest, concatenate) was left out: the copied
  part needs the encoder's exact SPS/PPS, which VideoToolbox doesn't let us match; the whole-selection re-encode is
  frame-exact and on an M-series Mac runs much faster than real time.
- *Audio files:* MP3/AAC "fast" is a stream copy (packet-accurate, ~26 ms); PCM/FLAC/ALAC are always re-encoded with
  their own codec (lossless and sample-exact; a PCM copy ends on a whole 4096-sample packet, 43 ms late in the test).

**Speed** (`speed-0.5x`, `speed-1.5x`, `speed-2x`): `setpts=PTS/f,fps=<source rate, ≤ 60>` keeps the frame rate (2× drops
every other frame, 0.5× shows each twice; no motion interpolation), `atempo=f` keeps the pitch (tested by counting zero
crossings of a 440 Hz tone: still 440 Hz at 2×). Chapters are dropped (their times would be wrong). Video at the source
bit rate; audio files keep PCM/FLAC/ALAC, MP3 and AAC are re-encoded at a high setting.

**Tests** use a generated clip whose frames carry their own number (left half luma 16 + 10 × (n mod 20), right half
16 + 10 × ⌊n/20⌋; read back from a 2×1 area-scaled grey frame), 25 fps with a 2 s GOP: fast starts on frame 50 for an
in point of 3.1 s (lossless, so exact pixel values) with keyframes [0, 2, 4, 6]; exact starts on frame 78 (3.12 s) and
ends on frame 212 (8.48 s), ±1; stream durations (video vs audio) agree within 0.05–0.1 s.

**Open:** trimming a promised clip (Photos) would need the window after the drop; several clips at once; a "split
here"; motion-interpolated slow motion; Speed for promised files works (no window), but goes to ~/Downloads.

## PDF page tools (T17q)

Five ⇧⌥ tools for PDFs, PDFKit/CoreGraphics only (nothing installed), each in `konvert-cli tool <id>`, the matrix, folder
rules, the history and Undo. Like every PDF tool they run in the `konvert-cli tool --json` child (`runIsolated`).
- **Split pages** (`split-pages`, `SplitPagesTool`): a copy of each page into its own `PDFDocument` (inserting the page
  itself would take it out of the source), the document info copied along, written into the work folder's `pages/`,
  which the registry places as `<name> pages` (a folder: `OutputNaming` with no extension, ` 2` when it exists).
  Files `<name> p01.pdf`: zero-padded to the page count, at least two digits (`p001` from 100 pages). One-page PDF:
  "nothing to gain". Progress per page (also restarts the child's 60 s clock).
- **Rotate 180°** (`rotate-180`, `RotateTool(.half)`, PDFs only): `PDFPage.rotation` += 180, i.e. the page dictionary's
  /Rotate; content streams aren't touched (tested: text layer kept, no image XObjects appear, CGPDF reads 180/270).
  Rotate ↻ (`rotate-right`) already did the same with 90 for PDFs; `RotateTool(.right)` is unchanged for images/video.
- **Remove blank pages** (`remove-blank`, `RemoveBlankPagesTool` + `BlankPage`): a page is blank when it has no text
  layer (`page.string` empty), no annotation other than links/popups, and its 72 dpi rendering on white is ≥ 99.5 % one
  colour: the background is the per-channel median (histograms), a pixel is "ink" when any channel is more than 24/255
  off it. **Anti-false-positive:** additionally no 12 × 12 px tile (≈ 4 mm, half-tile steps, summed-area table) inside
  a 3 % edge margin may hold ≥ 8 % ink. One line of faint text or a page number is far below 0.5 % of a page, but it
  is a cluster; grain and dust are spread out; the edge margin lets a duplex scanner's shadow line through. Tested
  with a generated scan (paper 240 ± 8, 30 specks, a 2 px shadow: blank), the same paper with two lines of #A6A6A6
  11 pt text (0.19 % ink, so kept only by the cluster check), a yellowish page with one 9 pt word (< 0.1 %: kept).
  The pages are removed from the opened document (bookmarks to them dangle, as in Preview). No blank page, or only
  blank pages: "nothing to gain", no file. Result note "removed N of M pages".
- **Reverse pages** (`reverse-pages`): `exchangePage(at:withPageAt:)` for the first half. One page: nothing to gain.
- **Extract images** (`extract-images`, `ExtractImagesTool` + `PDFImageExtractor`): CGPDF walk of each page's
  /Resources (inherited from the page tree when missing) → /XObject, into form XObjects (depth ≤ 8), image and form
  streams de-duplicated by address (a logo on every page is written once). `CGPDFStreamCopyData` hands back
  `.jpegEncoded` / `.JPEG2000` streams undecoded → written byte for byte as `.jpg` / `.jp2` (tested: identical to the
  JPEG inside a hand-written PDF). `.raw` samples are decoded: DeviceGray/RGB/CMYK, CalGray/CalRGB, ICCBased (the
  profile, else the device space for N), Indexed (expanded via the lookup table, 1/2/4/8 bit), named colour spaces
  from the resources, 1/2/4-bit grey, 16-bit (big-endian), /Decode arrays, ImageMask stencils (black on white),
  /SMask → straight alpha (resampled when its size differs) → PNG; CMYK drawn into sRGB first. Not decoded (counted,
  "N couldn't be read" in the note): Lab, Separation, DeviceN, colour < 8 bit. Skipped: images under 8 px a side,
  inline images (`BI … EI` in the content stream). Names `<name> p03-2.jpg` (page, place on the page in resource-name
  order). No image written at all → every page rendered at 300 dpi to PNG (`<name> p01.png`), note "no embedded
  images: N pages at 300 dpi".
- **Notes in the toast** (`ToolOutcome.noted(URL, String)`): `run` keeps the note while placing the file,
  `ChildResult.note` carries it through the child, `runAll` collects `BatchResult.notes` and `BatchItem.note`, the
  history keeps it as the entry's `message`, the toast appends it for one file ("Scan (no blanks).pdf · removed 4 of
  12 pages · 1.8 MB", also in a rule's toast), the CLI prints it after the path and the matrix after the size.
- **Folder rules:** every PDF tool is offered (`RuleActions.tools`); `RuleMatcher.outputExists` also knows the folder
  outputs (`<name> pages`, `<name> images`), so a split rule doesn't split the same file twice.
- **Wheel:** a PDF now has 13 tools, so two rings. Order (the registry's, so images and videos are unchanged): inner
  Compress, Split pages, Rotate ↻, Rotate 180°, Remove blank pages, Reverse pages; outer Extract images, Strip
  metadata, Trim borders, Read QR, Copy text, Text (OCR), Searchable PDF. One ring would have meant dropping three
  existing tools from PDFs or opening the file in the wheel path to hide page tools for one-page PDFs (`applies(to:)`
  must stay type-only: PDFKit in the app process on a hostile file). The snapshot writes `tools-pdf.txt`. Click mode:
  on two rings the slice digits now sit 6 pt from the slice's inner edge (11 before), so two-line labels ("Split
  pages", "Remove blank pages") don't run into them; one-ring wheels are unchanged.
- **Tests** (`PDFPageToolTests`, under the serialized `ToolRegistryTests`): fixtures drawn in-test (CoreText pages with
  a text layer, empty pages, 75 dpi scan bitmaps, a translucent image with a soft mask, a JPEG drawn by Quartz, and a
  hand-written PDF with a /DCTDecode stream). `KONVERT_PDFTOOLS_SAMPLES=<dir> Scripts/test.sh --filter
  writesPDFToolSamplesWhenAsked` writes them as files for the CLI.
- **Open:** page ranges ("pages 3–5"), merge/interleave two scans (front + back stacks), rotate single pages, a
  per-tool hide list for the ⇧⌥ wheel (would bring PDFs back to one ring), inline images, Lab/DeviceN images.

## Rename (T17s)

⇧⌥ → **Rename…** for any selection of files and folders (one window for all of them), `konvert-cli rename`, and a
folder-rule action. Core in `Sources/KonvertCore/Rename/`, UI-free and tested; the window is `Sources/Konvert/RenameWindow.swift`.
- **Spec** (`RenameSpec`, Codable): one of three modes (the window's tabs; each keeps its fields while another is shown),
  extension handling (keep / lowercase / change; packages always keep theirs, folders have none), sort order (name =
  `localizedStandardCompare`, date taken then name, or as selected; only the template mode numbers, the other modes keep
  the selection order) and `numberConflicts` (Finder's " 2"). The app remembers the last spec that renamed something
  (`Prefs.renameSpec`, without "Add “ 2”").
- **Template** (`RenameTemplate`): free text plus `{name}` (base name), `{ext}`, `{folder}` (the parent's name), `{n}` /
  `{n:3}` (counter from `start`, padded; a wider number isn't cut), `{date}` (`yyyy-MM-dd`) / `{date:<DateFormatter
  pattern>}`, `{time}` (`HH.mm.ss`: `:` isn't allowed in names) / `{time:…}`, `{{` `}}` for braces; token names ignore
  case; unknown tokens, unclosed braces, `{n:0}` and empty patterns are errors that disable Rename. Dates use the
  Gregorian calendar whatever the locale (Thai would write 2569) and the Mac's locale for month/weekday names.
- **Date taken** (`CaptureDate`, metadata only): EXIF DateTimeOriginal, else DateTimeDigitized (read as local wall-clock
  time, OffsetTimeOriginal ignored on purpose, so `{time}` is what the camera showed) → AVFoundation `creationDate`
  (QuickTime/MP4) → the PDF info dictionary's /CreationDate (`CGPDFStringCopyDate`, no PDFKit) → the file's creation
  date. The window reads every file's date once when it opens (off the main thread); the CLI only when the template or
  the sort needs it.
- **Plan** (`RenamePlan.make`, pure apart from an injected `exists`): new names in sort order; per row invalid (empty,
  "."/"..", `/`, `:`, control characters, > 255 bytes UTF-8, a new leading dot) or conflict. Names compare like APFS
  (case- and normalization-insensitive). Unchanged names keep their place; changed ones claim theirs first come first
  served; a name on disk is free when the file there is one of the batch that moves away (chains a→b→c, swaps a↔b,
  case-only changes). Rename is enabled only with no conflict, no invalid name, no template error and something to do.
- **Renaming** (`RenameBatch.apply`): `FileManager.moveItem` within each item's folder (it refuses to replace anything).
  Items whose name another item wants first step aside to a hidden `.konvert-rename-<id>` name in their folder, so
  order, swaps and case-only changes don't matter. Before anything moves, every target is checked again: a name taken
  since the preview stops the whole batch ("Nothing renamed: “x” is taken now"). A failed move renames everything
  done so far back: all or nothing.
- **History and Undo:** the batch is one `HistoryEntry` (action `rename`, inputs = old paths, `renamed` = old/new path +
  `FileIdentity` of the renamed file; the "renamed" key is only written when present). `HistoryUndo` renames back through
  the same `RenameBatch.apply` (so swaps undo too) for files that still match their identity and whose old name is free;
  the others are skipped and named ("not renamed back: “b.txt” is taken"). Undo of a rename never touches the Trash.
  Reveal in Finder selects the new names (the old ones once undone). Retry of a failed rename opens the window again.
- **Tool:** `RenameTool` (`rename`, last on the ⇧⌥ wheel) is interactive with `opensForSelection` (one window for any
  number of files, unlike Trim…) and `takesAnyFile` (offered for every file and folder, so a `.txt` or a folder gets a
  one-slice tools wheel). Never for promised files (they only arrive at the drop). Its `run` is "nothing to gain"
  (the matrix skips it). Side effect: the fullest photo wheel (a big JPEG) has 11 slices now and so two rings; a PDF
  has 14.
- **Folder rules:** action `RuleActions.rename` + `FolderRule.renameTemplate` (`renameSpec`: sort by date taken, extension
  kept). The files are renamed in place (output and "afterwards" don't apply, the editor hides them). With `{n}` a file
  takes the next number whose name is free (a later scan becomes "Scan 2026-10-15 02", not "… 01 2"); without it, a taken
  name gets " 2". The run's renamed files go into the loop guard (and, from the history, `LoopGuard.remember` takes
  `renamed` of rule entries only: files renamed in the window stay Jonas's own), so "scan*" → "Scan {date}" never
  loops. `konvert-cli watch <folder> --rename '<template>'` runs one on a test folder.
- **CLI:** `konvert-cli rename <files> --template … | --find … --replace … [--regex] [--case-sensitive] | --case …
  [--trim] [--underscores]`, `--ext`, `--sort`, `--start`, `--number-conflicts`, `--locale`, `--dry-run` (the preview
  table), `--json`. Without `--dry-run` it renames, or exits 1 while anything is red. No history (the app only).
- **Tests** (`RenameTests`, serialized, all in temp folders): tokens/padding/errors, locales and the Gregorian year, sort
  orders, regex and plain replace, case modes, extension handling, invalid names (bytes not characters), conflicts and
  numbering, chains/swaps/case-only on disk, cross-folder batch, rollback, Undo round trip through `HistoryLog`, skipped
  Undo, EXIF dates written with ImageIO, a hand-written PDF with /CreationDate, the rename rule (next free number, loop
  guard, Undo), the registry. `KONVERT_RENAME_SAMPLES=<dir> Scripts/test.sh --filter writesRenameSamplesWhenAsked`
  writes sample photos/scans for the CLI. The UI snapshot draws `rename-*.png`, `rule-editor-rename.png`,
  `30-tools-3-photos-rename-armed.png`, and writes `rename-preview.txt` / `rename-undo.txt` (a real rename + Undo in a
  temp folder).
- **Open:** a per-folder counter for cross-folder batches (the counter runs over the whole batch now), insert/remove
  characters at a position, EXIF fields beyond the date (camera model, GPS place), a rename rule with the other modes.

## Wheel settings (T17t)
- **Everyday formats first (Jonas, 2026-11-01):** "a lot of formats I will never use… just the main ones, what people
  use 80–90 % of the time, but bring them back very fast". The wheels now ship as `WheelConfig.essentials`: per kind the
  long tail starts unticked (photos: AVIF, TIFF, GIF, BMP, JPEG 2000, ICO, ICNS; videos: SDR MP4, WebM, MKV, M4A, WAV;
  audio: AIFF, FLAC; documents: RTF, ODT, HTML; everywhere 7z and TAR.GZ, plus TAR.XZ for archives). Never a kind's only
  way out. A photo's wheel went from 10–11 slices on up to two rings to 5; a video's from 9 to 4. Settings → Wheel:
  "N of M ticked · Show all" under the list; "Reset to defaults" goes back to the essentials. Stored settings win as
  they are (Jonas had none). Tools unchanged.
- **Why:** each new tool (OCR, PDF tools, Trim, Speed, Rename) pushed slices onto an outer ring: a photo's ⇧⌥ wheel had
  11 slices on two rings, a PDF's 14. Before T17t, Settings could only hide formats, never tools, in a fixed order.
- **Settings → Wheel** (its own tab; General only points to it): Formats (⇧) / Tools (⇧⌥), a kind of file (Photos and
  images, PDFs, Videos, Audio, Documents, Spreadsheets and data, Archives and folders; PDFs are a kind of their own now,
  `WheelKind`, because their wheels have little in common with a DOCX's), and that wheel's list: drag a row to reorder,
  untick to hide, ★ to pin to the inner ring. "Reset to defaults" and "Use my most-used" act on the kind shown. The
  preview on the right is the real `WheelView` (scaled, not a drop target) for one sample file of that kind (a JPG, a
  PDF, a MOV, an MP3, a DOCX, a CSV, a ZIP) as the filter arranges it, with "N slices, one ring / two rings, K inside".
  The list holds everything the wheel can offer for that kind (`ConversionEngine.catalog(for: WheelKind)`,
  `ToolRegistry.catalog(for:)`), so a photo's list also has Smaller PNG and Trim borders, which only PNG/TIFF/BMP get.
- **Store:** `WheelConfig` (Core, Codable) as JSON in UserDefaults under `wheelConfig`:
  `{"version":1,"formats":{"image":{"order":[…],"hidden":[…],"pinned":[…]}},"tools":{"pdf":{…}}}`, ids of formats and
  tools, sets sorted, untouched kinds left out. Unreadable → defaults; unknown kinds (a later version) dropped. The
  first read without it takes over the old `hiddenFormats` (documents' hidden formats go to PDFs too); the old key is
  left alone for an older Konvert.
- **Order rules** (`WheelSlicePrefs`): the wheel shows the user's order, then ids it doesn't know in default order,
  so a tool added in a later version shows up at the end, ticked. A hidden id stays hidden even while it isn't offered
  (no ffmpeg) and when it comes back. A kind never reordered keeps the default order, new tools included in place.
  Pinned slices always come first; the list mirrors that: dropping a row among the pinned ones pins it, below them
  unpins it, right at the border keeps its pin; ★ moves a row to that border. Ids missing right now keep their place
  in the stored order.
- **Engine:** `WheelFilter` (formats and tools) runs after the type filter: hidden out (for a mixed selection: hidden
  by any of its kinds, default order, no pins), the kind's order, pins first, then the archive slices' one-ring rule
  as before. It returns a `WheelArrangement` (items + pinned count); `WheelContent.pinned` → `WheelView.configure` →
  `WheelLayout(sliceCount:pinned:)`. Two rings: the pinned slices are the inner ring, 3 to 8 of them (fewer pins: the
  next slices fill up to 3; more than 8: the rest go first on the outer ring) and never more than 14 outside; no pins =
  the first 6 as before. One ring: pins only go first. The click wheel's digits and arrows follow the same order. The
  CLI (`tools`, `formats`, `matrix`) and folder rules don't use the filter: they list everything.
- **"Use my most-used"** (`WheelSlicePrefs.usingMostUsed`, `WheelUsage`): a button, never automatic. Counts picks per
  wheel, kind and slice from the history (`AppModel.wheelUsage`, nothing while the history is off): a batch counts
  once however many files it had, folder-rule runs and cancelled runs don't count, failed ones do (a slice was picked).
  The used slices go first, busiest first (ties in the current order); when the preview wheel has two rings, the top 6
  are pinned too. Hidden slices stay hidden and don't count. Nothing used yet: unchanged, with a note.
- **Tests** (`WheelConfigTests`, pure, a throwaway `UserDefaults(suiteName:)` per test, removed afterwards): store round
  trip and JSON shape, unreadable/newer storage, the `hiddenFormats` migration, a new tool at the end and a hidden one
  staying hidden, pins first, drag/★ in the list, `WheelLayout` pin geometry and hit-testing, the filter (per kind,
  mixed selections), the photo tools wheel back to one ring after hiding 2, the per-kind catalogs, usage counts and
  "most-used" from a fixture history.
- **Snapshot:** `KONVERT_UI_SNAPSHOT` also draws `settings-wheel-*.png` (photo tools as shipped, photo tools with Read QR
  and Text (OCR) hidden → one ring, PDF tools with 4 pinned, photo formats after "Use my most-used"), the matching
  `wheel-*.png`, and `wheel-settings.txt` (slices per ring). Made-up settings; it never reads or writes the real ones.

## Welcome and How to use (T17u)
- **Why:** by T17t Konvert had ⇧ formats, ⇧⌥ tools (OCR, Trim…, Speed, PDF page tools, Rename…), Finder services, the
  menu-bar drop, folder rules, Undo/Recent and wheel settings, and none of it was discoverable.
- **Welcome, once per version family:** three pages (the gesture, other ways in, make it yours), each with a "Try it"
  hint; Skip / Back / Next / Done. `WelcomeGate.family`: below 1.0 the minor version ("0.2"), from 1.0 the major ("1"),
  the unpackaged debug binary "dev". The family is stored in UserDefaults `welcomeSeenFamily` **when the window opens**,
  not when Done is clicked: "shown once" holds even after a Quit or a crash halfway. Menu bar → "Show Welcome Again…"
  and Settings → General → Help open it any time (`WelcomeGate.reset` exists for a "show at next launch", unused).
- **Gesture demo without video files:** `GestureDemo.frames` renders the real `WheelView` for one HEIC (the user's
  Settings → Wheel applied; the snapshot uses the defaults) into images once per window: plain, JPG armed
  (`simulateHover`), the tools wheel with Compress armed, and a click-mode wheel for page 2. `GestureDemoView` steps
  through drag → wheel → armed → dropped (the JPG next to the HEIC, a toast with Undo) → tools in a `.task` loop that
  ends with the window; key caps light up (⇧ or ⇧⌃, + ⌥ for the tools).
- **Permissions: none needed, checked anyway.** `DragMonitor` uses global monitors for left-mouse-down/-dragged only
  (Apple: only *key* events need Accessibility), reads `NSPasteboard(name: .drag)` and `NSEvent.modifierFlags`; Esc and
  ⌘Z are Carbon hot keys; the wheel polls the mouse buttons. None is gated by Accessibility or Input Monitoring, so
  `GesturePermissions.required` is empty and the real probe is never even called (Tangerine does the same gesture from
  the App Store sandbox). The welcome's page 1 and Settings → General → Permissions show "No permission needed". If a
  later change adds a key monitor or an event tap, it adds `.accessibility`/`.inputMonitoring` there and both places show
  what's missing with "Open System Settings…", which only opens the documented `x-apple.systempreferences:` pane.
  Konvert never calls a requesting API (`AXIsProcessTrustedWithOptions` with the prompt, `IOHIDRequestAccess`,
  `CGRequestListenEventAccess`), so it can't prompt repeatedly. `SystemPermissionProbe` preflights only.
- **Cheat sheet from the catalogs:** `CheatSheet.make` takes the engine and the registry (tests inject a registry with
  a fake tool: it appears under its kind, a `takesAnyFile` one under every kind). Formats and tools are the Settings →
  Wheel catalogs (`catalog(for: WheelKind)`, before hiding/reordering), so what's installed (ffmpeg, LibreOffice)
  changes them like it changes the wheel. Key rows carry the key presses they describe and the tests run them through
  `WheelPicker.Key` / `TrimEditor.Key`; the rename rows' samples through `RenameTemplate`.
- **Untested by hand:** the welcome at a real first launch, the demo's animation timing, "Open Settings…" from the
  welcome (`openSettings` from an `NSHostingView` window), and how the windows behave with Finder in front.

## Scans → searchable PDF (T17v)

The paperwork case: four phone photos of a letter → one clean, searchable PDF, in one ⇧⌥ pick. One tool chains what
"1 PDF", Searchable PDF (T17j) and Remove blank pages (T17q) did one at a time.
- **Tool:** `ScanPDFTool` (`scan-pdf`), offered for images and PDFs (any mix), wheel label "Scans → searchable PDF",
  "Scan → searchable PDF" for one file (`Tool.label(for:)`, the app's wheel and the snapshot use it). Placed after
  Searchable PDF, so a PDF's ⇧⌥ wheel has 15 slices (still two rings), a big photo's 12.
- **Whole selection, one result:** new `Tool.combinesSelection` (default false) + `Tool.ordered(_:)`. `ToolRequest.inputs`
  carries every input; `ToolRegistry.run(_:on: [URL])` orders them, names the result after the first
  (`<first> (scan).pdf`, next to it, never overwriting) and `runAll` makes it one `BatchItem` with all inputs (like
  "1 PDF"): one history entry, one Undo (the PDF to the Trash; the photos are never touched), Retry re-runs the batch.
  `runIsolated` sends the whole selection to one `konvert-cli tool scan-pdf a b c --json` child when any input is a PDF
  (images alone stay in-process like the other image tools); its progress lines restart the 60 s clock.
- **1. Order** (`ScanOrder.sorted`): when *every* file has a camera-style name (`IMG_0412`, `IMG-20261020-WA0001`,
  `DSC01234`, `DSCF…`, `PXL_2026…`, `P1000123`, `Photo 2026-…`: a known prefix, then ≥ 3 digits) *and* an EXIF capture
  time (`CaptureDate.exif`: DateTimeOriginal, else Digitized), by capture time, name breaking ties; otherwise by name,
  natural sort like Finder (`localizedStandardCompare`: "Brief 2" before "Brief 10", case-insensitive). One file without a
  time or with another name (a PDF, "Seite 3.jpg") puts the whole batch on name order: mixing the two rules would
  interleave unpredictably.
- **2. Upright:** EXIF first (`Imaging.uprightImage`), then the text: `TextOrientation` runs Vision's *accurate*
  recognizer (no language correction) on a copy ≤ 1600 px long and counts characters on lines running left→right vs
  right→left (Vision reports a line's corners in the text's own direction, so an upside-down page's lines run
  backwards). Turned by 180° when ≥ 12 characters run backwards and more than twice as many as forwards; pages with
  little text stay. Measured on the fixtures: 660/336/253 characters one way, 0 the other, about 0.3 s per page.
  The fast recognizer was tried first and is useless here: it reads upside-down glyphs as confident nonsense
  ("I UOA L 8iies"), scoring within 5 % of the upright reading. Sideways pages (90°) are not turned (EXIF covers phone
  photos; a sideways line doesn't vote). Scanned PDF pages (no text layer) get the same check on a 150 dpi rendering and
  are turned with /Rotate; typed pages are left alone.
- **3. Cleanup** (default on; Settings → General → Output "Scans → PDF: crop photos to the page and straighten them",
  `Prefs.scanCleanup`, `ConversionOptions.scanCleanup`, `--no-cleanup` in the CLI and the child): `DocumentCleanup`
  finds the sheet with `VNDetectDocumentSegmentationRequest` (confidence ≥ 0.5), else the largest
  `VNDetectRectanglesRequest` (≥ 30 % of the photo); `CIPerspectiveCorrection` takes it out straight (each corner first moved 2.5 % towards the
  middle: the detected edge can sit a few pixels out on the desk, which left a dark line along the page in the first
  CLI run); `CIColorControls` contrast 1.12. Plausibility, else the photo is used unchanged: ≥ 20 % of the photo; ≥ 95 % only when a corner is > 4 %
  off the frame's (a flatbed scan or a screenshot that is all page stays as it is); and the sheet must stand out: mean
  brightness inside vs outside the quad on a 96 × 96 thumbnail differ by ≥ 0.12 (the segmenter returns a skewed
  near-full-frame quad even for an empty white sheet). PDF pages are never cropped.
- **4. Combine:** each photo becomes one page 595.276 pt (A4) wide, height by its aspect ratio, pixels ≤ 2480 wide
  (300 dpi across A4; a 12 MP photo shrinks to about 7 MP), JPEG 0.8 (`Imaging.jpegBacked`). PDF pages are copied as
  they are (vector and text kept, own size). `PDFDocument` assembly like "1 PDF".
- **5. Blank pages:** `BlankPage.isBlank` (T17q) on every combined page, *before* recognition: the same pages go (a
  blank page has no text either way) and there's less to read. Only blank pages: all kept, like Remove blank pages.
- **6. OCR:** `SearchablePDF.makeFromPDF` (T17j) on the combined PDF: pages without a text layer recognized at 300 dpi
  on up to 4 cores and redrawn with the invisible text; typed pages pass through. "Already searchable" / "no text"
  are not failures: the combined PDF is used as it is.
- **7. Result:** `ToolOutcome.noted(<first> (scan).pdf, "4 pages · 1 blank removed · searchable")` ("no text found"
  instead of "searchable" when nothing was read), so the toast reads "Brief 1 (scan).pdf · 4 pages · 1 blank removed ·
  searchable · 1.4 MB" with Undo (+ ⌘Z), the history keeps the note. Progress: preparing the pages 0–40 %, OCR the rest.
- **Rules:** `RuleActions.tools` offers it automatically; `RuleRunner` goes through `runAll`, so a rule ("new photos in
  folder X → Scans → searchable PDF") makes one PDF per settled batch (the watcher waits up to 5 s while more files
  arrive), named after the batch's first file; "trash the original" trashes the batch's photos once the PDF exists.
- **Photos/Mail drops** (`PromisedDrop`) go through `runAll` too: four photos dragged out of Photos → one PDF in
  ~/Downloads.
- **Tests** (`ScanPDFTests` under the serialized `OCRTests`; all fixtures drawn in-test, no real photo): JPEG pages of the
  OCR fixtures' letter and two-column text, one stored upside down (no EXIF), one warped by `CIPerspectiveTransform`
  into a skewed quadrilateral on a dark 2000 × 2000 "desk", a white sheet; selected shuffled. Asserted: one `Brief 1
  (scan).pdf`, note "3 pages · 1 blank removed · searchable", one batch item with the four inputs in natural order,
  pages A4 wide, page order by their words, the turned page reads heading → footer and Vision finds it upright, the
  photographed page is A4-shaped after the crop (not square) with ≥ 95 % word recall (measured 100 %), PDFKit
  `findString` hits, Undo trashes the PDF only. Also: EXIF orientation 3 alone, a scanned PDF with a page at /Rotate 180
  plus a photo (name order across both), corner detection within 3 % of the drawn corners, nothing found on a flat scan
  or a white sheet, upside-down detection both ways, the order rule with injected times and with real EXIF, offers.
- **Open:** sideways (90°) detection, per-page auto-crop of flatbed scans with a dark lid border, a "keep colour /
  greyscale" choice (grey would halve the size), deskewing small angles on flatbed scans, PDF/A.

## Slideshow (T17x)
- **What:** ⇧⌥ on two or more photos and/or clips → "Slideshow…" → a small window → one `<first> (slideshow).mp4` or
  `.gif` next to the first file in show order. For sharing a trip in WhatsApp.
- **Decisions:** photos are fitted (letterboxed on black) so nothing is cut off; Ken Burns fills the frame instead
  (zooming into black bars looks broken) and alternates zoom in / zoom out, 12 %. One ffmpeg run for the whole show, so
  progress and Cancel are ffmpeg's (no extra child: images and media stay in-process, ffmpeg is the child). Photos are
  drawn by ImageIO first (HEIC, EXIF orientation, any size), so ffmpeg never decodes a photo itself. H.264 through
  VideoToolbox at 0.08 bits per pixel per frame (≈ 5 Mbit/s at 1080p30; mostly still pictures). GIF: palettegen over the
  whole show + bayer dithering, 15 fps. A crossfade needs every picture longer than 1 s, else the show cuts.
  Capture-date order needs an EXIF time on every file; clips have none, so a selection with clips goes by name (iPhone
  IMG_ numbers count up anyway). Not offered for one file (`Tool.minimumSelection`), promised files (it opens a window)
  or folder rules.
- **Open:** music; the clips' own sound (v1 is silent: `-an`); a blurred-photo background instead of black bars; QuickTime
  creation dates for clips in capture-date order; a cap on very large selections (each photo is one ffmpeg input).

## Fit for… (T17y)
- **What:** ⇧⌥ on a photo, PDF or video → "WhatsApp 16 MB", "Mail 20 MB" or "Fit to size…" → a copy next to the
  original that is at most that big, `<name> (WhatsApp).<ext>`, toast "14.8 MB ✓ fits". Sprint#335.
- **Decisions:**
  - Limits are decimal (16 000 000 / 20 000 000 bytes), like Finder's sizes and a little under WhatsApp's 16 MiB.
  - WhatsApp and Mail only show while the file is bigger than them (a stat in `applies(to: url)`): a 3 MB photo's wheel
    doesn't grow by two slices it can't use. Promised files (Photos, Mail) get them by type; a file that turns out to fit
    is "already fits … (2.4 MB)", like any nothing-to-gain. Fit to size… always shows, so every photo/PDF/video wheel
    grew by one slice: a video's tools wheel is two rings now (Trim… stays on the inner one: Fit comes after Speed).
  - Output kinds: video → H.264 MP4 whatever the source (HEVC/MOV don't play everywhere WhatsApp or mail go), photos →
    JPEG (HEIC/PNG too; GIF isn't offered, a JPEG would lose the animation), PDFs → PDF.
  - Video: VideoToolbox has no two-pass mode, so "two-pass" is: pass 1 at the computed rate, pass 2 (and 3) corrected by
    the measured miss. Synthetic noise showed VT's size grows with rate^≈0.5 and overshoots 2× at low rates, hence the
    exponent model (`nextBitRate`) instead of a plain ratio, `-maxrate 1.5×` + `-bufsize 2×`, and smaller sizes as
    fallbacks (720p, 480p, 360p, 240p) after three misses, six passes at most (a long clip that can't fit would
    otherwise keep the Mac busy for many minutes). Scaling starts below 0.05 bits per pixel; 60 fps becomes 30
    then. Sound is always re-encoded at 96 kbit/s (cheap, predictable).
  - Photos: the issue's long side ≤ 2560 px with a quality search, plus smaller sides (1920 … 640) when quality 0.5 isn't
    enough, rather than going to a blocky 0.1 at 2560 px. The "lowest quality" is 640 px at 0.1.
  - PDFs: "Smaller PDF" first; then a Quartz filter (Preview's "Reduce File Size" mechanism) at 150/110/72/50 dpi, so text
    stays text. PDFKit's `write(to:withOptions:)` takes it under the "QuartzFilter" key (undocumented but what Preview
    does; `QuartzFilter.apply(to: CGContext)` is the documented fallback if Apple ever drops it).
  - Impossible: the smallest attempt is kept and the toast says "✗ still over …"; if even that isn't smaller than the
    original, nothing is written ("can't get under …").
- **Open:** Slack (1 GB, rarely a problem) and Discord (10 MB) presets; GIF → MP4 for WhatsApp; audio files; keeping HEVC
  for Apple-only recipients; a folder rule with a typed size (presets work in rules already).

## Release kit (T17w)
- **Why:** signing and notarization wait for Jonas's Apple Developer enrolment (release plan, sprint `outputs/t17/release-plan.md`).
  Everything up to that step is built, so a release is: bump → changelog → tag → package (with `APP_IDENTITY`) → DMG →
  the printed `codesign` / `notarytool` / `stapler` commands.
- **Versioning:** `CFBundleShortVersionString` from the newest `v<x.y.z>` tag reachable from HEAD (`git describe --tags
  --long --dirty --match 'v[0-9]*'`; `v1.0.0-beta.1` → 1.0.0, the suffix stays in the describe line), else the `VERSION`
  file (replaces `version.env`). `CFBundleVersion` = `git rev-list --count HEAD`: it only grows, which Sparkle's
  comparison and Launch Services want, and Apple's rule of at most three integers holds (a "0.3.0.5" build would not).
  `IS_RELEASE` (exactly a tag, clean tree) only prints a note today. The parsing is Swift (`ReleaseVersion`, tested) and
  `package_app.sh` calls it through `konvert-cli version --env`, so script and app can't disagree.
- **Changelog:** `Scripts/changelog.sh` reads git only (no `gh`, no network): first-parent commits since the last tag,
  squash subjects ending in "(#N)" and "Merge pull request #N" bodies; `--include-commits` adds direct commits (the
  first 0.2.0 section was made that way, minus two internal entries). The section is a draft: edit the wording before
  the tag. Users see it with the sprint code and PR number stripped (`Changelog.userFacing`).
- **What's new vs the welcome:** a first install gets the welcome. An update to a newer version with a changelog section
  opens What's new once; if the update also starts a new welcome family (every 0.x minor bump), What's new offers "Take
  the Tour Again…" instead of stacking two windows, and the family is marked seen. Installs from before T17w recorded
  only `welcomeSeenFamily`, which counts as "updated". Downgrades, the same version and the debug binary show nothing.
- **Licences:** `LICENSES/*.txt` is the single list (About window, `konvert-cli licenses`, the bundle). Today: FFmpeg
  (LGPL-2.1-or-later, `ffmpeg`, `ffprobe`; notice, "separate programs, replaceable", source offer), LAME (LGPL-2.0, inside
  ffmpeg), libwebp (BSD-3, `cwebp`); texts copied from Homebrew's packages. When the LGPL build gains libvpx/libopus/
  SVT-AV1 (WebM/AVIF), add their notices or `package_app.sh` refuses (`--check`: every bundled tool needs `Applies-To`).
  The source offer URL is a placeholder (`example.invalid`) until the domain exists; `make_dmg.sh` warns about it.
- **DMG:** `make_dmg.sh` stages the app with `ditto`, an `Applications` symlink and a background drawn per run (so a
  rename changes its text), 1x + 2x in one TIFF. Layout mode creates a read-write image, attaches it visibly and lets
  Finder (AppleScript) set icon view, 128 pt icons, the background and the two positions, then converts to UDZO. That
  needs Automation permission for Finder once, so it's for Jonas at the terminal; `--no-layout` builds the same content
  without Finder (what the worker verified). No `rm`: scratch stays in a `mktemp -d` folder.
- **Untested by hand:** the Finder layout pass, What's new at a real update (needs two packaged versions), the About
  window in the running app (the snapshots render the views off screen).

## Document rendering notes
- TextKit 1 **never returns from layout** when one text block (styled HTML box, Word table cell, code box) is
  taller than a page. `PagedText.paginationSafe` splits boxes per paragraph, unboxes paragraphs > 1,500 chars,
  and flattens tables with an oversized cell. Markdown code boxes are one block per line. Regression test:
  `blocksTallerThanAPageStillPaginate`.
- Large plain text/CSV: `PagedText.renderPDF(chunked: true)` lays out ~120k-character windows (one text storage each),
  carrying the partial last page into the next window. One storage for 10 MB took > 150 s; chunked 5 s (release). Rich
  documents stay single-storage (blocks/tables can't be cut). Page cap `maxPages` = 5000 still applies. Tests: `tenMegabyteCSVToPDFFinishesWithinBudget`, `chunkedLayoutMatchesSingleStorageLayout`.
- Text blocks without an explicit width draw no background, so always set 100 %.
- Fidelity = TextEdit/Preview level. Word's exact pagination (its font metrics, spacing) isn't reproduced.
- **Word/ODT → PDF uses LibreOffice when it's installed** (T17i): `DocumentConverter` hands DOCX/DOC/ODT → PDF to
  `OfficeConverter` and falls back to the TextKit layout when soffice is missing, fails or times out. RTF, HTML and
  Markdown stay on TextKit. The isolated child gets `OfficeConverter.defaultTimeout` on top of its 60 s, so the
  fallback still runs before the parent kills it. Synthetic 6-page report (image + 19-row table): LibreOffice 6 pages
  with the image, TextKit 5 pages without it. `KONVERT_SOFFICE=/missing` pretends LibreOffice isn't installed (app:
  `open --env KONVERT_SOFFICE=/missing build/Konvert.app`); Settings then shows the install hint. Konvert never
  installs LibreOffice itself.
- The HTML/webarchive importer runs WebKit, so it must run on the main thread (`MainActor.run`). Everything else runs in the background.

## Benchmark numbers (M-series, real files, 2026-10-18)
Media: iPhone MOV → MP4 83 ms (rewrap) · → GIF 2.2 s / 6 MB · MP3 → FLAC 0.8 s. 30-page PDF → JPG 1.1 s, → PNG 3.3 s.
Docs → PDF: Word guide 69 ms (5 pages) · .doc form 93 ms · RTF CV 64 ms · Markdown handover with tables 103 ms (8 pages) ·
HTML 385 ms · Swift source 38 ms · SVG → PDF 39 ms.
iPhone HEIC 12 MP → JPG 0.36 s / 2.6 MB · → PDF 2.7 MB (JPEG-embedded) · → TIFF 10.4 MB (LZW) · → WebP 1.9 s / 0.8 MB.
Animated WhatsApp WebP sticker → animated GIF 1.0 s.
