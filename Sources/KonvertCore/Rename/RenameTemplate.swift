import Foundation

/// T17s: a rename template such as `{date:yyyy-MM-dd} Lisbon {n:2}`. Free text plus tokens:
/// - `{name}` the current base name (no extension), `{ext}` the current extension (no dot), `{folder}` the folder's name
/// - `{n}` the counter (from `RenameSpec.start`, in the batch's sort order), `{n:3}` padded to 3 digits
/// - `{date}` the capture date as `yyyy-MM-dd`, `{date:dd.MM.yy}` any `DateFormatter` pattern; `{time}` as `HH.mm.ss`
///   (`:` isn't allowed in file names), `{time:HHmm}`
/// - `{{` and `}}` for literal braces
/// Token names ignore case. Dates use the Gregorian calendar whatever the locale (no Buddhist year 2569 in Thai), the
/// locale only names months and weekdays (`{date:d. MMMM}` → "12. Oktober" in German).
public struct RenameTemplate: Sendable, Equatable {
    public enum Part: Sendable, Equatable {
        case text(String)
        case name
        case ext
        case folder
        case counter(width: Int)
        case date(String)
        case time(String)
    }

    public enum ParseError: Error, Equatable, LocalizedError {
        case unknownToken(String)
        case unclosed
        case strayBrace
        case badCounter(String)
        case emptyFormat(String)

        public var errorDescription: String? {
            switch self {
            case .unknownToken(let token): "Unknown token {\(token)}: use {name}, {n}, {n:3}, {date}, {time}, {ext}, {folder}"
            case .unclosed: "A “{” isn't closed"
            case .strayBrace: "A “}” has no “{” (write }} for a brace)"
            case .badCounter(let spec): "{n:\(spec)}: the padding is a number from 1 to 10"
            case .emptyFormat(let token): "{\(token):}: give a pattern such as {\(token):yyyy-MM-dd}"
            }
        }
    }

    public static let defaultDateFormat = "yyyy-MM-dd"
    public static let defaultTimeFormat = "HH.mm.ss"

    public let source: String
    public let parts: [Part]

    public init(_ source: String) throws {
        self.source = source
        parts = try Self.parse(source)
    }

    /// Whether the template counts (`{n}`): then the sort order matters.
    public var usesCounter: Bool { parts.contains { if case .counter = $0 { true } else { false } } }
    /// Whether it reads the capture date (`{date}`, `{time}`).
    public var usesDate: Bool {
        parts.contains {
            switch $0 {
            case .date, .time: true
            default: false
            }
        }
    }

    static func parse(_ source: String) throws -> [Part] {
        var parts: [Part] = []
        var text = ""
        var index = source.startIndex
        func flush() {
            if !text.isEmpty { parts.append(.text(text)) }
            text = ""
        }
        while index < source.endIndex {
            let character = source[index]
            let next = source.index(after: index)
            if character == "{" {
                if next < source.endIndex, source[next] == "{" {
                    text.append("{")
                    index = source.index(after: next)
                    continue
                }
                guard let close = source[next...].firstIndex(of: "}") else { throw ParseError.unclosed }
                flush()
                parts.append(try token(String(source[next..<close])))
                index = source.index(after: close)
            } else if character == "}" {
                guard next < source.endIndex, source[next] == "}" else { throw ParseError.strayBrace }
                text.append("}")
                index = source.index(after: next)
            } else {
                text.append(character)
                index = next
            }
        }
        flush()
        return parts
    }

    private static func token(_ body: String) throws -> Part {
        let colon = body.firstIndex(of: ":")
        let name = String(colon.map { body[..<$0] } ?? Substring(body)).trimmingCharacters(in: .whitespaces).lowercased()
        let argument = colon.map { String(body[body.index(after: $0)...]) }
        switch name {
        case "name" where argument == nil: return .name
        case "ext" where argument == nil: return .ext
        case "folder" where argument == nil: return .folder
        case "n":
            guard let argument else { return .counter(width: 1) }
            guard let width = Int(argument.trimmingCharacters(in: .whitespaces)), (1...10).contains(width) else {
                throw ParseError.badCounter(argument)
            }
            return .counter(width: width)
        case "date", "time":
            if let argument, argument.isEmpty { throw ParseError.emptyFormat(name) }
            let format = argument ?? (name == "date" ? defaultDateFormat : defaultTimeFormat)
            return name == "date" ? .date(format) : .time(format)
        default:
            throw ParseError.unknownToken(body)
        }
    }

    /// What one file's tokens stand for.
    public struct Values: Sendable {
        public var name: String
        public var ext: String
        public var folder: String
        /// The counter's value for this file (`start` + its place in the sort order).
        public var counter: Int
        public var date: Date

        public init(name: String, ext: String, folder: String, counter: Int, date: Date) {
            self.name = name
            self.ext = ext
            self.folder = folder
            self.counter = counter
            self.date = date
        }
    }

    /// The new base name. Formatters are made per pattern once per call; `Formatters` caches them for a whole batch.
    public func render(_ values: Values, formatters: Formatters) -> String {
        var result = ""
        for part in parts {
            switch part {
            case .text(let text): result += text
            case .name: result += values.name
            case .ext: result += values.ext
            case .folder: result += values.folder
            case .counter(let width):
                let digits = String(abs(values.counter))
                result += (values.counter < 0 ? "-" : "") + String(repeating: "0", count: max(0, width - digits.count)) + digits
            case .date(let format), .time(let format):
                result += formatters.formatter(format).string(from: values.date)
            }
        }
        return result
    }

    /// Date formatters by pattern for one locale and time zone (Gregorian calendar). Not Sendable: one per plan.
    public final class Formatters {
        let locale: Locale
        let timeZone: TimeZone
        private var cache: [String: DateFormatter] = [:]

        public init(locale: Locale = .current, timeZone: TimeZone = .current) {
            self.locale = locale
            self.timeZone = timeZone
        }

        func formatter(_ format: String) -> DateFormatter {
            if let cached = cache[format] { return cached }
            let formatter = DateFormatter()
            // The locale first: setting it brings its own calendar along.
            formatter.locale = locale
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = locale
            calendar.timeZone = timeZone
            formatter.calendar = calendar
            formatter.timeZone = timeZone
            formatter.dateFormat = format
            cache[format] = formatter
            return formatter
        }
    }
}
