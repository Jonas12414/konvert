import Foundation

/// T17w: one file of the `LICENSES/` folder (repo root, bundled as `Contents/Resources/LICENSES`). The About window
/// lists these and `konvert-cli licenses` prints them; nothing else keeps a list of third-party code. A file starts with
/// `Key: value` lines, then a line `---`, then the full licence text:
///
///     Component: FFmpeg
///     License: LGPL-2.1-or-later
///     Applies-To: ffmpeg, ffprobe
///     URL: https://ffmpeg.org
///     Notice: This software uses code of FFmpeg licensed under the LGPLv2.1 …
///     ---
///     <licence text>
///
/// `Notice` may repeat (one paragraph each). `{SOURCE_OFFER_URL}` in a notice is replaced with the bundle's
/// `KonvertSourceOfferURL` (set by `Scripts/package_app.sh` from `SOURCE_OFFER_URL`). `Order` sorts (default 100).
public struct LicenseNotice: Equatable, Sendable, Identifiable {
    public var file: String
    public var component: String
    public var license: String
    /// Bundled executables this covers (`Contents/Resources/Tools/<name>`); empty for code inside other binaries.
    public var appliesTo: [String]
    public var url: String?
    public var notices: [String]
    public var text: String
    public var order: Int

    public var id: String { file }
}

public enum LicenseNotices {
    public static let placeholder = "{SOURCE_OFFER_URL}"

    /// Nil when the header is missing a `Component`, a `License` or the `---` line.
    public static func parse(_ contents: String, file: String, sourceOfferURL: String? = nil) -> LicenseNotice? {
        let lines = contents.components(separatedBy: .newlines)
        guard let separator = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return nil }
        var fields: [String: [String]] = [:]
        for line in lines[..<separator] {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            fields[key, default: []].append(value)
        }
        guard let component = fields["component"]?.first, !component.isEmpty,
              let license = fields["license"]?.first, !license.isEmpty else { return nil }
        let notices = (fields["notice"] ?? []).map { notice in
            sourceOfferURL.map { notice.replacingOccurrences(of: placeholder, with: $0) } ?? notice
        }
        let tools = (fields["applies-to"]?.first ?? "").split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let text = lines[(separator + 1)...].joined(separator: "\n").trimmingCharacters(in: .newlines)
        return LicenseNotice(file: file, component: component, license: license, appliesTo: tools,
                             url: fields["url"]?.first, notices: notices, text: text,
                             order: fields["order"]?.first.flatMap { Int($0) } ?? 100)
    }

    /// Every `*.txt` in `directory` that parses, by `Order`, then component name.
    public static func load(from directory: URL, sourceOfferURL: String? = nil) -> [LicenseNotice] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "txt" }
            .compactMap { url in
                (try? String(contentsOf: url, encoding: .utf8))
                    .flatMap { parse($0, file: url.lastPathComponent, sourceOfferURL: sourceOfferURL) }
            }
            .sorted { ($0.order, $0.component.lowercased()) < ($1.order, $1.component.lowercased()) }
    }

    /// The packaged app's notices (`Contents/Resources/LICENSES`); empty for the unpackaged debug binary.
    public static func bundled(in bundle: Bundle = .main) -> [LicenseNotice] {
        guard let folder = bundle.resourceURL?.appendingPathComponent("LICENSES", isDirectory: true) else { return [] }
        return load(from: folder, sourceOfferURL: bundle.infoDictionary?["KonvertSourceOfferURL"] as? String)
    }

    /// Bundled tool names no notice covers. `Scripts/package_app.sh` refuses to package while this isn't empty.
    public static func uncovered(tools: [String], by notices: [LicenseNotice]) -> [String] {
        let covered = Set(notices.flatMap(\.appliesTo))
        return tools.filter { !covered.contains($0) }.sorted()
    }

    /// All notices as one text (`konvert-cli licenses`): heading, licence, what it covers, notices, full text.
    public static func plainText(_ notices: [LicenseNotice]) -> String {
        notices.map { notice in
            var lines = ["\(notice.component) — \(notice.license)"]
            if !notice.appliesTo.isEmpty { lines.append("Bundled as: \(notice.appliesTo.joined(separator: ", "))") }
            if let url = notice.url { lines.append(url) }
            lines += notice.notices.map { "\n" + $0 }
            lines.append("\n" + notice.text)
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n" + String(repeating: "=", count: 72) + "\n\n")
    }
}
