import Foundation

/// T17w: the version a packaged build carries. `Scripts/package_app.sh` asks `konvert-cli version` for it, which calls
/// `resolve`: the marketing version (`CFBundleShortVersionString`) comes from the newest `v<x.y.z>` tag via
/// `git describe --tags --long --dirty --match 'v[0-9]*'`, the build number (`CFBundleVersion`) is the commit count
/// (only grows, which Sparkle and Launch Services want), and without a usable tag the `VERSION` file in the repo root
/// is the fallback. The About window shows all three.
public struct ReleaseVersion: Equatable, Sendable {
    /// `CFBundleShortVersionString`: one to three integers, "0.3.0".
    public var marketing: String
    /// `CFBundleVersion`: the commit count, "412"; "1" when git isn't there.
    public var build: String
    /// What the About window shows after the version: the describe line ("v0.3.0-5-gabc1234-dirty") or
    /// "VERSION file" when no tag was usable.
    public var describe: String
    /// Commits since the tag (0 = a release build of exactly that tag); nil for the VERSION fallback.
    public var commitsSinceTag: Int?
    public var commit: String?
    public var isDirty: Bool

    public init(marketing: String, build: String, describe: String, commitsSinceTag: Int? = nil, commit: String? = nil,
                isDirty: Bool = false) {
        self.marketing = marketing
        self.build = build
        self.describe = describe
        self.commitsSinceTag = commitsSinceTag
        self.commit = commit
        self.isDirty = isDirty
    }

    /// True when the build is exactly a tag with a clean tree: what a release must be.
    public var isRelease: Bool { commitsSinceTag == 0 && !isDirty }

    /// One `git describe --tags --long --dirty` line.
    public struct Describe: Equatable, Sendable {
        public var tag: String
        public var distance: Int
        public var commit: String
        public var isDirty: Bool
    }

    /// "v0.3.0-5-gabc1234-dirty" → tag "v0.3.0", 5, "abc1234", dirty. Read from the right, so tags with dashes
    /// ("v1.0.0-beta.1") survive. Nil for anything else (`--long` output is required: it always has the distance).
    public static func parseDescribe(_ line: String) -> Describe? {
        var parts = line.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "-", omittingEmptySubsequences: false)
            .map(String.init)
        var dirty = false
        if parts.last == "dirty" {
            dirty = true
            parts.removeLast()
        }
        guard parts.count >= 3, let hash = parts.last, hash.count > 1, hash.hasPrefix("g"),
              hash.dropFirst().allSatisfy(\.isHexDigit),
              let distance = Int(parts[parts.count - 2]), distance >= 0 else { return nil }
        let tag = parts.dropLast(2).joined(separator: "-")
        guard !tag.isEmpty else { return nil }
        return Describe(tag: tag, distance: distance, commit: String(hash.dropFirst()), isDirty: dirty)
    }

    /// "v0.3.0" → "0.3.0", "v1.2" → "1.2", "1.0.0-beta.1" → "1.0.0" (the bundle key takes integers only; the suffix
    /// stays in `describe`). Nil when the tag doesn't start with one to three integers.
    public static func marketingVersion(fromTag tag: String) -> String? {
        var text = Substring(tag.trimmingCharacters(in: .whitespaces))
        if text.first == "v" || text.first == "V" { text = text.dropFirst() }
        let core = text.prefix { $0.isNumber || $0 == "." }
        let rest = text.dropFirst(core.count)
        guard rest.isEmpty || rest.first == "-" || rest.first == "+" else { return nil }
        let numbers = core.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(numbers.count), numbers.allSatisfy({ !$0.isEmpty && Int($0) != nil }) else { return nil }
        return numbers.map { String(Int($0)!) }.joined(separator: ".")
    }

    /// The `VERSION` file: the first line that isn't empty or a `#` comment, if it is a valid marketing version.
    public static func fallbackVersion(fromFile contents: String) -> String? {
        let line = contents.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("#") }
        return line.flatMap(marketingVersion(fromTag:))
    }

    /// The tag when `describe` parses and its tag is a version; else the `VERSION` file; else "0.0.0".
    /// `commitCount` (`git rev-list --count HEAD`) is the build number, "1" without it.
    public static func resolve(describe: String?, commitCount: Int?, fallbackFile: String?) -> ReleaseVersion {
        let build = commitCount.map { String(max($0, 1)) } ?? "1"
        if let line = describe, let parsed = parseDescribe(line), let marketing = marketingVersion(fromTag: parsed.tag) {
            return ReleaseVersion(marketing: marketing, build: build,
                                  describe: line.trimmingCharacters(in: .whitespacesAndNewlines),
                                  commitsSinceTag: parsed.distance, commit: parsed.commit, isDirty: parsed.isDirty)
        }
        let marketing = fallbackFile.flatMap(fallbackVersion(fromFile:)) ?? "0.0.0"
        return ReleaseVersion(marketing: marketing, build: build, describe: "VERSION file")
    }

    /// `KEY='value'` lines for `eval` in the packaging script (single quotes escaped).
    public var shellAssignments: String {
        func quoted(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        return [("MARKETING_VERSION", marketing), ("BUILD_NUMBER", build), ("GIT_DESCRIBE", describe),
                ("IS_RELEASE", isRelease ? "1" : "0")]
            .map { "\($0.0)=\(quoted($0.1))" }.joined(separator: "\n")
    }

    /// Numeric, component-wise ("0.10.0" > "0.9.3", "1.0" == "1.0.0"); a non-numeric component counts as 0.
    public static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        func parts(_ text: String) -> [Int] {
            let core = marketingVersion(fromTag: text) ?? text
            return core.split(separator: ".").map { Int($0) ?? 0 }
        }
        let left = parts(lhs), right = parts(rhs)
        for index in 0..<max(left.count, right.count) {
            let l = index < left.count ? left[index] : 0, r = index < right.count ? right[index] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }
}
