# Konvert

A native macOS menu-bar file converter: pick a format on a wheel and the converted file lands next to the original.
Fully offline. Build, test and architecture: `CLAUDE.md`; plan and decisions: `docs/PLAN.md`.

## How to use

There are three ways in. All three open the same wheel and convert through the same engine, with the same toast;
the output goes next to the originals (files promised by Photos, Mail or Safari go to ~/Downloads).

1. **⇧-drag** (the main gesture). Hold ⇧ while you drag files or folders, in Finder or anywhere else. The format
   wheel appears at the cursor; drop on a slice. Hold ⇧⌥ for the tools wheel (compress, resize, rotate, strip
   metadata, read QR, OCR). Settings → Gesture can change ⇧ to ⇧⌃.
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

### When the services don't show up
macOS reads the services from the app when it launches (Konvert calls `NSUpdateDynamicServices()`), from
/Applications and from a build started with `Scripts/run.sh` alike. If they're missing, run
`/System/Library/CoreServices/pbs -update` and relaunch Finder (⌥-right-click Finder in the Dock → Relaunch). If they
still don't appear, check that they're ticked in System Settings → Keyboard → Keyboard Shortcuts… → Services.
