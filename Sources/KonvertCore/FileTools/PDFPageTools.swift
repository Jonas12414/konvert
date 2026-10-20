import CoreGraphics
import Foundation
import PDFKit

// T17q: the everyday PDF page chores, PDFKit/CoreGraphics only. Like every PDF tool they run in the `konvert-cli tool
// --json` child (`ToolRegistry.runIsolated`), so a hostile file can hang or crash only the child.

/// Shared plumbing of the PDF page tools.
enum PDFPages {
    /// Opens a PDF a page tool can change: readable and not locked.
    static func open(_ url: URL) throws -> PDFDocument {
        let name = url.lastPathComponent
        guard let document = PDFDocument(url: url) else { throw ConversionError.unreadable(name) }
        guard !document.isLocked else { throw ConversionError.unsupported("password-protected \(name)") }
        return document
    }

    static func write(_ document: PDFDocument, to url: URL) throws {
        guard document.write(to: url) else { throw ConversionError.encodeFailed("PDF") }
    }

    /// Page `number` (1-based) zero-padded to the page count, at least two digits: "01" … "12", "001" … "120". Finder
    /// sorts them in page order either way.
    static func number(_ number: Int, of count: Int) -> String {
        let digits = max(2, String(count).count)
        let text = String(number)
        return String(repeating: "0", count: max(0, digits - text.count)) + text
    }

    /// For tools that only make sense with two or more pages.
    static func requireSeveralPages(_ document: PDFDocument, _ url: URL) throws {
        guard document.pageCount > 1 else {
            throw ConversionError.nothingToGain("\(url.lastPathComponent) has only \(document.pageCount == 1 ? "one page" : "no pages")")
        }
    }
}

/// "Split pages": one PDF per page in a folder `<name> pages/`, named `<name> p01.pdf` … Each page keeps its
/// annotations, links and rotation; the document's info (title, author) is copied to every part.
public struct SplitPagesTool: Tool {
    public let id = "split-pages"
    public let name = "Split pages"
    /// The result is a folder: "<name> pages".
    public let nameSuffix = " pages"

    public init() {}

    public func applies(to input: ToolInput) -> Bool { input == .pdf }

    public func run(_ request: ToolRequest) async throws -> ToolOutcome {
        let document = try PDFPages.open(request.input)
        try PDFPages.requireSeveralPages(document, request.input)
        let count = document.pageCount
        let base = request.input.deletingPathExtension().lastPathComponent
        let folder = request.workDirectory.appendingPathComponent("pages", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for index in 0..<count {
            try Task.checkCancellation()
            // A copy: inserting the page itself would take it out of `document`.
            guard let page = document.page(at: index)?.copy() as? PDFPage else {
                throw ConversionError.unreadable("page \(index + 1) of \(request.input.lastPathComponent)")
            }
            let single = PDFDocument()
            single.documentAttributes = document.documentAttributes
            single.insert(page, at: 0)
            let file = folder.appendingPathComponent("\(base) p\(PDFPages.number(index + 1, of: count))")
                .appendingPathExtension("pdf")
            try PDFPages.write(single, to: file)
            request.options.progress?(Double(index + 1) / Double(count))
        }
        return .file(folder)
    }
}

/// "Reverse pages": last page first, for scanners that feed back to front. `<name> (reversed).pdf`.
public struct ReversePagesTool: Tool {
    public let id = "reverse-pages"
    public let name = "Reverse pages"
    public let nameSuffix = " (reversed)"

    public init() {}

    public func applies(to input: ToolInput) -> Bool { input == .pdf }

    public func run(_ request: ToolRequest) async throws -> ToolOutcome {
        let document = try PDFPages.open(request.input)
        try PDFPages.requireSeveralPages(document, request.input)
        let count = document.pageCount
        for index in 0..<(count / 2) {
            document.exchangePage(at: index, withPageAt: count - 1 - index)
        }
        try PDFPages.write(document, to: request.output)
        return .file(request.output)
    }
}

/// "Remove blank pages": drops the pages `BlankPage` calls blank (the empty backs of a duplex scan) and says how many in
/// the toast. `<name> (no blanks).pdf`. A PDF with no blank page, or only blank pages, is left alone ("nothing to gain").
public struct RemoveBlankPagesTool: Tool {
    public let id = "remove-blank"
    public let name = "Remove blank pages"
    public let nameSuffix = " (no blanks)"

    public init() {}

    public func applies(to input: ToolInput) -> Bool { input == .pdf }

    public func run(_ request: ToolRequest) async throws -> ToolOutcome {
        let document = try PDFPages.open(request.input)
        let name = request.input.lastPathComponent
        let count = document.pageCount
        var blanks: [Int] = []
        for index in 0..<count {
            try Task.checkCancellation()
            if let page = document.page(at: index), BlankPage.isBlank(page) { blanks.append(index) }
            request.options.progress?(Double(index + 1) / Double(count))
        }
        guard !blanks.isEmpty else { throw ConversionError.nothingToGain("No blank pages in \(name)") }
        guard blanks.count < count else {
            throw ConversionError.nothingToGain("Every page of \(name) looks blank; left it as it is")
        }
        for index in blanks.reversed() { document.removePage(at: index) }
        try PDFPages.write(document, to: request.output)
        return .noted(request.output, "removed \(blanks.count) of \(count) pages")
    }
}

/// When a page counts as blank: no text layer, no annotation, and its 72 dpi rendering is at least 99.5 % one colour
/// (the background: per-channel median, so coloured paper works too). "One colour" allows `tolerance` per channel
/// for paper grain and scanner noise.
/// On top of the share, the anti-false-positive check: no 12 × 12 px tile (about 4 mm) away from the page's edges has
/// more than `tileInkShare` of its pixels off the background. Ink clusters (a line of faint text, a signature, a page
/// number) fail it even when they're far less than 0.5 % of the page; noise and dust specks are spread out and pass.
/// The edges are left out of the tile check: duplex scans often have a shadow line along one side.
enum BlankPage {
    static let dpi: CGFloat = 72
    static let uniformShare = 0.995
    /// Per channel, of 255. Light grey text (#C8C8C8 on white: 55) is ink; scanner grain on white is a few levels.
    static let tolerance = 24
    static let tile = 12
    /// 12 of a tile's 144 pixels.
    static let tileInkShare = 0.08
    /// Share of the width/height at each edge the tile check skips.
    static let edgeMargin = 0.03

    static func isBlank(_ page: PDFPage) -> Bool {
        if let text = page.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        // Links and popups draw nothing; anything else (a highlight, ink, a stamp, a form field) is content.
        if page.annotations.contains(where: { !["Link", "Popup"].contains($0.type ?? "") }) { return false }
        guard let image = try? PDFConverter.renderImage(page, dpi: dpi), let bitmap = try? RGBABitmap(image) else { return false }
        return isBlank(bitmap)
    }

    /// The pixel test alone (the rendering is opaque: drawn on white).
    static func isBlank(_ bitmap: RGBABitmap) -> Bool {
        let ink = measure(bitmap)
        return ink.share <= 1 - uniformShare && !ink.cluster
    }

    /// Share of the pixels off the background, and whether some tile away from the edges holds an ink cluster.
    static func measure(_ bitmap: RGBABitmap) -> (share: Double, cluster: Bool) {
        let width = bitmap.width, height = bitmap.height
        guard width > 0, height > 0 else { return (0, false) }
        return bitmap.pixels.withUnsafeBufferPointer { p -> (share: Double, cluster: Bool) in
            // Background = per-channel median, from histograms (no sort: 0.5 MP per A4 page).
            var histogram = [Int](repeating: 0, count: 3 * 256)
            histogram.withUnsafeMutableBufferPointer { h in
                for i in stride(from: 0, to: width * height * 4, by: 4) {
                    h[Int(p[i])] += 1
                    h[256 + Int(p[i + 1])] += 1
                    h[512 + Int(p[i + 2])] += 1
                }
            }
            let half = width * height / 2
            let background = (0..<3).map { channel -> Int in
                var seen = 0
                for value in 0..<256 {
                    seen += histogram[channel * 256 + value]
                    if seen > half { return value }
                }
                return 255
            }
            // Ink = off the background by more than `tolerance` in any channel. A summed-area table of it makes each
            // tile's count four lookups.
            let columns = width + 1
            let (b0, b1, b2) = (background[0], background[1], background[2])
            var sums = [Int](repeating: 0, count: columns * (height + 1))
            sums.withUnsafeMutableBufferPointer { s in
                for y in 0..<height {
                    var row = 0
                    for x in 0..<width {
                        let i = (y * width + x) * 4
                        let off = abs(Int(p[i]) - b0) > tolerance || abs(Int(p[i + 1]) - b1) > tolerance
                            || abs(Int(p[i + 2]) - b2) > tolerance
                        if off { row += 1 }
                        s[(y + 1) * columns + x + 1] = s[y * columns + x + 1] + row
                    }
                }
            }
            func ink(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Int {
                sums[y1 * columns + x1] - sums[y0 * columns + x1] - sums[y1 * columns + x0] + sums[y0 * columns + x0]
            }
            let share = Double(ink(0, 0, width, height)) / Double(width * height)
            guard share > 0 else { return (0, false) }

            let x0 = Int(Double(width) * edgeMargin), x1 = width - x0
            let y0 = Int(Double(height) * edgeMargin), y1 = height - y0
            let limit = Int(Double(tile * tile) * tileInkShare)
            // Half-tile steps, so a cluster on a tile corner isn't split four ways.
            for ty in stride(from: y0, to: y1, by: tile / 2) {
                for tx in stride(from: x0, to: x1, by: tile / 2)
                where ink(tx, ty, min(tx + tile, x1), min(ty + tile, y1)) >= limit {
                    return (share, true)
                }
            }
            return (share, false)
        }
    }
}
