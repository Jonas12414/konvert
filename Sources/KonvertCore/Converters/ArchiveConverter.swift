import Foundation
import UniformTypeIdentifiers

/// Archives with what macOS ships, nothing installed: `/usr/bin/tar` (bsdtar/libarchive) reads ZIP, 7z, TAR, TAR.GZ,
/// TAR.BZ2, TAR.XZ and RAR, and writes 7z, TAR.GZ and TAR.XZ; `/usr/bin/ditto` writes Finder's own ZIP (resource forks in
/// `__MACOSX`, as Archive Utility expects).
/// - Extract: into a folder next to the archive, through `SafeExtraction` (traversal, absolute path, symlink and
///   expansion guards). Like Archive Utility, an archive with one top-level item yields that item, otherwise a folder
///   named after the archive.
/// - Pack: one or more files/folders → one archive (`ConversionEngine.pack`). A single file keeps its extension
///   ("report.pdf.zip"), like Finder's Compress; several make "Archive.zip".
/// - Convert: archive → other archive format = extract into the work folder (guarded), then pack its contents.
/// 7z and TAR are written without Finder metadata (`--no-mac-metadata`, no xattrs/ACLs), so they're clean elsewhere.
public struct ArchiveConverter: Converter {
    public static let tarPath = "/usr/bin/tar"
    public static let dittoPath = "/usr/bin/ditto"

    /// Expansion cap: 100× the archive's size, at most 20 GB. At least 50 MB: a small archive of repetitive text or
    /// data easily packs better than 100:1 (a 2 KB tar.gz of a 200 KB log), and 50 MB can't hurt anyone.
    public static let maxExpansionRatio: Int64 = 100
    public static let maxExpandedBytes: Int64 = 20_000_000_000
    public static let minExpandedBytes: Int64 = 50_000_000

    /// Formats files and folders can be packed into, in wheel order. Archives convert between all of them.
    public static let packFormats: [Format] = [.zip, .sevenZip, .tarGz, .tarXz]

    /// Overrides the expansion cap (tests).
    public let expansionLimit: Int64?

    public init(expansionLimit: Int64? = nil) {
        self.expansionLimit = expansionLimit
    }

    static let archiveTypes = ["public.zip-archive", "org.7-zip.7-zip-archive", "public.tar-archive",
                               "org.gnu.gnu-zip-tar-archive", "public.tar-bzip2-archive", "org.tukaani.tar-xz-archive",
                               "com.rarlab.rar-archive"]
    static let archiveExtensions: Set<String> = ["zip", "7z", "tar", "tgz", "tbz", "tbz2", "txz", "rar"]

    /// ZIP (also JAR), 7z, TAR and its compressed forms, RAR. Not single compressed files (.gz alone, .bz2, .xz), not
    /// disk images, not Office files (they're ZIPs inside but don't say so).
    public static func isArchive(_ type: UTType) -> Bool {
        if archiveTypes.contains(where: { UTType($0).map(type.conforms(to:)) ?? (type.identifier == $0) }) { return true }
        return type.tags[.filenameExtension]?.contains(where: { archiveExtensions.contains($0.lowercased()) }) == true
    }

    public static func isArchive(_ url: URL) -> Bool {
        ConversionEngine.contentType(of: url).map(isArchive) ?? false
    }

    /// `.tar.gz`, `.tar.bz2`, `.tar.xz`: the system types only see the last extension (a plain compressed file).
    static func compoundType(of url: URL) -> UTType? {
        let name = url.lastPathComponent.lowercased()
        if name.hasSuffix(".tar.gz") { return UTType("org.gnu.gnu-zip-tar-archive") }
        if name.hasSuffix(".tar.bz2") || name.hasSuffix(".tar.bz") { return UTType("public.tar-bzip2-archive") }
        if name.hasSuffix(".tar.xz") { return UTType("org.tukaani.tar-xz-archive") }
        return nil
    }

    /// "photos.tar.gz" → "photos".
    static func baseName(of url: URL) -> String {
        let name = url.lastPathComponent
        for suffix in [".tar.gz", ".tar.bz2", ".tar.bz", ".tar.xz"] where name.lowercased().hasSuffix(suffix) {
            return String(name.dropLast(suffix.count))
        }
        return url.deletingPathExtension().lastPathComponent
    }

    /// 100× the archive, at least 50 MB, at most 20 GB.
    public func limit(for archive: URL) -> Int64 {
        if let expansionLimit { return expansionLimit }
        return Self.limit(forArchiveSize: Int64((try? archive.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0))
    }

    public static func limit(forArchiveSize size: Int64) -> Int64 {
        min(maxExpandedBytes, max(minExpandedBytes, size * maxExpansionRatio))
    }

    public func outputs(for type: UTType) -> [Format] {
        guard Self.isArchive(type) else { return [] }
        return [.extract] + Self.packFormats.filter { $0.typeIdentifier != type.identifier }
    }

    public func convert(_ request: ConversionRequest) async throws -> URL {
        guard Self.isArchive(request.input) else {
            // A plain file or folder: pack it on its own.
            try await Self.pack(.items([request.input]), as: request.format, to: request.output, work: request.workDirectory)
            return request.output
        }
        let root = try await extract(request.input, work: request.workDirectory, name: request.baseName)
        if request.format == .extract { return root.single ?? root.folder }
        try await Self.pack(.contents(of: root.folder), as: request.format, to: request.output, work: request.workDirectory)
        return request.output
    }

    /// Extracts into `work/<name>`; `single` is the only top-level item when there is exactly one.
    func extract(_ archive: URL, work: URL, name: String) async throws -> (folder: URL, single: URL?) {
        let folder = work.appendingPathComponent(name.isEmpty ? "Archive" : name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await SafeExtraction.extract(archive, into: folder, limit: limit(for: archive))
        try Task.checkCancellation()
        let items = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        guard !items.isEmpty else { throw ConversionError.nothingToGain("\(archive.lastPathComponent) is empty") }
        return (folder, items.count == 1 ? items[0] : nil)
    }

    /// What goes into a new archive: the given files/folders themselves, or everything inside a folder (an extracted
    /// archive being repacked, so its top level stays the top level).
    enum PackSource {
        case items([URL])
        case contents(of: URL)
    }

    static func pack(_ source: PackSource, as format: Format, to output: URL, work: URL) async throws {
        guard packFormats.contains(format) else { throw ConversionError.unsupported("archives as \(format.name)") }
        var source = source
        // Items from different folders (or two with the same name) are cloned into one folder first: tar and ditto
        // take their inputs relative to one folder. Clones on APFS cost no space.
        if case .items(let items) = source, items.count > 1,
           Set(items.map { $0.deletingLastPathComponent().standardizedFileURL.path }).count > 1 {
            let stage = work.appendingPathComponent("pack-\(UUID().uuidString.prefix(8))", isDirectory: true)
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
            for item in items {
                let base = item.lastPathComponent
                var target = stage.appendingPathComponent(base)
                var n = 2
                while FileManager.default.fileExists(atPath: target.path) {
                    let ext = (base as NSString).pathExtension
                    let stem = (base as NSString).deletingPathExtension
                    target = stage.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(stem) \(n).\(ext)")
                    n += 1
                }
                try FileManager.default.copyItem(at: item, to: target)
            }
            source = .contents(of: stage)
        }

        if format == .zip {
            switch source {
            case .items(let items) where items.count == 1:
                // A folder goes in as itself (--keepParent); for a file, --keepParent would add its parent folder.
                let isFolder = (try? items[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                try await Tools.run(dittoPath, ["-c", "-k", "--sequesterRsrc"] + (isFolder ? ["--keepParent"] : [])
                                    + [items[0].path, output.path], environment: SafeExtraction.environment)
            case .items(let items):
                // Same folder, several items: ditto packs whole folders only, so clone them into one.
                let stage = work.appendingPathComponent("pack-\(UUID().uuidString.prefix(8))", isDirectory: true)
                try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
                for item in items { try FileManager.default.copyItem(at: item, to: stage.appendingPathComponent(item.lastPathComponent)) }
                try await Tools.run(dittoPath, ["-c", "-k", "--sequesterRsrc", stage.path, output.path],
                                    environment: SafeExtraction.environment)
            case .contents(let folder):
                try await Tools.run(dittoPath, ["-c", "-k", "--sequesterRsrc", folder.path, output.path],
                                    environment: SafeExtraction.environment)
            }
            return
        }

        let (directory, names): (URL, [String]) = switch source {
        case .items(let items): (items[0].deletingLastPathComponent(), items.map(\.lastPathComponent))
        case .contents(let folder): (folder, try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted())
        }
        // Names go through a NUL-separated list, so "-C" or "@file" are just names.
        let list = work.appendingPathComponent("pack-\(UUID().uuidString.prefix(8)).list")
        try Data(names.map { $0 + "\0" }.joined().utf8).write(to: list)
        let mode: [String] = switch format {
        case .sevenZip: ["--format", "7zip"]
        case .tarGz: ["-z"]
        default: ["-J"]
        }
        try await Tools.run(tarPath, ["-c", "-f", output.path] + mode
                            + ["--no-mac-metadata", "--no-xattrs", "--no-acls", "--no-fflags",
                               "-C", directory.path, "--null", "-T", list.path],
                            environment: SafeExtraction.environment)
    }
}

public extension Format {
    /// An archive's contents, next to it. The result is a folder, or the archive's only item.
    static let extract = Format(id: "extract", name: "Extract", typeIdentifier: "online.jonasjancke.konvert.extracted",
                                kind: .archive, fileExtension: "")
    static let zip = Format(id: "zip", name: "ZIP", typeIdentifier: "public.zip-archive", kind: .archive)
    static let sevenZip = Format(id: "7z", name: "7z", typeIdentifier: "org.7-zip.7-zip-archive", kind: .archive)
    static let tarGz = Format(id: "tar.gz", name: "TAR.GZ", typeIdentifier: "org.gnu.gnu-zip-tar-archive", kind: .archive,
                              fileExtension: "tar.gz")
    static let tarXz = Format(id: "tar.xz", name: "TAR.XZ", typeIdentifier: "org.tukaani.tar-xz-archive", kind: .archive,
                              fileExtension: "tar.xz")

    /// ZIP, 7z, TAR.GZ, TAR.XZ: what any file or folder can be packed into.
    var isPack: Bool { ArchiveConverter.packFormats.contains(self) }
}
