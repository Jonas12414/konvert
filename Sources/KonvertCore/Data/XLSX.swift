import Foundation

/// A minimal OOXML workbook writer and reader of our own (zip + sheet XML + sharedStrings + styles), so CSV/JSON ↔ XLSX
/// needs neither LibreOffice nor Excel. Writer: plain numbers stay numbers, ISO dates and date-times become real dates
/// (one date style per spelling, so they come back the same), everything else is a shared string. Reader: every
/// worksheet, cached formula results, dates as ISO text, numbers at Excel's 15 digits.
enum XLSX {
    static let maxRows = 1_048_576
    static let maxColumns = 16_384

    // MARK: write

    static func write(_ sheets: [Table], to url: URL, progress: (@Sendable (Double) -> Void)? = nil) throws {
        let names = sheetNames(sheets.map(\.name))
        let zip = try ZipWriter(url: url)
        try zip.add("[Content_Types].xml", contentTypes(sheetCount: sheets.count))
        try zip.add("_rels/.rels", rootRelationships)
        try zip.add("xl/workbook.xml", workbook(names))
        try zip.add("xl/_rels/workbook.xml.rels", workbookRelationships(sheetCount: sheets.count))
        try zip.add("xl/styles.xml", styles)
        var strings = SharedStrings()
        let totalRows = max(1, sheets.reduce(0) { $0 + $1.rows.count })
        var rowsDone = 0
        for (index, sheet) in sheets.enumerated() {
            try zip.addEntry("xl/worksheets/sheet\(index + 1).xml") { sink in
                try writeSheet(sheet.rows, strings: &strings, sink: sink) { rows in
                    progress?(0.9 * Double(rowsDone + rows) / Double(totalRows))
                }
            }
            rowsDone += sheet.rows.count
        }
        try zip.addEntry("xl/sharedStrings.xml") { try strings.write(to: $0) }
        try zip.finish()
    }

    /// Excel's rules: at most 31 characters, none of `[]:*?/\`, unique ignoring case, not empty.
    static func sheetNames(_ wanted: [String]) -> [String] {
        var used = Set<String>()
        return wanted.enumerated().map { index, name in
            var base = String(name.filter { !"[]:*?/\\".contains($0) }.prefix(31))
                .trimmingCharacters(in: CharacterSet(charactersIn: "' "))
            if base.isEmpty || base.lowercased() == "history" { base = "Sheet\(index + 1)" }
            var candidate = base
            var n = 2
            while !used.insert(candidate.lowercased()).inserted {
                let suffix = " (\(n))"
                candidate = String(base.prefix(31 - suffix.count)) + suffix
                n += 1
            }
            return candidate
        }
    }

    static func writeSheet(_ rows: [[String]], strings: inout SharedStrings, sink: ZipWriter.EntrySink,
                           progress: (Int) -> Void) throws {
        guard rows.count <= maxRows else {
            throw ConversionError.unsupported("more than \(maxRows.formatted()) rows to XLSX")
        }
        let width = rows.reduce(0) { max($0, $1.count) }
        guard width <= maxColumns else { throw ConversionError.unsupported("more than \(maxColumns.formatted()) columns to XLSX") }
        let columns = (0..<max(width, 1)).map { Array(columnName($0).utf8) }
        var out: [UInt8] = []
        out.reserveCapacity(1 << 21)
        out.append(contentsOf: Array("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
        """.utf8))
        if width > 0, !rows.isEmpty {
            out.append(contentsOf: Array("<dimension ref=\"A1:\(columnName(width - 1))\(rows.count)\"/>".utf8))
        }
        out.append(contentsOf: Array("<sheetData>".utf8))
        for (r, row) in rows.enumerated() {
            guard row.contains(where: { !$0.isEmpty }) else { continue }
            var number: [UInt8] = []
            appendInt(r + 1, to: &number)
            out.append(contentsOf: Array("<row r=\"".utf8))
            out.append(contentsOf: number)
            out.append(contentsOf: [34, 62]) // ">
            for (c, cell) in row.enumerated() where !cell.isEmpty {
                out.append(contentsOf: [60, 99, 32, 114, 61, 34]) // <c r="
                out.append(contentsOf: columns[c])
                out.append(contentsOf: number)
                out.append(34) // "
                if let date = DateCell.parse(cell) {
                    out.append(contentsOf: Array(" s=\"\(date.style)\"><v>".utf8))
                    out.append(contentsOf: Array(date.serial.utf8))
                } else if CellText.isPlainNumber(cell) {
                    out.append(contentsOf: [62, 60, 118, 62]) // ><v>
                    out.append(contentsOf: cell.utf8)
                } else {
                    out.append(contentsOf: Array(" t=\"s\"><v>".utf8))
                    appendInt(strings.index(of: cell), to: &out)
                }
                out.append(contentsOf: [60, 47, 118, 62, 60, 47, 99, 62]) // </v></c>
            }
            out.append(contentsOf: Array("</row>".utf8))
            if out.count >= 1 << 20 {
                try sink.write(out)
                out.removeAll(keepingCapacity: true)
                progress(r + 1)
            }
        }
        out.append(contentsOf: Array("</sheetData></worksheet>".utf8))
        try sink.write(out)
        progress(rows.count)
    }

    /// 0 → A, 25 → Z, 26 → AA.
    static func columnName(_ index: Int) -> String {
        var index = index
        var name = ""
        repeat {
            name.insert(Character(Unicode.Scalar(UInt8(65 + index % 26))), at: name.startIndex)
            index = index / 26 - 1
        } while index >= 0
        return name
    }

    static func appendInt(_ value: Int, to out: inout [UInt8]) {
        if value < 10 {
            out.append(UInt8(48 + value))
            return
        }
        var digits: [UInt8] = []
        var value = value
        while value > 0 {
            digits.append(UInt8(48 + value % 10))
            value /= 10
        }
        out.append(contentsOf: digits.reversed())
    }

    struct SharedStrings {
        private var indices: [String: Int] = [:]
        private(set) var strings: [String] = []
        private(set) var references = 0

        mutating func index(of string: String) -> Int {
            references += 1
            if let index = indices[string] { return index }
            indices[string] = strings.count
            strings.append(string)
            return strings.count - 1
        }

        func write(to sink: ZipWriter.EntrySink) throws {
            var out: [UInt8] = []
            out.reserveCapacity(1 << 21)
            out.append(contentsOf: Array("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="\(references)" uniqueCount="\(strings.count)">
            """.utf8))
            for string in strings {
                let preserve = string.first.map { $0.isWhitespace } == true || string.last.map { $0.isWhitespace } == true
                out.append(contentsOf: Array((preserve ? "<si><t xml:space=\"preserve\">" : "<si><t>").utf8))
                XMLText.appendEscaped(string, to: &out)
                out.append(contentsOf: Array("</t></si>".utf8))
                if out.count >= 1 << 20 {
                    try sink.write(out)
                    out.removeAll(keepingCapacity: true)
                }
            }
            out.append(contentsOf: Array("</sst>".utf8))
            try sink.write(out)
        }
    }

    static func contentTypes(sheetCount: Int) -> String {
        let sheets = (1...max(sheetCount, 1)).map {
            "<Override PartName=\"/xl/worksheets/sheet\($0).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>"
        }.joined()
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">\
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
        <Default Extension="xml" ContentType="application/xml"/>\
        <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>\
        \(sheets)\
        <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>\
        <Override PartName="/xl/sharedStrings.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/>\
        </Types>
        """
    }

    static let rootRelationships = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
    <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>\
    </Relationships>
    """

    static func workbook(_ names: [String]) -> String {
        let sheets = names.enumerated().map { index, name in
            var escaped: [UInt8] = []
            XMLText.appendEscaped(name, to: &escaped, attribute: true)
            return "<sheet name=\"\(String(decoding: escaped, as: UTF8.self))\" sheetId=\"\(index + 1)\" r:id=\"rId\(index + 1)\"/>"
        }.joined()
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" \
        xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">\
        <sheets>\(sheets)</sheets></workbook>
        """
    }

    static func workbookRelationships(sheetCount: Int) -> String {
        let base = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let sheets = (1...max(sheetCount, 1)).map {
            "<Relationship Id=\"rId\($0)\" Type=\"\(base)/worksheet\" Target=\"worksheets/sheet\($0).xml\"/>"
        }.joined()
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
        \(sheets)\
        <Relationship Id="rId\(sheetCount + 1)" Type="\(base)/styles" Target="styles.xml"/>\
        <Relationship Id="rId\(sheetCount + 2)" Type="\(base)/sharedStrings" Target="sharedStrings.xml"/>\
        </Relationships>
        """
    }

    /// Style 0 is General; styles 1–5 are the date spellings of `DateCell.Pattern`, in its order.
    static let styles: String = {
        let formats = DateCell.Pattern.allCases.enumerated().map { index, pattern in
            "<numFmt numFmtId=\"\(164 + index)\" formatCode=\"\(pattern.excelCode.replacingOccurrences(of: "\"", with: "&quot;"))\"/>"
        }.joined()
        let xfs = DateCell.Pattern.allCases.indices.map {
            "<xf numFmtId=\"\(164 + $0)\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\" applyNumberFormat=\"1\"/>"
        }.joined()
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">\
        <numFmts count="\(DateCell.Pattern.allCases.count)">\(formats)</numFmts>\
        <fonts count="1"><font><sz val="12"/><name val="Calibri"/><family val="2"/></font></fonts>\
        <fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills>\
        <borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>\
        <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>\
        <cellXfs count="\(1 + DateCell.Pattern.allCases.count)"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>\(xfs)</cellXfs>\
        <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>\
        </styleSheet>
        """
    }()

    // MARK: read

    /// Every worksheet, in workbook order, named as in the workbook.
    static func read(_ url: URL) throws -> [Table] {
        let zip = try ZipReader(url: url)
        let unreadable = ConversionError.unreadable(url.lastPathComponent)
        var workbookPath = "xl/workbook.xml"
        if let rels = try zip.read("_rels/.rels"),
           let target = relationships(rels).first(where: { $0.type.hasSuffix("/officeDocument") })?.target {
            workbookPath = resolve(target, base: "")
        }
        guard let workbookXML = try zip.read(workbookPath) else { throw unreadable }
        let directory = (workbookPath as NSString).deletingLastPathComponent
        let relsPath = (directory.isEmpty ? "" : directory + "/") + "_rels/" + (workbookPath as NSString).lastPathComponent + ".rels"
        let rels = try zip.read(relsPath).map(relationships) ?? []
        let byID = Dictionary(rels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        let workbook = XMLElements.collect(workbookXML, names: ["sheet", "workbookPr"])
        let date1904 = workbook.contains { element in
            element.name == "workbookPr" && ["1", "true"].contains(element.attributes["date1904"]?.lowercased() ?? "")
        }
        var strings: [String] = []
        if let target = rels.first(where: { $0.type.hasSuffix("/sharedStrings") })?.target,
           let data = try zip.read(resolve(target, base: directory)) {
            strings = sharedStrings(data)
        }
        var dateStyles: [Int: DateCell.Pattern] = [:]
        if let target = rels.first(where: { $0.type.hasSuffix("/styles") })?.target,
           let data = try zip.read(resolve(target, base: directory)) {
            dateStyles = DateCell.styles(data)
        }

        var tables: [Table] = []
        for sheet in workbook where sheet.name == "sheet" {
            guard let id = sheet.attributes.first(where: { $0.key == "id" || $0.key.hasSuffix(":id") })?.value,
                  let rel = byID[id], rel.type.hasSuffix("/worksheet"),
                  let data = try zip.read(resolve(rel.target, base: directory))
            else { continue }
            let rows = readSheet(data, strings: strings, dateStyles: dateStyles, date1904: date1904)
            tables.append(Table(name: sheet.attributes["name"] ?? "Sheet\(tables.count + 1)", rows: rows))
        }
        guard !tables.isEmpty else { throw unreadable }
        return tables
    }

    struct Relationship {
        let id: String
        let type: String
        let target: String
    }

    static func relationships(_ data: Data) -> [Relationship] {
        XMLElements.collect(data, names: ["Relationship"]).compactMap { element in
            guard let id = element.attributes["Id"], let target = element.attributes["Target"],
                  element.attributes["TargetMode"] != "External"
            else { return nil }
            return Relationship(id: id, type: element.attributes["Type"] ?? "", target: target)
        }
    }

    /// A relationship target inside the package: absolute ("/xl/…") or relative to the part's folder.
    static func resolve(_ target: String, base: String) -> String {
        var parts: [Substring] = target.hasPrefix("/") ? [] : base.split(separator: "/")
        for part in target.split(separator: "/") {
            if part == ".." { _ = parts.popLast() } else if part != "." { parts.append(part) }
        }
        return parts.joined(separator: "/")
    }

    static func sharedStrings(_ data: Data) -> [String] {
        var strings: [String] = []
        data.withUnsafeBytes { bytes in
            var scan = XMLScan(bytes: bytes)
            var text: [UInt8] = []
            var inItem = false, inPhonetic = false
            while let tag = scan.nextTag() {
                if scan.named(tag, "si") {
                    if tag.isEnd {
                        strings.append(XMLText.decodeEscapes(String(decoding: text, as: UTF8.self)))
                        inItem = false
                    } else if tag.isEmpty {
                        strings.append("")
                    } else {
                        text.removeAll(keepingCapacity: true)
                        inItem = true
                    }
                } else if scan.named(tag, "rPh") {
                    inPhonetic = !tag.isEnd && !tag.isEmpty
                } else if scan.named(tag, "t"), inItem, !inPhonetic, !tag.isEnd, !tag.isEmpty {
                    scan.text(into: &text)
                }
            }
        }
        return strings
    }

    static func readSheet(_ data: Data, strings: [String], dateStyles: [Int: DateCell.Pattern], date1904: Bool) -> [[String]] {
        var rows: [[String]] = []
        data.withUnsafeBytes { bytes in
            var scan = XMLScan(bytes: bytes)
            var row = -1
            var nextColumn = 0
            var column = 0
            var type: [UInt8] = []
            var style = 0
            var value: [UInt8] = []
            var inline: [UInt8] = []
            var scratch: [UInt8] = []
            var inCell = false, inInline = false, inPhonetic = false

            func store(_ text: String) {
                guard !text.isEmpty, row >= 0 else { return }
                if rows.count <= row { rows.append(contentsOf: Array(repeating: [], count: row + 1 - rows.count)) }
                if rows[row].count <= column {
                    rows[row].append(contentsOf: Array(repeating: "", count: column + 1 - rows[row].count))
                }
                rows[row][column] = text
            }

            while let tag = scan.nextTag() {
                if scan.named(tag, "c") {
                    if tag.isEnd {
                        if inCell {
                            store(cellText(type: type, style: style, value: value, inline: inline, strings: strings,
                                           dateStyles: dateStyles, date1904: date1904))
                        }
                        inCell = false
                        continue
                    }
                    column = scan.attribute(tag, "r").map { scan.columnIndex($0) } ?? nextColumn
                    nextColumn = column + 1
                    type = scan.attribute(tag, "t").map { Array(UnsafeRawBufferPointer(rebasing: bytes[$0])) } ?? []
                    style = scan.attribute(tag, "s").map { scan.integer($0) } ?? 0
                    value.removeAll(keepingCapacity: true)
                    inline.removeAll(keepingCapacity: true)
                    inCell = !tag.isEmpty
                } else if scan.named(tag, "row") {
                    guard !tag.isEnd else { continue }
                    row = scan.attribute(tag, "r").map { scan.integer($0) - 1 } ?? row + 1
                    row = max(row, 0)
                    nextColumn = 0
                } else if scan.named(tag, "v") {
                    if inCell, !tag.isEnd, !tag.isEmpty { scan.text(into: &value) }
                } else if scan.named(tag, "is") {
                    inInline = !tag.isEnd && !tag.isEmpty
                } else if scan.named(tag, "rPh") {
                    inPhonetic = !tag.isEnd && !tag.isEmpty
                } else if scan.named(tag, "t") {
                    if inInline, !inPhonetic, !tag.isEnd, !tag.isEmpty { scan.text(into: &inline) }
                } else if scan.named(tag, "f") {
                    if !tag.isEnd, !tag.isEmpty {
                        scratch.removeAll(keepingCapacity: true)
                        scan.text(into: &scratch)
                    }
                }
            }
        }
        return rows
    }

    static func cellText(type: [UInt8], style: Int, value: [UInt8], inline: [UInt8], strings: [String],
                         dateStyles: [Int: DateCell.Pattern], date1904: Bool) -> String {
        let raw = String(decoding: value, as: UTF8.self)
        switch String(decoding: type, as: UTF8.self) {
        case "s":
            guard let index = Int(raw.trimmingCharacters(in: .whitespaces)), strings.indices.contains(index) else { return "" }
            return strings[index]
        case "inlineStr": return XMLText.decodeEscapes(String(decoding: inline, as: UTF8.self))
        case "b": return raw == "1" ? "TRUE" : "FALSE"
        case "str", "e", "d": return raw
        default:
            guard !raw.isEmpty else { return "" }
            if let pattern = dateStyles[style], let serial = Double(raw) {
                return DateCell.format(serial: serial, pattern: pattern, date1904: date1904) ?? raw
            }
            return formatNumber(raw)
        }
    }

    /// Our own plain numbers as written; anything else at Excel's 15 significant digits ("0.30000000000000004" → "0.3").
    static func formatNumber(_ raw: String) -> String {
        if CellText.isPlainNumber(raw) { return raw }
        guard let value = Double(raw), value.isFinite else { return raw }
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        var text = String(format: "%.15g", value)
        if text.contains("."), !text.contains("e") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text
    }
}

/// ISO dates in cells ↔ Excel date serials (1900 system: days since 1899-12-30, valid from 1900-03-01).
enum DateCell {
    /// The spellings that become dates, each with its own number format so XLSX → CSV writes them back the same way.
    enum Pattern: Int, CaseIterable, Sendable {
        case date, dateTimeSeconds, dateTimeMinutes, isoSeconds, isoMinutes, time

        var excelCode: String {
            switch self {
            case .date: "yyyy-mm-dd"
            case .dateTimeSeconds: "yyyy-mm-dd hh:mm:ss"
            case .dateTimeMinutes: "yyyy-mm-dd hh:mm"
            case .isoSeconds: "yyyy-mm-dd\"T\"hh:mm:ss"
            case .isoMinutes: "yyyy-mm-dd\"T\"hh:mm"
            case .time: "hh:mm:ss"
            }
        }
    }

    /// The serial number text and the style index (1-based in our styles.xml) of an ISO date cell, else nil.
    static func parse(_ text: String) -> (serial: String, style: Int)? {
        let count = text.utf8.count
        guard count == 10 || count == 16 || count == 19 else { return nil }
        var text = text
        return text.withUTF8 { b -> (String, Int)? in
            func number(_ range: Range<Int>) -> Int? {
                var value = 0
                for i in range {
                    guard CellText.isDigit(b[i]) else { return nil }
                    value = value * 10 + Int(b[i] - 48)
                }
                return value
            }
            guard b[4] == UInt8(ascii: "-"), b[7] == UInt8(ascii: "-"),
                  let year = number(0..<4), let month = number(5..<7), let day = number(8..<10),
                  (1...12).contains(month), day >= 1, day <= daysIn(month: month, year: year),
                  year >= 1900, year <= 9999, (year, month) >= (1900, 3)
            else { return nil }
            var seconds = 0
            var pattern = Pattern.date
            if count > 10 {
                let separator = b[10]
                guard separator == UInt8(ascii: " ") || separator == UInt8(ascii: "T"), b[13] == UInt8(ascii: ":"),
                      let hour = number(11..<13), let minute = number(14..<16), hour < 24, minute < 60
                else { return nil }
                seconds = hour * 3600 + minute * 60
                if count == 19 {
                    guard b[16] == UInt8(ascii: ":"), let second = number(17..<19), second < 60 else { return nil }
                    seconds += second
                }
                pattern = switch (separator == UInt8(ascii: "T"), count == 19) {
                case (false, true): .dateTimeSeconds
                case (false, false): .dateTimeMinutes
                case (true, true): .isoSeconds
                case (true, false): .isoMinutes
                }
            }
            let days = daysFromCivil(year, month, day) - daysFromCivil(1899, 12, 30)
            let serial = seconds == 0 ? String(days) : "\(Double(days) + Double(seconds) / 86_400)"
            return (serial, pattern.rawValue + 1)
        }
    }

    static func format(serial: Double, pattern: Pattern, date1904: Bool) -> String? {
        guard serial.isFinite, serial >= 0, serial < 2_958_466 else { return nil }
        var days = Int(serial.rounded(.down))
        var seconds = Int(((serial - Double(days)) * 86_400).rounded())
        if seconds >= 86_400 { days += 1; seconds -= 86_400 }
        // 1900 system: serial 60 is Excel's phantom 1900-02-29, so serials below 61 start a day later.
        let base = date1904 ? daysFromCivil(1904, 1, 1) : (days < 61 ? daysFromCivil(1899, 12, 31) : daysFromCivil(1899, 12, 30))
        let (year, month, day) = civilFromDays(base + days)
        // String(format:) is the slowest part of a big sheet's export; digits by hand.
        func digits(_ value: Int, _ count: Int) -> String {
            var bytes = [UInt8](repeating: 48, count: count)
            var value = value
            for index in stride(from: count - 1, through: 0, by: -1) {
                bytes[index] = UInt8(48 + value % 10)
                value /= 10
            }
            return String(decoding: bytes, as: UTF8.self)
        }
        let date = digits(year, 4) + "-" + digits(month, 2) + "-" + digits(day, 2)
        let hm = digits(seconds / 3600, 2) + ":" + digits(seconds / 60 % 60, 2)
        let hms = hm + ":" + digits(seconds % 60, 2)
        return switch pattern {
        case .date: date
        case .dateTimeSeconds: "\(date) \(hms)"
        case .dateTimeMinutes: "\(date) \(hm)"
        case .isoSeconds: "\(date)T\(hms)"
        case .isoMinutes: "\(date)T\(hm)"
        case .time: hms
        }
    }

    /// Date styles of a workbook: cellXfs index → how to write the date. Our own codes map back exactly; other date
    /// formats (Excel's built-in 14–22, 45–47 and custom codes with y/d/h/s) become ISO date, date-time or time.
    static func styles(_ data: Data) -> [Int: Pattern] {
        let elements = XMLElements.collect(data, names: ["numFmt", "xf"])
        var codes: [Int: String] = [:]
        for element in elements where element.name == "numFmt" {
            if let id = element.attributes["numFmtId"].flatMap(Int.init), let code = element.attributes["formatCode"] {
                codes[id] = code
            }
        }
        var result: [Int: Pattern] = [:]
        for (index, element) in elements.filter({ $0.name == "xf" && $0.parent == "cellXfs" }).enumerated() {
            guard let id = element.attributes["numFmtId"].flatMap(Int.init) else { continue }
            if let pattern = pattern(id: id, code: codes[id]) { result[index] = pattern }
        }
        return result
    }

    static func pattern(id: Int, code: String?) -> Pattern? {
        switch id {
        case 14...17, 27...36, 50...58: return .date
        case 18...21, 45...47: return .time
        case 22: return .dateTimeSeconds
        default: break
        }
        guard let code else { return nil }
        if let own = Pattern.allCases.first(where: { $0.excelCode == code }) { return own }
        // Drop quoted text, escaped characters and [colour]/[$-locale] sections, then look for date/time letters.
        var plain = ""
        var inQuotes = false, inBrackets = false, escaped = false
        for character in code {
            if escaped { escaped = false; continue }
            switch character {
            case "\\": escaped = true
            case "\"": inQuotes.toggle()
            case "[" where !inQuotes: inBrackets = true
            case "]" where !inQuotes: inBrackets = false
            default: if !inQuotes && !inBrackets { plain.append(character) }
            }
        }
        let lower = plain.lowercased()
        let hasDate = lower.contains("y") || lower.contains("d")
        let hasTime = lower.contains("h") || lower.contains("s")
        if hasDate && hasTime { return .dateTimeSeconds }
        if hasDate { return .date }
        if hasTime { return .time }
        return nil
    }

    static func daysIn(month: Int, year: Int) -> Int {
        switch month {
        case 2: (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    /// Days since 1970-01-01 (Howard Hinnant's algorithm).
    static func daysFromCivil(_ year: Int, _ month: Int, _ day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    static func civilFromDays(_ days: Int) -> (Int, Int, Int) {
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (month <= 2 ? 1 : 0), month, day)
    }
}

/// XML text escaping for cell strings, including OOXML's `_xHHHH_` escapes for control characters.
enum XMLText {
    static func appendEscaped(_ string: String, to out: inout [UInt8], attribute: Bool = false) {
        var string = string
        string.withUTF8 { b in
            var i = 0
            while i < b.count {
                let byte = b[i]
                switch byte {
                case UInt8(ascii: "&"): out.append(contentsOf: Array("&amp;".utf8))
                case UInt8(ascii: "<"): out.append(contentsOf: Array("&lt;".utf8))
                case UInt8(ascii: ">"): out.append(contentsOf: Array("&gt;".utf8))
                case UInt8(ascii: "\"") where attribute: out.append(contentsOf: Array("&quot;".utf8))
                case 0x0D: out.append(contentsOf: Array("&#13;".utf8)) // XML parsers turn a raw CR into LF
                case 0x09, 0x0A:
                    if attribute { out.append(contentsOf: Array("&#\(byte);".utf8)) } else { out.append(byte) }
                case 0..<0x20: out.append(contentsOf: Array(String(format: "_x%04X_", byte).utf8))
                case UInt8(ascii: "_") where looksLikeEscape(b, at: i):
                    out.append(contentsOf: Array("_x005F_".utf8)) // a literal "_x0041_" must not turn into "A"
                default: out.append(byte)
                }
                i += 1
            }
        }
    }

    /// `_xHHHH_` at `i`.
    static func looksLikeEscape(_ b: UnsafeBufferPointer<UInt8>, at i: Int) -> Bool {
        guard i + 6 < b.count, b[i] == UInt8(ascii: "_"), b[i + 1] == UInt8(ascii: "x"), b[i + 6] == UInt8(ascii: "_")
        else { return false }
        return (i + 2..<i + 6).allSatisfy { isHex(b[$0]) }
    }

    static func isHex(_ byte: UInt8) -> Bool {
        CellText.isDigit(byte) || (65...70).contains(byte) || (97...102).contains(byte)
    }

    /// Undoes `_xHHHH_` escapes (after entity decoding).
    static func decodeEscapes(_ string: String) -> String {
        guard string.contains("_x") else { return string }
        var string = string
        return string.withUTF8 { b in
            var out: [UInt8] = []
            out.reserveCapacity(b.count)
            var i = 0
            while i < b.count {
                if looksLikeEscape(b, at: i),
                   let value = UInt32(String(decoding: UnsafeBufferPointer(rebasing: b[(i + 2)..<(i + 6)]), as: UTF8.self), radix: 16),
                   let scalar = Unicode.Scalar(value) {
                    out.append(contentsOf: Array(String(Character(scalar)).utf8))
                    i += 7
                } else {
                    out.append(b[i])
                    i += 1
                }
            }
            return String(decoding: out, as: UTF8.self)
        }
    }
}

/// A fast forward-only scanner for the big, simple parts (sheets, shared strings): element tags by local name (any
/// namespace prefix), attribute values, and entity-decoded text. Comments, CDATA, processing instructions handled.
struct XMLScan {
    struct Tag {
        let name: Range<Int>
        let attributes: Range<Int>
        let isEnd: Bool
        let isEmpty: Bool
    }

    let bytes: UnsafeRawBufferPointer
    var i = 0

    init(bytes: UnsafeRawBufferPointer) {
        self.bytes = bytes
    }

    mutating func nextTag() -> Tag? {
        let n = bytes.count
        while i < n {
            guard let lt = find(UInt8(ascii: "<"), from: i) else { i = n; return nil }
            i = lt + 1
            guard i < n else { return nil }
            let first = bytes[i]
            if first == UInt8(ascii: "?") { skip(past: "?>"); continue }
            if first == UInt8(ascii: "!") {
                if starts(with: "!--", at: i) { skip(past: "-->") } else if starts(with: "![CDATA[", at: i) { skip(past: "]]>") } else { skip(past: ">") }
                continue
            }
            let isEnd = first == UInt8(ascii: "/")
            if isEnd { i += 1 }
            var nameStart = i
            while i < n, !isSpace(bytes[i]), bytes[i] != UInt8(ascii: ">"), bytes[i] != UInt8(ascii: "/") {
                if bytes[i] == UInt8(ascii: ":") { nameStart = i + 1 }
                i += 1
            }
            let name = nameStart..<i
            let attributesStart = i
            var quote: UInt8 = 0
            while i < n {
                let byte = bytes[i]
                if quote != 0 {
                    if byte == quote { quote = 0 }
                } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                    quote = byte
                } else if byte == UInt8(ascii: ">") {
                    break
                }
                i += 1
            }
            let isEmpty = i > attributesStart && bytes[i - 1] == UInt8(ascii: "/")
            let tag = Tag(name: name, attributes: attributesStart..<(isEmpty ? i - 1 : i), isEnd: isEnd, isEmpty: isEmpty)
            i += 1
            return tag
        }
        return nil
    }

    func named(_ tag: Tag, _ name: StaticString) -> Bool {
        guard tag.name.count == name.utf8CodeUnitCount else { return false }
        let expected = UnsafeRawBufferPointer(start: name.utf8Start, count: name.utf8CodeUnitCount)
        for k in 0..<expected.count where bytes[tag.name.lowerBound + k] != expected[k] { return false }
        return true
    }

    /// The raw (undecoded) value of the attribute with this exact (unprefixed) name.
    func attribute(_ tag: Tag, _ name: StaticString) -> Range<Int>? {
        let wanted = UnsafeRawBufferPointer(start: name.utf8Start, count: name.utf8CodeUnitCount)
        var k = tag.attributes.lowerBound
        let end = tag.attributes.upperBound
        while k < end {
            while k < end, isSpace(bytes[k]) { k += 1 }
            let nameStart = k
            while k < end, bytes[k] != UInt8(ascii: "="), !isSpace(bytes[k]) { k += 1 }
            let nameEnd = k
            while k < end, bytes[k] != UInt8(ascii: "\"") && bytes[k] != UInt8(ascii: "'") { k += 1 }
            guard k < end else { return nil }
            let quote = bytes[k]
            k += 1
            let valueStart = k
            while k < end, bytes[k] != quote { k += 1 }
            let value = valueStart..<k
            k += 1
            if nameEnd - nameStart == wanted.count,
               (0..<wanted.count).allSatisfy({ bytes[nameStart + $0] == wanted[$0] }) {
                return value
            }
        }
        return nil
    }

    func integer(_ range: Range<Int>) -> Int {
        var value = 0
        for k in range where CellText.isDigit(bytes[k]) { value = value * 10 + Int(bytes[k] - 48) }
        return value
    }

    /// "AB12" → 27.
    func columnIndex(_ range: Range<Int>) -> Int {
        var value = 0
        for k in range {
            let byte = bytes[k] & 0xDF // upper case
            guard byte >= 65, byte <= 90 else { break }
            value = value * 26 + Int(byte - 64)
        }
        return max(value - 1, 0)
    }

    /// Appends the decoded text up to the next element tag (CDATA sections included, comments skipped).
    mutating func text(into out: inout [UInt8]) {
        let n = bytes.count
        while i < n {
            let lt = find(UInt8(ascii: "<"), from: i) ?? n
            decodeEntities(i..<lt, into: &out)
            i = lt
            guard i < n else { return }
            if starts(with: "<![CDATA[", at: i) {
                let start = i + 9
                i = start
                skip(past: "]]>")
                out.append(contentsOf: UnsafeRawBufferPointer(rebasing: bytes[start..<max(start, i - 3)]))
            } else if starts(with: "<!--", at: i) {
                skip(past: "-->")
            } else {
                return
            }
        }
    }

    private func decodeEntities(_ range: Range<Int>, into out: inout [UInt8]) {
        var k = range.lowerBound
        while k < range.upperBound {
            let byte = bytes[k]
            guard byte == UInt8(ascii: "&"), let semicolon = find(UInt8(ascii: ";"), from: k, limit: min(range.upperBound, k + 12))
            else {
                out.append(byte)
                k += 1
                continue
            }
            let entity = String(decoding: UnsafeRawBufferPointer(rebasing: bytes[(k + 1)..<semicolon]), as: UTF8.self)
            var scalar: UInt32?
            switch entity {
            case "amp": scalar = 38
            case "lt": scalar = 60
            case "gt": scalar = 62
            case "quot": scalar = 34
            case "apos": scalar = 39
            default:
                if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
                    scalar = UInt32(entity.dropFirst(2), radix: 16)
                } else if entity.hasPrefix("#") {
                    scalar = UInt32(entity.dropFirst())
                }
            }
            if let scalar, let unicode = Unicode.Scalar(scalar) {
                out.append(contentsOf: Array(String(Character(unicode)).utf8))
                k = semicolon + 1
            } else {
                out.append(byte)
                k += 1
            }
        }
    }

    private func find(_ byte: UInt8, from start: Int, limit: Int? = nil) -> Int? {
        let end = limit ?? bytes.count
        guard start < end, let base = bytes.baseAddress else { return nil }
        guard let found = memchr(base + start, Int32(byte), end - start) else { return nil }
        return base.distance(to: UnsafeRawPointer(found))
    }

    private func starts(with literal: StaticString, at position: Int) -> Bool {
        let count = literal.utf8CodeUnitCount
        guard position + count <= bytes.count else { return false }
        return memcmp(bytes.baseAddress! + position, literal.utf8Start, count) == 0
    }

    private mutating func skip(past literal: StaticString) {
        let count = literal.utf8CodeUnitCount
        while i < bytes.count {
            guard let candidate = find(literal.utf8Start.pointee, from: i) else { i = bytes.count; return }
            if starts(with: literal, at: candidate) {
                i = candidate + count
                return
            }
            i = candidate + 1
        }
    }

    private func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }
}

/// Attributes of selected elements of a small XML part (workbook, relationships, styles), via XMLParser.
enum XMLElements {
    struct Element {
        let name: String
        let parent: String
        let attributes: [String: String]
    }

    static func collect(_ data: Data, names: Set<String>) -> [Element] {
        let collector = Collector(names: names)
        let parser = XMLParser(data: data)
        parser.delegate = collector
        parser.shouldResolveExternalEntities = false
        parser.parse()
        return collector.elements
    }

    private final class Collector: NSObject, XMLParserDelegate {
        let names: Set<String>
        var elements: [Element] = []
        var stack: [String] = []

        init(names: Set<String>) {
            self.names = names
        }

        private static func local(_ name: String) -> String {
            name.split(separator: ":").last.map(String.init) ?? name
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            let name = Self.local(elementName)
            if names.contains(name) {
                var plain: [String: String] = [:]
                for (key, value) in attributes {
                    // Keep prefixed keys as they are ("r:id"), and also unprefixed ones under their own name.
                    plain[key] = value
                }
                elements.append(Element(name: name, parent: stack.last ?? "", attributes: plain))
            }
            stack.append(name)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            _ = stack.popLast()
        }
    }
}
