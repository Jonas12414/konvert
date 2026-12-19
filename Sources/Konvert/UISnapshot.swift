import AppKit
import CoreImage
@preconcurrency import AVFoundation
import KonvertCore

import SwiftUI
import UniformTypeIdentifiers

/// Dev aid: `KONVERT_UI_SNAPSHOT=<folder> build/Konvert.app/Contents/MacOS/Konvert` draws a few wheels and toasts into
/// PNGs and quits, to check the drawing (two rings, greyed-out and armed slices, the click wheel, toast hints) without
/// the gesture. `services.txt` lists the bundle's Finder services and whether the provider answers each one.
@MainActor
enum UISnapshot {
    /// The ⇧ wheel's labels for one dragged file with this extension (nil = a folder), as the app builds them.
    static func realWheel(_ fileExtension: String?) -> [String] {
        let type = fileExtension.flatMap { UTType(filenameExtension: $0) } ?? .folder
        let engine = ConversionEngine.shared
        let formats = engine.formats(for: type) + engine.packFormats(forTypes: [type])
        return WheelFilter().visible(formats, for: [type]).map(\.name)
    }

    private static func wheelView(_ labels: [String], caption: String, unavailable: [Int: String],
                                  clickMode: Bool = false, pinned: Int = 0) -> WheelView {
        let side = WheelLayout(sliceCount: labels.count, pinned: pinned).diameter
        let view = WheelView(frame: NSRect(x: 0, y: 0, width: side, height: side))
        view.appearance = NSAppearance(named: .darkAqua)
        view.configure(labels: labels, caption: caption, clickMode: clickMode, pinned: pinned)
        view.setUnavailable(unavailable)
        return view
    }

    private static func write(_ view: NSView, to folder: URL, as name: String) {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name).png"))
    }

    /// The `NSServices` this bundle declares and whether `ServiceProvider` has each method (`<message>:userData:error:`).
    private static func writeServicesReport(to file: URL) {
        let provider = ServiceProvider(model: nil)
        let entries = Bundle.main.infoDictionary?["NSServices"] as? [[String: Any]] ?? []
        var lines = ["\(entries.count) Finder service(s) in \(Bundle.main.bundlePath)/Contents/Info.plist"]
        for entry in entries {
            let message = entry["NSMessage"] as? String ?? "?"
            let title = (entry["NSMenuItem"] as? [String: String])?["default"] ?? "?"
            let types = (entry["NSSendFileTypes"] as? [String] ?? []).joined(separator: ", ")
            let answers = provider.responds(to: Selector("\(message):userData:error:"))
            lines.append("\(title)  →  \(message):userData:error:  [\(types)]  provider answers: \(answers ? "yes" : "NO")")
        }
        // Where MenuBarDrop hooks in: the status bar window, and the delegate it would forward to.
        if let (window, _) = MenuBarDrop.statusItem() {
            let delegate = window.delegate.map { String(describing: type(of: $0)) } ?? "none"
            lines.append("menu-bar icon: \(type(of: window)) holds the NSStatusBarButton; window delegate before Konvert's: \(delegate)")
        } else {
            lines.append("menu-bar icon: not created yet when launching finished (MenuBarDrop looks again every 0.5 s)")
        }
        try? (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    private static func writeToast(_ view: ToastView, to folder: URL, as name: String) {
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .darkGray
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name).png"))
    }

    /// The done toast's click routing without a mouse, wired like `ToastController.render`: synthetic clicks on the
    /// Undo button and on the text. Also which key the ⌘Z hot key would use in the current keyboard layout.
    private static func writeToastClickCheck(to file: URL) {
        let clickView = ToastClickView()
        let host = NSHostingView(rootView: ToastView(text: "IMG_2041.jpg · 2.4 MB", style: .done, hint: .reveal, showsUndo: true,
                                                     onUndoFrame: { [weak clickView] frame in clickView?.undoFrame = frame }))
        let size = host.fittingSize
        clickView.frame = NSRect(origin: .zero, size: size)
        clickView.setContent(host, size: size)
        let window = NSWindow(contentRect: clickView.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = clickView
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3)) // SwiftUI reports the button's frame after layout
        var clicked = "nothing"
        clickView.onClick = { clicked = "reveal in Finder" }
        clickView.onUndo = { clicked = "Undo" }
        func click(x: CGFloat, yFromTop: CGFloat) -> String {
            clicked = "nothing"
            guard let event = NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: x, y: size.height - yFromTop),
                                                 modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 0, clickCount: 1, pressure: 0)
            else { return "no event" }
            clickView.mouseUp(with: event)
            return clicked
        }
        var lines = ["done toast with Undo, \(Int(size.width)) × \(Int(size.height)) pt"]
        if let frame = clickView.undoFrame {
            lines.append("Undo button reported at x \(Int(frame.minX))–\(Int(frame.maxX)), y \(Int(frame.minY))–\(Int(frame.maxY)) (from the top left)")
            lines.append("click on Undo → \(click(x: frame.midX, yFromTop: frame.midY))")
            lines.append("click on the text → \(click(x: 60, yFromTop: size.height / 2))")
        } else {
            lines.append("Undo button frame NOT reported: a click anywhere would reveal in Finder")
        }
        let code = UndoKey.keyCode(typing: "z")
        lines.append("⌘Z hot key: virtual key \(code.map(String.init) ?? "none, falls back to kVK_ANSI_Z (6)") types \"z\" in the current layout")
        try? (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    /// The toast window as `ToastController.render` sizes it: a short working toast, then a wide done one with Undo.
    /// The content must fill the window exactly each time, or the right end (Undo) is cut off.
    private static func writeToastResizeCheck(to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let clickView = ToastClickView()
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = clickView
        var lines: [String] = []
        let steps: [ToastView] = [
            ToastView(text: "Converting to PDF… 34 %", style: .working, hint: .cancel),
            ToastView(text: "Abschlussbericht_KAS_Jonas_Jancke.pdf · 68 KB", style: .done, hint: .reveal,
                      detail: "in Documents › KAS", showsUndo: true),
            ToastView(text: "Done", style: .info, hint: nil),
        ]
        for (number, view) in steps.enumerated() {
            let host = NSHostingView(rootView: view)
            let size = host.fittingSize
            ToastController.place(host, size: size, in: clickView, window: window, at: NSPoint(x: 0, y: 0))
            host.layoutSubtreeIfNeeded()
            let fits = host.frame == clickView.bounds
            lines.append("step \(number + 1): window \(Int(window.frame.width))×\(Int(window.frame.height)), content \(Int(host.frame.minX)),\(Int(host.frame.minY)) \(Int(host.frame.width))×\(Int(host.frame.height)) → \(fits ? "fits" : "CUT OFF")")
            if let rep = clickView.bitmapImageRepForCachingDisplay(in: clickView.bounds) {
                clickView.cacheDisplay(in: clickView.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("toast-resize-\(number + 1).png"))
            }
        }
        try? (lines.joined(separator: "\n") + "\n").write(to: folder.appendingPathComponent("toast-resize.txt"), atomically: true, encoding: .utf8)
    }

    // MARK: Recent submenu (T17n)

    /// Runs as the history would hold them after a morning of use; the files don't exist.
    static func sampleRuns(now: Date) -> [HistoryRun] {
        let made = FileIdentity(size: 2_400_000, device: 1, inode: 1, modified: 0, isFolder: false)
        func entry(_ inputs: [String], _ action: HistoryEntry.Action, minutesAgo: Double, batch: UUID = UUID(),
                   result: HistoryEntry.Result = .ok, message: String? = nil, outputs: [String] = [],
                   undone: Bool = false) -> HistoryEntry {
            HistoryEntry(time: now.addingTimeInterval(-minutesAgo * 60), batch: batch, action: action, inputs: inputs,
                         outputs: outputs.map { HistoryEntry.Output(path: $0, file: made) }, result: result,
                         message: message, undone: undone ? now : nil)
        }
        let pictures = "/Users/you/Pictures/"
        let batch = UUID()
        var entries = [
            entry(["/Users/you/Desktop/Kassenbon.jpg"], .tool(CopyTextTool()), minutesAgo: 26 * 60),
            entry((1...3).map { "\(pictures)Holiday \($0).jpg" }, .format(.combinedPDF), minutesAgo: 25 * 60,
                  outputs: ["\(pictures)Combined.pdf"], undone: true),
            entry(["/Users/you/Movies/clip.mov"], .format(.mp4), minutesAgo: 5 * 60, outputs: ["/Users/you/Movies/clip.mp4"]),
            entry(["/Users/you/Documents/Quarterly report.docx"], .format(.pdf), minutesAgo: 3 * 60 + 5, result: .failed,
                  message: "Couldn't convert Quarterly report.docx (took too long)"),
            entry(["/Users/you/Desktop/Screenshot 2026-10-20 at 09.41.12.png"], .tool(CompressTool()), minutesAgo: 62,
                  outputs: ["/Users/you/Desktop/Screenshot 2026-10-20 at 09.41.12 (compressed).png"]),
        ]
        entries += (2001...2040).map {
            entry(["\(pictures)IMG_\($0).HEIC"], .format(.jpg), minutesAgo: 14, batch: batch, outputs: ["\(pictures)IMG_\($0).jpg"])
        }
        entries.append(entry(["\(pictures)IMG_2041.HEIC"], .format(.jpg), minutesAgo: 2, outputs: ["\(pictures)IMG_2041.jpg"]))
        return HistoryRun.runs(entries)
    }

    /// The menu-bar menu with Recent open, and one run's submenu. AppKit menus can't be captured off screen, so this
    /// draws them, with the same lines and actions as `MenuContent` (`HistoryRun.menuTitle`, `RecentMenu`).
    private static func writeRecentMenu(to folder: URL) {
        let now = Date()
        let runs = Array(sampleRuns(now: now).prefix(RecentMenu.maxRuns))
        var report = ["Recent (\(runs.count) runs, newest first)"]
        for run in runs {
            report.append("  \(run.menuTitle(now: now))")
            if let detail = RecentMenu.detail(for: run) { report.append("      \(detail)  [disabled]") }
            for action in RecentMenu.actions(for: run) { report.append("      \(action.rawValue)") }
        }
        report += ["  ──", "  \(RecentMenu.clear)"]
        try? (report.joined(separator: "\n") + "\n").write(to: folder.appendingPathComponent("recent-menu.txt"),
                                                            atomically: true, encoding: .utf8)
        if let newest = runs.first {
            writeMenu(runs: runs, open: newest, now: now, to: folder, as: "menu-recent-undo")
        }
        if let failed = runs.first(where: { $0.canRetry }) {
            writeMenu(runs: runs, open: failed, now: now, to: folder, as: "menu-recent-failed-retry")
        }
    }

    private static func writeMenu(runs: [HistoryRun], open: HistoryRun, now: Date, to folder: URL, as name: String) {
        let main: [MenuDrawing.Row] = [
            .init("Enabled", checked: true), .init("Hold ⇧ while dragging files", enabled: false),
            .init("Hold ⇧⌥ for tools", enabled: false),
            .init("Or right-click files → Services → Convert with Konvert…", enabled: false),
            .init("Or drop files on this icon (⌥ for tools)", enabled: false), .separator,
            .init(RecentMenu.title, highlighted: true, submenu: true), .separator,
            .init("Settings…", shortcut: "⌘,"), .init("Quit Konvert", shortcut: "⌘Q"),
        ]
        let recent = runs.map { MenuDrawing.Row($0.menuTitle(now: now), highlighted: $0.id == open.id, submenu: true) }
            + [.separator, .init(RecentMenu.clear)]
        let actions = (RecentMenu.detail(for: open).map { [MenuDrawing.Row($0, enabled: false)] } ?? [])
            + RecentMenu.actions(for: open).map { MenuDrawing.Row($0.rawValue, enabled: RecentMenu.isEnabled($0, for: open)) }
        let recentTop = MenuDrawing.top(of: main.firstIndex { $0.title == RecentMenu.title } ?? 0, in: main)
        let runTop = recentTop + MenuDrawing.top(of: runs.firstIndex { $0.id == open.id } ?? 0, in: recent)
        let widths: (main: CGFloat, recent: CGFloat, run: CGFloat) = (370, 450, 380)
        let drawing = ZStack(alignment: .topLeading) {
            MenuDrawing(rows: main, width: widths.main)
            MenuDrawing(rows: recent, width: widths.recent).offset(x: widths.main - 6, y: recentTop - 5)
            MenuDrawing(rows: actions, width: widths.run).offset(x: widths.main + widths.recent - 12, y: runTop - 5)
        }
        .frame(width: widths.main + widths.recent + widths.run, height: max(MenuDrawing.height(of: main),
                                                                            recentTop + MenuDrawing.height(of: recent),
                                                                            runTop + MenuDrawing.height(of: actions)),
               alignment: .topLeading)
        .padding(12)
        .background(Color(nsColor: .darkGray))
        let host = NSHostingView(rootView: drawing)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.appearance = NSAppearance(named: .darkAqua)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        write(host, to: folder, as: name)
    }

    static func render(into folder: URL) {
        // T17w: KONVERT_UI_SNAPSHOT_ONLY=release draws just the About and What's new windows (seconds, no media).
        if ProcessInfo.processInfo.environment["KONVERT_UI_SNAPSHOT_ONLY"] == "release" {
            writeRelease(to: folder)
            return
        }
        // T17x: KONVERT_UI_SNAPSHOT_ONLY=slideshow draws just the Slideshow… window (no files, no media).
        if ProcessInfo.processInfo.environment["KONVERT_UI_SNAPSHOT_ONLY"] == "slideshow" {
            writeSlideshow(to: folder)
            return
        }
        // T17y: KONVERT_UI_SNAPSHOT_ONLY=fit draws just Fit for…: a big clip's tools wheel and the toasts (no media).
        if ProcessInfo.processInfo.environment["KONVERT_UI_SNAPSHOT_ONLY"] == "fit" {
            writeFit(to: folder)
            return
        }
        // KONVERT_UI_SNAPSHOT_ONLY=wheel draws just the wheels as they ship (essentials) and lists every kind's
        // catalog against what the essentials show (seconds, no media).
        // KONVERT_UI_SNAPSHOT_ONLY=glass: the wheel's frosted glass over a colourful backdrop, the blur approximated
        // (glass-*.png). Seconds, nothing on screen.
        // KONVERT_UI_SNAPSHOT_ONLY=toast: the done toasts (where the file went, Show in Finder, Undo) and whether a
        // toast that grows (working → done) still fits its window (toast-resize.txt).
        if ProcessInfo.processInfo.environment["KONVERT_UI_SNAPSHOT_ONLY"] == "toast" {
            writeToastResizeCheck(to: folder)
            return
        }
        if ProcessInfo.processInfo.environment["KONVERT_UI_SNAPSHOT_ONLY"] == "glass" {
            writeGlass(to: folder)
            return
        }
        if ProcessInfo.processInfo.environment["KONVERT_UI_SNAPSHOT_ONLY"] == "wheel" {
            writeShippedWheels(to: folder)
            writeWheelSettings(to: folder)
            return
        }
        let images = ["JPG", "PNG", "HEIC", "WebP", "PDF", "TIFF", "GIF", "ICO", "ICNS", "BMP"]
        // One file: the labels the app's wheel shows for one ("Scan → searchable PDF", T17v).
        let photoTools = ToolRegistry.shared.tools(forTypes: [.jpeg]).map { $0.label(for: 1) }
        let pdfTools = ToolRegistry.shared.tools(forTypes: [.pdf]).map { $0.label(for: 1) }
        let pngTools = ToolRegistry.shared.tools(forTypes: [.png]).map { $0.label(for: 1) }
        let tiffTools = ToolRegistry.shared.tools(forTypes: [.tiff]).map { $0.label(for: 1) }
        let video = realWheel("mov")
        // T17p: what one video gets on the ⇧⌥ wheel (Trim… only for one file; size checks aside).
        let videoTools = ToolRegistry.shared.tools.filter { $0.applies(to: .video) }.map(\.name)
        // T17s: three photos on disk: the batch tools plus Rename… (one window for all of them); a text file gets only it.
        let photosTools = ToolRegistry.shared.tools
            .filter { (!$0.isInteractive || $0.opensForSelection) && $0.applies(to: .image(.jpg)) }.map { $0.label(for: 3) }
        // T17v: four photographed pages of a letter (the same slices as three photos).
        let scanTools = ToolRegistry.shared.tools
            .filter { (!$0.isInteractive || $0.opensForSelection) && $0.applies(to: .image(.jpg)) }.map { $0.label(for: 4) }
        let cases: [(name: String, labels: [String], caption: String, unavailable: [Int: String], hover: Int?, pending: Int?)] = [
            ("1-image-10-slices-jpg-armed", images, "1 file", [:], 0, nil),
            ("2-promise-11-slices-two-rings", images.prefix(6) + ["JPEG 2000"] + images.suffix(4), "1 file", [:], 6, nil),
            ("3-silent-video-hovering-mp3", ["MOV", "GIF", "MP3", "M4A", "WAV"], "1 file",
             [2: "no audio track", 3: "no audio track", 4: "no audio track"], 2, nil),
            ("4-slip-png-pending-jpg-armed", images, "1 file", [:], 0, 1),
            // The real tool wheels, from the registry: a photo (10 slices, the OCR tools last) and a PDF.
            ("5-tools", photoTools, "Tools · 1 file", [:], nil, nil),
            ("7-tools-photo-copy-text-armed", photoTools, "Tools · 1 file", [:], photoTools.firstIndex(of: "Copy text"), nil),
            ("8-tools-pdf-searchable-armed", pdfTools, "Tools · 1 file", [:], pdfTools.firstIndex(of: "Searchable PDF"), nil),
            ("6-twenty-slices", images + ["JPEG 2000", "1 PDF", "DOCX", "RTF", "ODT", "TXT", "HTML", "MP4", "MOV", "CSV"],
             "3 files", [:], 13, nil),
            // T17k, from the real engine and the default wheel filter: an archive, a CSV, a folder, and a photo whose
            // ten formats leave no room for the archive slices.
            ("9-zip-extract-armed", realWheel("zip"), "1 file", [:], 0, nil),
            ("10-csv-xlsx-armed", realWheel("csv"), "1 file", [:], 0, nil),
            ("11-folder-zip-armed", realWheel(nil), "1 file", [:], 0, nil),
            // T17m: with AVIF a photo has eleven formats, so two rings (AVIF inside).
            ("12-photo-avif-armed", realWheel("jpg"), "1 file", [:], realWheel("jpg").firstIndex(of: "AVIF"), nil),
            // An iPhone (HDR) clip: SDR MP4, WebM and MKV next to the rewrap; a screen recording greys out SDR MP4.
            ("19-video-sdr-mp4-armed", video, "1 file", [:], video.firstIndex(of: "SDR MP4"), nil),
            ("20-screen-recording-hovering-greyed-sdr", video, "1 file",
             video.firstIndex(of: "SDR MP4").map { [$0: "not HDR"] } ?? [:], video.firstIndex(of: "SDR MP4"), nil),
            ("21-video-webm-armed", video, "1 file", [:], video.firstIndex(of: "WebM"), nil),
            ("22-gif-avif-armed", realWheel("gif"), "1 file", [:], realWheel("gif").firstIndex(of: "AVIF"), nil),
            // The ⇧⌥ wheel: Trim borders for screenshots (a big one: two rings) and PDFs, Smaller PNG for TIFF/BMP.
            ("23-tools-screenshot-trim-armed", pngTools, "Tools · 1 file", [:], pngTools.firstIndex(of: "Trim borders"), nil),
            ("24-tools-pdf-trim-armed", pdfTools, "Tools · 1 file", [:], pdfTools.firstIndex(of: "Trim borders"), nil),
            ("25-tools-tiff-smaller-png-armed", tiffTools, "Tools · 1 file", [:], tiffTools.firstIndex(of: "Smaller PNG"), nil),
            ("26-tools-video-trim-armed", videoTools, "Tools · 1 file", [:], videoTools.firstIndex(of: "Trim…"), nil),
            // T17q: the PDF page tools. 13 slices for a PDF, so two rings: the page chores inside, the rest outside.
            ("27-tools-pdf-split-armed", pdfTools, "Tools · 1 file", [:], pdfTools.firstIndex(of: "Split pages"), nil),
            ("28-tools-pdf-remove-blank-armed", pdfTools, "Tools · 1 file", [:], pdfTools.firstIndex(of: "Remove blank pages"), nil),
            ("29-tools-pdf-extract-images-armed", pdfTools, "Tools · 1 file", [:], pdfTools.firstIndex(of: "Extract images"), nil),
            ("30-tools-3-photos-rename-armed", photosTools, "Tools · 3 files", [:], photosTools.firstIndex(of: "Rename…"), nil),
            ("31-tools-text-rename-armed", ["Rename…"], "Tools · 1 file", [:], 0, nil),
            ("32-tools-4-photos-scan-pdf-armed", scanTools, "Tools · 4 files", [:],
             scanTools.firstIndex(of: ScanPDFTool().label(for: 4)), nil),
            ("33-tools-photo-scan-pdf-armed", photoTools, "Tools · 1 file", [:],
             photoTools.firstIndex(of: ScanPDFTool().label(for: 1)), nil),
        ]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for item in cases {
            let view = wheelView(item.labels, caption: item.caption, unavailable: item.unavailable)
            view.simulateHover(item.hover, then: item.pending)
            write(view, to: folder, as: item.name)
        }
        // T17l click mode (a Finder service, a drop on the menu-bar icon): digits on the slices, the hint below, the
        // selection from the mouse (`hover`) or the keys.
        let photo = realWheel("jpg")
        let twenty = images + ["JPEG 2000", "1 PDF", "DOCX", "RTF", "ODT", "TXT", "HTML", "MP4", "MOV", "CSV"]
        let clickCases: [(name: String, labels: [String], caption: String, unavailable: [Int: String], hover: Int?,
                          keys: [WheelPicker.Key])] = [
            ("13-click-photo-just-opened", photo, "1 file", [:], nil, []),
            ("14-click-photo-mouse-on-png", photo, "1 file", [:], photo.firstIndex(of: "PNG"), []),
            ("15-click-pdf-tools-arrows-to-copy-text", pdfTools, "Tools · 1 file", [:], nil,
             Array(repeating: .next, count: (pdfTools.firstIndex(of: "Copy text") ?? 0) + 1)),
            ("16-click-twenty-slices-outer-ring-selected", twenty, "3 files", [:], 8, []),
            ("17-click-silent-video-mouse-on-greyed-mp3", ["MOV", "GIF", "MP3", "M4A", "WAV"], "1 file",
             [2: "no audio track", 3: "no audio track", 4: "no audio track"], 2, []),
            ("18-click-folder-from-menu-bar-left-arrow", realWheel(nil), "1 file", [:], nil, [.previous]),
        ]
        for item in clickCases {
            let view = wheelView(item.labels, caption: item.caption, unavailable: item.unavailable, clickMode: true)
            view.simulateClickMode(hovering: item.hover, keys: item.keys)
            write(view, to: folder, as: item.name)
        }
        writeServicesReport(to: folder.appendingPathComponent("services.txt"))
        // T17q: the PDF tool wheel's slices and rings, as the wheel lays them out.
        let pdfLayout = WheelLayout(sliceCount: pdfTools.count)
        let rings = pdfLayout.rings.enumerated().map { index, ring in
            "\(pdfLayout.rings.count == 1 ? "ring" : index == 0 ? "inner" : "outer") (\(ring.slices.count)): "
                + ring.slices.map { pdfTools[$0] }.joined(separator: ", ")
        }
        try? (["PDF tools: \(pdfTools.count) slices, \(pdfLayout.rings.count) ring(s)"] + rings).joined(separator: "\n")
            .appending("\n").write(to: folder.appendingPathComponent("tools-pdf.txt"), atomically: true, encoding: .utf8)
        let toasts: [(name: String, text: String, style: ToastStyle, hint: ToastHint?)] = [
            ("toast-working", "Converting to MP4… 34 %", .working, .cancel),
            ("toast-done", "IMG_0042.jpg · 2.4 MB", .done, .reveal),
            ("toast-cancelled", "Cancelled · 2 done", .info, .reveal),
            ("toast-too-quick", "Too quick: rest on a slice for a moment, then let go", .info, nil),
            ("toast-ocr-progress", "Searchable PDF… 40 %", .working, .cancel),
            ("toast-copied-text", CopiedText.toast(["Stadtwerke Süd GmbH\nKundenservice\n" + String(repeating: "x", count: 1200)],
                                                   toolID: CopyTextTool.toolID), .done, nil),
            ("toast-no-text", "No text found in IMG_0042.jpg", .info, nil),
            // T17l: what the click wheel and the services say when they can't help.
            ("toast-cant-convert", "Konvert can't convert “notes.konvert-unknown”", .info, nil),
            ("toast-services-off", "Finder services are off in Konvert's Settings", .info, nil),
            // T17m.
            ("toast-png-compressed", "Screenshot 2026-10-20 at 09.41.12 (compressed).png · 334 KB", .done, .reveal),
            ("toast-no-border", "No border to trim in Screenshot 2026-10-20 at 09.41.12.png", .info, nil),
            ("toast-sdr-progress", "Converting to SDR MP4… 42 %", .working, .cancel),
            // T17q.
            ("toast-pdf-no-blank-pages", "No blank pages in Brief.pdf", .info, nil),
            ("toast-pdf-split-progress", "Split pages… 60 %", .working, .cancel),
        ]
        for toast in toasts {
            writeToast(ToastView(text: toast.text, style: toast.style, hint: toast.hint), to: folder, as: toast.name)
        }
        // T17n: Undo in the toast (button + ⌘Z), what Undo says afterwards, and the Recent submenu.
        let photos = (2041...2080).map { URL(fileURLWithPath: "/Users/you/Pictures/IMG_\($0).jpg") }
        var undone = UndoReport()
        undone.trashed = photos
        var leftAlone = UndoReport()
        leftAlone.trashed = Array(photos.dropFirst())
        leftAlone.skipped = [.init(name: "IMG_2041.jpg", reason: "changed since")]
        var nothing = UndoReport()
        nothing.skipped = [.init(name: "IMG_2041.jpg", reason: "moved or deleted since")]
        // T17s: Rename… and its Undo.
        var renamedBack = UndoReport()
        renamedBack.renamedBack = photos
        var renamedBackPartly = UndoReport()
        renamedBackPartly.renamedBack = Array(photos.dropFirst())
        renamedBackPartly.skipped = [.init(name: "2026-10-12 Lisbon 02.jpg", reason: "not renamed back: “IMG_2042.JPG” is taken")]
        let undoToasts: [(name: String, text: String, style: ToastStyle, hint: ToastHint?, undo: Bool)] = [
            ("toast-done-undo", "IMG_2041.jpg · 2.4 MB", .done, .reveal, true),
            ("toast-batch-undo", "40 files → JPG · 96.3 MB", .done, .reveal, true),
            ("toast-partly-failed-undo", "39 done, 1 failed: Couldn't read IMG_2077.HEIC", .failed, nil, true),
            ("toast-undone", undone.toast, .done, nil, false),
            ("toast-undo-left-alone", leftAlone.toast, .info, nil, false),
            ("toast-undo-nothing", nothing.toast, .info, nil, false),
            ("toast-rename-undo", "Renamed 40 files", .done, .reveal, true),
            ("toast-rename-one-undo", "Renamed IMG_2041.JPG → 2026-10-11 Lisbon 01.jpg", .done, .reveal, true),
            ("toast-rename-undone", renamedBack.toast, .done, nil, false),
            ("toast-rename-undo-left-alone", renamedBackPartly.toast, .info, nil, false),
            ("toast-rename-rule-undo", "Renamed scan_0003.pdf → Scan 2026-10-15 03.pdf in Scans", .done, .reveal, true),
            // T17q: the page tools' results, with Undo (a folder goes to the Trash as a whole).
            ("toast-pdf-no-blanks-undo", "Scan 2026-10-20 (no blanks).pdf · removed 4 of 12 pages · 1.8 MB", .done, .reveal, true),
            ("toast-pdf-split-undo", "Vertrag pages · 3.1 MB", .done, .reveal, true),
            ("toast-pdf-extract-images-undo", "Katalog images · 12 images · 8.4 MB", .done, .reveal, true),
            // T17v: four photos of a letter → one searchable PDF, one Undo.
            ("toast-scan-pdf-undo", "Brief 1 (scan).pdf · 4 pages · 1 blank removed · searchable · 1.4 MB", .done, .reveal, true),
        ]
        for toast in undoToasts {
            writeToast(ToastView(text: toast.text, style: toast.style, hint: toast.hint, showsUndo: toast.undo),
                       to: folder, as: toast.name)
        }
        writeRecentMenu(to: folder)
        writeToastClickCheck(to: folder.appendingPathComponent("toast-clicks.txt"))
        // Settings with the "Ways in" section (reads the current preferences, changes nothing).
        let settings = NSHostingView(rootView: GeneralSettingsView(permissions: .notNeeded))
        let settingsWindow = NSWindow(contentRect: NSRect(origin: .zero, size: settings.fittingSize), styleMask: .borderless,
                                      backing: .buffered, defer: false)
        settingsWindow.appearance = NSAppearance(named: .darkAqua)
        settingsWindow.contentView = settings
        settings.layoutSubtreeIfNeeded()
        write(settings, to: folder, as: "settings-ways-in")
        writeRules(to: folder)
        writeTrim(to: folder)
        writeRename(to: folder)
        writeSlideshow(to: folder)
        writeWheelSettings(to: folder)
        writeWelcome(to: folder)
        writeRelease(to: folder)
    }

    // MARK: About and What's new (T17w)

    /// The About window as a packaged build would show it (version resolved from this checkout's git like
    /// `Scripts/package_app.sh` does, the repo's LICENSES/ with the placeholder source offer URL, FFmpeg's licence text
    /// open), the debug binary's About, and the What's new window for the VERSION file's changelog section, plain and
    /// on an update into a new version family. about.txt has the version, the notices and the user-facing bullets.
    private static func writeRelease(to folder: URL) {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        func git(_ arguments: [String]) -> String? {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", root.path] + arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return process.terminationStatus == 0 && !text.isEmpty ? text : nil
        }
        let versionFile = try? String(contentsOf: root.appendingPathComponent("VERSION"), encoding: .utf8)
        let version = ReleaseVersion.resolve(describe: git(["describe", "--tags", "--long", "--dirty", "--match", "v[0-9]*"]),
                                             commitCount: git(["rev-list", "--count", "HEAD"]).flatMap { Int($0) },
                                             fallbackFile: versionFile)
        let info = AppInfo(version: version.marketing, build: version.build, describe: version.describe,
                           commit: git(["rev-parse", "--short", "HEAD"]), copyright: "© 2026 Jonas Jancke")
        let sourceOffer = "https://example.invalid/konvert/source"
        let notices = LicenseNotices.load(from: root.appendingPathComponent("LICENSES", isDirectory: true),
                                          sourceOfferURL: sourceOffer)
        let changelog = (try? String(contentsOf: root.appendingPathComponent("CHANGELOG.md"), encoding: .utf8)) ?? ""
        let section = Changelog.section(for: version.marketing, in: changelog)
        let icon = NSImage(contentsOf: root.appendingPathComponent("Resources/AppIcon.png"))
        writeHosted(AboutView(info: info, notices: notices, hasWhatsNew: section != nil, scrolls: false,
                              expanded: Set(notices.prefix(1).map(\.id)), icon: icon).windowBackground,
                    to: folder, as: "about")
        writeHosted(AboutView(info: AppInfo(), notices: [], scrolls: false).windowBackground, to: folder, as: "about-dev-build")
        if let section {
            writeHosted(WhatsNewView(version: version.marketing, section: section, scrolls: false, icon: icon).windowBackground,
                        to: folder, as: "whats-new")
            writeHosted(WhatsNewView(version: version.marketing, section: section, offerWelcome: true, scrolls: false,
                                     icon: icon).windowBackground,
                        to: folder, as: "whats-new-new-family")
        }
        var lines = ["version: \(version.marketing) (\(version.build)) · \(version.describe)"
                     + (version.isRelease ? "" : " · not a release build"),
                     "about: \(info.versionLine) · \(info.detailLine ?? "-")", "",
                     "licence notices (\(root.lastPathComponent)/LICENSES, source offer \(sourceOffer)):"]
        lines += notices.map { "  \($0.component) — \($0.license)" + ($0.appliesTo.isEmpty ? "" : " · bundled as "
                                                                       + $0.appliesTo.joined(separator: ", ")) }
        lines += ["", "what's new in \(version.marketing): \(section.map { "\($0.items.count) items" } ?? "no section")"]
        lines += (section?.items ?? []).map { "  • " + Changelog.userFacing($0) }
        try? (lines.joined(separator: "\n") + "\n").write(to: folder.appendingPathComponent("about.txt"), atomically: true,
                                                         encoding: .utf8)
    }

    // MARK: Welcome and How to use (T17u)

    /// The welcome's three pages (the demo frozen on JPG armed), the demo's steps, the permission line as it is today
    /// and as it would look if a permission were missing (made up: nothing asks macOS), the cheat sheet as a PNG and
    /// as text. Default wheel settings and ⇧, whatever this Mac's preferences say.
    private static func writeWelcome(to folder: URL) {
        let frames = GestureDemo.frames(filter: WheelFilter())
        let names: [WelcomePage: String] = [.gesture: "welcome-1-gesture", .waysIn: "welcome-2-ways-in",
                                            .makeItYours: "welcome-3-make-it-yours"]
        for page in WelcomePage.allCases {
            writeHosted(WelcomeView(frames: frames, gesture: .shift, permissions: .notNeeded, animates: false,
                                    demoStep: .armed, page: page),
                        to: folder, as: names[page] ?? "welcome-\(page.rawValue)")
        }
        writeHosted(WelcomeView(frames: frames, gesture: .shift, permissions: .missing([.accessibility]), animates: false,
                                demoStep: .armed),
                    to: folder, as: "welcome-1-permission-missing-made-up")
        for step in GestureDemo.Step.allCases {
            writeHosted(GestureDemoView(frames: frames, gesture: .shift, animates: false, step: step).padding(12)
                            .background(Color(nsColor: .windowBackgroundColor)),
                        to: folder, as: "gesture-demo-\(step.rawValue + 1)-\(step)")
        }
        writeHosted(GestureDemoView(frames: frames, gesture: .shiftControl, animates: false, step: .tools).padding(12)
                        .background(Color(nsColor: .windowBackgroundColor)),
                    to: folder, as: "gesture-demo-tools-shift-control")
        writeHosted(Form { Section("Permissions") { PermissionStatusView(state: .missing([.accessibility]), compact: true) } }
                        .formStyle(.grouped).frame(width: 480),
                    to: folder, as: "settings-permission-missing-made-up")
        let sheet = CheatSheet.make()
        writeHosted(CheatSheetView(sheet: sheet, scrolls: false), to: folder, as: "cheat-sheet")
        try? (sheet.plainText + "\n").write(to: folder.appendingPathComponent("cheat-sheet.txt"), atomically: true, encoding: .utf8)
        let state = GesturePermissions.state(probe: NoProbe())
        try? ("gesture permissions required: \(GesturePermissions.required.map(\.title))\nstate: \(state.headline)\n"
              + "\(state.explanation)\nwelcome version family of this build: \(WelcomeGate.family(of: HelpWindows.appVersion))\n")
            .write(to: folder.appendingPathComponent("welcome.txt"), atomically: true, encoding: .utf8)
    }

    /// The snapshot never asks macOS: every permission "not determined".
    private struct NoProbe: PermissionProbe {
        func access(to permission: PrivacyPermission) -> PermissionAccess { .notDetermined }
    }

    // MARK: Settings → Wheel (T17t)

    /// Settings → Wheel with made-up settings (nothing read from or written to the real preferences), the wheels
    /// they give, and `wheel-settings.txt` with each wheel's slices and rings.
    private static func writeWheelSettings(to folder: URL) {
        let registry = ToolRegistry.shared
        let photoTools = registry.sampleWheel(for: .image)
        let pdfTools = registry.sampleWheel(for: .pdf)
        var report: [String] = []
        func describe(_ name: String, _ labels: [String], pinned: Int) {
            let layout = WheelLayout(sliceCount: labels.count, pinned: pinned)
            report.append("\(name): \(labels.count) slices, \(layout.rings.count) ring(s)")
            for (index, ring) in layout.rings.enumerated() {
                let title = layout.rings.count == 1 ? "ring" : index == 0 ? "inner" : "outer"
                report.append("  \(title) (\(ring.slices.count)): " + ring.slices.map { labels[$0] }.joined(separator: ", "))
            }
        }
        func shoot(_ config: WheelConfig, wheel: WheelMode, kind: WheelKind, note: String? = nil, as name: String) {
            let model = WheelSettingsModel(config: config, persist: { _ in }, loadUsage: { WheelUsage() })
            model.wheel = wheel
            model.kind = kind
            model.note = note
            let view = WheelSettingsView(model: model, reloads: false)
            writeHosted(view, to: folder, as: name)
            let preview = model.preview
            describe("\(name) preview", preview.labels, pinned: preview.pinned)
            // The wheel itself, as a drag would show it.
            let wheelView = wheelView(preview.labels, caption: wheel == .tools ? "Tools · 1 file" : "1 file",
                                      unavailable: [:], pinned: preview.pinned)
            write(wheelView, to: folder, as: "wheel-\(name.replacingOccurrences(of: "settings-wheel-", with: ""))")
        }

        // The photo's tools wheel as it ships: two rings since Rename….
        shoot(.essentials, wheel: .tools, kind: .image, as: "settings-wheel-tools-photo-default")
        // The photo's formats as they ship: the everyday ones ticked, the long tail not, "Show all" on.
        shoot(.essentials, wheel: .formats, kind: .image, as: "settings-wheel-formats-photo-shipped")
        // Read QR and Text (OCR) hidden: back to one ring.
        var twoHidden = WheelConfig()
        twoHidden[.tools, .image] = WheelSlicePrefs(hidden: ["read-qr", "ocr-txt"])
        shoot(twoHidden, wheel: .tools, kind: .image, as: "settings-wheel-tools-photo-2-hidden-one-ring")
        // The PDF's tools: four page chores pinned to the inner ring, Rename… moved up.
        var pdfPinned = WheelConfig()
        var pdfPrefs = WheelSlicePrefs()
        let pdfIDs = registry.catalog(for: .pdf).map(\.id)
        for id in ["split-pages", "remove-blank", "compress", "ocr-pdf"] { pdfPrefs.setPinned(true, id, in: pdfIDs) }
        if let rename = pdfPrefs.listed(pdfIDs).firstIndex(of: RenameTool.toolID) {
            pdfPrefs.move(pdfIDs, from: [rename], to: 4)
        }
        pdfPinned[.tools, .pdf] = pdfPrefs
        shoot(pdfPinned, wheel: .tools, kind: .pdf, as: "settings-wheel-tools-pdf-4-pinned")
        // "Use my most-used" on the photo formats, from a made-up history: PNG, WebP, JPG, PDF picked most.
        let photoFormats = ConversionEngine.shared.catalog(for: WheelKind.image).map(\.id)
        let uses = ["png": 14, "webp": 9, "jpg": 6, "pdf": 3, "heic": 1]
        let sampleCount = WheelFilter().formats(ConversionEngine.shared.sampleWheel(for: .image), for: [.jpeg]).items.count
        var mostUsed = WheelConfig()
        mostUsed[.formats, .image] = WheelSlicePrefs().usingMostUsed(uses, ids: photoFormats, sliceCount: sampleCount)
        let pinnedCount = mostUsed[.formats, .image].pinned.count
        shoot(mostUsed, wheel: .formats, kind: .image,
              note: pinnedCount > 0 ? "Your \(pinnedCount) most-used pinned to the inner ring, from the history."
                  : "Your \(uses.count) most-used first, from the history.",
              as: "settings-wheel-formats-photo-most-used")
        report.insert("photo tools before Settings: \(photoTools.count), PDF tools: \(pdfTools.count)", at: 0)
        try? (report.joined(separator: "\n") + "\n")
            .write(to: folder.appendingPathComponent("wheel-settings.txt"), atomically: true, encoding: .utf8)
    }

    // MARK: Rename… window (T17s)

    /// A JPEG with this EXIF DateTimeOriginal ("2026:10:12 18:41:07"), for the snapshot's generated photos.
    private static func exifPhoto(_ url: URL, taken: String, hue: CGFloat) throws {
        guard let context = CGContext(data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw ConversionError.encodeFailed("JPEG") }
        context.setFillColor(NSColor(hue: hue, saturation: 0.6, brightness: 0.9, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        let properties: [CFString: Any] = [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: taken]]
        CGImageDestinationAddImage(destination, context.makeImage()!, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ConversionError.encodeFailed("JPEG") }
    }

    /// The Rename… window on generated files in a temp folder (never Jonas's): holiday photos with EXIF dates and a
    /// name that's taken (red, then numbered), find & replace with a regex, case, and a batch from two folders.
    /// `rename-preview.txt` lists each plan; `rename-undo.txt` renames the photos for real (in the temp folder) through
    /// `RenameBatch`, logs the entry into a temp history and undoes it.
    private static func writeRename(to folder: URL) {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("konvert-rename-snapshot-\(UUID().uuidString)")
        let trip = work.appendingPathComponent("Lisbon trip", isDirectory: true)
        let scans = work.appendingPathComponent("Scans", isDirectory: true)
        let done = Done()
        var lines: [String] = []
        func describe(_ name: String, _ plan: RenamePlan) {
            lines.append("== \(name)")
            for row in plan.rows {
                let mark = row.problem.map { "  ✗ \($0.text)" } ?? (row.numbered ? "  (numbered)" : "")
                lines.append("\(row.oldName) → \(row.isChange ? row.newName : "(unchanged)")  [\(row.item.dateSource.rawValue)]\(mark)")
            }
            lines.append(plan.status + (plan.canRename ? " · Rename enabled" : " · Rename disabled"))
        }
        func shoot(_ session: RenameSession, _ name: String) {
            describe(name, session.plan)
            writeHosted(RenameView(session: session), to: folder, as: name)
        }
        Task { @MainActor in
            defer { done.value = true }
            do {
                for dir in [trip, scans] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
                let photos = [("IMG_2043.JPG", "2026:10:12 19:02:44"), ("IMG_2041.JPG", "2026:10:11 09:05:00"),
                              ("IMG_2042.JPG", "2026:10:12 18:41:07"), ("IMG_2044.JPG", "2026:10:13 11:20:31")]
                for (index, (name, taken)) in photos.enumerated() {
                    try exifPhoto(trip.appendingPathComponent(name), taken: taken, hue: CGFloat(index) / 5)
                }
                // Not part of the batch, and the name the second photo wants.
                try exifPhoto(trip.appendingPathComponent("2026-10-12 Lisbon 02.jpg"), taken: "2026:10:12 08:00:00", hue: 0.9)
                for name in ["scan_rechnung_OKT  2026.pdf", "my_HOLIDAY notes.txt", "Meeting_notes_final_FINAL.txt"] {
                    try Data("generated".utf8).write(to: scans.appendingPathComponent(name))
                }
                let photoURLs = photos.map { trip.appendingPathComponent($0.0) }
                var spec = RenameSpec.template("{date:yyyy-MM-dd} Lisbon {n:2}", sort: .date)
                spec.fileExtension = .lowercase
                let session = await RenameSession.load(photoURLs, spec: spec)
                shoot(session, "rename-template-conflict")
                session.spec.numberConflicts = true
                shoot(session, "rename-template-numbered")
                let replace = await RenameSession.load(photoURLs, spec: .replace(#"IMG_(\d+)"#, with: "Lisbon $1", regex: true))
                replace.spec.fileExtension = .change("jpeg")
                shoot(replace, "rename-replace-regex")
                let scanURLs = ["scan_rechnung_OKT  2026.pdf", "my_HOLIDAY notes.txt", "Meeting_notes_final_FINAL.txt"]
                    .map { scans.appendingPathComponent($0) }
                shoot(await RenameSession.load(scanURLs, spec: .changeCase(.title, trimSpaces: true, underscoresToSpaces: true)),
                      "rename-case-title")
                var invalid = RenameSpec.template("{name} {time:HH:mm}")
                invalid.sort = .selection
                shoot(await RenameSession.load(Array(scanURLs.prefix(2)), spec: invalid), "rename-invalid")
                var cross = RenameSpec.template("{folder} {n:3}", sort: .selection)
                cross.fileExtension = .lowercase
                shoot(await RenameSession.load([photoURLs[0], scanURLs[0], photoURLs[1]], spec: cross), "rename-cross-folder")

                // For real, in the temp folder: rename, log, undo.
                var undoLines: [String] = []
                func listing() -> String {
                    ((try? FileManager.default.contentsOfDirectory(atPath: trip.path)) ?? []).sorted().joined(separator: ", ")
                }
                undoLines.append("before:  " + listing())
                let plan = session.plan
                let outcome = RenameBatch.apply(plan.moves)
                let entry = RenameBatch.entry(plan.moves, outcome: outcome)
                undoLines.append("rename:  \(outcome.toast)\(outcome.error.map { " (\($0))" } ?? "")")
                undoLines.append("after:   " + listing())
                let log = HistoryLog(file: work.appendingPathComponent("history.jsonl"))
                let runs = HistoryRun.runs(try await log.append([entry]))
                undoLines.append("history: \(runs.first?.menuTitle(now: Date()) ?? "-") · canUndo \(runs.first?.canUndo ?? false)")
                let report = await HistoryUndo.undo(runs.first?.entries ?? [], trash: RenameSnapshotTrash())
                undoLines.append("undo:    \(report.toast)")
                undoLines.append("after:   " + listing())
                try (undoLines.joined(separator: "\n") + "\n").write(to: folder.appendingPathComponent("rename-undo.txt"),
                                                                     atomically: true, encoding: .utf8)
            } catch {
                lines.append("FAILED: \(error.localizedDescription)")
            }
        }
        let deadline = Date().addingTimeInterval(30)
        while !done.value, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        try? (lines.joined(separator: "\n") + "\n").write(to: folder.appendingPathComponent("rename-preview.txt"),
                                                         atomically: true, encoding: .utf8)
    }

    // MARK: Trim window (T17p)

    @MainActor final class Done { var value = false }

    /// The trim window on generated media (never Jonas's files): a 10 s 720p test pattern with a tone and a 2 s GOP,
    /// and a 20 s voice-memo-like tone. Loaded the way the window loads them (keyframes via ffprobe, filmstrip via
    /// AVAssetImageGenerator, waveform via AVAssetReader); the player is replaced by the frame at the playhead, since
    /// AVPlayerLayer can't be captured off screen. `trim-keys.txt` walks the keys through the same session.
    private static func writeTrim(to folder: URL) {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("konvert-trim-snapshot-\(UUID().uuidString)")
        let clip = work.appendingPathComponent("IMG_2041.mov")
        let memo = work.appendingPathComponent("Voice memo.m4a")
        let done = Done()
        var lines: [String] = []
        Task { @MainActor in
            defer { done.value = true }
            do {
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                try await Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y",
                                               "-f", "lavfi", "-i", "testsrc2=duration=10:size=1280x720:rate=30",
                                               "-f", "lavfi", "-i", "sine=frequency=440:duration=10",
                                               "-c:v", "libx264", "-g", "60", "-keyint_min", "60", "-sc_threshold", "0",
                                               "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", clip.path])
                try await Tools.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y",
                                               "-f", "lavfi", "-i", "sine=frequency=220:duration=20",
                                               "-af", "volume='0.15+0.85*abs(sin(t*1.3))*abs(sin(t*0.31))':eval=frame",
                                               "-c:a", "aac", memo.path])
                let video = try await TrimSession.load(clip, withPlayer: false)
                video.editor.setIn(3.1)
                video.editor.setOut(8.5)
                video.editor.seek(5)
                video.still = await frame(of: clip, at: 5)
                lines.append("video: \(String(format: "%.2f", video.editor.duration)) s, keyframes \(video.editor.keyframes), "
                             + "\(video.thumbnails.count) filmstrip frames")
                writeHosted(TrimView(session: video), to: folder, as: "trim-video-fast")
                lines.append("fast: \(video.editor.modeNote)")
                video.editor.mode = .exact
                writeHosted(TrimView(session: video), to: folder, as: "trim-video-exact")
                lines.append("exact: \(video.editor.modeNote)")

                let audio = try await TrimSession.load(memo, withPlayer: false)
                audio.editor.setIn(2)
                audio.editor.setOut(14.5)
                audio.editor.seek(6)
                lines.append("audio: \(String(format: "%.2f", audio.editor.duration)) s, \(audio.waveform.count) waveform peaks, "
                             + "keyframes \(audio.editor.keyframes.isEmpty ? "none" : "\(audio.editor.keyframes.count)")")
                writeHosted(TrimView(session: audio), to: folder, as: "trim-audio")

                // Keys, as the window's key monitor hands them over (key codes → TrimEditor.Key → the session).
                let keys = TrimSession(url: clip, editor: TrimEditor(duration: video.editor.duration, frameRate: 30,
                                                                     keyframes: video.editor.keyframes), isAudio: false, player: nil)
                var exported: TrimSpec?
                var cancelled = false
                keys.onExport = { exported = $0 }
                keys.onCancel = { cancelled = true }
                let presses: [(String, UInt16, String?, Bool)] = [
                    ("→", 124, nil, false), ("→", 124, nil, false), ("⇧→", 124, nil, true), ("⇧→", 124, nil, true),
                    ("⇧→", 124, nil, true), ("I", 34, "i", false), ("⇧→", 124, nil, true), ("⇧→", 124, nil, true),
                    ("⇧→", 124, nil, true), ("⇧→", 124, nil, true), ("⇧→", 124, nil, true), ("←", 123, nil, false),
                    ("O", 31, "o", false), ("Return", 36, "\r", false), ("Esc", 53, nil, false),
                ]
                lines.append("")
                lines.append("keys (10 s clip, 30 fps, keyframes every 2 s):")
                let untouched = TrimSession(url: clip, editor: TrimEditor(duration: 10, frameRate: 30), isAudio: false, player: nil)
                var exportedUntouched = false
                untouched.onExport = { _ in exportedUntouched = true }
                if let key = TrimEditor.Key(keyCode: 36, characters: "\r", shift: false) { untouched.handle(key) }
                lines.append("Return before any trim → \(exportedUntouched ? "EXPORTED (wrong)" : "beep, nothing exported")")
                for (label, code, characters, shift) in presses {
                    guard let key = TrimEditor.Key(keyCode: code, characters: characters, shift: shift) else {
                        lines.append("\(label) → (ignored)")
                        continue
                    }
                    keys.handle(key)
                    let e = keys.editor
                    lines.append("\(label) → playhead \(TrimEditor.clock(e.playhead)) · in \(TrimEditor.clock(e.inPoint)) · "
                                 + "out \(TrimEditor.clock(e.outPoint))")
                }
                if let exported {
                    lines.append("exported: \(TrimEditor.clock(exported.start))–\(TrimEditor.clock(exported.end)), \(exported.mode.rawValue)"
                                 + " (fast starts at the keyframe \(TrimEditor.clock(keys.editor.exportStart)))")
                }
                lines.append("Esc → \(cancelled ? "window closed (cancel)" : "?")")
                lines.append("output name: \(TrimView.outputName(clip))")

                // The real window and its key monitor: key-down events sent through NSApp, as the keyboard would.
                let controller = TrimWindowController()
                var fromWindow: TrimSpec?
                try await controller.show(clip, offScreen: true) { fromWindow = $0 }
                guard let window = controller.window else { throw ConversionError.encodeFailed("trim window") }
                func send(_ code: UInt16, _ characters: String, shift: Bool = false) {
                    guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [],
                                                       timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                       characters: characters, charactersIgnoringModifiers: characters,
                                                       isARepeat: false, keyCode: code) else { return }
                    NSApp.sendEvent(event)
                }
                let right = String(UnicodeScalar(NSRightArrowFunctionKey)!)
                for _ in 0..<3 { send(124, right, shift: true) }
                send(34, "i")
                for _ in 0..<4 { send(124, right, shift: true) }
                send(124, right)
                send(31, "o")
                let state = controller.session.map {
                    "in \(TrimEditor.clock($0.editor.inPoint)) · out \(TrimEditor.clock($0.editor.outPoint)), player at "
                        + TrimEditor.clock($0.player?.currentTime().seconds ?? -1)
                } ?? "no session"
                send(36, "\r")
                lines.append("")
                lines.append("window (key-down events through NSApp → the window's key monitor):")
                lines.append("⇧→ ×3, I, ⇧→ ×4, →, O → \(state)")
                lines.append("Return → " + (fromWindow.map { "export \(TrimEditor.clock($0.start))–\(TrimEditor.clock($0.end)) \($0.mode.rawValue)" }
                                           ?? "nothing") + ", window \(controller.isOpen ? "STILL OPEN" : "closed")")
            } catch {
                lines.append("FAILED: \(error.localizedDescription)")
            }
        }
        let deadline = Date().addingTimeInterval(60)
        while !done.value, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        try? (lines.joined(separator: "\n") + "\n").write(to: folder.appendingPathComponent("trim-keys.txt"), atomically: true,
                                                           encoding: .utf8)
    }

    /// One frame for the preview, upright.
    private static func frame(of url: URL, at seconds: Double) async -> NSImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        guard let image = try? await generator.image(at: TrimSession.time(seconds)).image else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    // MARK: folder rules (T17o)

    /// The three rules the README suggests, on made-up paths (nothing is read or watched).
    static func sampleRules() -> [FolderRule] {
        let created = Date(timeIntervalSince1970: 1_760_950_000)
        return [
            FolderRule(folder: URL(fileURLWithPath: "/Users/you/Downloads"), filter: RuleFilter(extensions: ["heic", "heif"]),
                       action: .format(.jpg), created: created),
            FolderRule(folder: URL(fileURLWithPath: "/Users/you/Desktop"),
                       filter: RuleFilter(extensions: ["png"], namePattern: "Screenshot*, Bildschirmfoto*"),
                       action: .tool(CompressTool()), original: .trash, created: created),
            FolderRule(folder: URL(fileURLWithPath: "/Users/you/Scans"), filter: RuleFilter(kinds: [.pdfs]),
                       action: .tool(SearchablePDFTool()), output: .subfolder("Searchable"), isEnabled: false, created: created),
        ]
    }

    /// The Slideshow… window (T17x) for three photos and a clip: the defaults, and a square crossfaded Ken Burns GIF.
    /// The names only (nothing is read), so the order is by name.
    /// T17y: the ⇧⌥ wheel of one clip too big for WhatsApp and Mail (every video tool for one file, Fit's three slices
    /// after Speed), armed on WhatsApp and on Fit to size…, its rings as text, and the toasts a fit ends with.
    private static func writeFit(to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let clip = ToolRegistry.shared.tools.filter { $0.applies(to: .video) && $0.minimumSelection <= 1 }.map { $0.label(for: 1) }
        for (name, armed) in [("fit-video-whatsapp-armed", FitTool(.whatsapp).name), ("fit-video-size-armed", FitTool(.custom).name)] {
            let view = wheelView(clip, caption: "Tools · 1 file", unavailable: [:])
            view.simulateHover(clip.firstIndex(of: armed), then: nil)
            write(view, to: folder, as: name)
        }
        let layout = WheelLayout(sliceCount: clip.count)
        let rings = layout.rings.enumerated().map { index, ring in
            "\(layout.rings.count == 1 ? "ring" : index == 0 ? "inner" : "outer") (\(ring.slices.count)): "
                + ring.slices.map { clip[$0] }.joined(separator: ", ")
        }
        try? (["Video tools, one 30 MB clip: \(clip.count) slices, \(layout.rings.count) ring(s)"] + rings).joined(separator: "\n")
            .write(to: folder.appendingPathComponent("fit-wheel.txt"), atomically: true, encoding: .utf8)
        let toasts: [(name: String, text: String, style: ToastStyle, hint: ToastHint?, undo: Bool)] = [
            ("toast-fit-working", "WhatsApp 16 MB… 40 %", .working, .cancel, false),
            ("toast-fit-whatsapp-undo", "IMG_2041 (WhatsApp).mp4 · 14.8 MB ✓ fits", .done, .reveal, true),
            ("toast-fit-mail-undo", "Vertrag (Mail).pdf · 18.9 MB ✓ fits", .done, .reveal, true),
            ("toast-fit-size-undo", "Beach (500 KB).jpg · 496 KB ✓ fits", .done, .reveal, true),
            ("toast-fit-still-over-undo",
             "Concert (WhatsApp).mp4 · 17.2 MB ✗ still over WhatsApp's 16 MB at the lowest quality", .info, .reveal, true),
            ("toast-fit-already-fits", "IMG_2041.jpg already fits WhatsApp's 16 MB (2.4 MB)", .info, nil, false),
            ("toast-fit-not-a-size", "“ten” isn't a size. Try 10 MB or 500 KB", .failed, nil, false),
        ]
        for toast in toasts {
            writeToast(ToastView(text: toast.text, style: toast.style, hint: toast.hint, showsUndo: toast.undo),
                       to: folder, as: toast.name)
        }
    }

    // MARK: wheels as they ship

    /// `wheel-shipped.txt`: per kind, the whole formats catalog (hidden ones in brackets) and the sample file's wheel
    /// under `WheelConfig.essentials`; PNGs of those wheels, a few in states (armed, waiting, greyed, click mode), and
    /// one with everything shown (two rings).
    private static func writeShippedWheels(to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let engine = ConversionEngine.shared
        let filter = WheelFilter(config: .essentials)
        var lines: [String] = []
        for kind in WheelKind.allCases {
            let hidden = WheelConfig.essentials[.formats, kind].hidden
            let catalog = engine.catalog(for: kind).map { hidden.contains($0.id) ? "[\($0.name)]" : $0.name }
            let wheel = filter.formats(engine.sampleWheel(for: kind), for: [kind.sampleType]).items.map(\.name)
            lines.append("\(kind.rawValue): catalog \(catalog.joined(separator: ", "))")
            lines.append("  \(kind.sampleTitle) wheel (\(wheel.count)): \(wheel.joined(separator: ", "))")
            let view = wheelView(wheel, caption: "1 file", unavailable: [:])
            view.simulateHover(0)
            write(view, to: folder, as: "shipped-\(kind.rawValue)")
        }
        // The hover tick, as a file to listen to, and whether AppKit plays it.
        let tone = WheelSound.tone()
        try? tone.write(to: folder.appendingPathComponent("wheel-tick.wav"))
        lines.append("tick: \(tone.count) bytes, NSSound \(NSSound(data: tone).map { String(format: "%.3f s", $0.duration) } ?? "can't read it")")
        try? (lines.joined(separator: "\n") + "\n")
            .write(to: folder.appendingPathComponent("wheel-shipped.txt"), atomically: true, encoding: .utf8)
        let photo = filter.formats(engine.sampleWheel(for: .image), for: [.jpeg]).items.map(\.name)
        let pending = wheelView(photo, caption: "1 file", unavailable: [:])
        pending.simulateHover(0, then: 1)
        write(pending, to: folder, as: "state-photo-waiting")
        // The live wheel's blur is shaped by this mask; it must line up with the tiles above (upright, same size).
        if let mask = pending.glassMask(), let tiff = mask.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
            try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("glass-mask-photo.png"))
        }
        let video = filter.formats(engine.sampleWheel(for: .video), for: [.quickTimeMovie]).items.map(\.name)
        let silent = Dictionary(uniqueKeysWithValues: video.indices.filter { ["MP3", "M4A", "WAV"].contains(video[$0]) }
            .map { ($0, "no audio track") })
        let greyed = wheelView(video, caption: "1 file", unavailable: silent)
        greyed.simulateHover(silent.keys.min())
        write(greyed, to: folder, as: "state-silent-video-greyed")
        let click = wheelView(photo, caption: "1 file", unavailable: [:], clickMode: true)
        click.simulateClickMode(hovering: 1)
        write(click, to: folder, as: "state-photo-click-mode")
        let everything = WheelFilter().formats(engine.sampleWheel(for: .image), for: [.jpeg]).items.map(\.name)
        let all = wheelView(everything, caption: "1 file", unavailable: [:])
        all.simulateHover(everything.count - 1)
        write(all, to: folder, as: "state-photo-everything-two-rings")
        let tools = ToolRegistry.shared.tools(forTypes: [.pdf]).map { $0.label(for: 1) }
        let pdfTools = wheelView(tools, caption: "Tools · 1 file", unavailable: [:])
        pdfTools.simulateHover(2)
        write(pdfTools, to: folder, as: "state-pdf-tools-two-rings")
    }

    /// A desktop stand-in: a bright gradient, blobs and text, so the blur and the tint show.
    private final class Backdrop: NSView {
        override func draw(_ dirtyRect: NSRect) {
            NSGradient(colors: [.systemTeal, .systemPurple, .systemPink, .systemOrange])?.draw(in: bounds, angle: -35)
            for (x, y, r, color) in [(0.25, 0.7, 70.0, NSColor.white), (0.7, 0.3, 90.0, .systemYellow), (0.8, 0.8, 50.0, .black)] {
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: bounds.width * x - r, y: bounds.height * y - r, width: 2 * r, height: 2 * r)).fill()
            }
            let text = NSAttributedString(string: "Desktop text behind the wheel · Quarterly report.pdf",
                                          attributes: [.font: NSFont.systemFont(ofSize: 22, weight: .bold),
                                                       .foregroundColor: NSColor.black])
            for row in 0..<6 { text.draw(at: NSPoint(x: 20, y: 40 + CGFloat(row) * 80)) }
        }
    }

    /// The window server's blur can't be captured without screen-recording permission (a capture of Konvert's own
    /// windows shows the material's flat fallback grey), so this approximates it: the backdrop blurred and more saturated, a material tint, masked
    /// by `glassMask`, then the real `WheelView` (glass) on top. glass-*.png; for judging the tiles' tints, not the
    /// material itself.
    private static func writeSimulatedGlass(_ labels: [String], hovering: Int, material tint: NSColor, to folder: URL,
                                            as name: String) {
        let side: CGFloat = 520
        let backdrop = Backdrop(frame: NSRect(x: 0, y: 0, width: side, height: side))
        backdrop.appearance = NSAppearance(named: .darkAqua)
        let wheel = WheelView(frame: .zero)
        wheel.appearance = NSAppearance(named: .darkAqua)
        wheel.glass = true
        wheel.configure(labels: labels, caption: "1 file", clickMode: true)
        wheel.simulateClickMode(hovering: hovering)
        let diameter = wheel.layout.diameter
        wheel.frame = NSRect(x: 0, y: 0, width: diameter, height: diameter)
        guard let back = backdrop.bitmapImageRepForCachingDisplay(in: backdrop.bounds),
              let front = wheel.bitmapImageRepForCachingDisplay(in: wheel.bounds),
              let maskImage = wheel.glassMask()?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return }
        backdrop.cacheDisplay(in: backdrop.bounds, to: back)
        wheel.cacheDisplay(in: wheel.bounds, to: front)
        guard let backImage = CIImage(bitmapImageRep: back), let frontImage = CIImage(bitmapImageRep: front) else { return }
        let scale = backImage.extent.width / side
        let offset = CGAffineTransform(translationX: (side - diameter) / 2 * scale, y: (side - diameter) / 2 * scale)
        let mask = CIImage(cgImage: maskImage)
            .transformed(by: CGAffineTransform(scaleX: diameter * scale / CGFloat(maskImage.width),
                                               y: diameter * scale / CGFloat(maskImage.height)).concatenating(offset))
        let frosted = backImage.clampedToExtent().applyingGaussianBlur(sigma: 22 * Double(scale))
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.6])
            .cropped(to: backImage.extent)
        let tinted = CIImage(color: CIColor(color: tint) ?? .black).cropped(to: backImage.extent).composited(over: frosted)
        let glass = tinted.applyingFilter("CIBlendWithAlphaMask", parameters: [kCIInputBackgroundImageKey: backImage,
                                                                                 kCIInputMaskImageKey: mask])
        let result = frontImage.transformed(by: offset).composited(over: glass)
        guard let cg = CIContext().createCGImage(result, from: backImage.extent) else { return }
        try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?
            .write(to: folder.appendingPathComponent("glass-\(name).png"))
    }

    private static func writeGlass(to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let photo = WheelFilter(config: .essentials).formats(ConversionEngine.shared.sampleWheel(for: .image), for: [.jpeg])
            .items.map(\.name)
        let tools = ToolRegistry.shared.tools(forTypes: [.pdf]).map { $0.label(for: 1) }
        // A rough stand-in for the HUD material: a grey veil over the blurred, more saturated desktop.
        let veil = NSColor(calibratedWhite: 0.16, alpha: 0.55)
        writeSimulatedGlass(photo, hovering: 1, material: veil, to: folder, as: "photo")
        writeSimulatedGlass(tools, hovering: 8, material: veil, to: folder, as: "pdf-tools")
    }

    private static func writeSlideshow(to folder: URL) {
        let trip = URL(fileURLWithPath: "/tmp/Lisbon trip", isDirectory: true)
        let urls = ["IMG_2043.JPG", "IMG_2041.HEIC", "IMG_2042.HEIC", "IMG_2044.MOV"].map { trip.appendingPathComponent($0) }
        writeHosted(SlideshowView(session: SlideshowSession(urls: urls, spec: .default)), to: folder, as: "slideshow-default")
        let gif = SlideshowSpec(seconds: 2, transition: .crossfade, kenBurns: true, size: .square, output: .gif)
        writeHosted(SlideshowView(session: SlideshowSession(urls: urls, spec: gif)), to: folder, as: "slideshow-gif-square")
    }

    private static func writeHosted(_ view: some View, to folder: URL, as name: String) {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        write(host, to: folder, as: name)
    }

    /// Settings → Rules (empty, three rules, waiting on the battery), the editor, the menu-bar line and the toasts.
    private static func writeRules(to folder: URL) {
        let rules = sampleRules()
        let counts = [rules[0].id: 12, rules[1].id: 3, rules[2].id: 0]
        writeHosted(RulesSettingsView(rules: .preview([])), to: folder, as: "settings-rules-empty")
        writeHosted(RulesSettingsView(rules: .preview(rules, existing: counts)), to: folder, as: "settings-rules-three")
        writeHosted(RulesSettingsView(rules: .preview(rules, existing: counts, powerPause: "on battery at 15 %")),
                    to: folder, as: "settings-rules-waiting-battery")
        writeHosted(RuleEditor(draft: RuleDraft(rules[0], isNew: true), onSave: { _ in }, onCancel: {}), to: folder,
                    as: "rule-editor-new-heic-jpg")
        writeHosted(RuleEditor(draft: RuleDraft(rules[1], isNew: false), onSave: { _ in }, onCancel: {}), to: folder,
                    as: "rule-editor-screenshots-trash")
        writeHosted(RuleEditor(draft: RuleDraft(nil, isNew: true), onSave: { _ in }, onCancel: {}), to: folder,
                    as: "rule-editor-blank")
        // T17s: a Rename rule (scans → "Scan {date} {n:2}"): the template and an example instead of output/afterwards.
        let renameRule = FolderRule(folder: URL(fileURLWithPath: "/Users/you/Scans"), filter: RuleFilter(kinds: [.pdfs], namePattern: "scan*"),
                                    action: RuleActions.rename, created: rules[0].created, renameTemplate: "Scan {date} {n:2}")
        writeHosted(RuleEditor(draft: RuleDraft(renameRule, isNew: false), onSave: { _ in }, onCancel: {}), to: folder,
                    as: "rule-editor-rename")

        let states: [(name: String, title: String)] = [
            ("menu-rules-active", RulesMenu.title(active: 2, pausedByUser: false, powerPause: nil)),
            ("menu-rules-paused", RulesMenu.title(active: 2, pausedByUser: true, powerPause: nil)),
            ("menu-rules-waiting", RulesMenu.title(active: 2, pausedByUser: false, powerPause: "on battery at 15 %")),
        ]
        var report = ["Menu-bar line (shown only while a rule exists; a click toggles Pause all):"]
        for state in states {
            report.append("  \(state.title)")
            let rows: [MenuDrawing.Row] = [
                .init("Enabled", checked: true), .init("Hold ⇧ while dragging files", enabled: false),
                .init("Hold ⇧⌥ for tools", enabled: false), .separator,
                .init(state.title, highlighted: true), .separator,
                .init(RecentMenu.title, submenu: true), .separator,
                .init("Settings…", shortcut: "⌘,"), .init("Quit Konvert", shortcut: "⌘Q"),
            ]
            let drawing = MenuDrawing(rows: rows, width: 400)
                .padding(12)
                .background(Color(nsColor: .darkGray))
            writeHosted(drawing, to: folder, as: state.name)
        }

        // The toasts of rule runs, built by RuleRun.toast from real results (the files don't exist).
        let downloads = rules[0]
        let photos = (2041...2043).map { URL(fileURLWithPath: "/Users/you/Downloads/IMG_\($0).HEIC") }
        let jpgs = photos.map { $0.deletingPathExtension().appendingPathExtension("jpg") }
        let batch = BatchResult(outputs: jpgs, items: zip(photos, jpgs).map { BatchItem(inputs: [$0], outputs: [$1], status: .ok) })
        let done = RuleRun(rule: downloads, inputs: photos, result: batch, entries: [], trashed: [], trashError: nil)
        let shots = (1...2).map { URL(fileURLWithPath: "/Users/you/Desktop/Screenshot 2026-10-20 at 09.4\($0).12.png") }
        let compressed = shots.map { URL(fileURLWithPath: $0.deletingPathExtension().path + " (compressed).png") }
        let trashed = RuleRun(rule: rules[1], inputs: shots, result: BatchResult(
            outputs: compressed, items: zip(shots, compressed).map { BatchItem(inputs: [$0], outputs: [$1], status: .ok) }),
            entries: [], trashed: shots, trashError: nil)
        let broken = URL(fileURLWithPath: "/Users/you/Downloads/IMG_2044.HEIC")
        let failed = RuleRun(rule: downloads, inputs: photos + [broken], result: BatchResult(
            outputs: jpgs, errors: ["Couldn't read IMG_2044.HEIC"],
            items: zip(photos, jpgs).map { BatchItem(inputs: [$0], outputs: [$1], status: .ok) }
                + [BatchItem(inputs: [broken], status: .failed("Couldn't read IMG_2044.HEIC"))]),
            entries: [], trashed: [], trashError: nil)
        let toasts: [(name: String, text: String, style: ToastStyle, hint: ToastHint?, undo: Bool)] = [
            ("toast-rule-working", "Downloads rule: converting 3 files to JPG… 40 %", .working, .clickToCancel, false),
            ("toast-rule-done-undo", done.toast ?? "", .done, .reveal, true),
            ("toast-rule-originals-trashed-undo", trashed.toast ?? "", .done, .reveal, true),
            ("toast-rule-partly-failed-undo", failed.toast ?? "", .failed, nil, true),
        ]
        report.append("Toasts:")
        for toast in toasts {
            report.append("  \(toast.name): \(toast.text)")
            writeToast(ToastView(text: toast.text, style: toast.style, hint: toast.hint, showsUndo: toast.undo,
                                 showsUndoKey: false), to: folder, as: toast.name)
        }
        report.append("  (Undo is a button only: no ⌘Z hot key for a toast nobody asked for)")
        report.append("Rules (sample):")
        for rule in rules { report.append("  \(rule.title) · \(rule.detail)") }
        try? (report.joined(separator: "\n") + "\n").write(to: folder.appendingPathComponent("rules.txt"), atomically: true,
                                                            encoding: .utf8)
    }
}

/// A drawn NSMenu (rows of 22 pt, separators of 11 pt) for the snapshot.
private struct MenuDrawing: View {
    struct Row: Identifiable {
        let id = UUID()
        var title: String
        var enabled = true
        var highlighted = false
        var submenu = false
        var checked = false
        var shortcut: String?
        var isSeparator = false

        init(_ title: String, enabled: Bool = true, highlighted: Bool = false, submenu: Bool = false, checked: Bool = false,
             shortcut: String? = nil) {
            self.title = title
            self.enabled = enabled
            self.highlighted = highlighted
            self.submenu = submenu
            self.checked = checked
            self.shortcut = shortcut
        }

        static var separator: Row {
            var row = Row("")
            row.isSeparator = true
            return row
        }
    }

    static let rowHeight: CGFloat = 22
    static let separatorHeight: CGFloat = 11
    static let inset: CGFloat = 5

    let rows: [Row]
    let width: CGFloat

    /// The y of a row's top inside the menu.
    static func top(of index: Int, in rows: [Row]) -> CGFloat {
        inset + rows.prefix(index).reduce(0) { $0 + ($1.isSeparator ? separatorHeight : rowHeight) }
    }

    static func height(of rows: [Row]) -> CGFloat { top(of: rows.count, in: rows) + inset }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                if row.isSeparator {
                    Rectangle().fill(Color.primary.opacity(0.15)).frame(height: 1)
                        .padding(.horizontal, 10).frame(height: Self.separatorHeight)
                } else {
                    HStack(spacing: 0) {
                        Text(row.checked ? "✓" : "").frame(width: 20)
                        Text(row.title).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 12)
                        if let shortcut = row.shortcut {
                            Text(shortcut).foregroundStyle(row.highlighted ? Color.white : Color.secondary)
                        }
                        if row.submenu {
                            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                        }
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(row.highlighted ? Color.white : row.enabled ? Color.primary : Color.primary.opacity(0.35))
                    .padding(.horizontal, 6)
                    .frame(height: Self.rowHeight)
                    .background(row.highlighted ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                    .padding(.horizontal, Self.inset)
                }
            }
        }
        .padding(.vertical, Self.inset)
        .frame(width: width, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.2)))
        .shadow(radius: 6)
    }
}

/// Undo of a rename never reaches the Trash; this one says so if it ever did.
private struct RenameSnapshotTrash: TrashCan {
    func recycle(_ urls: [URL]) async -> TrashResult {
        TrashResult(moved: [:], error: "the rename snapshot never trashes anything")
    }
}

private extension View {
    /// Hosted views draw on a transparent window: give the snapshot the window's own background.
    var windowBackground: some View { background(Color(nsColor: .windowBackgroundColor)) }
}
