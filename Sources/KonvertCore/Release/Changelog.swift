import Foundation

/// T17w: `CHANGELOG.md` (repo root, bundled as `Contents/Resources/CHANGELOG.md`). `Scripts/changelog.sh` writes a
/// section per release from the merged PR titles since the last tag; the What's new window reads the section of the
/// running version. Headings it understands: `## 0.3.0 — 2026-10-21`, `## [0.3.0] - 2026-10-21`, `## v0.3.0`,
/// `## Unreleased`. `### Added` style subheadings group the bullets; text that isn't a bullet is kept as notes.
public struct ChangelogSection: Equatable, Sendable {
    public struct Group: Equatable, Sendable {
        public var title: String?
        public var items: [String]
    }

    /// As written in the heading, without brackets or a leading "v": "0.3.0", "Unreleased".
    public var version: String
    public var date: String?
    public var groups: [Group]
    /// Paragraph lines that aren't bullets, in order.
    public var notes: [String]

    public var items: [String] { groups.flatMap(\.items) }
    public var isEmpty: Bool { items.isEmpty && notes.isEmpty }

    mutating func addItem(_ item: String) {
        if groups.isEmpty { groups.append(.init(title: nil, items: [])) }
        groups[groups.count - 1].items.append(item)
    }

    /// False when there is no bullet to continue.
    mutating func extendLastItem(with text: String) -> Bool {
        guard let group = groups.indices.last, let item = groups[group].items.indices.last else { return false }
        groups[group].items[item] += " " + text
        return true
    }
}

public enum Changelog {
    /// Every `## ` section, top to bottom.
    public static func sections(in markdown: String) -> [ChangelogSection] {
        var sections: [ChangelogSection] = []
        var current: ChangelogSection?
        func finish() {
            if var section = current {
                section.groups.removeAll { $0.items.isEmpty }
                sections.append(section)
            }
            current = nil
        }
        for raw in markdown.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") {
                finish()
                let (version, date) = heading(String(line.dropFirst(3)))
                current = ChangelogSection(version: version, date: date, groups: [.init(title: nil, items: [])], notes: [])
                continue
            }
            if line.hasPrefix("# ") { finish(); continue }
            guard current != nil, !line.isEmpty, !line.hasPrefix("<!--") else { continue }
            if line.hasPrefix("### ") {
                current?.groups.append(.init(title: String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces), items: []))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                current?.addItem(String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces))
            } else if raw.first == " " || raw.first == "\t", current?.extendLastItem(with: line) == true {
                // An indented continuation of the bullet above.
            } else {
                current?.notes.append(line)
            }
        }
        finish()
        return sections
    }

    /// The section for `version` ("0.3" finds "## 0.3.0"); nil when there is none.
    public static func section(for version: String, in markdown: String) -> ChangelogSection? {
        guard ReleaseVersion.marketingVersion(fromTag: version) != nil else { return nil }
        return sections(in: markdown).first { section in
            ReleaseVersion.marketingVersion(fromTag: section.version) != nil
                && ReleaseVersion.compare(section.version, version) == .orderedSame
        }
    }

    /// "0.3.0 — 2026-10-21" / "[0.3.0] - 2026-10-21" / "v0.3.0 (2026-10-21)" → ("0.3.0", "2026-10-21").
    static func heading(_ text: String) -> (String, String?) {
        let words = text.split(whereSeparator: { $0 == " " }).map(String.init)
        guard let first = words.first else { return ("", nil) }
        var version = first.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if version.hasPrefix("v") || version.hasPrefix("V"), version.dropFirst().first?.isNumber == true {
            version.removeFirst()
        }
        let date = words.dropFirst().map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "()")) }
            .first { $0.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil }
        return (version, date)
    }

    /// A PR title as a user reads it: without the sprint code in front ("T17u: ") and the PR number at the end
    /// (" (#20)"), first letter capitalised.
    public static func userFacing(_ item: String) -> String {
        var text = item.replacingOccurrences(of: #"^[A-Z]\d+[a-z]{0,2}:\s+"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(\s*\(#\d+(,\s*#\d+)*\))+$"#, with: "", options: .regularExpression)
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }
}
