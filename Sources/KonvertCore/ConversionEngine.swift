import Foundation
import UniformTypeIdentifiers

public final class ConversionEngine: Sendable {
    public static let shared = ConversionEngine(converters: [ImageConverter(), DocumentConverter()])

    private let converters: [any Converter]

    public init(converters: [any Converter]) {
        self.converters = converters
    }

    public static func contentType(of url: URL) -> UTType? {
        if let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType {
            return type
        }
        return UTType(filenameExtension: url.pathExtension)
    }

    public func formats(for type: UTType) -> [Format] {
        var seen = Set<String>()
        return converters
            .flatMap { $0.outputs(for: type) }
            .filter { seen.insert($0.id).inserted }
    }

    /// Formats every file in the selection can end up as. A file that already is the
    /// format counts as satisfied, so a JPG+PNG selection still offers both.
    public func formats(for urls: [URL]) -> [Format] {
        var candidates: [Format] = []
        var allowedPerFile: [Set<String>] = []
        for url in urls {
            guard let type = Self.contentType(of: url) else { return [] }
            let outputs = formats(for: type)
            var allowed = Set(outputs.map(\.id))
            if let own = Format.matching(type) { allowed.insert(own.id) }
            allowedPerFile.append(allowed)
            candidates += outputs
        }
        var seen = Set<String>()
        let ordered = Format.all.filter { format in candidates.contains(format) } + candidates.filter { !Format.all.contains($0) }
        return ordered.filter { format in
            seen.insert(format.id).inserted
                && allowedPerFile.allSatisfy { $0.contains(format.id) }
                && !urls.allSatisfy { isAlready($0, format) }
        }
    }

    public func isAlready(_ url: URL, _ format: Format) -> Bool {
        Self.contentType(of: url).flatMap(Format.matching) == format
    }

    /// Converts `input` and places the result next to it (or in `directory`) without
    /// overwriting anything. Returns the final URL.
    public func convert(
        _ input: URL,
        to format: Format,
        options: ConversionOptions = .init(),
        into directory: URL? = nil
    ) async throws -> URL {
        guard let type = Self.contentType(of: input),
              let converter = converters.first(where: { $0.outputs(for: type).contains(format) })
        else {
            throw ConversionError.unsupported("\(input.lastPathComponent) to \(format.name)")
        }

        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("Konvert-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let baseName = input.deletingPathExtension().lastPathComponent
        let temp = work.appendingPathComponent(baseName).appendingPathExtension(format.fileExtension)
        try await converter.convert(ConversionRequest(input: input, format: format, output: temp, options: options))
        guard fm.fileExists(atPath: temp.path) else {
            throw ConversionError.encodeFailed(format.name)
        }
        return try OutputNaming.place(
            temp,
            in: directory ?? input.deletingLastPathComponent(),
            baseName: baseName,
            fileExtension: format.fileExtension
        )
    }
}

enum OutputNaming {
    /// Moves `file` to `dir/baseName.ext`, or `baseName 2.ext`, `baseName 3.ext`, ... like Finder.
    static func place(_ file: URL, in dir: URL, baseName: String, fileExtension: String) throws -> URL {
        let fm = FileManager.default
        for n in 1...10_000 {
            let name = n == 1 ? baseName : "\(baseName) \(n)"
            let destination = dir.appendingPathComponent(name).appendingPathExtension(fileExtension)
            guard !fm.fileExists(atPath: destination.path) else { continue }
            do {
                try fm.moveItem(at: file, to: destination)
                return destination
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue // lost a race with a parallel conversion; take the next name
            }
        }
        throw ConversionError.encodeFailed(fileExtension)
    }
}
