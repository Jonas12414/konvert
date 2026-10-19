import AppKit
import KonvertCore

import SwiftUI

/// Dev aid: `KONVERT_UI_SNAPSHOT=<folder> build/Konvert.app/Contents/MacOS/Konvert` draws a few wheels and toasts into
/// PNGs and quits, to check the drawing (two rings, greyed-out and armed slices, toast hints) without the gesture.
@MainActor
enum UISnapshot {
    static func render(into folder: URL) {
        let images = ["JPG", "PNG", "HEIC", "WebP", "PDF", "TIFF", "GIF", "ICO", "ICNS", "BMP"]
        let cases: [(name: String, labels: [String], caption: String, unavailable: [Int: String], hover: Int?, pending: Int?)] = [
            ("1-image-10-slices-jpg-armed", images, "1 file", [:], 0, nil),
            ("2-promise-11-slices-two-rings", images.prefix(6) + ["JPEG 2000"] + images.suffix(4), "1 file", [:], 6, nil),
            ("3-silent-video-hovering-mp3", ["MOV", "GIF", "MP3", "M4A", "WAV"], "1 file",
             [2: "no audio track", 3: "no audio track", 4: "no audio track"], 2, nil),
            ("4-slip-png-pending-jpg-armed", images, "1 file", [:], 0, 1),
            ("5-tools", ["Compress", "Resize 50 %", "Max 2048 px", "Max 1080 px", "Rotate right", "Strip metadata", "Read QR"],
             "Tools · 1 file", [:], nil, nil),
            ("6-twenty-slices", images + ["JPEG 2000", "1 PDF", "DOCX", "RTF", "ODT", "TXT", "HTML", "MP4", "MOV", "CSV"],
             "3 files", [:], 13, nil),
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
