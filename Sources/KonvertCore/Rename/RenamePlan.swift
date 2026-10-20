import Foundation

/// T17s: one file or folder of a Rename… batch, with what the templates need to know about it.
public struct RenameItem: Sendable, Equatable, Identifiable {
    public let url: URL
    /// A folder that isn't a package: its whole name is the base name, it has no extension.
    public let isFolder: Bool
    /// `.app`, `.rtfd`, `.photoslibrary`: the extension is part of what the item is and never changes.
    public let isPackage: Bool
    public let date: Date
    public let dateSource: CaptureDate.Source

    public var id: URL { url }

    public init(url: URL, isFolder: Bool = false, isPackage: Bool = false, date: Date = Date(),
                dateSource: CaptureDate.Source = .file) {
        self.url = url
        self.isFolder = isFolder
        self.isPackage = isPackage
        self.date = date
        self.dateSource = dateSource
    }

    /// Looks at each file (folder or package) and, when `dates`, reads its capture date. Opens every file's
    /// metadata, so call it off the main thread. Keeps the order.
    public static func load(_ urls: [URL], dates: Bool = true) async -> [RenameItem] {
        var items: [RenameItem] = []
        for url in urls {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            let isPackage = values?.isPackage ?? false
            let isFolder = (values?.isDirectory ?? false) && !isPackage
            let (date, source) = dates ? await CaptureDate.of(url) : (CaptureDate.fileCreation(url), .file)
            items.append(RenameItem(url: url, isFolder: isFolder, isPackage: isPackage, date: date, dateSource: source))
        }
        return items
    }

    public var name: String { url.lastPathComponent }
    public var folder: URL { url.deletingLastPathComponent() }

    /// The name without its extension; a folder's whole name. ".env" is all base name, ".config.json" → ".config".
    public var baseName: String { isFolder ? name : url.deletingPathExtension().lastPathComponent }
    public var fileExtension: String { isFolder ? "" : url.pathExtension }
}

/// What makes a file name invalid on macOS (or a trap: a name that hides the file).
public enum RenameValidation {
    /// Why `newName` can't be the name of `item`, or nil. `/` and `:` (Finder shows one as the other), control
    /// characters, more than 255 bytes of UTF-8, "." / "..", empty; a leading dot only when the name had one.
    public static func problem(_ newName: String, for item: RenameItem) -> String? {
        if newName.isEmpty || newName.allSatisfy({ $0 == " " }) { return "empty name" }
        if newName == "." || newName == ".." { return "“\(newName)” isn't a name" }
        if newName.contains("/") { return "contains “/”" }
        if newName.contains(":") { return "contains “:”" }
        if newName.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return "contains a control character"
        }
        if newName.utf8.count > 255 { return "longer than 255 bytes" }
        if newName.hasPrefix("."), !item.name.hasPrefix(".") { return "a leading “.” would hide it" }
        return nil
    }

    /// Why an extension typed for "Change to" won't do, or nil.
    public static func extensionProblem(_ ext: String) -> String? {
        let trimmed = normalizedExtension(ext)
        if trimmed.isEmpty { return "Type the new extension, e.g. jpg" }
        if trimmed.contains("/") || trimmed.contains(":") || trimmed.contains(" ") || trimmed.contains(".") {
            return "An extension is one word, e.g. jpg"
        }
        return nil
    }

    /// ".JPG " → "JPG": no dots or spaces around it.
    public static func normalizedExtension(_ ext: String) -> String {
        ext.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }
}

/// One line of the preview: old name → new name, and what's wrong with it.
public struct RenameRow: Sendable, Equatable, Identifiable {
    public enum Problem: Sendable, Equatable {
        /// The new name isn't a valid name ("contains “/”").
        case invalid(String)
        /// The new name is taken: by a file that stays, or by another file of the batch.
        case conflict(String)

        public var text: String {
            switch self {
            case .invalid(let reason), .conflict(let reason): reason
            }
        }
    }

    public let item: RenameItem
    public let newName: String
    public let problem: Problem?
    /// Finder's " 2" was added because the name was taken (`RenameSpec.numberConflicts`).
    public let numbered: Bool

    public var id: URL { item.url }
    public var oldName: String { item.name }
    public var isChange: Bool { newName != item.name }
    public var target: URL { item.folder.appendingPathComponent(newName) }
}

/// The live preview, and what Rename does: every item's new name in the sort order, with conflicts and invalid names.
/// Rename is possible only when nothing conflicts, nothing is invalid and something changes.
public struct RenamePlan: Sendable, Equatable {
    public let rows: [RenameRow]
    /// A template or regex that doesn't parse: nothing is renamed, every row keeps its name.
    public let error: String?

    public var conflicts: Int { rows.filter { if case .conflict = $0.problem { true } else { false } }.count }
    public var invalid: Int { rows.filter { if case .invalid = $0.problem { true } else { false } }.count }
    public var changes: Int { rows.filter { $0.isChange && $0.problem == nil }.count }
    public var canRename: Bool { error == nil && conflicts == 0 && invalid == 0 && changes > 0 }

    /// The renames to do (changed rows only), in the preview's order.
    public var moves: [RenameMove] {
        rows.filter(\.isChange).map { RenameMove(from: $0.item.url, to: $0.target) }
    }

    /// "12 files · 10 renamed", "2 names taken", "1 invalid name", or the template's error.
    public var status: String {
        if let error { return error }
        var parts = ["\(rows.count) \(rows.count == 1 ? "file" : "files")"]
        if conflicts > 0 { parts.append(conflicts == 1 ? "1 name taken" : "\(conflicts) names taken") }
        if invalid > 0 { parts.append(invalid == 1 ? "1 invalid name" : "\(invalid) invalid names") }
        if conflicts == 0, invalid == 0 {
            parts.append(changes == 0 ? "no name changes" : "\(changes) to rename")
        }
        return parts.joined(separator: " · ")
    }

    /// Builds the preview.
    /// - Parameters:
    ///   - items: the selection, in the order it came (the `.selection` sort keeps it).
    ///   - exists: whether something is at a path; injected by tests. Case-insensitive like APFS: "a.JPG" exists when
    ///     "a.jpg" does.
    public static func make(_ items: [RenameItem], spec: RenameSpec, locale: Locale = .current,
                            timeZone: TimeZone = .current,
                            exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> RenamePlan {
        let ordered = sorted(items, by: spec.mode == .template ? spec.sort : .selection)
        let names: [Result<String, NameFailure>]
        switch newNames(ordered, spec: spec, locale: locale, timeZone: timeZone) {
        case .success(let made): names = made
        case .failure(let error):
            return RenamePlan(rows: ordered.map { RenameRow(item: $0, newName: $0.name, problem: nil, numbered: false) },
                              error: error.message)
        }

        // Unchanged names keep their place; changed ones claim theirs in order, first come first served. A name taken
        // on disk is free when the file there is one of the batch moving away (a → b, b → c; a swap; a.JPG → a.jpg).
        let leaving = Set(zip(ordered, names).compactMap { item, name in
            (try? name.get()).flatMap { $0 != item.name ? key(item.url) : nil }
        })
        var claimed = Set(zip(ordered, names).compactMap { item, name in
            (try? name.get()) == item.name ? key(item.url) : nil
        })
        var rows: [RenameRow] = []
        for (item, name) in zip(ordered, names) {
            let newName: String
            switch name {
            case .failure(let failure):
                rows.append(RenameRow(item: item, newName: item.name, problem: .invalid(failure.reason), numbered: false))
                continue
            case .success(let made): newName = made
            }
            guard newName != item.name else {
                rows.append(RenameRow(item: item, newName: newName, problem: nil, numbered: false))
                continue
            }
            if let reason = RenameValidation.problem(newName, for: item) {
                rows.append(RenameRow(item: item, newName: newName, problem: .invalid(reason), numbered: false))
                continue
            }
            func taken(_ name: String) -> String? {
                let url = item.folder.appendingPathComponent(name)
                let target = key(url)
                if claimed.contains(target) { return "same name as another file here" }
                if exists(url), !leaving.contains(target) { return "“\(name)” already exists" }
                return nil
            }
            guard let reason = taken(newName) else {
                claimed.insert(key(item.folder.appendingPathComponent(newName)))
                rows.append(RenameRow(item: item, newName: newName, problem: nil, numbered: false))
                continue
            }
            guard spec.numberConflicts, let numbered = numberedName(newName, for: item, isFree: { taken($0) == nil }) else {
                rows.append(RenameRow(item: item, newName: newName, problem: .conflict(reason), numbered: false))
                continue
            }
            claimed.insert(key(item.folder.appendingPathComponent(numbered)))
            rows.append(RenameRow(item: item, newName: numbered, problem: nil, numbered: true))
        }
        return RenamePlan(rows: rows, error: nil)
    }

    /// "Lisbon 01.jpg" → "Lisbon 01 2.jpg", "Lisbon 01 3.jpg", …: Finder's way, before the extension.
    static func numberedName(_ name: String, for item: RenameItem, isFree: (String) -> Bool) -> String? {
        let url = URL(fileURLWithPath: name)
        let ext = item.isFolder ? "" : url.pathExtension
        let base = ext.isEmpty ? name : url.deletingPathExtension().lastPathComponent
        for n in 2...10_000 {
            let candidate = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            if RenameValidation.problem(candidate, for: item) != nil { return nil }
            if isFree(candidate) { return candidate }
        }
        return nil
    }

    /// The same name to APFS: case and Unicode normalization ignored.
    static func key(_ url: URL) -> String {
        url.standardizedFileURL.path.precomposedStringWithCanonicalMapping.lowercased()
    }

    static func sorted(_ items: [RenameItem], by sort: RenameSpec.Sort) -> [RenameItem] {
        switch sort {
        case .selection: return items
        case .name: return items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .date:
            return items.sorted {
                $0.date != $1.date ? $0.date < $1.date : $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
    }

    struct SpecError: Error {
        let message: String
    }

    struct NameFailure: Error {
        let reason: String
    }

    /// Each item's new full name, or why it has none.
    static func newNames(_ items: [RenameItem], spec: RenameSpec, locale: Locale,
                         timeZone: TimeZone) -> Result<[Result<String, NameFailure>], SpecError> {
        if let problem = spec.problem { return .failure(SpecError(message: problem)) }
        var bases: [String] = []
        switch spec.mode {
        case .template:
            guard let template = try? RenameTemplate(spec.template) else { return .failure(SpecError(message: "Bad template")) }
            let formatters = RenameTemplate.Formatters(locale: locale, timeZone: timeZone)
            for (index, item) in items.enumerated() {
                let values = RenameTemplate.Values(name: item.baseName, ext: item.fileExtension,
                                                   folder: item.folder.lastPathComponent, counter: spec.start + index,
                                                   date: item.date)
                bases.append(template.render(values, formatters: formatters))
            }
        case .replace:
            for item in items {
                guard let replaced = RenameText.replace(item.baseName, find: spec.find, with: spec.replacement,
                                                        regex: spec.regex, caseSensitive: spec.caseSensitive) else {
                    return .failure(SpecError(message: "That regular expression doesn't parse"))
                }
                bases.append(replaced)
            }
        case .changeCase:
            bases = items.map {
                RenameText.changeCase($0.baseName, spec.letterCase, trimSpaces: spec.trimSpaces,
                                      underscoresToSpaces: spec.underscoresToSpaces, locale: locale)
            }
        }
        return .success(zip(items, bases).map { item, base in
            let ext = newExtension(item, spec.fileExtension)
            if base.isEmpty, !ext.isEmpty { return .failure(NameFailure(reason: "empty name")) }
            return .success(ext.isEmpty ? base : "\(base).\(ext)")
        })
    }

    static func newExtension(_ item: RenameItem, _ handling: RenameSpec.ExtensionHandling) -> String {
        let ext = item.fileExtension
        guard !item.isFolder, !item.isPackage else { return ext }
        switch handling {
        case .keep: return ext
        case .lowercase: return ext.lowercased()
        case .change(let new): return RenameValidation.normalizedExtension(new)
        }
    }
}
