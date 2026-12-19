import AppKit
import KonvertCore
import SwiftUI

/// T17w: what the About window says about this build. From the packaged app's Info.plist (`Scripts/package_app.sh`:
/// version from the git tag or the VERSION file, build = commit count, describe line, commit, copyright); the unpackaged
/// debug binary has none of it and says "dev build".
struct AppInfo: Equatable {
    var name = "Konvert"
    var version: String?
    var build: String?
    var describe: String?
    var commit: String?
    var copyright: String?

    static var current: AppInfo {
        let info = Bundle.main.infoDictionary ?? [:]
        return AppInfo(name: info["CFBundleName"] as? String ?? "Konvert",
                       version: info["CFBundleShortVersionString"] as? String,
                       build: info["CFBundleVersion"] as? String,
                       describe: info["KonvertGitDescribe"] as? String,
                       commit: info["GitCommit"] as? String,
                       copyright: info["NSHumanReadableCopyright"] as? String)
    }

    /// "Version 0.2.0 (25)" / "dev build".
    var versionLine: String {
        guard let version else { return "dev build" }
        return build.map { "Version \(version) (\($0))" } ?? "Version \(version)"
    }

    /// "v0.3.0-5-gabc1234 · commit abc1234"; nil when there's nothing beyond the version.
    var detailLine: String? {
        let parts = [describe, commit.map { "commit \($0)" }].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// For bug reports: "Konvert 0.2.0 (25) VERSION file, commit abc1234, macOS 15.6".
    var copyText: String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return "\(name) \(version ?? "dev") (\(build ?? "-"))" + (detailLine.map { " \($0)" } ?? "")
            + ", macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
    }
}

struct AboutView: View {
    let info: AppInfo
    let notices: [LicenseNotice]
    /// The bundled changelog has a section for this version.
    var hasWhatsNew = false
    var onWhatsNew: () -> Void = {}
    /// The window scrolls the notices; the snapshot draws them at full height.
    var scrolls = true
    /// Notices whose full licence text starts open (the snapshot opens one).
    var expanded: Set<String> = []
    /// The app's icon; the snapshot passes Resources/AppIcon.png (the debug binary has the generic one).
    var icon: NSImage?

    /// Notices the user opened or closed, relative to `expanded`.
    @State private var toggled: Set<String> = []
    @State private var copied = false

    private let width: CGFloat = 520

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 16)
            Divider()
            if scrolls {
                ScrollView { licences }.frame(height: 300)
            } else {
                licences
            }
        }
        .frame(width: width)
    }

    private var header: some View {
        VStack(spacing: 10) {
            Image(nsImage: icon ?? NSApp.applicationIconImage ?? NSImage())
                .resizable().frame(width: 88, height: 88)
            Text(info.name).font(.title.bold())
            VStack(spacing: 3) {
                Text(info.versionLine).font(.callout)
                if let detail = info.detailLine {
                    Text(detail).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            Text("Hold ⇧ while dragging files to convert them, ⇧⌥ for tools. Everything runs on this Mac.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if hasWhatsNew {
                    Button("What’s New in \(info.version ?? "This Version")…", action: onWhatsNew)
                }
                Button(copied ? "Copied" : "Copy Version Info") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(info.copyText, forType: .string)
                    copied = true
                }
            }
            VStack(spacing: 2) {
                Text("Made by Jonas Jancke. Conversions use Apple’s ImageIO, PDFKit, Vision, AVFoundation and VideoToolbox; "
                     + "video and audio go through the bundled FFmpeg.")
                Text(info.copyright ?? "© Jonas Jancke")
            }
            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    private var licences: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Third-party software").font(.headline)
            if notices.isEmpty {
                Text("This build carries no third-party programs: the unpackaged debug binary uses the ffmpeg and "
                     + "cwebp it finds in Homebrew. Packaged builds list their licences here (LICENSES/).")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(notices) { notice in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(notice.component).font(.callout.weight(.semibold))
                        Text(notice.license).font(.caption.monospaced()).foregroundStyle(.secondary)
                        Spacer()
                        if let url = notice.url.flatMap(URL.init(string:)) {
                            Link("Website", destination: url).font(.caption)
                        }
                    }
                    if !notice.appliesTo.isEmpty {
                        Text("Bundled as \(notice.appliesTo.joined(separator: ", ")) in Contents/Resources/Tools")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(Array(notice.notices.enumerated()), id: \.offset) { _, paragraph in
                        Text(paragraph).font(.caption).fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    DisclosureGroup(isExpanded: binding(for: notice.id)) {
                        Text(scrolls ? notice.text : String(notice.text.prefix(900)) + (notice.text.count > 900 ? "\n…" : ""))
                            .font(.system(size: 10, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
                    } label: {
                        Text("Licence text").font(.caption)
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.06)))
            }
        }
        .padding(20)
        .frame(width: width, alignment: .leading)
    }

    private func binding(for id: String) -> Binding<Bool> {
        Binding(get: { toggled.contains(id) != expanded.contains(id) },
                set: { isOpen in
                    if isOpen != (toggled.contains(id) != expanded.contains(id)) { toggled.formSymmetricDifference([id]) }
                })
    }
}

/// T17w: shown once after an update (`LaunchGuide`), and from the About window. The bullets are the changelog
/// section of this version as users read them (`Changelog.userFacing`).
struct WhatsNewView: View {
    let version: String
    let section: ChangelogSection
    /// This update starts a new version family: link to the welcome instead of opening it on top.
    var offerWelcome = false
    var onWelcome: () -> Void = {}
    var onClose: () -> Void = {}
    var scrolls = true
    var icon: NSImage?

    private let width: CGFloat = 480

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: icon ?? NSApp.applicationIconImage ?? NSImage()).resizable().frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text("What’s new in Konvert \(version)").font(.title2.bold())
                    if let date = section.date {
                        Text(date).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            if scrolls {
                ScrollView { items }.frame(height: min(360, CGFloat(section.items.count) * 44 + 40))
            } else {
                items
            }
            HStack {
                if offerWelcome {
                    Button("Take the Tour Again…", action: onWelcome)
                }
                Spacer()
                Button("Continue", action: onClose).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: width)
    }

    private var items: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(section.notes.enumerated()), id: \.offset) { _, note in
                Text(note).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(section.groups.enumerated()), id: \.offset) { _, group in
                if let title = group.title {
                    Text(title).font(.headline).padding(.top, 4)
                }
                ForEach(Array(group.items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "sparkle").font(.caption).foregroundStyle(.tint)
                        Text(Changelog.userFacing(item)).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension HelpWindows {
    /// The packaged app's `CHANGELOG.md`; nil for the debug binary.
    static var bundledChangelog: String? {
        Bundle.main.url(forResource: "CHANGELOG", withExtension: "md")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    /// At launch (T17w): the welcome on a first install, What's new once after an update (`LaunchGuide`).
    func showAtLaunch() {
        switch LaunchGuide.atLaunch(in: .standard, version: Self.appVersion, changelog: Self.bundledChangelog) {
        case .nothing: break
        case .welcome: showWelcome()
        case .whatsNew(let section, let offerWelcome): showWhatsNew(section, offerWelcome: offerWelcome)
        }
    }

    func showAbout() {
        let info = AppInfo.current
        let section = info.version.flatMap { version in
            Self.bundledChangelog.flatMap { Changelog.section(for: version, in: $0) }
        }
        let view = AboutView(info: info, notices: LicenseNotices.bundled(), hasWhatsNew: section != nil,
                             onWhatsNew: { [weak self] in
                                 if let section { self?.showWhatsNew(section, offerWelcome: false) }
                             })
        about = present(view, title: "About \(info.name)", replacing: about)
    }

    func showWhatsNew(_ section: ChangelogSection, offerWelcome: Bool) {
        let view = WhatsNewView(version: Self.appVersion ?? section.version, section: section, offerWelcome: offerWelcome,
                                onWelcome: { [weak self] in
                                    self?.whatsNew?.close()
                                    self?.showWelcome()
                                },
                                onClose: { [weak self] in self?.whatsNew?.close() })
        whatsNew = present(view, title: "What’s New", replacing: whatsNew)
    }
}
