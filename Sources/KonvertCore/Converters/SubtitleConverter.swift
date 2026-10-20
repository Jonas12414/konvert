import Foundation
import UniformTypeIdentifiers

/// SRT ↔ WebVTT. Timestamps change their decimal mark (`,` ↔ `.`), SRT cue numbers become VTT cue identifiers and come
/// back as numbers. Styling: `<b>`, `<i>`, `<u>` exist in both and stay; SRT's `<font …>` and `{\an8}` codes and VTT's
/// classes, voices, ruby and inline timestamps are dropped. VTT settings, NOTE, STYLE and REGION blocks don't exist in
/// SRT and are dropped. Input may be UTF-8 (BOM or not) or Windows-1252; output is UTF-8.
public struct SubtitleConverter: Converter {
    public init() {}

    static func isSRT(_ type: UTType) -> Bool {
        type.tags[.filenameExtension]?.contains("srt") == true || type.identifier == Format.srt.typeIdentifier
    }

    static func isVTT(_ type: UTType) -> Bool {
        type.conforms(to: UTType(Format.vtt.typeIdentifier) ?? .data) || type.tags[.filenameExtension]?.contains("vtt") == true
    }

    public func outputs(for type: UTType) -> [Format] {
        if Self.isSRT(type) { return [.vtt] }
        if Self.isVTT(type) { return [.srt] }
        return []
    }

    public func convert(_ request: ConversionRequest) async throws -> URL {
        let text = TextDecoding.string(try Data(contentsOf: request.input))
        let output: String
        switch request.format {
        case .vtt: output = Subtitles.vtt(Subtitles.parseSRT(text))
        case .srt: output = Subtitles.srt(Subtitles.parseVTT(text))
        default: throw ConversionError.unsupported("\(request.input.lastPathComponent) to \(request.format.name)")
        }
        try Data(output.utf8).write(to: request.output)
        return request.output
    }
}

public extension Format {
    /// SRT has no system type on a stock Mac (a dynamic one, derived from the extension), so the id is resolved here.
    static let srt = Format(id: "srt", name: "SRT", typeIdentifier: UTType(filenameExtension: "srt")?.identifier ?? "public.srt",
                            kind: .document)
    static let vtt = Format(id: "vtt", name: "VTT", typeIdentifier: "org.w3.webvtt", kind: .document)
}

enum Subtitles {
    struct Cue: Equatable {
        var identifier: String?
        /// Milliseconds.
        var start: Int
        var end: Int
        var lines: [String]
    }

    static func blocks(_ text: String) -> [[String]] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var blocks: [[String]] = []
        var current: [String] = []
        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if !current.isEmpty { blocks.append(current) }
                current = []
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty { blocks.append(current) }
        return blocks
    }

    /// "00:01:02,345 --> 00:01:04,000" (also "." and missing hours) → milliseconds.
    static func timing(_ line: String) -> (Int, Int)? {
        let parts = line.components(separatedBy: "-->")
        guard parts.count == 2,
              let start = timestamp(parts[0].trimmingCharacters(in: .whitespaces)),
              let end = timestamp(parts[1].trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? "")
        else { return nil }
        return (start, end)
    }

    static func timestamp(_ text: String) -> Int? {
        let fields = text.replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard (2...3).contains(fields.count) else { return nil }
        let secondsField = fields.last!.split(separator: ".", omittingEmptySubsequences: false)
        guard let seconds = Int(secondsField[0]), let minutes = Int(fields[fields.count - 2]) else { return nil }
        let hours = fields.count == 3 ? Int(fields[0]) : 0
        guard let hours else { return nil }
        var millis = 0
        if secondsField.count > 1 {
            let digits = secondsField[1].prefix(3)
            guard let value = Int(digits) else { return nil }
            millis = value * [100, 10, 1][digits.count - 1]
        }
        return ((hours * 60 + minutes) * 60 + seconds) * 1000 + millis
    }

    static func format(_ millis: Int, separator: Character) -> String {
        let ms = millis % 1000, total = millis / 1000
        return String(format: "%02d:%02d:%02d", total / 3600, total / 60 % 60, total % 60) + "\(separator)" + String(format: "%03d", ms)
    }

    // MARK: SRT

    static func parseSRT(_ text: String) -> [Cue] {
        blocks(text).compactMap { block in
            guard let timingIndex = block.firstIndex(where: { $0.contains("-->") }),
                  let (start, end) = timing(block[timingIndex])
            else { return nil }
            let identifier = timingIndex > 0 ? block[0].trimmingCharacters(in: .whitespaces) : nil
            return Cue(identifier: identifier, start: start, end: end, lines: Array(block[(timingIndex + 1)...]))
        }
    }

    static func srt(_ cues: [Cue]) -> String {
        cues.enumerated().map { index, cue in
            let number = cue.identifier.flatMap { Int($0) }.map(String.init) ?? String(index + 1)
            let text = cue.lines.map(vttTextToSRT).joined(separator: "\n")
            return "\(number)\n\(format(cue.start, separator: ",")) --> \(format(cue.end, separator: ","))\n\(text)\n"
        }.joined(separator: "\n")
    }

    // MARK: VTT

    static func parseVTT(_ text: String) -> [Cue] {
        var cues: [Cue] = []
        for (index, block) in blocks(text).enumerated() {
            let first = block[0].trimmingCharacters(in: .whitespaces)
            if index == 0, first.hasPrefix("WEBVTT") { continue }
            if first.hasPrefix("NOTE") || first == "STYLE" || first == "REGION" { continue }
            guard let timingIndex = block.firstIndex(where: { $0.contains("-->") }), timingIndex <= 1,
                  let (start, end) = timing(block[timingIndex])
            else { continue }
            cues.append(Cue(identifier: timingIndex == 1 ? first : nil, start: start, end: end,
                            lines: Array(block[(timingIndex + 1)...])))
        }
        return cues
    }

    static func vtt(_ cues: [Cue]) -> String {
        "WEBVTT\n\n" + cues.map { cue in
            let identifier = cue.identifier.map { $0.replacingOccurrences(of: "-->", with: "->") + "\n" } ?? ""
            let text = cue.lines.map(srtTextToVTT).joined(separator: "\n")
            return "\(identifier)\(format(cue.start, separator: ".")) --> \(format(cue.end, separator: "."))\n\(text)\n"
        }.joined(separator: "\n")
    }

    static let keptTags: Set<String> = ["b", "i", "u"]

    /// SRT line → VTT: `<b>/<i>/<u>` stay (lower case), other tags and `{\…}` codes go, `&` and stray `<`/`>` are escaped.
    static func srtTextToVTT(_ line: String) -> String {
        var out = ""
        var rest = Substring(line)
        while let character = rest.first {
            if character == "{", rest.dropFirst().first == "\\", let close = rest.firstIndex(of: "}") {
                rest = rest[rest.index(after: close)...]
                continue
            }
            if character == "<", let close = rest.firstIndex(of: ">"), let tag = tagName(rest[rest.index(after: rest.startIndex)..<close]) {
                if keptTags.contains(tag.name) { out += tag.closing ? "</\(tag.name)>" : "<\(tag.name)>" }
                rest = rest[rest.index(after: close)...]
                continue
            }
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            default: out.append(character)
            }
            rest = rest.dropFirst()
        }
        return out.replacingOccurrences(of: "-->", with: "--&gt;")
    }

    /// VTT line → SRT: `<b>/<i>/<u>` stay (classes dropped), voices, classes, ruby, lang and timestamp tags go, entities
    /// are decoded.
    static func vttTextToSRT(_ line: String) -> String {
        var out = ""
        var rest = Substring(line)
        while let character = rest.first {
            if character == "<", let close = rest.firstIndex(of: ">") {
                if let tag = tagName(rest[rest.index(after: rest.startIndex)..<close]), keptTags.contains(tag.name) {
                    out += tag.closing ? "</\(tag.name)>" : "<\(tag.name)>"
                }
                rest = rest[rest.index(after: close)...]
                continue
            }
            if character == "&", let semicolon = rest.prefix(10).firstIndex(of: ";") {
                let entity = String(rest[rest.index(after: rest.startIndex)..<semicolon])
                if let decoded = decode(entity) {
                    out += decoded
                    rest = rest[rest.index(after: semicolon)...]
                    continue
                }
            }
            out.append(character)
            rest = rest.dropFirst()
        }
        return out
    }

    /// "b", "/i", "c.yellow", "v Bob", "font color=…", "00:00:01.000" → the tag's name (before any class or
    /// annotation), lower case. nil when it isn't a tag at all ("a < b > c").
    static func tagName(_ inner: Substring) -> (name: String, closing: Bool)? {
        var inner = inner
        let closing = inner.first == "/"
        if closing { inner = inner.dropFirst() }
        if let first = inner.first, first.isNumber { return ("timestamp", closing) }
        let name = inner.prefix { $0.isLetter }.lowercased()
        guard !name.isEmpty, inner.dropFirst(name.count).first.map({ $0 == "." || $0 == " " }) ?? true else { return nil }
        return (name, closing)
    }

    static func decode(_ entity: String) -> String? {
        switch entity {
        case "amp": "&"
        case "lt": "<"
        case "gt": ">"
        case "nbsp": "\u{00A0}"
        case "lrm": "\u{200E}"
        case "rlm": "\u{200F}"
        case "quot": "\""
        case "apos": "'"
        default:
            if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
                UInt32(entity.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else if entity.hasPrefix("#") {
                UInt32(entity.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else {
                nil
            }
        }
    }
}
