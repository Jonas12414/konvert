import AppKit
import Foundation
import PDFKit
import Testing
@testable import KonvertCore

@Suite struct DocumentConverterTests {
    let engine = ConversionEngine.shared

    func write(_ text: String, as fileExtension: String, name: String = "doc") throws -> URL {
        let url = try Fixture.directory().appendingPathComponent(name).appendingPathExtension(fileExtension)
        try Data(text.utf8).write(to: url)
        return url
    }

    func writeRich(_ text: NSAttributedString, as type: NSAttributedString.DocumentType, fileExtension: String) throws -> URL {
        let url = try Fixture.directory().appendingPathComponent("doc").appendingPathExtension(fileExtension)
        let data = try text.data(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: type])
        try data.write(to: url)
        return url
    }

    func pdf(_ url: URL) throws -> PDFDocument {
        try #require(PDFDocument(url: url), "not a PDF: \(url.lastPathComponent)")
    }

    @Test func docxToPDFKeepsTextOnOnePage() async throws {
        let docx = try writeRich(NSAttributedString(string: "Hello Konvert from Word"), as: .officeOpenXML, fileExtension: "docx")
        #expect(engine.formats(for: [docx]).first == .pdf)
        let document = try pdf(try await engine.convert(docx, to: .pdf))
        #expect(document.pageCount == 1)
        #expect(document.string?.contains("Hello Konvert from Word") == true)
    }

    @Test func longTextPaginatesOnPaperSizedPages() async throws {
        let lines = (1...400).map { "Line \($0) of a long plain text file." }.joined(separator: "\n")
        let document = try pdf(try await engine.convert(try write(lines, as: "txt"), to: .pdf))
        #expect(document.pageCount > 5)
        let paper = PageLayout.localPaper
        for index in 0..<document.pageCount {
            let box = try #require(document.page(at: index)).bounds(for: .mediaBox)
            #expect(abs(box.width - paper.width) < 1 && abs(box.height - paper.height) < 1)
        }
        #expect(document.page(at: document.pageCount - 1)?.string?.contains("Line 400") == true)
    }

    @Test func formFeedStartsANewPage() async throws {
        let document = try pdf(try await engine.convert(try write("first page\u{0C}second page", as: "txt"), to: .pdf))
        #expect(document.pageCount == 2)
        #expect(document.page(at: 1)?.string?.contains("second page") == true)
    }

    @Test func htmlKeepsUTF8() async throws {
        let html = try write("<h1>Hallo</h1><p>Grüße aus Lissabon – ça va?</p>", as: "html")
        let document = try pdf(try await engine.convert(html, to: .pdf))
        #expect(document.string?.contains("Grüße aus Lissabon – ça va?") == true)
    }

    @Test func markdownBecomesStyledText() throws {
        let rendered = Markdown.render("""
        # Title

        Some *emphasis* and **bold**.

        - one
        - two

        1. first
        2. second

        ```
        let x = 1
        ```
        """)
        #expect(rendered.string == "Title\nSome emphasis and bold.\n•\tone\n•\ttwo\n1.\tfirst\n2.\tsecond\nlet x = 1")
        let titleFont = rendered.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        #expect(titleFont?.pointSize == 22)
        let boldRange = (rendered.string as NSString).range(of: "bold")
        let boldFont = rendered.attribute(.font, at: boldRange.location, effectiveRange: nil) as? NSFont
        #expect(boldFont?.fontDescriptor.symbolicTraits.contains(.bold) == true)
    }

    @Test func markdownTablesBecomeTextTables() {
        let rendered = Markdown.render("| File | Role |\n|---|---|\n| a.py | **does** things |\n| b.py | more |\n")
        #expect(rendered.string == "File\nRole\na.py\ndoes things\nb.py\nmore")
        var cells: [NSTextTableBlock] = []
        rendered.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: rendered.length)) { value, _, _ in
            cells += (value as? NSParagraphStyle)?.textBlocks.compactMap { $0 as? NSTextTableBlock } ?? []
        }
        let unique = Dictionary(grouping: cells, by: ObjectIdentifier.init).values.map { $0[0] }
        #expect(unique.count == 6)
        #expect(Set(unique.map { "\($0.startingRow),\($0.startingColumn)" }) == ["0,0", "0,1", "1,0", "1,1", "2,0", "2,1"])
        #expect(Set(unique.map { ObjectIdentifier($0.table) }).count == 1)
    }

    @Test func markdownToPDFAndDOCX() async throws {
        let markdown = try write("# Plan\n\nShip **Konvert**.\n", as: "md")
        let formats = engine.formats(for: [markdown])
        #expect(formats.first == .pdf)
        #expect(formats.contains(.docx))
        let document = try pdf(try await engine.convert(markdown, to: .pdf))
        #expect(document.string?.contains("Ship Konvert.") == true)
        let docx = try await engine.convert(markdown, to: .docx)
        let roundTrip = try NSAttributedString(url: docx, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
                                               documentAttributes: nil)
        #expect(roundTrip.string.contains("Ship Konvert."))
    }

    @Test func richFormatsInterconvert() async throws {
        let docx = try writeRich(NSAttributedString(string: "Round trip"), as: .officeOpenXML, fileExtension: "docx")
        let rtf = try await engine.convert(docx, to: .rtf)
        let txt = try await engine.convert(rtf, to: .txt)
        #expect(try String(contentsOf: txt, encoding: .utf8).contains("Round trip"))
        let odt = try await engine.convert(docx, to: .odt)
        #expect(try NSAttributedString(url: odt, options: [:], documentAttributes: nil).string.contains("Round trip"))
    }

    @Test func codeFilesOnlyOfferPDFDataFilesAlsoTheirDataFormats() throws {
        #expect(engine.formats(for: [try write("{\"a\": 1}", as: "json")]) == [.csv, .xlsx, .pdf])
        #expect(engine.formats(for: [try write("print(1)", as: "py")]) == [.pdf])
        #expect(engine.formats(for: [try write("a,b\n1,2", as: "csv")]) == [.xlsx, .json, .pdf])
    }

    @Test func plainTextOffersDocumentFormats() throws {
        #expect(engine.formats(for: [try write("hi", as: "txt")]) == [.pdf, .docx, .rtf])
    }

    @Test func svgToVectorPDFAndCrispPNG() async throws {
        let svg = try write(##"<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80"><rect width="120" height="80" fill="#f60"/></svg>"##,
                            as: "svg")
        #expect(engine.formats(for: [svg]) == [.png, .pdf, .jpg])
        let document = try pdf(try await engine.convert(svg, to: .pdf))
        let box = try #require(document.page(at: 0)).bounds(for: .mediaBox)
        #expect(box.size == CGSize(width: 120, height: 80))
        let png = try await engine.convert(svg, to: .png)
        let source = try #require(CGImageSourceCreateWithURL(png as CFURL, nil))
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        #expect(props[kCGImagePropertyPixelWidth] as? Int == 1024)
        let pixel = try Fixture.pixel(png, x: 10, y: 10)
        #expect(pixel.r > 240 && pixel.g > 80 && pixel.g < 120 && pixel.b < 20, "got \(pixel)")
    }

    /// TextKit never finishes layout when one text block is taller than a page; these used to hang.
    @Test(.timeLimit(.minutes(1)))
    func blocksTallerThanAPageStillPaginate() async throws {
        let code = (1...150).map { "let line\($0) = \($0)" }.joined(separator: "\n")
        let longCode = try write("# Code\n\n```\n\(code)\n```\n", as: "md")
        #expect(try pdf(try await engine.convert(longCode, to: .pdf)).pageCount >= 2)

        let paragraphs = (1...300).map { "<p>Paragraph \($0) inside one styled wrapper.</p>" }.joined()
        let bigDiv = try write("<div style=\"background:#eef;padding:12px\">\(paragraphs)</div>", as: "html", name: "div")
        #expect(try pdf(try await engine.convert(bigDiv, to: .pdf)).pageCount >= 4)

        let cell = (1...200).map { "Line \($0) in one tall cell.<br>" }.joined()
        let tallCell = try write("<table border=1><tr><td>\(cell)</td><td>side</td></tr></table>", as: "html", name: "cell")
        let document = try pdf(try await engine.convert(tallCell, to: .pdf))
        #expect(document.pageCount >= 2)
        #expect(document.string?.contains("Line 200 in one tall cell.") == true)
    }

    @Test func markdownCodeBoxIsOneBlockPerLine() {
        let rendered = Markdown.render("```\na\nb\nc\n```")
        var blocks: [NSTextBlock] = []
        rendered.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: rendered.length)) { value, _, _ in
            blocks += (value as? NSParagraphStyle)?.textBlocks ?? []
        }
        #expect(Set(blocks.map(ObjectIdentifier.init)).count == 3)
        #expect(blocks.allSatisfy { $0.backgroundColor != nil && $0.value(for: .width) == 100 })
    }

    @Test func darkModeColorsPrintBlack() {
        let text = NSAttributedString(string: "x", attributes: [.foregroundColor: NSColor.textColor])
        let color = PagedText.printReady(text).attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(color == NSColor.black)
    }

    // MARK: large plain text (#88)

    func csv(megabytes: Int) -> String {
        var out = "id,name,email,amount,note\n"
        var row = 0
        while out.utf8.count < megabytes * 1_000_000 {
            out += "\(row),Customer \(row),customer\(row)@example.com,\(Double(row) * 1.37),some free text note for row \(row)\n"
            row += 1
        }
        return out + "LAST-ROW-MARKER\n"
    }

    /// The pagination hang (#88) shows as the time limit. The 30 s budget is a performance check (`KONVERT_PERF=1`):
    /// 12 s on a quiet run, 20 s with the Mac loaded.
    @Test(.timeLimit(.minutes(5))) func tenMegabyteCSVToPDFFinishesWithinBudget() async throws {
        let file = try write(csv(megabytes: 10), as: "csv", name: "big")
        let started = Date()
        let output = try await engine.convert(file, to: .pdf)
        let seconds = Date().timeIntervalSince(started)
        print("10 MB CSV -> PDF: \(String(format: "%.1f", seconds)) s")
        if Fixture.checksPerformance { #expect(seconds < 30, "took \(seconds) s") }
        let document = try pdf(output)
        #expect(document.pageCount > 100)
        #expect(document.page(at: document.pageCount - 1)?.string?.contains("LAST-ROW-MARKER") == true)
        #expect(document.page(at: 0)?.string?.hasPrefix("id,name,email") == true)
    }

    @Test func chunkedLayoutMatchesSingleStorageLayout() throws {
        // Window size is 120k characters, so 500k characters crosses several window boundaries.
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = 1.1
        let font = NSFont.monospacedSystemFont(ofSize: 9, weight: .regular)
        var string = ""
        var row = 0
        while string.count < 500_000 { string += "line \(row) " + String(repeating: "x", count: row % 150) + "\n"; row += 1 }
        let text = NSAttributedString(string: string, attributes: [.font: font, .paragraphStyle: style, .foregroundColor: NSColor.black])
        let dir = try Fixture.directory()
        let single = dir.appendingPathComponent("single.pdf"), chunk = dir.appendingPathComponent("chunk.pdf")
        try PagedText.renderPDF(text, layout: .compact, title: "t", chunked: false, to: single)
        try PagedText.renderPDF(text, layout: .compact, title: "t", chunked: true, to: chunk)
        let a = try pdf(single), b = try pdf(chunk)
        #expect(a.pageCount > 20)
        #expect(a.pageCount == b.pageCount)
        for index in 0..<a.pageCount {
            #expect(a.page(at: index)?.string == b.page(at: index)?.string, "page \(index) differs")
        }
    }
}
