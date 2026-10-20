import Foundation

/// T17s: what Rename… does to each name. One of three modes (the window's tabs; each keeps its fields while another is
/// shown), plus the extension handling and, for numbering, the sort order. Codable for folder rules.
public struct RenameSpec: Codable, Sendable, Equatable {
    public enum Mode: String, Codable, Sendable, CaseIterable, Identifiable {
        /// `{date:yyyy-MM-dd} Lisbon {n:2}` (`RenameTemplate`).
        case template
        /// Find & replace in the base name, plain or regex.
        case replace
        /// lower, UPPER, Title, Sentence; trim spaces; `_` → space.
        case changeCase = "case"

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .template: "Template"
            case .replace: "Find & Replace"
            case .changeCase: "Case"
            }
        }
    }

    /// The order the counter runs in (and the preview lists).
    public enum Sort: String, Codable, Sendable, CaseIterable, Identifiable {
        /// Finder's order: "IMG 2" before "IMG 10".
        case name
        /// By the capture date (EXIF, QuickTime, PDF, else the file's creation date), then by name.
        case date
        /// As the files came: the selection's order.
        case selection

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .name: "Name"
            case .date: "Date taken"
            case .selection: "As selected"
            }
        }
    }

    public enum LetterCase: String, Codable, Sendable, CaseIterable, Identifiable {
        case unchanged, lower, upper, title, sentence

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .unchanged: "Unchanged"
            case .lower: "lower case"
            case .upper: "UPPER CASE"
            case .title: "Title Case"
            case .sentence: "Sentence case"
            }
        }
    }

    /// What happens to the extension (every mode only changes the base name).
    public enum ExtensionHandling: Codable, Sendable, Equatable, Hashable {
        case keep
        case lowercase
        /// To this extension (without the dot): `.jpeg` → `.jpg`. Packages (`.app`, `.rtfd`) always keep theirs.
        case change(String)

        public var label: String {
            switch self {
            case .keep: "keep"
            case .lowercase: "lowercase"
            case .change(let ext): ext
            }
        }
    }

    public var mode: Mode
    // Template
    public var template: String
    /// The first `{n}`.
    public var start: Int
    public var sort: Sort
    // Find & replace
    public var find: String
    public var replacement: String
    public var regex: Bool
    public var caseSensitive: Bool
    // Case
    public var letterCase: LetterCase
    public var trimSpaces: Bool
    public var underscoresToSpaces: Bool
    // Every mode
    public var fileExtension: ExtensionHandling
    /// Names that are taken get Finder's " 2", " 3" instead of blocking Rename.
    public var numberConflicts: Bool

    public init(mode: Mode = .template, template: String = "{name}", start: Int = 1, sort: Sort = .name, find: String = "",
                replacement: String = "", regex: Bool = false, caseSensitive: Bool = false,
                letterCase: LetterCase = .unchanged, trimSpaces: Bool = false, underscoresToSpaces: Bool = false,
                fileExtension: ExtensionHandling = .keep, numberConflicts: Bool = false) {
        self.mode = mode
        self.template = template
        self.start = start
        self.sort = sort
        self.find = find
        self.replacement = replacement
        self.regex = regex
        self.caseSensitive = caseSensitive
        self.letterCase = letterCase
        self.trimSpaces = trimSpaces
        self.underscoresToSpaces = underscoresToSpaces
        self.fileExtension = fileExtension
        self.numberConflicts = numberConflicts
    }

    public static func template(_ template: String, start: Int = 1, sort: Sort = .name) -> RenameSpec {
        RenameSpec(mode: .template, template: template, start: start, sort: sort)
    }

    public static func replace(_ find: String, with replacement: String, regex: Bool = false,
                               caseSensitive: Bool = false) -> RenameSpec {
        RenameSpec(mode: .replace, find: find, replacement: replacement, regex: regex, caseSensitive: caseSensitive)
    }

    public static func changeCase(_ letterCase: LetterCase, trimSpaces: Bool = false,
                                  underscoresToSpaces: Bool = false) -> RenameSpec {
        RenameSpec(mode: .changeCase, letterCase: letterCase, trimSpaces: trimSpaces,
                   underscoresToSpaces: underscoresToSpaces)
    }

    /// "Template {date} {n:2}", "Replace “IMG_” with “Lisbon ”", "Title Case".
    public var summary: String {
        switch mode {
        case .template: "Template \(template)"
        case .replace: "Replace “\(find)” with “\(replacement)”" + (regex ? " (regex)" : "")
        case .changeCase:
            ([letterCase == .unchanged ? nil : letterCase.title, trimSpaces ? "trim spaces" : nil,
              underscoresToSpaces ? "_ → space" : nil].compactMap { $0 }.joined(separator: ", "))
        }
    }

    /// Why the spec can't make names (a bad template or regex), or nil.
    public var problem: String? {
        switch mode {
        case .template:
            do { _ = try RenameTemplate(template) } catch { return error.localizedDescription }
            if template.isEmpty { return "Type a template, e.g. {date} {n:2}" }
        case .replace:
            if find.isEmpty { return nil } // nothing to find: names stay
            if regex {
                do { _ = try NSRegularExpression(pattern: find, options: caseSensitive ? [] : [.caseInsensitive]) } catch {
                    return "That regular expression doesn't parse"
                }
            }
        case .changeCase:
            break
        }
        if case .change(let ext) = fileExtension, let problem = RenameValidation.extensionProblem(ext) { return problem }
        return nil
    }

    /// Whether the plan needs the capture dates (reading them opens every file's metadata).
    public var needsDates: Bool {
        guard mode == .template else { return false }
        let template = try? RenameTemplate(template)
        return sort == .date || (template?.usesDate ?? false)
    }
}

/// The base-name transforms of the find & replace and case modes.
public enum RenameText {
    /// Plain or regex (with `$1` references), every match. Nil when the regex doesn't parse.
    public static func replace(_ name: String, find: String, with replacement: String, regex: Bool,
                               caseSensitive: Bool) -> String? {
        guard !find.isEmpty else { return name }
        if regex {
            guard let expression = try? NSRegularExpression(pattern: find, options: caseSensitive ? [] : [.caseInsensitive])
            else { return nil }
            return expression.stringByReplacingMatches(in: name, range: NSRange(name.startIndex..., in: name),
                                                       withTemplate: replacement)
        }
        return name.replacingOccurrences(of: find, with: replacement, options: caseSensitive ? [] : [.caseInsensitive])
    }

    public static func changeCase(_ name: String, _ letterCase: RenameSpec.LetterCase, trimSpaces: Bool,
                                  underscoresToSpaces: Bool, locale: Locale = .current) -> String {
        var result = underscoresToSpaces ? name.replacingOccurrences(of: "_", with: " ") : name
        if trimSpaces {
            result = result.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        }
        switch letterCase {
        case .unchanged: break
        case .lower: result = result.lowercased(with: locale)
        case .upper: result = result.uppercased(with: locale)
        case .title: result = titleCased(result, locale: locale)
        case .sentence:
            let lower = result.lowercased(with: locale)
            if let first = lower.firstIndex(where: \.isLetter) {
                result = String(lower[..<first]) + String(lower[first]).uppercased(with: locale)
                    + String(lower[lower.index(after: first)...])
            } else {
                result = lower
            }
        }
        return result
    }

    /// Each word's first letter up, the rest down; words split at spaces, `-`, `_`, `.` and `(`. Digits stay.
    static func titleCased(_ text: String, locale: Locale) -> String {
        var result = ""
        var atWordStart = true
        for character in text {
            if character.isLetter {
                result += atWordStart ? String(character).uppercased(with: locale) : String(character).lowercased(with: locale)
                atWordStart = false
            } else {
                result.append(character)
                atWordStart = character == " " || character == "-" || character == "_" || character == "." || character == "("
                    || character == "["
            }
        }
        return result
    }
}
