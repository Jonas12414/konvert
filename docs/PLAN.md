# Konvert: build plan

Goal: a Tangerine-class Mac file converter. Hold ⇧ while dragging files and a wheel of target
formats appears at the cursor. Drop on a slice and the converted file lands next to the original.
Fully offline and native. Tangerine is the benchmark: 188 conversions, 25 tools, €35 one-time
purchase after 20 free actions.

Codename **Konvert**. Rename before launch. No citrus name, and no look-alike icon or UI.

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
| 3 | Audio + video | ✅ ffmpeg: MOV↔MP4 (lossless rewrap for H.264/HEVC+AAC, else VideoToolbox H.264), video → GIF/MP3/M4A/WAV, audio → MP3/M4A/WAV/AIFF/FLAC, % progress in the toast, cancel (Esc / toast click, T17e), slices greyed out for silent or audio-only files (T17e). Open: WebM/MKV/AVIF output, HDR→SDR tone mapping | iPhone MOV → MP4 in < 0.1 s | 🟡 core done 2026-10-18 |
| 4 | ⇧⌥ tools wheel | ✅ compress, resize (50 %, 2048/1080 px, 1080p/720p), strip metadata (ImageIO/ffmpeg, no ExifTool), rotate 90° right, read QR (Vision → clipboard), all also for promised files (→ ~/Downloads). ✅ OCR (T17j, beyond Tangerine): Copy text → clipboard, Text (OCR) → TXT, Searchable PDF, for images and PDFs, Vision on-device, per-page progress + Esc. Open: crop, trim, speed, lossy PNG (palette quantization) | each tool in CLI + wheel | 🟡 built 2026-10-19 (T17a), OCR 2026-10-20 (T17j), gesture untested |
| 5 | Office, iWork, archives | PPTX/XLSX/DOCX/Pages/Keynote/Numbers → PDF (LibreOffice-if-installed for personal use; bundle choice for release), ZIP/7z/TAR via libarchive (`/usr/bin/tar` reads RAR), SRT↔VTT, CSV↔XLSX↔JSON | matrix green on Jonas's real decks | sprint T17 (Office only) |
| 6 | Ship | ✅ icon, ✅ install to /Applications, ✅ open-at-login toggle. Open: name, onboarding, free-action counter + lifetime unlock, Developer ID signing + notarization, Sparkle, LGPL ffmpeg build bundled, landing page on Hetzner/Caddy | first paid download | 🟡 |

Estimate: 4–6 weeks of sessions to Tangerine parity, with Jonas testing about an hour a day.

## Decisions taken
- **No Xcode project.** SwiftPM plus scripts (`Scripts/package_app.sh`). The full Xcode app is only needed later for icons and App Store upload.
- **macOS 14+**, Apple silicon first.
- **Distribution: direct first** (Developer ID + notarization + Sparkle + Lemon Squeezy/Paddle license).
  The sandbox makes "write next to the original" and bundled helper tools painful, so the App Store comes second, if at all.
- **ffmpeg ships as a separate executable** (like Tangerine), which keeps LGPL compliance simple. H.264/HEVC/AAC encode through Apple's VideoToolbox/AudioToolbox, so no codec patent exposure.
- **WebP encode via cwebp** (ImageIO only decodes WebP). AVIF encode moves to Phase 3 via ffmpeg; ImageIO can't write it.

## Known gaps / risks
1. **The gesture is unproven.** Global mouse monitors plus the drag pasteboard should see Finder drags (Dropover-style). Needs Jonas's test.
2. **File promises** (T17b). Photos, Mail and Safari drag file *promises*, not URLs. `DragMonitor` reads the promised
   types off the drag pasteboard (`FilePromise`: UTI, legacy extension / HFS code / MIME, else the suggested file name),
   the wheel is built from those types and also offers the own format ("JPG" saves a JPEG photo as-is). At the drop,
   `PromisedDrop` receives the files into a private temp folder (0700), converts them into **~/Downloads** (no "next to
   the original"), never overwrites, and deletes the temp copies. Gesture untested until Jonas tries Photos/Mail; a Live
   Photo may promise HEIC + MOV, which leaves no common format and no wheel. Legacy sources that list one type for
   several files only deliver the first one.
3. **Animated GIF → WebP** keeps the first frame only (cwebp). gif2webp comes in Phase 3.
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
  `hiddenFormats` = `{"image": ["ico", …]}`).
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
