import Foundation

/// T17u: what the "How to use Konvert" window lists, generated from the catalogs (`ConversionEngine.catalog(for:)`,
/// `ToolRegistry.catalog(for:)`, `KonvertService`) so a new format, tool or Finder service shows up by itself. The
/// keyboard rows carry the key presses they describe; the tests feed them through the real key parsers
/// (`WheelPicker.Key`, `TrimEditor.Key`, `RenameTemplate`), so a row can't promise a key the code ignores.
public struct CheatSheet: Sendable, Equatable {
    /// One kind of dragged file: every format the ⇧ wheel can offer and every tool the ⇧⌥ wheel can offer, in
    /// catalog (wheel) order, before Settings → Wheel hides or reorders anything.
    public struct Kind: Sendable, Equatable, Identifiable {
        public let kind: WheelKind
        public let title: String
        public let formats: [String]
        public let tools: [String]
        public var id: String { kind.rawValue }
    }

    /// A key press a shortcut row stands for, fed to the parser in the tests.
    struct KeyPress: Sendable, Equatable {
        let keyCode: UInt16
        let characters: String?
        var shift = false
    }

    public struct Shortcut: Sendable, Equatable, Identifiable {
        public let keys: String
        public let action: String
        /// What `keys` means for the group's parser (none for mouse rows and the ways in).
        let presses: [KeyPress]
        /// Rename tokens: a template using the token, which must parse.
        let sample: String?
        public var id: String { keys }

        init(_ keys: String, _ action: String, presses: [KeyPress] = [], sample: String? = nil) {
            self.keys = keys
            self.action = action
            self.presses = presses
            self.sample = sample
        }
    }

    public struct Group: Sendable, Equatable, Identifiable {
        /// Which parser checks the rows' key presses (tests).
        enum Parser: Sendable { case none, clickWheel, trim, rename }

        public let title: String
        public let note: String?
        public let shortcuts: [Shortcut]
        let parser: Parser
        public var id: String { title }
    }

    public let waysIn: Group
    public let kinds: [Kind]
    /// Slices that depend on the selection rather than the kind.
    public let kindsNote: String
    public let groups: [Group]

    /// - Parameter gesture: Settings → Gesture (⇧ or ⇧⌃), so the rows name the keys this Mac uses.
    public static func make(engine: ConversionEngine = .shared, registry: ToolRegistry = .shared,
                            gesture: GestureModifier = .shift) -> CheatSheet {
        let kinds = WheelKind.allCases.map { kind in
            Kind(kind: kind, title: title(of: kind),
                 formats: engine.catalog(for: kind).map(\.name),
                 tools: registry.catalog(for: kind).map(\.name))
        }
        let services = KonvertService.allCases.map(\.menuTitle).joined(separator: ", ")
        let symbol = gesture.symbol
        let waysIn = Group(title: "Ways in", note: nil, shortcuts: [
            Shortcut("\(symbol) + drag", "Format wheel at the cursor: rest on a slice, then let go (the middle cancels)"),
            Shortcut("\(symbol)⌥ + drag", "Tools wheel; pressing ⌥ during the drag switches to it"),
            Shortcut("Right-click → Services", "Finder (some macOS versions: Quick Actions): \(services)"),
            Shortcut("Drop on the menu-bar icon", "Format wheel without a key; hold ⌥ while dropping for the tools"),
            Shortcut("Folder rules", "Settings → Rules: new files in a folder you pick convert by themselves (none by default)"),
        ], parser: .none)
        return CheatSheet(waysIn: waysIn, kinds: kinds, kindsNote: kindsNote, groups: [clickWheel, trim, rename, undo])
    }

    /// The window's heading per kind.
    public static func title(of kind: WheelKind) -> String {
        switch kind {
        case .image: "Photos and images"
        case .pdf: "PDFs"
        case .video: "Videos"
        case .audio: "Audio"
        case .document: "Documents"
        case .data: "Spreadsheets and data"
        case .archive: "Archives and folders"
        }
    }

    static let kindsNote = "Some slices depend on the selection: 1 PDF needs several files, Trim… takes one clip, and "
        + "ZIP, 7z and TAR.GZ show while the wheel has room (TAR.XZ for folders and archives). What needs ffmpeg or "
        + "LibreOffice shows only when it's installed. Settings → Wheel can reorder, hide and pin all of it."

    static let clickWheel = Group(
        title: "The wheel without a drag",
        note: "Opened by a Finder service or a drop on the menu-bar icon.",
        shortcuts: [
            Shortcut("Click", "Picks the slice under the mouse"),
            Shortcut("← → ↑ ↓ or Tab", "Walk the slices (⇧Tab goes back)",
                     presses: [.init(keyCode: 123, characters: nil), .init(keyCode: 124, characters: nil),
                               .init(keyCode: 125, characters: nil), .init(keyCode: 126, characters: nil),
                               .init(keyCode: 48, characters: "\t"), .init(keyCode: 48, characters: "\t", shift: true)]),
            Shortcut("Return or Space", "Picks the selected slice",
                     presses: [.init(keyCode: 36, characters: "\r"), .init(keyCode: 49, characters: " ")]),
            Shortcut("1 – 9, 0", "Picks that slice at once (0 is the tenth)",
                     presses: [.init(keyCode: 18, characters: "1"), .init(keyCode: 25, characters: "9"),
                               .init(keyCode: 29, characters: "0")]),
            Shortcut("Esc", "Closes it (so does a click in the middle or outside)",
                     presses: [.init(keyCode: 53, characters: "\u{1b}")]),
        ],
        parser: .clickWheel)

    static let trim = Group(
        title: "Trim… window",
        note: "The tools wheel on one video or audio file, then Trim…",
        shortcuts: [
            Shortcut("← →", "One frame back or forward",
                     presses: [.init(keyCode: 123, characters: nil), .init(keyCode: 124, characters: nil)]),
            Shortcut("⇧← ⇧→", "One second back or forward",
                     presses: [.init(keyCode: 123, characters: nil, shift: true),
                               .init(keyCode: 124, characters: nil, shift: true)]),
            Shortcut("I  O", "Sets the in or out point at the playhead",
                     presses: [.init(keyCode: 34, characters: "i"), .init(keyCode: 31, characters: "o")]),
            Shortcut("Space", "Play or pause", presses: [.init(keyCode: 49, characters: " ")]),
            Shortcut("Return", "Trims (once something is cut away)", presses: [.init(keyCode: 36, characters: "\r")]),
            Shortcut("Esc", "Closes without trimming", presses: [.init(keyCode: 53, characters: "\u{1b}")]),
        ],
        parser: .trim)

    static let rename = Group(
        title: "Rename… template",
        note: "The tools wheel on any selection, then Rename…; for example {date:yyyy-MM-dd} Lisbon {n:2}",
        shortcuts: [
            Shortcut("{name}", "The current name, without the extension", sample: "{name}"),
            Shortcut("{n}  {n:3}", "A counter, padded to 3 digits", sample: "{n} {n:3}"),
            Shortcut("{date}  {date:dd.MM.yy}", "Capture date (EXIF, video, PDF, else the file's)", sample: "{date} {date:dd.MM.yy}"),
            Shortcut("{time}  {time:HHmm}", "Capture time", sample: "{time} {time:HHmm}"),
            Shortcut("{ext}  {folder}", "The extension, the folder's name", sample: "{ext} {folder}"),
        ],
        parser: .rename)

    static let undo = Group(
        title: "Undo and cancel",
        note: nil,
        shortcuts: [
            Shortcut("Undo  ⌘Z", "In the done toast (⌘Z while it's up): what that run made goes to the Trash"),
            Shortcut("Menu bar → Recent", "The last 10 runs: Reveal in Finder, Undo, Retry"),
            Shortcut("Esc", "While converting: cancels (Settings can turn this off)"),
            Shortcut("Click the toast", "Working: cancels. Done: reveals the files in Finder"),
        ],
        parser: .none)

    /// The same content as plain text (the snapshot's `cheat-sheet.txt`).
    public var plainText: String {
        var lines = ["How to use Konvert", ""]
        func add(_ group: Group) {
            lines.append(group.title)
            if let note = group.note { lines.append("  (\(note))") }
            let width = group.shortcuts.map(\.keys.count).max() ?? 0
            for shortcut in group.shortcuts {
                lines.append("  " + shortcut.keys.padding(toLength: width, withPad: " ", startingAt: 0) + "  " + shortcut.action)
            }
            lines.append("")
        }
        add(waysIn)
        lines.append("What each kind of file gets")
        for kind in kinds {
            lines.append("  \(kind.title)")
            lines.append("    Formats: " + (kind.formats.isEmpty ? "none" : kind.formats.joined(separator: " · ")))
            lines.append("    Tools:   " + (kind.tools.isEmpty ? "none" : kind.tools.joined(separator: " · ")))
        }
        lines.append("  " + kindsNote)
        lines.append("")
        groups.forEach(add)
        return lines.joined(separator: "\n")
    }
}
