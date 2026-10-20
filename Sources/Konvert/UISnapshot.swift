import AppKit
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
                                  clickMode: Bool = false) -> WheelView {
        let side = WheelLayout(sliceCount: labels.count).diameter
        let view = WheelView(frame: NSRect(x: 0, y: 0, width: side, height: side))
        view.appearance = NSAppearance(named: .darkAqua)
        view.configure(labels: labels, caption: caption, clickMode: clickMode)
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

    static func render(into folder: URL) {
        let images = ["JPG", "PNG", "HEIC", "WebP", "PDF", "TIFF", "GIF", "ICO", "ICNS", "BMP"]
        let photoTools = ToolRegistry.shared.tools(forTypes: [.jpeg]).map(\.name)
        let pdfTools = ToolRegistry.shared.tools(forTypes: [.pdf]).map(\.name)
        let pngTools = ToolRegistry.shared.tools(forTypes: [.png]).map(\.name)
        let tiffTools = ToolRegistry.shared.tools(forTypes: [.tiff]).map(\.name)
        let video = realWheel("mov")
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
        ]
        for toast in toasts {
            let host = NSHostingView(rootView: ToastView(text: toast.text, style: toast.style, hint: toast.hint))
            let size = host.fittingSize
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            window.backgroundColor = .darkGray
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(toast.name).png"))
        }
        // Settings with the "Ways in" section (reads the current preferences, changes nothing).
        let settings = NSHostingView(rootView: SettingsView())
        let settingsWindow = NSWindow(contentRect: NSRect(origin: .zero, size: settings.fittingSize), styleMask: .borderless,
                                      backing: .buffered, defer: false)
        settingsWindow.appearance = NSAppearance(named: .darkAqua)
        settingsWindow.contentView = settings
        settings.layoutSubtreeIfNeeded()
        write(settings, to: folder, as: "settings-ways-in")
    }
}
