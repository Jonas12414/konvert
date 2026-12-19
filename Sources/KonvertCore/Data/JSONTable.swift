import Foundation

/// JSON that keeps object keys in file order and numbers as written (JSONSerialization does neither), so a table
/// survives CSV → JSON → CSV unchanged.
indirect enum JSONValue: Equatable, Sendable {
    case object([JSONMember])
    case array([JSONValue])
    case string(String)
    /// The number's text as it appears in the file.
    case number(String)
    case bool(Bool)
    case null
}

struct JSONMember: Equatable, Sendable {
    let key: String
    let value: JSONValue
}

enum JSONText {
    struct SyntaxError: LocalizedError {
        let offset: Int
        var errorDescription: String? { "invalid JSON near byte \(offset)" }
    }

    // MARK: parse

    static func parse(_ data: Data) throws -> JSONValue {
        let text = TextDecoding.utf8(data)
        return try text.withUnsafeBytes { bytes in
            var parser = Parser(bytes: bytes)
            parser.skipSpace()
            let value = try parser.value(depth: 0)
            parser.skipSpace()
            guard parser.i == bytes.count else { throw SyntaxError(offset: parser.i) }
            return value
        }
    }

    private struct Parser {
        let bytes: UnsafeRawBufferPointer
        var i = 0
        var scratch: [UInt8] = []

        init(bytes: UnsafeRawBufferPointer) {
            self.bytes = bytes
        }

        var error: SyntaxError { SyntaxError(offset: i) }

        mutating func skipSpace() {
            while i < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[i]) { i += 1 }
        }

        mutating func expect(_ literal: String) throws {
            for byte in literal.utf8 {
                guard i < bytes.count, bytes[i] == byte else { throw error }
                i += 1
            }
        }

        mutating func value(depth: Int) throws -> JSONValue {
            guard depth < 512, i < bytes.count else { throw error }
            switch bytes[i] {
            case UInt8(ascii: "{"):
                i += 1
                var members: [JSONMember] = []
                skipSpace()
                if i < bytes.count, bytes[i] == UInt8(ascii: "}") { i += 1; return .object(members) }
                while true {
                    skipSpace()
                    let key = try string()
                    skipSpace()
                    try expect(":")
                    skipSpace()
                    members.append(JSONMember(key: key, value: try value(depth: depth + 1)))
                    skipSpace()
                    guard i < bytes.count else { throw error }
                    if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                    try expect("}")
                    return .object(members)
                }
            case UInt8(ascii: "["):
                i += 1
                var items: [JSONValue] = []
                skipSpace()
                if i < bytes.count, bytes[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
                while true {
                    skipSpace()
                    items.append(try value(depth: depth + 1))
                    skipSpace()
                    guard i < bytes.count else { throw error }
                    if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                    try expect("]")
                    return .array(items)
                }
            case UInt8(ascii: "\""):
                return .string(try string())
            case UInt8(ascii: "t"):
                try expect("true")
                return .bool(true)
            case UInt8(ascii: "f"):
                try expect("false")
                return .bool(false)
            case UInt8(ascii: "n"):
                try expect("null")
                return .null
            default:
                return .number(try number())
            }
        }

        mutating func number() throws -> String {
            let start = i
            if i < bytes.count, bytes[i] == UInt8(ascii: "-") { i += 1 }
            let digitsStart = i
            while i < bytes.count, CellText.isDigit(bytes[i]) { i += 1 }
            guard i > digitsStart else { throw error }
            if i < bytes.count, bytes[i] == UInt8(ascii: ".") {
                i += 1
                let fraction = i
                while i < bytes.count, CellText.isDigit(bytes[i]) { i += 1 }
                guard i > fraction else { throw error }
            }
            if i < bytes.count, bytes[i] == UInt8(ascii: "e") || bytes[i] == UInt8(ascii: "E") {
                i += 1
                if i < bytes.count, bytes[i] == UInt8(ascii: "+") || bytes[i] == UInt8(ascii: "-") { i += 1 }
                let exponent = i
                while i < bytes.count, CellText.isDigit(bytes[i]) { i += 1 }
                guard i > exponent else { throw error }
            }
            return String(decoding: UnsafeRawBufferPointer(rebasing: bytes[start..<i]), as: UTF8.self)
        }

        mutating func string() throws -> String {
            guard i < bytes.count, bytes[i] == UInt8(ascii: "\"") else { throw error }
            i += 1
            let start = i
            // Fast path: no escapes.
            while i < bytes.count, bytes[i] != UInt8(ascii: "\""), bytes[i] != UInt8(ascii: "\\") { i += 1 }
            guard i < bytes.count else { throw error }
            if bytes[i] == UInt8(ascii: "\"") {
                defer { i += 1 }
                return String(decoding: UnsafeRawBufferPointer(rebasing: bytes[start..<i]), as: UTF8.self)
            }
            scratch.removeAll(keepingCapacity: true)
            scratch.append(contentsOf: UnsafeRawBufferPointer(rebasing: bytes[start..<i]))
            while i < bytes.count {
                let byte = bytes[i]
                if byte == UInt8(ascii: "\"") {
                    i += 1
                    return String(decoding: scratch, as: UTF8.self)
                }
                guard byte == UInt8(ascii: "\\") else {
                    scratch.append(byte)
                    i += 1
                    continue
                }
                i += 1
                guard i < bytes.count else { throw error }
                let escape = bytes[i]
                i += 1
                switch escape {
                case UInt8(ascii: "n"): scratch.append(0x0A)
                case UInt8(ascii: "r"): scratch.append(0x0D)
                case UInt8(ascii: "t"): scratch.append(0x09)
                case UInt8(ascii: "b"): scratch.append(0x08)
                case UInt8(ascii: "f"): scratch.append(0x0C)
                case UInt8(ascii: "u"):
                    var scalar = try hex4()
                    if (0xD800..<0xDC00).contains(scalar), i + 1 < bytes.count, bytes[i] == UInt8(ascii: "\\"),
                       bytes[i + 1] == UInt8(ascii: "u") {
                        i += 2
                        let low = try hex4()
                        if (0xDC00..<0xE000).contains(low) {
                            scalar = 0x10000 + ((scalar - 0xD800) << 10) + (low - 0xDC00)
                        }
                    }
                    scratch.append(contentsOf: Array(String(Unicode.Scalar(scalar).map(Character.init) ?? "\u{FFFD}").utf8))
                default: scratch.append(escape) // \" \\ \/
                }
            }
            throw error
        }

        mutating func hex4() throws -> UInt32 {
            guard i + 4 <= bytes.count,
                  let value = UInt32(String(decoding: UnsafeRawBufferPointer(rebasing: bytes[i..<(i + 4)]), as: UTF8.self), radix: 16)
            else { throw error }
            i += 4
            return value
        }
    }

    // MARK: write

    static func appendString(_ string: String, to out: inout [UInt8]) {
        out.append(UInt8(ascii: "\""))
        var string = string
        string.withUTF8 { bytes in
            for byte in bytes {
                switch byte {
                case UInt8(ascii: "\""): out.append(contentsOf: [92, 34])
                case UInt8(ascii: "\\"): out.append(contentsOf: [92, 92])
                case 0x0A: out.append(contentsOf: [92, UInt8(ascii: "n")])
                case 0x0D: out.append(contentsOf: [92, UInt8(ascii: "r")])
                case 0x09: out.append(contentsOf: [92, UInt8(ascii: "t")])
                case 0..<0x20: out.append(contentsOf: Array(String(format: "\\u%04x", byte).utf8))
                default: out.append(byte)
                }
            }
        }
        out.append(UInt8(ascii: "\""))
    }

    /// Compact, for values nested inside a cell.
    static func append(_ value: JSONValue, to out: inout [UInt8]) {
        switch value {
        case .object(let members):
            out.append(UInt8(ascii: "{"))
            for (index, member) in members.enumerated() {
                if index > 0 { out.append(UInt8(ascii: ",")) }
                appendString(member.key, to: &out)
                out.append(UInt8(ascii: ":"))
                append(member.value, to: &out)
            }
            out.append(UInt8(ascii: "}"))
        case .array(let items):
            out.append(UInt8(ascii: "["))
            for (index, item) in items.enumerated() {
                if index > 0 { out.append(UInt8(ascii: ",")) }
                append(item, to: &out)
            }
            out.append(UInt8(ascii: "]"))
        case .string(let string): appendString(string, to: &out)
        case .number(let text): out.append(contentsOf: Array(text.utf8))
        case .bool(let flag): out.append(contentsOf: Array((flag ? "true" : "false").utf8))
        case .null: out.append(contentsOf: Array("null".utf8))
        }
    }

    // MARK: tables

    /// The header row's names as object keys: empty ones become "column N", repeated ones "name 2".
    static func keys(for header: [String], width: Int) -> [String] {
        var seen = Set<String>()
        return (0..<max(width, header.count)).map { index in
            let base = index < header.count && !header[index].isEmpty ? header[index] : "column \(index + 1)"
            var key = base
            var n = 2
            while !seen.insert(key).inserted {
                key = "\(base) \(n)"
                n += 1
            }
            return key
        }
    }

    /// An array of objects, one per row after the header, one object per line. Plain numbers and true/false become
    /// JSON numbers and booleans (written exactly as in the cell), everything else a string.
    static func records(_ rows: [[String]]) -> Data {
        guard let header = rows.first else { return Data("[]\n".utf8) }
        let width = rows.reduce(0) { max($0, $1.count) }
        let keys = keys(for: header, width: width)
        var out: [UInt8] = []
        out.reserveCapacity(rows.count * 64)
        out.append(UInt8(ascii: "["))
        for (index, row) in rows.dropFirst().enumerated() {
            out.append(contentsOf: Array((index == 0 ? "\n  {" : ",\n  {").utf8))
            for (column, key) in keys.enumerated() {
                if column > 0 { out.append(contentsOf: [UInt8(ascii: ","), UInt8(ascii: " ")]) }
                appendString(key, to: &out)
                out.append(contentsOf: [UInt8(ascii: ":"), UInt8(ascii: " ")])
                let cell = column < row.count ? row[column] : ""
                if cell == "true" || cell == "false" || CellText.isPlainNumber(cell) {
                    out.append(contentsOf: Array(cell.utf8))
                } else {
                    appendString(cell, to: &out)
                }
            }
            out.append(UInt8(ascii: "}"))
        }
        out.append(contentsOf: Array((rows.count > 1 ? "\n]\n" : "]\n").utf8))
        return Data(out)
    }

    /// A table from JSON: an array of objects (keys in first-seen order → header), an array of arrays (rows as they
    /// are), an array of plain values (one column "value"), or a single object (one row). Nested values become
    /// compact JSON text in their cell; null becomes an empty cell.
    static func table(from value: JSONValue) throws -> [[String]] {
        switch value {
        case .array(let items):
            if items.isEmpty { return [] }
            if items.allSatisfy({ if case .array = $0 { true } else { false } }) {
                return items.map { item in
                    guard case .array(let cells) = item else { return [] }
                    return cells.map(cellText)
                }
            }
            if items.contains(where: { if case .object = $0 { true } else { false } }) {
                var keys: [String] = []
                var index: [String: Int] = [:]
                for case .object(let members) in items {
                    for member in members where index[member.key] == nil {
                        index[member.key] = keys.count
                        keys.append(member.key)
                    }
                }
                var rows: [[String]] = [keys]
                rows.reserveCapacity(items.count + 1)
                for item in items {
                    var row = [String](repeating: "", count: keys.count)
                    if case .object(let members) = item {
                        for member in members { row[index[member.key]!] = cellText(member.value) }
                    } else if let first = row.indices.first {
                        row[first] = cellText(item)
                    }
                    rows.append(row)
                }
                return rows
            }
            return [["value"]] + items.map { [cellText($0)] }
        case .object(let members):
            return [members.map(\.key), members.map { cellText($0.value) }]
        default:
            throw ConversionError.unsupported("JSON that isn't a list or an object")
        }
    }

    static func cellText(_ value: JSONValue) -> String {
        switch value {
        case .string(let string): return string
        case .number(let text): return text
        case .bool(let flag): return flag ? "true" : "false"
        case .null: return ""
        case .object, .array:
            var out: [UInt8] = []
            append(value, to: &out)
            return String(decoding: out, as: UTF8.self)
        }
    }
}
