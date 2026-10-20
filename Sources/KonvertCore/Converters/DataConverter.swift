import Foundation
import UniformTypeIdentifiers

/// CSV ↔ JSON ↔ XLSX through one table model (`Table`), with no LibreOffice: CSV/TSV parsing with delimiter and
/// encoding detection (`CSV`), JSON that keeps key order and numbers as written (`JSONText`), and our own OOXML
/// reader/writer (`XLSX`). A workbook with several sheets becomes a folder with one CSV/JSON per sheet.
/// XLSX → PDF stays with LibreOffice (`OfficeConverter`), CSV/JSON → PDF with the text layout (`DocumentConverter`).
public struct DataConverter: Converter {
    public init() {}

    enum Kind {
        case csv, tsv, json, xlsx
    }

    static func kind(of type: UTType) -> Kind? {
        if type.conforms(to: .commaSeparatedText) { return .csv }
        if type.conforms(to: .tabSeparatedText) { return .tsv }
        if type.conforms(to: .json) { return .json }
        if type.identifier == Format.xlsx.typeIdentifier || type.preferredFilenameExtension == "xlsx" { return .xlsx }
        return nil
    }

    /// CSV, TSV, JSON or XLSX: the "Data" kind of the wheel filter.
    public static func isTabular(_ type: UTType) -> Bool { kind(of: type) != nil }

    public func outputs(for type: UTType) -> [Format] {
        switch Self.kind(of: type) {
        case .csv: [.xlsx, .json]
        case .tsv: [.xlsx, .csv, .json]
        case .json: [.csv, .xlsx]
        case .xlsx: [.csv, .json]
        case nil: []
        }
    }

    public func convert(_ request: ConversionRequest) async throws -> URL {
        guard let type = ConversionEngine.contentType(of: request.input), let kind = Self.kind(of: type) else {
            throw ConversionError.unsupported(request.input.lastPathComponent)
        }
        let progress = request.options.progress
        let tables = try Self.load(request.input, kind: kind, name: request.baseName)
        try Task.checkCancellation()
        progress?(0.3)
        switch request.format {
        case .xlsx:
            try XLSX.write(tables, to: request.output) { value in progress?(0.3 + 0.7 * value) }
            return request.output
        case .csv, .json:
            let write: (Table, URL) throws -> Void = { table, url in
                let data = request.format == .csv ? CSV.write(Self.padded(table.rows)) : JSONText.records(table.rows)
                try data.write(to: url)
            }
            guard tables.count > 1 else {
                try write(tables[0], request.output)
                return request.output
            }
            // One file per sheet, in a folder the engine names "<book> CSV".
            let folder = request.workDirectory.appendingPathComponent("sheets", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var used = Set<String>()
            for table in tables {
                var name = Self.fileName(table.name)
                var n = 2
                while !used.insert(name.lowercased()).inserted {
                    name = "\(Self.fileName(table.name)) \(n)"
                    n += 1
                }
                try write(table, folder.appendingPathComponent(name).appendingPathExtension(request.format.fileExtension))
            }
            return folder
        default:
            throw ConversionError.unsupported("\(request.input.lastPathComponent) to \(request.format.name)")
        }
    }

    static func load(_ url: URL, kind: Kind, name: String) throws -> [Table] {
        switch kind {
        case .csv, .tsv:
            return [Table(name: name, rows: CSV.parse(try Data(contentsOf: url, options: .alwaysMapped)).rows)]
        case .json:
            return [Table(name: name, rows: try JSONText.table(from: JSONText.parse(try Data(contentsOf: url, options: .alwaysMapped))))]
        case .xlsx:
            return try XLSX.read(url)
        }
    }

    /// Rows padded to the widest one, as spreadsheet apps export them.
    static func padded(_ rows: [[String]]) -> [[String]] {
        let width = rows.reduce(0) { max($0, $1.count) }
        guard rows.contains(where: { $0.count != width }) else { return rows }
        return rows.map { $0.count == width ? $0 : $0 + Array(repeating: "", count: width - $0.count) }
    }

    /// A sheet name as a file name: no "/" or ":", not hidden, not empty.
    static func fileName(_ sheet: String) -> String {
        var name = sheet.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        while name.hasPrefix(".") { name.removeFirst() }
        name = name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "Sheet" : name
    }
}

public extension Format {
    static let xlsx = Format(id: "xlsx", name: "XLSX", typeIdentifier: "org.openxmlformats.spreadsheetml.sheet", kind: .data)
    static let json = Format(id: "json", name: "JSON", typeIdentifier: "public.json", kind: .data)
}
