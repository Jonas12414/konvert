import AppKit
import Foundation
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import KonvertCore

private let libreOfficeInstalled = OfficeConverter.isInstalled

extension ConversionEngine {
    /// `shared`, but LibreOffice may take 15 minutes instead of 2. The app's 120 s is a hang guard: on a loaded Mac
    /// single soffice runs took longer, and 3 tests failed on the guard, not on a result.
    static let patientOffice = standard(office: OfficeConverter(timeout: OfficeConverterTests.sofficeTimeout))
}

/// Every test that runs LibreOffice hangs off this suite (`WordToPDFTests`, `XLSXInLibreOfficeTests`), and it is
/// serialized: seven soffice runs side by side on a loaded Mac starved each other, one took over 600 s.
@Suite(.serialized) struct OfficeConverterTests {
    let engine = ConversionEngine.patientOffice
    /// Upper bound for one soffice run in the tests (a hang guard, not a speed budget).
    static let sofficeTimeout: TimeInterval = 900

    static let fodp = """
    <?xml version="1.0" encoding="UTF-8"?>
    <office:document xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" xmlns:presentation="urn:oasis:names:tc:opendocument:xmlns:presentation:1.0" office:version="1.2" office:mimetype="application/vnd.oasis.opendocument.presentation">
    <office:body><office:presentation>
    \((1...3).map { n in "<draw:page draw:name=\"p\(n)\"><draw:frame svg:width=\"20cm\" svg:height=\"3cm\" svg:x=\"2cm\" svg:y=\"2cm\" xmlns:svg=\"urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0\"><draw:text-box><text:p>Slide \(n) Konvert</text:p></draw:text-box></draw:frame></draw:page>" }.joined(separator: "\n"))
    </office:presentation></office:body></office:document>
    """

    static let fods = """
    <?xml version="1.0" encoding="UTF-8"?>
    <office:document xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" office:version="1.2" office:mimetype="application/vnd.oasis.opendocument.spreadsheet">
    <office:body><office:spreadsheet><table:table table:name="Sheet1">
    <table:table-row><table:table-cell office:value-type="string"><text:p>name</text:p></table:table-cell><table:table-cell office:value-type="string"><text:p>qty</text:p></table:table-cell></table:table-row>
    <table:table-row><table:table-cell office:value-type="string"><text:p>apples</text:p></table:table-cell><table:table-cell office:value-type="float" office:value="3"><text:p>3</text:p></table:table-cell></table:table-row>
    </table:table></office:spreadsheet></office:body></office:document>
    """

    /// Has LibreOffice itself build a real PPTX/XLSX from a flat ODF source.
    func makeOffice(_ source: String, sourceExtension: String, target: String) async throws -> URL {
        let dir = try Fixture.directory()
        let flat = dir.appendingPathComponent("fixture").appendingPathExtension(sourceExtension)
        try Data(source.utf8).write(to: flat)
        let out = dir.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let profile = dir.appendingPathComponent("lo-profile")
        try await Tools.run(OfficeConverter.sofficeDefaultPath,
                            ["-env:UserInstallation=\(profile.absoluteString)", "--headless", "--norestore",
                             "--convert-to", target, "--outdir", out.path, flat.path], timeout: Self.sofficeTimeout)
        return out.appendingPathComponent("fixture").appendingPathExtension(target)
    }

    @Test func absentLibreOfficeOffersNothing() {
        let missing = OfficeConverter(sofficePath: "/nonexistent/soffice")
        for ext in ["pptx", "xlsx", "ods", "odp", "ppt", "xls"] {
            #expect(missing.outputs(for: UTTypeFor(ext)).isEmpty)
        }
        #expect(ConversionEngine(converters: [missing]).formats(for: UTTypeFor("pptx")).isEmpty)
    }

    @Test(.enabled(if: libreOfficeInstalled)) func offersSlicesWhenInstalled() {
        #expect(engine.formats(for: UTTypeFor("pptx")) == [.pdf, .png])
        // CSV/JSON come from our own XLSX reader (every sheet), PDF from LibreOffice.
        #expect(engine.formats(for: UTTypeFor("xlsx")) == [.csv, .json, .pdf])
    }

    @Test(.enabled(if: libreOfficeInstalled)) func pptxToPDFHasOnePagePerSlide() async throws {
        let pptx = try await makeOffice(Self.fodp, sourceExtension: "fodp", target: "pptx")
        let result = try await engine.convert(pptx, to: .pdf)
        let document = try #require(PDFDocument(url: result))
        #expect(document.pageCount == 3)
        #expect(document.string?.contains("Slide 2 Konvert") == true)
    }

    @Test(.enabled(if: libreOfficeInstalled)) func pptxToPNGWritesOneImagePerSlide() async throws {
        let pptx = try await makeOffice(Self.fodp, sourceExtension: "fodp", target: "pptx")
        let folder = try await engine.convert(pptx, to: .png)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(files.count == 3)
        #expect(files.allSatisfy { $0.hasSuffix(".png") })
    }

    @Test(.enabled(if: libreOfficeInstalled)) func xlsxToCSVAndPDF() async throws {
        let xlsx = try await makeOffice(Self.fods, sourceExtension: "fods", target: "xlsx")
        let csv = try await engine.convert(xlsx, to: .csv)
        #expect(try String(contentsOf: csv, encoding: .utf8).contains("apples"))
        let document = try #require(PDFDocument(url: try await engine.convert(xlsx, to: .pdf)))
        #expect(document.pageCount >= 1)
        #expect(document.string?.contains("apples") == true)
    }

    @Test(.enabled(if: libreOfficeInstalled)) func neverOverwritesAndLeavesNoProfileBehind() async throws {
        let xlsx = try await makeOffice(Self.fods, sourceExtension: "fods", target: "xlsx")
        let first = try await engine.convert(xlsx, to: .pdf)
        let second = try await engine.convert(xlsx, to: .pdf)
        #expect(first != second)
        #expect(second.lastPathComponent.contains(" 2"))
        let siblings = try FileManager.default.contentsOfDirectory(atPath: xlsx.deletingLastPathComponent().path)
        #expect(!siblings.contains { $0.contains("lock") || $0.contains("lo-profile") })
    }

    /// The fake soffice would hang for 10 minutes: returning within the time limit means the 1 s timeout killed it.
    @Test(.timeLimit(.minutes(1))) func timeoutGivesUpOnAHangingSoffice() async throws {
        let dir = try Fixture.directory()
        let fake = dir.appendingPathComponent("soffice")
        try Data("#!/bin/sh\nexec sleep 600\n".utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let input = dir.appendingPathComponent("x.xlsx")
        try Data().write(to: input)
        let engine = ConversionEngine(converters: [OfficeConverter(sofficePath: fake.path, timeout: 1)])
        await #expect(throws: ConversionError.self) { _ = try await engine.convert(input, to: .pdf) }
    }
}

extension OfficeConverterTests {
    /// Word → PDF: LibreOffice's layout when it's installed, the TextKit layout otherwise or when it fails.
    @Suite struct WordToPDFTests {
        let engine = ConversionEngine.patientOffice

        /// Three pages (hard page breaks), an embedded PNG and a table, as a flat ODF text document.
        static func fodt(imageBase64: String) -> String {
            """
            <?xml version="1.0" encoding="UTF-8"?>
            <office:document xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0" xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0" xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0" office:version="1.2" office:mimetype="application/vnd.oasis.opendocument.text">
            <office:automatic-styles><style:style style:name="Break" style:family="paragraph"><style:paragraph-properties fo:break-before="page"/></style:style></office:automatic-styles>
            <office:body><office:text>
            <text:p>Page 1 Konvert</text:p>
            <text:p><draw:frame draw:name="picture" text:anchor-type="as-char" svg:width="4cm" svg:height="3cm"><draw:image><office:binary-data>\(imageBase64)</office:binary-data></draw:image></draw:frame></text:p>
            <text:p text:style-name="Break">Page 2 Konvert</text:p>
            <table:table table:name="Fruit"><table:table-column table:number-columns-repeated="2"/>
            <table:table-row><table:table-cell office:value-type="string"><text:p>apples</text:p></table:table-cell><table:table-cell office:value-type="string"><text:p>3</text:p></table:table-cell></table:table-row>
            <table:table-row><table:table-cell office:value-type="string"><text:p>pears</text:p></table:table-cell><table:table-cell office:value-type="string"><text:p>5</text:p></table:table-cell></table:table-row>
            </table:table>
            <text:p text:style-name="Break">Page 3 Konvert</text:p>
            </office:text></office:body></office:document>
            """
        }

        /// A DOCX written by AppKit, so it exists even without LibreOffice.
        func appKitDOCX(_ text: String) throws -> URL {
            let url = try Fixture.directory().appendingPathComponent("letter.docx")
            let string = NSAttributedString(string: text)
            try string.data(from: NSRange(location: 0, length: string.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
                .write(to: url)
            return url
        }

        func producer(_ document: PDFDocument) -> String {
            document.documentAttributes?[PDFDocumentAttribute.producerAttribute] as? String ?? ""
        }

        func fakeSoffice(_ body: String) throws -> String {
            let fake = try Fixture.directory().appendingPathComponent("soffice")
            try Data("#!/bin/sh\n\(body)\n".utf8).write(to: fake)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
            return fake.path
        }

        @Test(.enabled(if: libreOfficeInstalled)) func docxToPDFUsesLibreOfficeLayout() async throws {
            let png = try Data(contentsOf: try Fixture.image(.png)).base64EncodedString()
            let docx = try await OfficeConverterTests().makeOffice(Self.fodt(imageBase64: png), sourceExtension: "fodt", target: "docx")
            #expect(engine.formats(for: [docx]).first == .pdf)
            let document = try #require(PDFDocument(url: try await engine.convert(docx, to: .pdf)))
            #expect(document.pageCount == 3)
            #expect(producer(document).contains("LibreOffice"), "producer: \(producer(document))")
            #expect(document.page(at: 1)?.string?.contains("apples") == true)
            #expect(document.page(at: 2)?.string?.contains("Page 3 Konvert") == true)
        }

        @Test func missingLibreOfficeFallsBackToTextLayout() async throws {
            let docx = try appKitDOCX("Fallback Konvert")
            let converter = DocumentConverter(office: OfficeConverter(sofficePath: "/nonexistent/soffice"))
            #expect(!converter.usesLibreOffice(for: .init(filenameExtension: "docx")!, to: .pdf))
            let engine = ConversionEngine(converters: [converter, OfficeConverter(sofficePath: "/nonexistent/soffice")])
            #expect(engine.formats(for: [docx]) == [.pdf, .rtf, .odt, .txt, .html])
            let document = try #require(PDFDocument(url: try await engine.convert(docx, to: .pdf)))
            #expect(document.string?.contains("Fallback Konvert") == true)
            #expect(!producer(document).contains("LibreOffice"))
        }

        @Test func failingLibreOfficeFallsBackToTextLayout() async throws {
            let docx = try appKitDOCX("Still converts")
            let converter = DocumentConverter(office: OfficeConverter(sofficePath: try fakeSoffice("echo broken >&2; exit 1")))
            #expect(converter.usesLibreOffice(for: .init(filenameExtension: "docx")!, to: .pdf))
            let document = try #require(PDFDocument(url: try await ConversionEngine(converters: [converter]).convert(docx, to: .pdf)))
            #expect(document.string?.contains("Still converts") == true)
            let siblings = try FileManager.default.contentsOfDirectory(atPath: docx.deletingLastPathComponent().path)
            #expect(siblings.sorted() == ["letter.docx", "letter.pdf"])
        }

        @Test func onlyWordAndODTToPDFUseLibreOffice() throws {
            let converter = DocumentConverter(office: OfficeConverter(sofficePath: try fakeSoffice("exit 0")))
            for ext in ["docx", "doc", "odt"] {
                #expect(converter.usesLibreOffice(for: UTTypeFor(ext), to: .pdf), "\(ext)")
                #expect(!converter.usesLibreOffice(for: UTTypeFor(ext), to: .rtf), "\(ext)")
                #expect(!converter.usesLibreOffice(for: UTTypeFor(ext), to: .txt), "\(ext)")
            }
            for ext in ["rtf", "md", "html", "txt", "swift"] {
                #expect(!converter.usesLibreOffice(for: UTTypeFor(ext), to: .pdf), "\(ext)")
            }
        }

        @Test(.enabled(if: libreOfficeInstalled)) func isolatedChildGetsTimeForLibreOfficeAndTheFallback() {
            let base = ConversionEngine.isolatedTimeout
            #expect(ConversionEngine.isolationTimeout(for: URL(fileURLWithPath: "/x/a.docx"), to: .pdf, base: base)
                == base + OfficeConverter.defaultTimeout)
            #expect(ConversionEngine.isolationTimeout(for: URL(fileURLWithPath: "/x/a.docx"), to: .rtf, base: base) == base)
            #expect(ConversionEngine.isolationTimeout(for: URL(fileURLWithPath: "/x/a.txt"), to: .pdf, base: base) == base)
        }
    }
}

private func UTTypeFor(_ ext: String) -> UTType { UTType(filenameExtension: ext)! }
