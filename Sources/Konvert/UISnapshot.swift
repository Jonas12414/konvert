import AppKit
import KonvertCore

import SwiftUI
import UniformTypeIdentifiers

/// Dev aid: `KONVERT_UI_SNAPSHOT=<folder> build/Konvert.app/Contents/MacOS/Konvert` draws a few wheels and toasts into
/// PNGs and quits, to check the drawing (two rings, greyed-out and armed slices, toast hints) without the gesture.
@MainActor
enum UISnapshot {
    /// The ⇧ wheel's labels for one dragged file with this extension (nil = a folder), as the app builds them.
    static func realWheel(_ fileExtension: String?) -> [String] {
        let type = fileExtension.flatMap { UTType(filenameExtension: $0) } ?? .folder
        let engine = ConversionEngine.shared
        let formats = engine.formats(for: type) + engine.packFormats(forTypes: [type])
        return WheelFilter().visible(formats, for: [type]).map(\.name)
    }

    static func render(into folder: URL) {
        let images = ["JPG", "PNG", "HEIC", "WebP", "PDF", "TIFF", "GIF", "ICO", "ICNS", "BMP"]
        let photoTools = ToolRegistry.shared.tools(forTypes: [.jpeg]).map(\.name)
        let pdfTools = ToolRegistry.shared.tools(forTypes: [.pdf]).map(\.name)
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
            ("12-photo-one-ring", realWheel("jpg"), "1 file", [:], nil, nil),
        ]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for item in cases {
            let side = WheelLayout(sliceCount: item.labels.count).diameter
            let view = WheelView(frame: NSRect(x: 0, y: 0, width: side, height: side))
            view.appearance = NSAppearance(named: .darkAqua)
            view.configure(labels: item.labels, caption: item.caption)
            view.setUnavailable(item.unavailable)
            view.simulateHover(item.hover, then: item.pending)
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(item.name).png"))
        }
        let toasts: [(name: String, text: String, style: ToastStyle, hint: ToastHint?)] = [
            ("toast-working", "Converting to MP4… 34 %", .working, .cancel),
            ("toast-done", "IMG_0042.jpg · 2.4 MB", .done, .reveal),
            ("toast-cancelled", "Cancelled · 2 done", .info, .reveal),
            ("toast-too-quick", "Too quick: rest on a slice for a moment, then let go", .info, nil),
            ("toast-ocr-progress", "Searchable PDF… 40 %", .working, .cancel),
            ("toast-copied-text", CopiedText.toast(["Stadtwerke Süd GmbH\nKundenservice\n" + String(repeating: "x", count: 1200)],
                                                   toolID: CopyTextTool.toolID), .done, nil),
            ("toast-no-text", "No text found in IMG_0042.jpg", .info, nil),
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
    }
}
