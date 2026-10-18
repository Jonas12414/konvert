import AppKit

struct PageLayout {
    var paperSize: CGSize
    var margins: NSEdgeInsets

    static let a4 = CGSize(width: 595.28, height: 841.89)
    static let letter = CGSize(width: 612, height: 792)
    static var localPaper: CGSize { Locale.current.measurementSystem == .us ? letter : a4 }

    /// Prose: ~2.25 cm margins.
    static var standard: PageLayout { PageLayout(paperSize: localPaper, margins: NSEdgeInsets(top: 64, left: 64, bottom: 64, right: 64)) }
    /// Code, logs, data: more columns per page.
    static var compact: PageLayout { PageLayout(paperSize: localPaper, margins: NSEdgeInsets(top: 44, left: 44, bottom: 44, right: 44)) }

    init(paperSize: CGSize, margins: NSEdgeInsets) {
        self.paperSize = paperSize
        self.margins = margins
    }

    /// Paper size and margins from a Word/RTF/ODT file, falling back to `standard` for anything missing or absurd.
    init(documentAttributes attributes: [NSAttributedString.DocumentAttributeKey: Any]?) {
        self = .standard
        guard let attributes else { return }
        if let size = (attributes[.paperSize] as? NSValue)?.sizeValue, size.width >= 144, size.height >= 144 {
            paperSize = size
        }
        func margin(_ key: NSAttributedString.DocumentAttributeKey) -> CGFloat? {
            guard let value = (attributes[key] as? NSNumber)?.doubleValue, value >= 0, value <= 216 else { return nil }
            return CGFloat(value)
        }
        margins.top = margin(.topMargin) ?? margins.top
        margins.left = margin(.leftMargin) ?? margins.left
        margins.bottom = margin(.bottomMargin) ?? margins.bottom
        margins.right = margin(.rightMargin) ?? margins.right
    }

    func apply(to attributes: inout [NSAttributedString.DocumentAttributeKey: Any]) {
        attributes[.paperSize] = NSValue(size: paperSize)
        attributes[.topMargin] = margins.top
        attributes[.leftMargin] = margins.left
        attributes[.bottomMargin] = margins.bottom
        attributes[.rightMargin] = margins.right
    }
}

/// Lays an attributed string out page by page with TextKit 1 (one text container per page,
/// so tables, text blocks and form-feed page breaks work) and draws it into a PDF.
enum PagedText {
    static let maxPages = 5000

    /// Plain text is laid out in windows of about this many characters (one text storage each), because
    /// TextKit 1 layout cost is superlinear in the size of a single storage (a 10 MB CSV took > 60 s).
    static let chunkCharacters = 120_000

    /// `chunked`: only for text without text blocks/tables (plain text), where the string can be cut at
    /// paragraph boundaries. Output matches the one-storage path; pages simply continue across windows.
    static func renderPDF(_ text: NSAttributedString, layout: PageLayout, title: String, chunked: Bool = false,
                          to url: URL) throws {
        let prepared = paginationSafe(printReady(text))
        let content = CGSize(width: layout.paperSize.width - layout.margins.left - layout.margins.right,
                             height: layout.paperSize.height - layout.margins.top - layout.margins.bottom)
        guard content.width > 72, content.height > 72 else { throw ConversionError.encodeFailed("PDF (page too small)") }

        var mediaBox = CGRect(origin: .zero, size: layout.paperSize)
        let info = [kCGPDFContextTitle: title, kCGPDFContextCreator: "Konvert"] as CFDictionary
        guard let pdf = CGContext(url as CFURL, mediaBox: &mediaBox, info) else { throw ConversionError.encodeFailed("PDF") }
        let previous = NSGraphicsContext.current
        defer { NSGraphicsContext.current = previous }
        let origin = CGPoint(x: layout.margins.left, y: layout.margins.top)

        let string = prepared.string as NSString
        var start = 0
        var pageCount = 0
        repeat {
            var end = prepared.length
            if chunked, end - start > chunkCharacters {
                // Cut at a paragraph (line) end so no line is split across windows.
                end = NSMaxRange(string.paragraphRange(for: NSRange(location: start + chunkCharacters, length: 0)))
            }
            let isLast = end >= prepared.length
            let storage = NSTextStorage(attributedString: prepared.attributedSubstring(from: NSRange(location: start, length: end - start)))
            let manager = NSLayoutManager()
            storage.addLayoutManager(manager)

            var pages: [NSTextContainer] = []
            var reachedEnd = false
            while pageCount + pages.count < maxPages {
                let container = NSTextContainer(size: content)
                container.lineFragmentPadding = 0
                manager.addTextContainer(container)
                pages.append(container)
                let range = manager.glyphRange(for: container)
                if NSMaxRange(range) >= manager.numberOfGlyphs { reachedEnd = true; break }
                if range.length == 0 { // nothing fits (e.g. an attachment taller than the page): stop
                    manager.removeTextContainer(at: pages.count - 1)
                    pages.removeLast()
                    break
                }
            }

            // A window that is not the last ends mid-page: that page is laid out again at the start of the next window.
            var consumed = end - start
            if !isLast, reachedEnd, pages.count > 1, let partial = pages.popLast() {
                let range = manager.glyphRange(for: partial)
                consumed = manager.characterRange(forGlyphRange: range, actualGlyphRange: nil).location
            }

            for container in pages.isEmpty && pageCount == 0 ? [nil] : pages.map(Optional.some) {
                pdf.beginPDFPage(nil)
                if let container {
                    pdf.saveGState()
                    pdf.translateBy(x: 0, y: layout.paperSize.height)
                    pdf.scaleBy(x: 1, y: -1)
                    NSGraphicsContext.current = NSGraphicsContext(cgContext: pdf, flipped: true)
                    let range = manager.glyphRange(for: container)
                    // Light appearance so any remaining system colours resolve for paper, not dark mode.
                    (NSAppearance(named: .aqua) ?? NSAppearance.currentDrawing()).performAsCurrentDrawingAppearance {
                        manager.drawBackground(forGlyphRange: range, at: origin)
                        manager.drawGlyphs(forGlyphRange: range, at: origin)
                    }
                    NSGraphicsContext.current = nil
                    pdf.restoreGState()
                }
                pdf.endPDFPage()
            }
            pageCount += pages.count
            start += consumed
            if isLast || pageCount >= maxPages || consumed == 0 { break }
        } while start < prepared.length
        pdf.closePDF()
    }

    /// TextKit 1 never returns from layout when a text block (a styled HTML box, a Word table
    /// cell, a code box) is taller than a page. So boxes get split per paragraph, paragraphs
    /// too long to stay boxed lose the box, and tables with an oversized cell are flattened.
    static let maxBlockCharacters = 1500

    static func paginationSafe(_ text: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        let all = NSRange(location: 0, length: result.length)

        var blockSizes: [ObjectIdentifier: Int] = [:]
        result.enumerateAttribute(.paragraphStyle, in: all) { value, range, _ in
            for block in (value as? NSParagraphStyle)?.textBlocks ?? [] {
                blockSizes[ObjectIdentifier(block), default: 0] += range.length
            }
        }
        var flattenedTables = Set<ObjectIdentifier>()
        result.enumerateAttribute(.paragraphStyle, in: all) { value, _, _ in
            for case let cell as NSTextTableBlock in (value as? NSParagraphStyle)?.textBlocks ?? []
            where blockSizes[ObjectIdentifier(cell), default: 0] > maxBlockCharacters {
                flattenedTables.insert(ObjectIdentifier(cell.table))
            }
        }

        let string = result.string as NSString
        var location = 0
        while location < string.length {
            let paragraph = string.paragraphRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(paragraph)
            guard let style = result.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle,
                  !style.textBlocks.isEmpty
            else { continue }

            let cells = style.textBlocks.compactMap { $0 as? NSTextTableBlock }
                .filter { !flattenedTables.contains(ObjectIdentifier($0.table)) }
            let blocks: [NSTextBlock]
            if !cells.isEmpty || style.textBlocks.contains(where: { $0 is NSTextTableBlock }) {
                blocks = cells // keep the table intact; drop decorative boxes around it
            } else if paragraph.length <= maxBlockCharacters {
                blocks = style.textBlocks.compactMap { $0.copy() as? NSTextBlock } // own box per paragraph
            } else {
                blocks = []
            }
            guard let rewritten = style.mutableCopy() as? NSMutableParagraphStyle else { continue }
            rewritten.textBlocks = blocks
            result.addAttribute(.paragraphStyle, value: rewritten, range: paragraph)
        }
        return result
    }

    /// Text without an explicit colour, or with a dynamic system colour (white in dark mode),
    /// becomes black; dynamic backgrounds are dropped.
    static func printReady(_ text: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        let all = NSRange(location: 0, length: result.length)
        result.enumerateAttribute(.foregroundColor, in: all) { value, range, _ in
            if (value as? NSColor)?.type != .componentBased {
                result.addAttribute(.foregroundColor, value: NSColor.black, range: range)
            }
        }
        result.enumerateAttribute(.backgroundColor, in: all) { value, range, _ in
            if let color = value as? NSColor, color.type == .catalog {
                result.removeAttribute(.backgroundColor, range: range)
            }
        }
        return result
    }
}
