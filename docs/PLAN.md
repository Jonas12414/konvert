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
| 2 | PDF column | ✅ DOCX/DOC/RTF/RTFD/ODT/HTML/webarchive/MD/TXT/code/data → PDF (TextKit 1 pagination, A4/Letter by locale or the doc's own page setup), doc ↔ doc (DOCX RTF ODT TXT HTML), SVG → PDF (vector)/PNG/JPG. Open: PDF → PNG/JPG per page, merge, split, compress, file promises | matrix green on real docs | 🟡 docs → PDF done 2026-10-18 |
| 3 | Audio + video | AVFoundation first (MOV↔MP4, M4A, HEVC), ffmpeg for MKV/WebM/AVI/FLAC/OGG/OPUS/MP3/WAV/AVIF; video → GIF, extract audio; progress in toast, cancel | 1 GB video converts with progress | |
| 4 | ⇧⌥ tools wheel | compress, resize, strip metadata (ImageIO/ffmpeg, no ExifTool), crop, rotate, QR read (Vision), OCR → TXT/searchable PDF (beyond Tangerine), trim, speed | each tool in CLI + wheel | |
| 5 | Office, iWork, archives | PPTX/XLSX/DOCX/Pages/Keynote/Numbers → PDF (LibreOffice-if-installed for personal use; bundle choice for release), ZIP/7z/TAR via libarchive (`/usr/bin/tar` reads RAR), SRT↔VTT, CSV↔XLSX↔JSON | matrix green on Jonas's real decks | |
| 6 | Ship | name, icon, onboarding, launch at login, free-action counter + lifetime unlock, Developer ID signing + notarization, Sparkle, LGPL ffmpeg build, landing page on Hetzner/Caddy | first paid download | |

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
2. **File promises.** Photos.app and Mail drag file *promises*, not URLs, so no wheel for those yet. Fix with `NSFilePromiseReceiver` in Phase 2.
3. **Animated GIF → WebP** keeps the first frame only (cwebp). gif2webp comes in Phase 3.
4. **Office fidelity** will never be pixel-perfect without MS Office/LibreOffice.
5. **The 188-conversion matrix** needs a real-file fixture set (`Tests/Fixtures/real/`, gitignored).

## Document rendering notes
- TextKit 1 **never returns from layout** when one text block (styled HTML box, Word table cell, code box) is
  taller than a page. `PagedText.paginationSafe` splits boxes per paragraph, unboxes paragraphs > 1,500 chars,
  and flattens tables with an oversized cell. Markdown code boxes are one block per line. Regression test:
  `blocksTallerThanAPageStillPaginate`.
- Text blocks without an explicit width draw no background, so always set 100 %.
- Fidelity = TextEdit/Preview level. Word's exact pagination (its font metrics, spacing) isn't reproduced.
- The HTML/webarchive importer runs WebKit, so it must run on the main thread (`MainActor.run`). Everything else runs in the background.

## Benchmark numbers (M-series, real files, 2026-10-18)
Docs → PDF: Word guide 69 ms (5 pages) · .doc form 93 ms · RTF CV 64 ms · Markdown handover with tables 103 ms (8 pages) ·
HTML 385 ms · Swift source 38 ms · SVG → PDF 39 ms.
iPhone HEIC 12 MP → JPG 0.36 s / 2.6 MB · → PDF 2.7 MB (JPEG-embedded) · → TIFF 10.4 MB (LZW) · → WebP 1.9 s / 0.8 MB.
Animated WhatsApp WebP sticker → animated GIF 1.0 s.
