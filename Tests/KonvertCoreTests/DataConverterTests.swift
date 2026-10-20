import Foundation
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import KonvertCore

/// CSV ↔ JSON ↔ XLSX (T17k): fixtures are written here, never read from the disk.
/// Serialized: Quick Look, LibreOffice and bsdtar runs at once starve the timing tests elsewhere in the suite.
@Suite(.serialized) struct DataConverterTests {
    let engine = ConversionEngine.shared

    /// Plain data as our writer writes it: ",", LF, quotes only where needed, UTF-8 without BOM. Numbers, leading
    /// zeros, decimals, ISO dates and date-times, umlauts, quotes, a comma and a line break inside fields, spaces.
    static let plainCSV = [
        "id,name,city,amount,date,when,code,note",
        #"1,Müller,Köln,1.50,2026-10-20,2026-10-20 14:05:09,007,"süß, rot""#,
        #"2,Ørsted,Malmö,-12,2026-01-02,2026-01-02T08:30,0042,"Er sagte ""hallo""""#,
        "3,Zoë,Zürich,0.99,1999-12-31,2026-03-01 00:00,1e5,\"zwei\nZeilen\"",
        "4,Ünal,München,1234567,2024-02-29,2024-02-29T23:59:59,+49," + "  Leerzeichen  ",
        "5,=SUM(A1),Berlin,0,2026-10-20,1899-12-31,TRUE,_x0041_ bleibt",
    ].joined(separator: "\n") + "\n"

    func write(_ text: String, as ext: String, name: String = "data", encoding: String.Encoding = .utf8) throws -> URL {
        let url = try Fixture.directory().appendingPathComponent(name).appendingPathExtension(ext)
        try #require(text.data(using: encoding)).write(to: url)
        return url
    }

    @Test func wheelOffersDataFormatsFirst() throws {
        #expect(engine.formats(for: [try write("a,b\n1,2\n", as: "csv")]) == [.xlsx, .json, .pdf])
        #expect(engine.formats(for: [try write("a\tb\n1\t2\n", as: "tsv")]) == [.xlsx, .csv, .json, .pdf])
        #expect(engine.formats(for: [try write("[{\"a\": 1}]", as: "json")]) == [.csv, .xlsx, .pdf])
        let xlsx = UTType(filenameExtension: "xlsx")!
        #expect(Array(engine.formats(for: xlsx).prefix(2)) == [.csv, .json])
        #expect(engine.packFormats(for: [try write("a\n", as: "csv")]) == ArchiveConverter.packFormats)
    }

    @Test func csvToXLSXToCSVIsByteEqual() async throws {
        let csv = try write(Self.plainCSV, as: "csv")
        let xlsx = try await engine.convert(csv, to: .xlsx)
        #expect(xlsx.lastPathComponent == "data.xlsx")
        let back = try await engine.convert(xlsx, to: .csv, into: try Fixture.directory())
        #expect(try Data(contentsOf: back) == Data(Self.plainCSV.utf8))
    }

    @Test func csvToJSONToCSVIsEqual() async throws {
        let csv = try write(Self.plainCSV, as: "csv")
        let json = try await engine.convert(csv, to: .json)
        let text = try String(contentsOf: json, encoding: .utf8)
        // Numbers and booleans stay numbers as written, everything else is a string; one record per line.
        #expect(text.contains(#"{"id": 1, "name": "Müller", "city": "Köln", "amount": 1.50, "date": "2026-10-20""#))
        #expect(text.contains(#""code": "007""#))
        #expect(text.contains(#""note": "zwei\nZeilen""#))
        #expect(text.contains(#""code": "1e5""#))
        let parsed = try JSONSerialization.jsonObject(with: Data(contentsOf: json)) as? [[String: Any]]
        #expect(parsed?.count == 5)
        let back = try await engine.convert(json, to: .csv, into: try Fixture.directory())
        #expect(try Data(contentsOf: back) == Data(Self.plainCSV.utf8))
    }

    @Test func jsonToXLSXGoesThroughTheSameTable() async throws {
        let json = try write("""
        [{"name": "Anna", "age": 31, "tags": ["a", "b"], "active": true, "note": null},
         {"name": "Ben", "city": "Wien"}]
        """, as: "json")
        let xlsx = try await engine.convert(json, to: .xlsx)
        let csv = try await engine.convert(xlsx, to: .csv)
        #expect(try String(contentsOf: csv, encoding: .utf8) == """
        name,age,tags,active,note,city
        Anna,31,"[""a"",""b""]",true,,
        Ben,,,,,Wien

        """)
        let again = try await engine.convert(xlsx, to: .json, into: try Fixture.directory())
        #expect(try String(contentsOf: again, encoding: .utf8).contains(#"{"name": "Anna", "age": 31, "tags": "[\"a\",\"b\"]", "active": true"#))
    }

    @Test func detectsDelimiterAndEncoding() async throws {
        // Windows-1252 with semicolons (German Excel), UTF-8 with BOM and tabs.
        let latin = try write("Name;Ort;Betrag\nMüller;Köln;3,50\nGroß;Düsseldorf;12\n", as: "csv", name: "latin", encoding: .windowsCP1252)
        let json = try await engine.convert(latin, to: .json)
        let text = try String(contentsOf: json, encoding: .utf8)
        #expect(text.contains(#"{"Name": "Müller", "Ort": "Köln", "Betrag": "3,50"}"#))
        #expect(text.contains(#""Betrag": 12"#))

        let bom = try Fixture.directory().appendingPathComponent("bom.csv")
        try (Data([0xEF, 0xBB, 0xBF]) + Data("a\tb\nä\t2\n".utf8)).write(to: bom)
        let rows = CSV.parse(try Data(contentsOf: bom))
        #expect(rows.delimiter == UInt8(ascii: "\t"))
        #expect(rows.rows == [["a", "b"], ["ä", "2"]])
        #expect(CSV.parse(Data("one column\nx\n".utf8)).rows == [["one column"], ["x"]])
        #expect(CSV.parse(Data("a,b\r\n1,\"x\r\ny\"\r\n".utf8)).rows == [["a", "b"], ["1", "x\r\ny"]])
    }

    @Test func xlsxKeepsNumbersAndDatesTyped() async throws {
        let xlsx = try await engine.convert(try write(Self.plainCSV, as: "csv"), to: .xlsx)
        let zip = try ZipReader(url: xlsx)
        let sheet = String(decoding: try #require(try zip.read("xl/worksheets/sheet1.xml")), as: UTF8.self)
        #expect(sheet.contains(#"<c r="A2"><v>1</v></c>"#))
        #expect(sheet.contains(#"<c r="D2"><v>1.50</v></c>"#))
        // 2026-10-20 = serial 46315, with the yyyy-mm-dd style.
        #expect(sheet.contains(#"<c r="E2" s="1"><v>46315</v></c>"#))
        // Leading zeros, exponents, a plus sign and formulas stay text (shared strings), so they come back as written.
        #expect(sheet.contains(#"<c r="G2" t="s">"#))
        let strings = String(decoding: try #require(try zip.read("xl/sharedStrings.xml")), as: UTF8.self)
        #expect(strings.contains("<t>=SUM(A1)</t>"))
        #expect(strings.contains(#"<t xml:space="preserve">  Leerzeichen  </t>"#))
        #expect(strings.contains("_x005F_x0041_ bleibt"))
    }

    /// Our XLSX must open in Quick Look and be well-formed OOXML.
    @Test func xlsxIsValidAndOpensInQuickLook() async throws {
        let xlsx = try await engine.convert(try write(Self.plainCSV, as: "csv"), to: .xlsx)
        // Zip structure: the parts Excel needs, readable by bsdtar too.
        let listing = try await Tools.capture(ArchiveConverter.tarPath, ["-tf", xlsx.path], environment: SafeExtraction.environment)
        #expect(Set(listing.split(separator: "\n").map(String.init)) == [
            "[Content_Types].xml", "_rels/.rels", "xl/workbook.xml", "xl/_rels/workbook.xml.rels", "xl/styles.xml",
            "xl/worksheets/sheet1.xml", "xl/sharedStrings.xml",
        ])
        // Every part is well-formed XML.
        let parts = try Fixture.directory()
        try await Tools.run(ArchiveConverter.tarPath, ["-xf", xlsx.path, "-C", parts.path], environment: SafeExtraction.environment)
        let xmlFiles = listing.split(separator: "\n").map { parts.appendingPathComponent(String($0)).path }
        try await Tools.run("/usr/bin/xmllint", ["--noout"] + xmlFiles, timeout: 30)
        // Quick Look renders a thumbnail (it hangs instead on a broken workbook, so the timeout is the failure; generous,
        // because it's a hang guard and a loaded Mac is slow to start Quick Look).
        let thumbnails = try Fixture.directory()
        try await Tools.run("/usr/bin/qlmanage", ["-t", "-s", "256", "-o", thumbnails.path, xlsx.path], timeout: 120)
        let png = thumbnails.appendingPathComponent("data.xlsx.png")
        #expect(FileManager.default.fileExists(atPath: png.path))
        #expect(FileSize.total(of: png) > 1000)
    }

    @Test func multiSheetWorkbookBecomesAFolderPerFormat() async throws {
        let xlsx = try Fixture.directory().appendingPathComponent("Book.xlsx")
        try XLSX.write([Table(name: "Umsatz 2026", rows: [["a", "b"], ["1", "2"]]),
                        Table(name: "Kosten Q1", rows: [["x"], ["ü"]])], to: xlsx)
        let folder = try await engine.convert(xlsx, to: .csv)
        #expect(folder.lastPathComponent == "Book CSV")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(files == ["Kosten Q1.csv", "Umsatz 2026.csv"])
        #expect(try String(contentsOf: folder.appendingPathComponent("Umsatz 2026.csv"), encoding: .utf8) == "a,b\n1,2\n")
        let jsonFolder = try await engine.convert(xlsx, to: .json)
        #expect(try String(contentsOf: jsonFolder.appendingPathComponent("Kosten Q1.json"), encoding: .utf8)
            == "[\n  {\"x\": \"ü\"}\n]\n")
        // Sheet names other apps allow but file names don't.
        #expect(DataConverter.fileName("a/b:c") == "a-b-c")
        #expect(DataConverter.fileName("..hidden") == "hidden")
        #expect(DataConverter.fileName(" ") == "Sheet")
    }

    /// A workbook as other apps write it: namespace prefixes, inline and rich-text strings, formulas with cached
    /// values, booleans, float noise, Excel's built-in date format, gaps between rows and cells.
    @Test func readsWorkbooksFromOtherApps() async throws {
        let xlsx = try Fixture.directory().appendingPathComponent("foreign.xlsx")
        let zip = try ZipWriter(url: xlsx)
        try zip.add("[Content_Types].xml", XLSX.contentTypes(sheetCount: 1))
        try zip.add("_rels/.rels", XLSX.rootRelationships)
        try zip.add("xl/workbook.xml", """
        <x:workbook xmlns:x="http://schemas.openxmlformats.org/spreadsheetml/2006/main" \
        xmlns:rel="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><x:sheets>\
        <x:sheet name="Data" sheetId="7" rel:id="rId1"/></x:sheets></x:workbook>
        """)
        try zip.add("xl/_rels/workbook.xml.rels", XLSX.workbookRelationships(sheetCount: 1))
        try zip.add("xl/styles.xml", """
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><numFmts count="1">\
        <numFmt numFmtId="200" formatCode="[$-407]dd/mm/yyyy\\ hh:mm"/></numFmts><cellXfs count="3"><xf numFmtId="0"/>\
        <xf numFmtId="14"/><xf numFmtId="200"/></cellXfs></styleSheet>
        """)
        try zip.add("xl/sharedStrings.xml", """
        <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><si><t>plain &amp; simple</t></si>\
        <si><r><t>rich </t></r><r><rPr><b/></rPr><t>text</t></r><rPh><t>ignored</t></rPh></si><si><t/></si></sst>
        """)
        try zip.add("xl/worksheets/sheet1.xml", """
        <x:worksheet xmlns:x="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><x:sheetData>\
        <x:row r="1"><x:c r="A1" t="s"><x:v>0</x:v></x:c><x:c r="C1" t="s"><x:v>1</x:v></x:c></x:row>\
        <x:row r="3"><x:c r="A3"><x:v>0.30000000000000004</x:v></x:c><x:c r="B3" t="b"><x:v>1</x:v></x:c>\
        <x:c r="C3" t="str"><x:f>A3&amp;"x"</x:f><x:v>0.3x</x:v></x:c><x:c r="D3" t="inlineStr"><x:is><x:t>in&lt;line</x:t></x:is></x:c></x:row>\
        <x:row r="4"><x:c r="A4" s="1"><x:v>46315</x:v></x:c><x:c r="B4" s="2"><x:v>46315.5</x:v></x:c>\
        <x:c r="C4"><x:f>SUM(1,2)</x:f><x:v>3</x:v></x:c><x:c r="D4" t="e"><x:v>#DIV/0!</x:v></x:c></x:row>\
        </x:sheetData></x:worksheet>
        """)
        try zip.addEntry("xl/sharedStrings.unused") { try $0.write(Data()) }
        try zip.finish()
        let csv = try await engine.convert(xlsx, to: .csv)
        #expect(try String(contentsOf: csv, encoding: .utf8) == """
        plain & simple,,rich text,
        ,,,
        0.3,TRUE,0.3x,in<line
        2026-10-20,2026-10-20 12:00:00,3,#DIV/0!

        """)
    }

    @Test func dateSerialsRoundTrip() {
        for text in ["1900-03-01", "1970-01-01", "2000-02-29", "2026-10-20", "9999-12-31"] {
            let parsed = DateCell.parse(text)
            #expect(parsed != nil, "\(text)")
            #expect(DateCell.format(serial: Double(parsed!.serial)!, pattern: .date, date1904: false) == text)
        }
        #expect(DateCell.parse("2026-10-20")?.serial == "46315")
        #expect(DateCell.parse("2026-02-30") == nil)
        #expect(DateCell.parse("1900-02-28") == nil) // before Excel's phantom leap day: stays text
        #expect(DateCell.parse("2026-10-20 24:00") == nil)
        #expect(DateCell.format(serial: 1, pattern: .date, date1904: false) == "1900-01-01")
        #expect(DateCell.format(serial: 0, pattern: .date, date1904: true) == "1904-01-01")
        #expect(DateCell.pattern(id: 200, code: "[$-407]dd/mm/yyyy\\ hh:mm") == .dateTimeSeconds)
        #expect(DateCell.pattern(id: 201, code: "#,##0.00\" days\"") == nil)
        #expect(DateCell.pattern(id: 202, code: "h:mm") == .time)
    }

    @Test func numbersFollowOneRule() {
        for number in ["0", "-1", "1.50", "123456789012345", "0.00000000000001", "-0.5"] {
            #expect(CellText.isPlainNumber(number), "\(number)")
        }
        for text in ["007", "1e5", "+3", "3,14", "1.", ".5", "1234567890123456", "", "-", "1 000", "0x1F", "١٢"] {
            #expect(!CellText.isPlainNumber(text), "\(text)")
        }
        #expect(XLSX.formatNumber("0.30000000000000004") == "0.3")
        #expect(XLSX.formatNumber("1E-3") == "0.001")
        #expect(XLSX.formatNumber("46315") == "46315")
        #expect(XLSX.formatNumber("1.0") == "1.0")
    }

    @Test func sheetNamesFollowExcelsRules() {
        #expect(XLSX.sheetNames(["a/b", "", "A/B", "History", String(repeating: "x", count: 40)])
            == ["ab", "Sheet2", "AB (2)", "Sheet4", String(repeating: "x", count: 31)])
        #expect(XLSX.columnName(0) == "A")
        #expect(XLSX.columnName(25) == "Z")
        #expect(XLSX.columnName(26) == "AA")
        #expect(XLSX.columnName(16_383) == "XFD")
    }

    @Test func zipWriterOutputIsReadableByBsdtar() async throws {
        let url = try Fixture.directory().appendingPathComponent("parts.zip")
        let zip = try ZipWriter(url: url)
        var big = Data(count: 1_500_000) // more than one 1 MB deflate buffer in, cheap to build in a debug test
        big.withUnsafeMutableBytes { bytes in for index in stride(from: 0, to: bytes.count, by: 997) { bytes[index] = UInt8(index % 251) } }
        try zip.addEntry("big.bin") { try $0.write(big) }
        try zip.add("empty.txt", "")
        try zip.add("ü.txt", "grüße")
        try zip.finish()
        let reader = try ZipReader(url: url)
        #expect(try reader.read("big.bin") == big)
        #expect(try reader.read("empty.txt") == Data())
        #expect(CRC32.checksum(Data("123456789".utf8)) == 0xCBF4_3926)
        let out = try Fixture.directory()
        try await Tools.run(ArchiveConverter.tarPath, ["-xf", url.path, "-C", out.path], environment: SafeExtraction.environment)
        #expect(try Data(contentsOf: out.appendingPathComponent("big.bin")) == big)
    }

    /// The child (`konvert-cli convert --json`) reports progress; the parent forwards it to the toast.
    @Test func childProgressReachesTheCaller() async throws {
        let csv = try write("a\n1\n", as: "csv")
        let output = try Fixture.directory().appendingPathComponent("data.xlsx")
        try Data().write(to: output)
        let script = try Fixture.directory().appendingPathComponent("fake-konvert-cli")
        try Data("""
        #!/bin/sh
        echo '{"progress":0.25}'
        echo '{"progress":0.75}'
        echo '{"ok":true,"output":"\(output.path)","ms":1}'

        """.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let seen = ProgressLog()
        let result = try await engine.convertIsolated(csv, to: .xlsx, options: .init(progress: { seen.record($0) }),
                                                      tool: script.path, timeout: 10)
        #expect(result == output)
        #expect(seen.all == [0.25, 0.75])
        #expect(ConversionEngine.needsIsolation(try write("x", as: "xlsx")))
    }

    /// Packing a document runs in-process: ditto/tar are children already, and a long 7z prints no progress.
    @Test func packingADocumentNeedsNoChild() async throws {
        let csv = try write("a\n1\n", as: "csv")
        let script = try Fixture.directory().appendingPathComponent("fake-konvert-cli")
        try Data("#!/bin/sh\nexit 3\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let zip = try await engine.convertIsolated(csv, to: .zip, tool: script.path, timeout: 5)
        #expect(zip.lastPathComponent == "data.csv.zip")
        await #expect(throws: ConversionError.self) { _ = try await engine.convertIsolated(csv, to: .xlsx, tool: script.path, timeout: 5) }
    }
}

extension OfficeConverterTests {
    /// With the other LibreOffice tests, which run one at a time.
    @Suite struct XLSXInLibreOfficeTests {
        /// The existing LibreOffice path for XLSX → PDF stays, and LibreOffice reads our workbook.
        @Test(.enabled(if: OfficeConverter.isInstalled)) func libreOfficeReadsOurXLSX() async throws {
            let engine = ConversionEngine.patientOffice
            let csv = try DataConverterTests().write(DataConverterTests.plainCSV, as: "csv")
            let xlsx = try await engine.convert(csv, to: .xlsx)
            let pdf = try await engine.convert(xlsx, to: .pdf)
            let text = try #require(PDFDocument(url: pdf)?.string)
            #expect(text.contains("Müller"))
            #expect(text.contains("Zürich"))
        }
    }
}
