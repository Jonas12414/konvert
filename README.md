# Konvert

A native macOS menu-bar file converter: pick a format on a wheel and the converted file lands next to the original.
Fully offline. Build, test and architecture: `CLAUDE.md`; plan and decisions: `docs/PLAN.md`.

## How to use

There are three ways in. All three open the same wheel and convert through the same engine, with the same toast;
the output goes next to the originals (files promised by Photos, Mail or Safari go to ~/Downloads).

1. **⇧-drag** (the main gesture). Hold ⇧ while you drag files or folders, in Finder or anywhere else. The format
   wheel appears at the cursor; drop on a slice. Hold ⇧⌥ for the tools wheel (compress, resize, rotate, strip
   metadata, trim borders, read QR, OCR). Settings → Gesture can change ⇧ to ⇧⌃.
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

### Undo and Recent

- **Undo:** the toast after a conversion has an **Undo** button; **⌘Z** does the same while the toast is up. Undo moves
  what that run made to the **Trash** (never deletes it; put it back from the Trash if you change your mind). A drop of
  40 photos is undone as a whole. A file you changed, renamed or moved since is left alone, and the toast names it.
- **Recent** (the menu-bar icon → Recent) lists the last 10 runs, like "IMG_2041.HEIC → JPG · 2 min ago". Each has
  **Reveal in Finder** and **Undo**; a failed run shows its error and **Retry** (the same format or tool on the files
  that failed). **Clear history** empties the list.
- The history (the last 200 runs) stays on this Mac in `~/Library/Application Support/Konvert/history.jsonl`; nothing is
  uploaded. **Settings → History** turns it off, which also clears it; the toast's Undo keeps working.

### When the services don't show up
macOS reads the services from the app when it launches (Konvert calls `NSUpdateDynamicServices()`), from
/Applications and from a build started with `Scripts/run.sh` alike. If they're missing, run
`/System/Library/CoreServices/pbs -update` and relaunch Finder (⌥-right-click Finder in the Dock → Relaunch). If they
still don't appear, check that they're ticked in System Settings → Keyboard → Keyboard Shortcuts… → Services.

## Smaller files for sending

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
