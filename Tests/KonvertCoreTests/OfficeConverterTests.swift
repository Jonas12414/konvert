import Foundation
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import KonvertCore

private let libreOfficeInstalled = OfficeConverter.isInstalled

@Suite struct OfficeConverterTests {
    let engine = ConversionEngine.shared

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
                             "--convert-to", target, "--outdir", out.path, flat.path], timeout: 120)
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
        #expect(engine.formats(for: UTTypeFor("xlsx")) == [.pdf, .csv])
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

    @Test func timeoutGivesUpOnAHangingSoffice() async throws {
        let dir = try Fixture.directory()
        let fake = dir.appendingPathComponent("soffice")
        try Data("#!/bin/sh\nsleep 30\n".utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let input = dir.appendingPathComponent("x.xlsx")
        try Data().write(to: input)
        let engine = ConversionEngine(converters: [OfficeConverter(sofficePath: fake.path, timeout: 1)])
        let start = Date()
        await #expect(throws: ConversionError.self) { _ = try await engine.convert(input, to: .pdf) }
        #expect(Date().timeIntervalSince(start) < 10)
    }
}

private func UTTypeFor(_ ext: String) -> UTType { UTType(filenameExtension: ext)! }
