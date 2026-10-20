import AppKit
import KonvertCore
import SwiftUI

/// The Rename… window's live state (T17s): the selection (with capture dates, read once), the spec the fields edit, and
/// the preview `RenamePlan` (UI-free, tested in Core), rebuilt on every change.
@MainActor
@Observable
final class RenameSession {
    let items: [RenameItem]
    var spec: RenameSpec {
        didSet {
            guard spec != oldValue else { return }
            if case .change(let ext) = spec.fileExtension { newExtension = ext }
            refresh()
        }
    }
    private(set) var plan: RenamePlan
    /// The extension field of "Change to", kept while another choice is picked.
    var newExtension: String

    @ObservationIgnored var onRename: (([RenameMove], RenameSpec) -> Void)?
    @ObservationIgnored var onCancel: (() -> Void)?

    init(items: [RenameItem], spec: RenameSpec) {
        self.items = items
        self.spec = spec
        if case .change(let ext) = spec.fileExtension { newExtension = ext } else { newExtension = "jpg" }
        plan = RenamePlan.make(items, spec: spec)
    }

    /// Reads the files' kinds and capture dates off the main thread (EXIF, QuickTime, PDF: metadata only).
    static func load(_ urls: [URL], spec: RenameSpec) async -> RenameSession {
        let items = await Task.detached(priority: .userInitiated) { await RenameItem.load(urls) }.value
        return RenameSession(items: items, spec: spec)
    }

    func refresh() {
        plan = RenamePlan.make(items, spec: spec)
    }

    func rename() {
        refresh() // a file may have appeared since the last keystroke
        guard plan.canRename else { return NSSound.beep() }
        onRename?(plan.moves, spec)
    }

    enum ExtensionChoice: String, CaseIterable, Identifiable {
        case keep, lowercase, change
        var id: String { rawValue }
        var title: String {
            switch self {
            case .keep: "Keep"
            case .lowercase: "lowercase"
            case .change: "Change to"
            }
        }
    }

    var extensionChoice: ExtensionChoice {
        get {
            switch spec.fileExtension {
            case .keep: .keep
            case .lowercase: .lowercase
            case .change: .change
            }
        }
        set {
            switch newValue {
            case .keep: spec.fileExtension = .keep
            case .lowercase: spec.fileExtension = .lowercase
            case .change: spec.fileExtension = .change(newExtension)
            }
        }
    }

    var extensionText: String {
        get { newExtension }
        set {
            newExtension = newValue
            if extensionChoice == .change { spec.fileExtension = .change(newValue) }
        }
    }
}

/// One titled window at a time, like the trim window: Return renames, Esc cancels.
@MainActor
final class RenameWindowController: NSObject, NSWindowDelegate {
    private(set) var window: NSWindow?
    private(set) var session: RenameSession?

    var isOpen: Bool { window != nil }

    /// Opens the window for `urls`; `onRename` gets the renames (and the spec, to remember) after the window closed.
    func show(_ urls: [URL], spec: RenameSpec, onRename: @escaping ([RenameMove], RenameSpec) -> Void) async {
        close()
        let session = await RenameSession.load(urls, spec: spec)
        session.onRename = { [weak self] moves, spec in
            self?.close()
            onRename(moves, spec)
        }
        session.onCancel = { [weak self] in self?.close() }
        self.session = session

        let host = NSHostingView(rootView: RenameView(session: session))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.title = urls.count == 1 ? "Rename “\(urls[0].lastPathComponent)”" : "Rename \(urls.count) Items"
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.delegate = self
        window.center()
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// - Parameter closingWindow: false when the window is already closing (its close button, ⌘W).
    func close(closingWindow: Bool = true) {
        session = nil
        guard let window else { return }
        self.window = nil
        window.delegate = nil
        if closingWindow { window.close() }
        // A menu-bar app: with no other window of its own up, hand the keys back to the app in front before.
        let others = NSApp.windows.filter { $0.isVisible && $0.canBecomeMain && $0 !== window }
        if others.isEmpty { NSApp.deactivate() }
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        close(closingWindow: false)
    }
}

struct RenameView: View {
    @Bindable var session: RenameSession

    static let width: CGFloat = 680
    static let tokens = ["{name}", "{n}", "{n:2}", "{date}", "{time}", "{ext}", "{folder}"]

    private var plan: RenamePlan { session.plan }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Mode", selection: $session.spec.mode) {
                ForEach(RenameSpec.Mode.allCases) { mode in Text(mode.title).tag(mode) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            fields
                .frame(minHeight: 84, alignment: .top)
            extensionRow
            Divider()
            preview
            footer
        }
        .padding(16)
        .frame(width: Self.width)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder private var fields: some View {
        switch session.spec.mode {
        case .template:
            VStack(alignment: .leading, spacing: 8) {
                TextField("Template", text: $session.spec.template, prompt: Text("{date:yyyy-MM-dd} Lisbon {n:2}"))
                    .font(.system(.body, design: .monospaced))
                    .textFieldStyle(.roundedBorder)
                HStack(spacing: 6) {
                    ForEach(Self.tokens, id: \.self) { token in
                        Button(token) { session.spec.template += token }
                            .controlSize(.small)
                            .font(.system(.caption, design: .monospaced))
                    }
                }
                HStack(spacing: 16) {
                    Stepper("Start at \(session.spec.start)", value: $session.spec.start, in: 0...99_999)
                    Picker("Order", selection: $session.spec.sort) {
                        ForEach(RenameSpec.Sort.allCases) { sort in Text(sort.title).tag(sort) }
                    }
                    .fixedSize()
                    Spacer()
                }
                Text("{n:3} pads to 3 digits · {date:dd.MM.yy} any date pattern · date taken: EXIF, video, PDF, else the file's")
                    .font(.caption).foregroundStyle(.tertiary)
            }
        case .replace:
            VStack(alignment: .leading, spacing: 8) {
                TextField("Find", text: $session.spec.find, prompt: Text(session.spec.regex ? #"IMG_(\d+)"# : "Find"))
                    .font(.system(.body, design: .monospaced))
                    .textFieldStyle(.roundedBorder)
                TextField("Replace with", text: $session.spec.replacement,
                          prompt: Text(session.spec.regex ? "Lisbon $1" : "Replace with"))
                    .font(.system(.body, design: .monospaced))
                    .textFieldStyle(.roundedBorder)
                HStack(spacing: 16) {
                    Toggle("Regular expression", isOn: $session.spec.regex)
                    Toggle("Match case", isOn: $session.spec.caseSensitive)
                    Spacer()
                    Text("In the name only, never the extension").font(.caption).foregroundStyle(.tertiary)
                }
            }
        case .changeCase:
            VStack(alignment: .leading, spacing: 8) {
                Picker("Case", selection: $session.spec.letterCase) {
                    ForEach(RenameSpec.LetterCase.allCases) { letterCase in Text(letterCase.title).tag(letterCase) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                HStack(spacing: 16) {
                    Toggle("Trim spaces", isOn: $session.spec.trimSpaces)
                    Toggle("_ → space", isOn: $session.spec.underscoresToSpaces)
                    Spacer()
                }
            }
        }
    }

    private var extensionRow: some View {
        HStack(spacing: 10) {
            Text("Extension").foregroundStyle(.secondary)
            Picker("Extension", selection: $session.extensionChoice) {
                ForEach(RenameSession.ExtensionChoice.allCases) { choice in Text(choice.title).tag(choice) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            if session.extensionChoice == .change {
                TextField("jpg", text: $session.extensionText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 70)
            }
            Spacer()
        }
    }

    private var preview: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(plan.rows.enumerated()), id: \.element.id) { index, row in
                    RenamePreviewRow(row: row, showFolder: showsFolders, showDate: session.spec.needsDates)
                        .background(index.isMultiple(of: 2) ? Color.primary.opacity(0.04) : Color.clear)
                }
            }
        }
        .frame(height: 250)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.1)))
    }

    private var showsFolders: Bool { Set(plan.rows.map(\.item.folder)).count > 1 }

    private var footer: some View {
        HStack(spacing: 10) {
            Text(plan.status)
                .foregroundStyle(plan.error != nil || plan.conflicts > 0 || plan.invalid > 0 ? Color.red : Color.secondary)
                .lineLimit(2)
            Spacer()
            if plan.conflicts > 0 || session.spec.numberConflicts {
                Toggle("Add “ 2” to taken names", isOn: $session.spec.numberConflicts)
                    .help("Like Finder: the first free “ 2”, “ 3”, … before the extension")
            }
            Button("Cancel") { session.onCancel?() }
                .keyboardShortcut(.cancelAction)
            Button(plan.changes > 1 ? "Rename \(plan.changes) Items" : "Rename") { session.rename() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!plan.canRename)
        }
    }
}

/// old name → new name; a conflict or an invalid name in red with the reason, unchanged names dimmed.
struct RenamePreviewRow: View {
    let row: RenameRow
    let showFolder: Bool
    /// The template uses the date or sorts by it: show each file's, and where it came from.
    let showDate: Bool

    private static let dateFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    var body: some View {
        HStack(spacing: 8) {
            Text(showFolder ? "\(row.item.folder.lastPathComponent)/\(row.oldName)" : row.oldName)
                .lineLimit(1).truncationMode(.middle)
                .foregroundStyle(.secondary)
                .frame(width: 250, alignment: .leading)
            Image(systemName: "arrow.right").font(.caption).foregroundStyle(.tertiary)
            Text(row.newName)
                .lineLimit(1).truncationMode(.middle)
                .foregroundStyle(row.problem != nil ? Color.red : row.isChange ? Color.primary : Color.secondary)
                .fontWeight(row.isChange && row.problem == nil ? .medium : .regular)
            Spacer(minLength: 8)
            Text(note)
                .font(.caption)
                .foregroundStyle(row.problem != nil ? Color.red : Color.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .help(row.problem?.text ?? "")
    }

    private var note: String {
        if let problem = row.problem { return problem.text }
        if row.numbered { return "numbered: name was taken" }
        let date = showDate ? "\(Self.dateFormat.string(from: row.item.date)) · \(row.item.dateSource.rawValue)" : ""
        if !row.isChange { return date.isEmpty ? "unchanged" : "unchanged · \(date)" }
        return date
    }
}
