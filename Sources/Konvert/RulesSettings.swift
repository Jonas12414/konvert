import AppKit
import KonvertCore
import SwiftUI

/// Settings → Rules (T17o): the folder rules, add/edit, on/off, "Run on existing files now" with its count, and the
/// power pauses. Starts empty: Konvert watches no folder until a rule is added here.
struct RulesSettingsView: View {
    @Bindable var rules: RulesController
    @State private var editing: RuleDraft?
    @State private var confirmRun: FolderRule?
    @AppStorage(Prefs.rulesPauseOnBatteryKey) private var pauseOnBattery = true
    @AppStorage(Prefs.rulesPauseInLowPowerModeKey) private var pauseInLowPowerMode = true

    var body: some View {
        Form {
            Section {
                if rules.rules.isEmpty {
                    Text("No rules yet. Konvert watches no folder until you add one.")
                        .foregroundStyle(.secondary)
                }
                ForEach(rules.rules) { rule in
                    RuleRow(rule: rule, existing: rules.existing[rule.id],
                            onToggle: { rules.setEnabled($0, for: rule) },
                            onEdit: { editing = RuleDraft(rule, isNew: false) },
                            onRemove: { rules.remove(rule) },
                            onRun: { confirmRun = rule })
                        .onAppear { rules.refreshExisting(rule) }
                }
                HStack {
                    Button("Add Rule…") { editing = RuleDraft(nil, isNew: true) }
                    Spacer()
                    if let error = rules.loadError {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                }
            } header: {
                Text("Folder rules")
            } footer: {
                Text("A rule watches one folder and converts each new file that matches, a couple of seconds after it has finished arriving (downloads, copies, screenshots). Only the folder's own files, not its subfolders. Files Konvert made are never picked up again. Every run gets a toast with Undo and shows up in Recent.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Pause") {
                Toggle("Pause on battery below \(PowerPolicy.defaultBatteryThreshold) %", isOn: $pauseOnBattery)
                    .onChange(of: pauseOnBattery) { rules.updatePower() }
                Toggle("Pause in Low Power Mode", isOn: $pauseInLowPowerMode)
                    .onChange(of: pauseInLowPowerMode) { rules.updatePower() }
                if let reason = rules.powerPause {
                    LabeledContent("Now", value: "waiting (\(reason))")
                }
                Text("Files that arrive while rules wait are converted once the Mac is back on power. The menu bar's Pause all stops the rules completely; files that arrive then are left alone.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize()
        .sheet(item: $editing) { draft in
            RuleEditor(draft: draft, onSave: { rule in
                rules.save(rule)
                rules.refreshExisting(rule)
                editing = nil
            }, onCancel: { editing = nil })
        }
        .confirmationDialog(confirmRun.map(confirmTitle) ?? "", isPresented: Binding(
            get: { confirmRun != nil }, set: { if !$0 { confirmRun = nil } }), titleVisibility: .visible) {
            if let rule = confirmRun {
                Button("Run Now") {
                    rules.runNow(rule)
                    confirmRun = nil
                }
                Button("Cancel", role: .cancel) { confirmRun = nil }
            }
        } message: {
            if let rule = confirmRun, rule.original == .trash {
                Text("The originals go to the Trash afterwards; Undo in the toast or in Recent brings them back.")
            }
        }
    }

    /// "Convert 12 files in Downloads to JPG?", "Compress 3 files in Desktop?"
    private func confirmTitle(_ rule: FolderRule) -> String {
        let count = rules.existing[rule.id]?.files.count ?? 0
        let files = count == 1 ? "1 file" : "\(count) files"
        let folder = rule.folderURL.lastPathComponent
        return rule.action.kind == .format ? "Convert \(files) in \(folder) to \(rule.action.name)?"
            : "\(rule.action.name): \(files) in \(folder)?"
    }
}

/// One rule in the list: on/off, what and where, Run on existing files now (with the count), edit, remove.
struct RuleRow: View {
    let rule: FolderRule
    let existing: (files: [URL], alreadyConverted: Int)?
    var onToggle: (Bool) -> Void
    var onEdit: () -> Void
    var onRemove: () -> Void
    var onRun: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Toggle("", isOn: Binding(get: { rule.isEnabled }, set: { onToggle($0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text(rule.title)
                    .foregroundStyle(rule.isEnabled ? .primary : .secondary)
                Text(rule.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button(runTitle, action: onRun)
                .controlSize(.small)
                .disabled((existing?.files.count ?? 0) == 0)
                .help(runHelp)
            Menu {
                Button("Edit…", action: onEdit)
                Button("Remove", role: .destructive, action: onRemove)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    /// "Run on 12 existing files", "No existing files to run".
    private var runTitle: String {
        guard let existing else { return "Counting…" }
        switch existing.files.count {
        case 0: return "No existing files"
        case 1: return "Run on 1 existing file"
        default: return "Run on \(existing.files.count) existing files"
        }
    }

    private var runHelp: String {
        let already = existing?.alreadyConverted ?? 0
        return already == 0 ? "Runs the rule now on the files already in the folder"
            : "Runs the rule now on the files already in the folder (\(already) already done, skipped)"
    }
}

/// The editor's working copy. `FolderRule` needs a folder; a new rule has none until one is chosen.
struct RuleDraft: Identifiable {
    let id: UUID
    let isNew: Bool
    var folder: URL?
    var kind: RuleFilter.Kind?
    var extensions: String
    var namePattern: String
    var actionTag: String
    var useSubfolder: Bool
    var subfolder: String
    var isEnabled: Bool
    var onlyNewFiles: Bool
    var original: FolderRule.Original
    var created: Date
    /// T17s: the template when the action is Rename.
    var renameTemplate: String

    init(_ rule: FolderRule?, isNew: Bool) {
        id = rule?.id ?? UUID()
        self.isNew = isNew
        folder = rule?.folderURL
        kind = rule?.filter.kinds.first
        extensions = rule?.filter.extensions.joined(separator: ", ") ?? ""
        namePattern = rule?.filter.namePattern ?? ""
        actionTag = rule.map { Self.tag($0.action) } ?? ""
        if case .subfolder(let name) = rule?.output {
            useSubfolder = true
            subfolder = name
        } else {
            useSubfolder = false
            subfolder = RuleOutput.defaultSubfolder
        }
        isEnabled = rule?.isEnabled ?? true
        onlyNewFiles = rule?.onlyNewFiles ?? true
        original = rule?.original ?? .keep
        created = rule?.created ?? Date()
        renameTemplate = rule?.renameTemplate ?? "Scan {date} {n:2}"
    }

    static func tag(_ action: HistoryEntry.Action) -> String { "\(action.kind.rawValue):\(action.id)" }

    static let renameTag = tag(RuleActions.rename)
    var renames: Bool { actionTag == Self.renameTag }

    /// "scan.pdf → Scan 2026-10-20 01.pdf": the template on a made-up file, for the editor.
    var renameExample: String {
        var spec = RenameSpec.template(renameTemplate, sort: .date)
        spec.numberConflicts = true
        let item = RenameItem(url: (folder ?? URL(fileURLWithPath: "/Folder")).appendingPathComponent("scan0042.pdf"),
                              date: Date(), dateSource: .pdf)
        let plan = RenamePlan.make([item], spec: spec, exists: { _ in false })
        if let error = plan.error { return error }
        let row = plan.rows[0]
        return row.problem.map { "\(row.newName): \($0.text)" } ?? "scan0042.pdf → \(row.newName)"
    }

    var action: HistoryEntry.Action? {
        if renames { return RuleActions.rename }
        let parts = actionTag.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        switch parts[0] {
        case "format": return Format.with(id: parts[1]).map { .format($0) }
        case "tool": return ToolRegistry.shared.tool(id: parts[1]).map { .tool($0) }
        default: return nil
        }
    }

    /// The rule, or why it can't be saved yet.
    var rule: Result<FolderRule, RuleProblem> {
        guard let folder else { return .failure(RuleProblem("Choose a folder")) }
        guard let action else { return .failure(RuleProblem("Choose what to do")) }
        let rule = FolderRule(id: id, folder: folder,
                              filter: RuleFilter(kinds: kind.map { [$0] } ?? [], extensions: RuleFilter.extensions(from: extensions),
                                                 namePattern: namePattern),
                              action: action,
                              output: useSubfolder && !renames ? .subfolder(subfolder.trimmingCharacters(in: .whitespaces)) : .nextToOriginal,
                              isEnabled: isEnabled, onlyNewFiles: onlyNewFiles, original: renames ? .keep : original,
                              created: isNew ? Date() : created, renameTemplate: renames ? renameTemplate : nil)
        if let problem = rule.problem() { return .failure(RuleProblem(problem)) }
        return .success(rule)
    }
}

struct RuleProblem: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// Add or edit a rule: folder, filter, action (from the same catalog as the wheels), output, options.
struct RuleEditor: View {
    @State var draft: RuleDraft
    var onSave: (FolderRule) -> Void
    var onCancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    LabeledContent("Folder") {
                        HStack {
                            Text(draft.folder.map(RulePaths.abbreviated) ?? "None chosen")
                                .foregroundStyle(draft.folder == nil ? .secondary : .primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Button("Choose…", action: chooseFolder)
                            }
                    }
                }
                Section("Which files") {
                    Picker("Kind", selection: $draft.kind) {
                        Text("Any kind").tag(RuleFilter.Kind?.none)
                        ForEach(RuleFilter.Kind.allCases) { kind in
                            Text(kind.title).tag(RuleFilter.Kind?.some(kind))
                        }
                    }
                    TextField("Or extensions", text: $draft.extensions, prompt: Text("heic, heif"))
                    TextField("Name", text: $draft.namePattern, prompt: Text("Screenshot*, Bildschirmfoto*"))
                    Text("A file is taken when it has one of the extensions or is of the kind (empty: any file the action works on), and its name matches one of the patterns (* and ?, any case; empty: every name).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Section("What to do") {
                    Picker("Action", selection: $draft.actionTag) {
                        Text("Choose…").tag("")
                        Section("Convert to") {
                            ForEach(formats) { format in
                                Text(format.name).tag(RuleDraft.tag(.format(format)))
                            }
                        }
                        Section("Tools") {
                            ForEach(RuleActions.tools(), id: \.id) { tool in
                                Text(tool.name).tag(RuleDraft.tag(.tool(tool)))
                            }
                        }
                        Section("Rename") {
                            Text("Rename with a template").tag(RuleDraft.renameTag)
                        }
                    }
                    if draft.renames {
                        TextField("Template", text: $draft.renameTemplate, prompt: Text("Scan {date} {n:2}"))
                            .font(.system(.body, design: .monospaced))
                        Text("\(draft.renameExample)\nIn place, by date taken: {n} takes the next free number, a taken name gets “ 2”. "
                             + "Tokens: {name} {n} {n:2} {date} {date:yyyy-MM} {time} {ext} {folder}.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Picker("Put the result", selection: $draft.useSubfolder) {
                            Text("Next to the original").tag(false)
                            Text("In a subfolder").tag(true)
                        }
                        if draft.useSubfolder {
                            TextField("Subfolder", text: $draft.subfolder, prompt: Text(RuleOutput.defaultSubfolder))
                        }
                        Picker("Afterwards", selection: $draft.original) {
                            Text("Keep the original").tag(FolderRule.Original.keep)
                            Text("Move the original to the Trash").tag(FolderRule.Original.trash)
                        }
                        if draft.original == .trash {
                            Text("Only after it worked. Undo (the toast, ⌘Z, or Recent) moves the result to the Trash and puts the original back.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                Section {
                    Toggle("Only files that arrive from now on", isOn: $draft.onlyNewFiles)
                    Toggle("Rule is on", isOn: $draft.isEnabled)
                }
            }
            .formStyle(.grouped)
            HStack {
                if case .failure(let problem) = draft.rule, draft.folder != nil || !draft.actionTag.isEmpty {
                    Text(problem.message).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(draft.isNew ? "Add Rule" : "Save") {
                    if case .success(let rule) = draft.rule { onSave(rule) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!draft.canSave)
            }
            .padding([.horizontal, .bottom], 20)
            .padding(.top, 4)
        }
        .frame(width: 480)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    /// The ⇧ wheel's formats for the chosen kind (all of them for "Any kind"), from the same catalog.
    private var formats: [Format] {
        RuleActions.formats(for: draft.kind.map(RuleActions.formatKinds(for:)) ?? [])
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Watch This Folder"
        panel.message = "Konvert converts new files in this folder (not in its subfolders)."
        if let folder = draft.folder { panel.directoryURL = folder }
        if panel.runModal() == .OK, let url = panel.url {
            draft.folder = RulePaths.canonical(url)
        }
    }
}

extension RuleDraft {
    var canSave: Bool {
        if case .success = rule { return true }
        return false
    }
}
