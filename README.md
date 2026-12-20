# Konvert

A native macOS menu-bar file converter: pick a format on a wheel and the converted file lands next to the original.
Fully offline. Build, test and architecture: `CLAUDE.md`; plan and decisions: `docs/PLAN.md`.

## Install

Download `Konvert-<version>.dmg` from the Releases page, open it and drag Konvert to Applications. Needs macOS 14 or newer on an Apple
Silicon Mac. The app is not notarized by Apple yet, so macOS blocks the first launch: right-click Konvert → **Open** →
**Open**, or run `xattr -dr com.apple.quarantine /Applications/Konvert.app` once.

Images, PDFs, documents, archives, data files, OCR, scans, rename and folder rules work out of the box. Video and
audio conversion (and the trim and speed tools) need ffmpeg: `brew install ffmpeg`. Konvert greys out what it can't do.
Word and Excel files to PDF use LibreOffice if you have it installed.

Build it yourself (no Xcode, only the Command Line Tools): `Scripts/install.sh`.

## How to use

**First launch** opens a short welcome: the gesture as a live demo, the other ways in, and what you can make your own
(wheel settings, folder rules, Undo and Recent). Each page has a "Try it" hint; Next, Skip and Done close or move on. It
opens once on a new install (an update shows What's new instead, see below); menu bar → **Show Welcome Again…** (or Settings →
General → Help) opens it any time. Menu bar → **How to use Konvert…** is the cheat sheet: every format and tool per kind
of file, the ways in, and the keys of the click wheel, Trim… and Rename…. It's built from Konvert's own lists, so a new
format or tool shows up there by itself.

**No Dock icon, no window.** Konvert lives only in the menu bar (the circular-arrows icon). Opening it again from
Applications, Spotlight or Launchpad while it runs shows **How to use Konvert** (or brings an open Konvert window forward).

**Permissions: none.** The gesture watches mouse drags (any app may) and reads the dragged files; it never sees what you
type, so Konvert needs no Accessibility or Input Monitoring access. The welcome and Settings → General → Permissions say
so. If a later version ever needs one, both explain which and offer a button that opens that page of System Settings;
Konvert never asks macOS for it by itself.

**After an update** a small **What's new** window opens once with that version's notes (from `CHANGELOG.md`), instead of
the welcome; it has a link to the tour when the update starts a new version family. Menu bar → **About Konvert** (or
Settings → General → Help) shows the version and build, **Copy Version Info** for bug reports, the notes again, and the
third-party licences: FFmpeg (LGPL, with where to get its source) and the other bundled programs, each with its full
licence text.

There are three ways in. All three open the same wheel and convert through the same engine, with the same toast;
the output goes next to the originals (files promised by Photos, Mail or Safari go to ~/Downloads).

1. **⇧-drag** (the main gesture). Hold ⇧ while you drag files or folders, in Finder or anywhere else. The format
   wheel appears at the cursor; drop on a slice. Hold ⇧⌥ for the tools wheel (compress, resize, rotate, strip
   metadata, trim borders, read QR, OCR; for videos and audio also Trim… and Speed; for PDFs also the page tools:
   split, rotate 180°, remove blank pages, reverse, extract images; for any files and folders **Rename…**).
   Settings → Gesture can change ⇧ to ⇧⌃.
2. **Right-click → Services** (Finder). Select files, right-click, open **Services** at the bottom of the menu (some
   macOS versions also list them under **Quick Actions**), then pick:
   - **Convert with Konvert…**: the format wheel opens at the mouse.
   - **Konvert Tools…**: the tools wheel.
   - **Konvert: Copy Text (OCR)**: no wheel. The text of the selected images and PDFs goes to the clipboard.
   Finder's own menu bar has them too, under Finder → Services. To give one a keyboard shortcut, or to hide it, use
   System Settings → Keyboard → Keyboard Shortcuts… → Services → Files and Folders.
3. **Drop on the menu-bar icon.** Drag files onto Konvert's icon in the menu bar; no key needed. The wheel opens
   just below the icon. Hold ⌥ while dropping for the tools. This takes files from Finder and other apps that drag
   real files; photos from Photos or attachments from Mail still need the ⇧-drag gesture.

**The wheel without a drag** (ways 2 and 3) works by click and keyboard:
- move the mouse onto a slice and click it;
- or use the arrow keys (or Tab) to walk the slices, then Return;
- or type the number on a slice (1–9, 0 for the tenth) to pick it at once;
- Esc, a click in the middle or a click anywhere outside the wheel closes it.

**Settings → Ways in** has a switch for each way in (all on by default). Switching the services off makes Konvert
ignore them; Finder keeps listing them until they're unticked in System Settings as above.

### Your own wheels (Settings → Wheel)

Each kind of file (photos, PDFs, videos, audio, documents, spreadsheets, archives and folders) has its own format wheel
and its own tools wheel. **Settings → Wheel** shows one at a time, with a live preview of the wheel next to it:
- **drag** a row to change the order (slice 1 sits at 12 o'clock, the rest follow clockwise);
- **untick** a row to hide that slice. Hiding two of a photo's tools (say Read QR and Text (OCR)) brings its ⇧⌥ wheel
  back to one ring;
- **★** pins a slice to the inner ring when the wheel has two rings (more than 10 slices); on one ring pinned slices
  simply come first;
- **Use my most-used** puts the formats or tools you picked most for that kind (from the history) first, and pins the
  top six when the wheel has two rings. It only happens when you click it;
- **Show all** ticks every format or tool for that kind at once;
- **Reset to defaults** undoes all of it for that kind.

**The wheel** is a ring of frosted glass tiles with nothing around them (the slice you're on turns frosted blue), and
it ticks softly when a slice lights up (Settings → General → Gesture → "Tick when a slice lights up" turns that off).

**The format wheels start small.** Out of the box each wheel shows the everyday formats only: a photo gets PNG/JPG,
HEIC, WebP, PDF and ZIP; a PDF gets JPG, PNG, Smaller, TXT and ZIP; a video MP4/MOV, GIF, MP3 and ZIP; audio MP3, M4A
and WAV; a document PDF, DOCX and TXT. The rest (AVIF, TIFF, GIF, BMP, JPEG 2000, ICO, ICNS for photos; SDR MP4, WebM,
MKV, M4A, WAV for videos; AIFF, FLAC; RTF, ODT, HTML; 7z, TAR.GZ, TAR.XZ) are in the list, unticked: tick one to bring it
back, or **Show all**. Tools all start ticked.

New formats and tools from a later version show up at the end, ticked. A selection that mixes kinds (a photo and a
PDF) hides what either hides and keeps the default order. The command line and folder rules always offer everything.

### Undo and Recent

- **Where it went:** the toast after a conversion names the new file and, on a second line, the folder it's in ("in
  Downloads", "in Documents › KAS": next to the original, unless it came from Photos, Mail or Safari, which go to
  Downloads). **Show in Finder** (or a click anywhere on the toast but Undo) selects it in Finder.
- **Undo:** the toast after a conversion has an **Undo** button; **⌘Z** does the same while the toast is up. Undo moves
  what that run made to the **Trash** (never deletes it; put it back from the Trash if you change your mind). A drop of
  40 photos is undone as a whole. A file you changed, renamed or moved since is left alone, and the toast names it.
- **Recent** (the menu-bar icon → Recent) lists the last 10 runs, like "IMG_2041.HEIC → JPG · 2 min ago". Each has
  **Reveal in Finder** and **Undo**; a failed run shows its error and **Retry** (the same format or tool on the files
  that failed). **Clear history** empties the list.
- The history (the last 200 runs) stays on this Mac in `~/Library/Application Support/Konvert/history.jsonl`; nothing is
  uploaded. **Settings → History** turns it off, which also clears it; the toast's Undo keeps working.

### Folder rules (automatic conversions)

Konvert can watch folders you pick and convert new files in them by itself. **Settings → Rules** starts empty:
nothing is watched until you add a rule there.

- **Add Rule…:** choose the folder, which files (a kind such as "Photos and images", or extensions such as
  `heic, heif`, and optionally a name pattern such as `Screenshot*`), what to do (any format from the ⇧ wheel or tool
  from the ⇧⌥ wheel), where the result goes (next to the original, or a subfolder such as `Converted/`), and whether
  the original is kept (the default) or moved to the Trash afterwards.
- **What it takes:** only files that arrive in that folder (downloaded, copied, moved, saved) after you added the
  rule, a couple of seconds after they're complete. Only the folder's own files, never its subfolders. Files Konvert
  made, and anything in the rule's output subfolder, are never picked up, so nothing loops.
- **What you see:** a toast per batch, like "3 photos → JPG in Downloads", with **Undo** (a button only; ⌘Z stays
  with the app you're typing in). Undo moves the results to the Trash and, if the rule trashed the originals, puts
  them back. The runs are in **Recent** too ("… · by a rule").
- **Run on existing files now:** each rule in the list shows how many files already in the folder it would take, and
  runs on them after a confirmation.
- **Pausing:** the menu-bar menu shows **Rules: 2 active · Pause all** (click to pause, click again to resume). Rules
  also wait on battery below 20 % and in Low Power Mode (both can be switched off in Settings → Rules); files that
  arrive meanwhile are converted once the Mac is back on power.
- Rules live in `~/Library/Application Support/Konvert/rules.json`, on this Mac only.

Rules worth adding (Konvert doesn't add them for you):

| Rule | Folder | Files | Action | Output |
|---|---|---|---|---|
| HEIC → JPG | `~/Downloads` | extensions `heic, heif` | JPG | next to the original |
| Screenshots → Compress | `~/Desktop` | extension `png`, name `Screenshot*` (on a German Mac: `Bildschirmfoto*`; both: `Screenshot*, Bildschirmfoto*`) | Compress | next to the original (or move the original to the Trash) |
| Scans → Searchable PDF | the folder your scanner app saves to | kind PDFs | Searchable PDF | a subfolder such as `Searchable` |
| Duplex scans → Remove blank pages | the folder your scanner app saves to | kind PDFs | Remove blank pages | a subfolder such as `Clean` |
| Scans → Rename | the folder your scanner app saves to | kind PDFs, name `scan*` | Rename with a template: `Scan {date} {n:2}` | renamed in place |

Point rules at folders where new files simply land. Don't aim them at folders that another tool or script already
sorts or moves files in and out of.

### When the services don't show up
macOS reads the services from the app when it launches (Konvert calls `NSUpdateDynamicServices()`), from
/Applications and from a build started with `Scripts/run.sh` alike. If they're missing, run
`/System/Library/CoreServices/pbs -update` and relaunch Finder (⌥-right-click Finder in the Dock → Relaunch). If they
still don't appear, check that they're ticked in System Settings → Keyboard → Keyboard Shortcuts… → Services.

### Trim a clip, change its speed

- **Trim…** (⇧⌥ on one video or audio file: MOV, MP4, M4V, MP3, M4A, WAV, AIFF, FLAC) opens a small window: the clip
  with a filmstrip (or the waveform of a sound file) and two yellow handles for the in and out points.
  - Drag a handle, or click/drag in the strip to move the playhead. **←/→** step one frame, **⇧←/⇧→** one second,
    **I** / **O** set the in / out point at the playhead, **Space** plays the selection, **Return** exports, **Esc**
    cancels.
  - **Fast (keyframe)** (the default) copies the clip without re-encoding: instant and lossless. It has to start on a
    keyframe, so it may begin a little before your in point (an iPhone clip has one about every second); the dashed
    line in the strip and the note under the toggle show where it really starts. The out point is kept.
  - **Exact (re-encode)** starts and ends on the frames you chose. It re-encodes just the selection (H.264, or HEVC for
    HEVC clips, at the original bit rate), which takes about as long as the selection plays.
  - The result is `<name> (trimmed).<ext>` next to the original, with Undo in the toast and in Recent like any other run.
- **Speed 0.5× / 1.5× / 2×** (⇧⌥, video and audio): plays the clip slower or faster, the sound keeps its pitch.
  Saved as `<name> (2x speed).<ext>` next to the original. Video is re-encoded at the original bit rate and frame rate.
- From Terminal: `konvert-cli trim clip.mov --in 1.2 --out 8.5 [--exact]`, `konvert-cli tool speed-2x clip.mov`.

### PDF page tools

⇧⌥ on a PDF gives 15 tools on two rings (the last two are Scan → searchable PDF and Rename…, see below). The inner ring holds the page chores:

- **Split pages:** one PDF per page, in a new folder `<name> pages/` (`<name> p01.pdf`, `<name> p02.pdf`, …). Links,
  notes and each page's rotation are kept.
- **Rotate ↻** (90° right) and **Rotate 180°:** every page, for a scan fed sideways or upside down. Only the pages'
  rotation setting changes, so nothing is re-rendered and text stays selectable. `<name> (rotated).pdf`.
- **Remove blank pages:** drops the empty backs of a duplex scan. A page counts as blank when it has no text, no
  notes or highlights, and is at least 99.5 % one colour (paper grain, dust and a scanner's shadow line are allowed).
  A page with a few words of faint text or a page number is kept. `<name> (no blanks).pdf`; the toast says
  "removed 4 of 12 pages". A PDF without blank pages is left alone.
- **Reverse pages:** last page first, for scanners that feed back to front. `<name> (reversed).pdf`.

On the outer ring:

- **Extract images:** the pictures inside the PDF at their own resolution, in a folder `<name> images/`
  (`<name> p03-1.jpg`: page 3, first picture). Photos (JPEG) are copied exactly as stored, other pictures are saved
  as PNG (with transparency). A picture used on several pages (a logo) is saved once. A PDF without pictures (a letter,
  a slide deck of shapes) gets every page as a 300 dpi PNG instead; the toast says which happened.

Every result has **Undo** in the toast and in Recent; a folder goes to the Trash as a whole. Folder rules can use all
of them, e.g. "Scans → Remove blank pages" or "Split pages" on a scan folder. Password-protected PDFs aren't changed.
From Terminal: `konvert-cli tool split-pages|rotate-right|rotate-180|remove-blank|reverse-pages|extract-images file.pdf`.

### Scans → searchable PDF

Photographed a letter page by page? Select the photos (and any scanned PDFs), hold ⇧⌥ while dragging and pick
**Scans → searchable PDF** ("Scan → searchable PDF" for one photo). You get one `<first file> (scan).pdf` next to the
first file, and the toast says what happened: "4 pages · 1 blank removed · searchable".

- **Order:** by name the way Finder sorts it ("Brief 2" before "Brief 10"). Straight from the camera or phone
  (`IMG_0412.jpg`, `PXL_2026…`, `DSC01234.jpg`), with the time the photo was taken in every file: in the order you took
  them. Rename the files first (Rename…) if you want another order.
- **Upright:** turned by the photo's own orientation, and a page that lies upside down is turned the right way round
  (Konvert reads the text to tell).
- **Clean pages:** each photo is cropped to the sheet of paper, straightened (no more trapezoid pages) and gets a
  little more contrast. When Konvert can't find the paper's edge, the photo is used as it is. Turn it off in
  Settings → General → Output ("Scans → PDF: crop photos to the page and straighten them").
- **One PDF:** A4 width, each page as tall as its photo, compressed (JPEG). Pages from PDFs are kept as they are.
- **Searchable:** the text is recognized on your Mac (nothing is uploaded), in German and English: search, select and
  copy work in Preview.
- **No blank pages:** empty sheets (the back of a page) are dropped.

**Undo** in the toast (and in Recent) moves the PDF to the Trash; the photos are never touched. A folder rule can do it
too: "new photos in folder X → Scans → searchable PDF" makes one PDF of each batch that arrives (named after its first
file). From Terminal: `konvert-cli tool scan-pdf IMG_*.jpg` (`--no-cleanup` to keep the photos uncropped).

### Rename files

⇧⌥ on any selection (files, folders, from several folders at once) → **Rename…** opens a window with a live preview:
every old name → new name, in the order they'll be numbered. Three ways to rename (the tabs):

- **Template:** free text plus tokens. `{name}` the current name, `{n}` a counter (`{n:2}` → 01, 02, …; **Start at**
  sets the first number), `{date}` the date taken (`{date:dd.MM.yy}` or any other pattern; month names follow the
  Mac's language), `{time}` (`18.41.07`), `{ext}` the extension, `{folder}` the folder's name. Example:
  `{date:yyyy-MM-dd} Lisbon {n:2}` → `2026-10-12 Lisbon 01.jpg`. The date taken is the photo's camera date (EXIF),
  a video's recording date, a PDF's creation date, otherwise when the file was created. **Order:** by name (Finder's
  order), by date taken, or as selected.
- **Find & Replace:** plain text or a regular expression (`IMG_(\d+)` → `Lisbon $1`), with **Match case**. Only the
  name changes, never the extension.
- **Case:** lower case, UPPER CASE, Title Case, Sentence case; **Trim spaces** (also double spaces inside);
  **_ → space**.
- **Extension** (all tabs): keep (the default), lowercase (`.JPG` → `.jpg`), or change to another (`.jpeg` → `.jpg`).
  Apps and other packages (`.app`, `.rtfd`) always keep theirs.

**Nothing is ever overwritten.** A name that's taken (by a file that stays, or by two files of the selection) shows in
red and **Rename** stays off until it's resolved: change the template, or tick **Add “ 2” to taken names** (Finder's
way: `Lisbon 02 2.jpg`). Names Finder wouldn't accept (with `/` or `:`, longer than 255 bytes, a new leading dot that
would hide the file) are red too, with the reason. Swapping names (a ↔ b) and changing only the case work. Each file
stays in its own folder. **Return** renames, **Esc** cancels; the window remembers the last settings.

The whole batch is one entry in **Recent**, and **Undo** (the toast, ⌘Z while it's up, or Recent) gives every file its
old name back; a file you changed since, or whose old name is taken again, is left alone and named in the toast. Rename
never uses the Trash. Folder rules can rename too ("Scans → `Scan {date} {n:2}`"): the files are renamed in place,
`{n}` takes the next free number, and a renamed file is never picked up again.

From Terminal: `konvert-cli rename *.jpg --template '{date} Lisbon {n:2}' --sort date --dry-run` prints the preview
table; without `--dry-run` it renames (and refuses while anything is red; `--number-conflicts` adds the “ 2”).
`--find/--replace [--regex]` and `--case lower|upper|title|sentence [--trim] [--underscores]` for the other tabs,
`--ext keep|lower|jpg`.

## Smaller files for sending

- **Fit for… WhatsApp / Mail / any size** (⇧⌥ on a photo, PDF or MOV/MP4/M4V): **WhatsApp 16 MB** and **Mail 20 MB**
  show up when a file is too big for them; **Fit to size…** is always there and asks for a size (`10 MB`, `500 KB`,
  `1.5 GB`; it remembers the last one). You get a copy next to the original that is at most that big,
  `IMG_2041 (WhatsApp).mp4`, and the toast says `14.8 MB ✓ fits`. Videos become H.264 MP4 (720p or smaller only when the
  clip is too long for the size, sound at 96 kbit/s), photos become JPEG (long side at most 2560 px, the best quality
  that fits), PDFs stay PDFs with their text (images get smaller). When even the lowest setting is too big, Konvert keeps
  the smallest result and says so: `17.2 MB ✗ still over WhatsApp's 16 MB at the lowest quality`. Undo works as usual.
  From the Terminal: `konvert-cli tool fit-whatsapp clip.mov`, `tool fit-mail scan.pdf`, `tool fit-custom photo.heic --target 2MB`.

- **Screenshots (PNG):** ⇧⌥ → **Compress** gives them a 256-colour palette, like pngquant/TinyPNG: typically 60–65 %
  smaller, with the colour profile and Retina DPI kept and no visible change (Konvert refuses the palette when the
  image would look different, SSIM below 0.95, and then keeps it lossless). **Smaller PNG** does the same for TIFF and
  BMP screenshots.
- **Trim borders** (⇧⌥): cuts white margins, a solid frame or transparent padding off screenshots (PNG/TIFF/BMP) and
  scanned pages. For PDFs only each page's crop box changes; nothing is re-rendered.
- **AVIF** (⇧ wheel, images): a fraction of a JPG's size (a 12 MP test landscape: 2 MB JPEG → 78 KB AVIF, where WebP
  gives 240 KB at about the same quality). An animated GIF becomes an animated AVIF. Transparency becomes white.
- **WebM** (⇧ wheel, videos): VP9 + Opus for the web. **MKV**: a lossless rewrap when the codecs allow it.
- **SDR MP4** (⇧ wheel, iPhone HDR videos): tone-maps HLG/Dolby Vision/HDR10 to normal SDR H.264, for players and
  apps that show HDR washed out or too dark. Greyed out for videos that aren't HDR.
- These slices appear when the installed ffmpeg has the encoders (Homebrew's does: libsvtav1, libvpx-vp9, libopus).

## License

MIT (see `LICENSE`). Bundled third-party tools keep their own licences, listed in `LICENSES/`.
