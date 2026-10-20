import Foundation

/// A sheet of text cells: what CSV, JSON and XLSX convert through. Rows keep their own length (ragged CSVs stay ragged).
public struct Table: Sendable, Equatable {
    public var name: String
    public var rows: [[String]]

    public init(name: String, rows: [[String]]) {
        self.name = name
        self.rows = rows
    }

    /// Widest row.
    public var width: Int { rows.reduce(0) { max($0, $1.count) } }
}

/// What a cell's text looks like, decided the same way for XLSX and JSON so CSV → XLSX/JSON → CSV gives back the bytes.
enum CellText {
    /// Plain decimal: `-?(0|[1-9][0-9]*)(\.[0-9]+)?` with at most 15 digits (Excel's precision). "007", "1e5", "+3",
    /// "3,14" and 16-digit IDs stay text, so they come back exactly as written.
    static func isPlainNumber(_ text: String) -> Bool {
        guard text.utf8.count <= 17 else { return false }
        var text = text
        return text.withUTF8 { isPlainNumber($0) }
    }

    static func isPlainNumber(_ b: UnsafeBufferPointer<UInt8>) -> Bool {
        let n = b.count
        guard n > 0, n <= 17 else { return false }
        var i = 0
        if b[0] == UInt8(ascii: "-") { i = 1 }
        guard i < n, isDigit(b[i]) else { return false }
        var digits = 0
        if b[i] == UInt8(ascii: "0") {
            i += 1
            digits = 1
        } else {
            while i < n, isDigit(b[i]) { i += 1; digits += 1 }
        }
        if i < n {
            guard b[i] == UInt8(ascii: "."), i + 1 < n else { return false }
            i += 1
            while i < n, isDigit(b[i]) { i += 1; digits += 1 }
            guard i == n else { return false }
        }
        return digits <= 15
    }

    @inline(__always) static func isDigit(_ byte: UInt8) -> Bool { byte >= 48 && byte <= 57 }
}

enum TextDecoding {
    /// The file as UTF-8 bytes: UTF-8 with or without BOM, UTF-16 with BOM, else Windows-1252 (old Excel exports).
    static func utf8(_ data: Data) -> Data {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return data.dropFirst(3) }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return Data((String(data: data, encoding: .utf16) ?? "").utf8)
        }
        if String(data: data, encoding: .utf8) != nil { return data }
        return Data((String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)).utf8)
    }

    static func string(_ data: Data) -> String {
        String(decoding: utf8(data), as: UTF8.self)
    }
}

/// RFC 4180 CSV with the real-world extras: `,` `;` or tab (detected), CRLF/LF/CR, quotes doubled inside quoted fields,
/// UTF-8 with or without BOM, Windows-1252 fallback. Written back as UTF-8 without BOM, `,`, LF, quotes only where needed.
public enum CSV {
    static let quote = UInt8(ascii: "\""), cr = UInt8(13), lf = UInt8(10)
    static let candidates: [UInt8] = [UInt8(ascii: ","), UInt8(ascii: ";"), UInt8(ascii: "\t")]

    public static func parse(_ data: Data) -> (rows: [[String]], delimiter: UInt8) {
        let text = TextDecoding.utf8(data)
        return text.withUnsafeBytes { bytes in
            let delimiter = detectDelimiter(bytes)
            return (parse(bytes, delimiter: delimiter), delimiter)
        }
    }

    /// The candidate that splits the first lines into the same number of fields (more than one), else the most
    /// frequent one, else ",". Counts outside quotes only.
    static func detectDelimiter(_ bytes: UnsafeRawBufferPointer) -> UInt8 {
        var counts: [[Int]] = Array(repeating: [], count: candidates.count)
        var current = [Int](repeating: 0, count: candidates.count)
        var inQuotes = false
        var lines = 0
        var i = 0
        let limit = min(bytes.count, 1 << 16)
        while i < limit, lines < 30 {
            let byte = bytes[i]
            if byte == quote {
                inQuotes.toggle()
            } else if !inQuotes, byte == lf || byte == cr {
                if current.contains(where: { $0 > 0 }) || lines > 0 {
                    for k in candidates.indices { counts[k].append(current[k]) }
                    lines += 1
                }
                current = [Int](repeating: 0, count: candidates.count)
                if byte == cr, i + 1 < limit, bytes[i + 1] == lf { i += 1 }
            } else if !inQuotes, let k = candidates.firstIndex(of: byte) {
                current[k] += 1
            }
            i += 1
        }
        if current.contains(where: { $0 > 0 }) { for k in candidates.indices { counts[k].append(current[k]) } }
        var best: (index: Int, score: Int)?
        for k in candidates.indices {
            let line = counts[k].filter { $0 > 0 }
            guard let first = counts[k].first, first > 0, line.count == counts[k].count, Set(line).count == 1 else { continue }
            if best == nil || first > best!.score { best = (k, first) }
        }
        if let best { return candidates[best.index] }
        let totals = counts.map { $0.reduce(0, +) }
        if let max = totals.max(), max > 0, let k = totals.firstIndex(of: max) { return candidates[k] }
        return candidates[0]
    }

    static func parse(_ bytes: UnsafeRawBufferPointer, delimiter: UInt8) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var scratch: [UInt8] = []
        let n = bytes.count
        var i = 0
        while i < n {
            if bytes[i] == quote {
                i += 1
                scratch.removeAll(keepingCapacity: true)
                var segment = i
                var closed = false
                while i < n {
                    if bytes[i] == quote {
                        scratch.append(contentsOf: UnsafeRawBufferPointer(rebasing: bytes[segment..<i]))
                        if i + 1 < n, bytes[i + 1] == quote {
                            scratch.append(quote)
                            i += 2
                            segment = i
                            continue
                        }
                        i += 1
                        closed = true
                        break
                    }
                    i += 1
                }
                if !closed { scratch.append(contentsOf: UnsafeRawBufferPointer(rebasing: bytes[segment..<n])) }
                // Lenient: anything between the closing quote and the delimiter belongs to the field.
                let rest = i
                while i < n, bytes[i] != delimiter, bytes[i] != cr, bytes[i] != lf { i += 1 }
                if i > rest { scratch.append(contentsOf: UnsafeRawBufferPointer(rebasing: bytes[rest..<i])) }
                row.append(String(decoding: scratch, as: UTF8.self))
            } else {
                let start = i
                while i < n, bytes[i] != delimiter, bytes[i] != cr, bytes[i] != lf { i += 1 }
                row.append(String(decoding: UnsafeRawBufferPointer(rebasing: bytes[start..<i]), as: UTF8.self))
            }
            guard i < n else { break }
            if bytes[i] == delimiter {
                i += 1
                if i == n { row.append("") }
                continue
            }
            if bytes[i] == cr, i + 1 < n, bytes[i + 1] == lf { i += 2 } else { i += 1 }
            rows.append(row)
            row = []
        }
        if !row.isEmpty { rows.append(row) }
        return rows
    }

    public static func write(_ rows: [[String]], delimiter: UInt8 = UInt8(ascii: ",")) -> Data {
        var out: [UInt8] = []
        out.reserveCapacity(rows.count * 32)
        for row in rows {
            for (index, field) in row.enumerated() {
                if index > 0 { out.append(delimiter) }
                append(field, delimiter: delimiter, to: &out)
            }
            out.append(lf)
        }
        return Data(out)
    }

    static func append(_ field: String, delimiter: UInt8, to out: inout [UInt8]) {
        var field = field
        field.withUTF8 { bytes in
            guard bytes.contains(where: { $0 == delimiter || $0 == quote || $0 == cr || $0 == lf }) else {
                out.append(contentsOf: bytes)
                return
            }
            out.append(quote)
            for byte in bytes {
                if byte == quote { out.append(quote) }
                out.append(byte)
            }
            out.append(quote)
        }
    }
}
