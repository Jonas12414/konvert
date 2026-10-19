import Foundation
import PDFKit
import UniformTypeIdentifiers

public final class ConversionEngine: Sendable {
    public static let shared = ConversionEngine(converters: [
        ImageConverter(), DocumentConverter(), PDFConverter(), MediaConverter(), OfficeConverter(),
    ])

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

    /// Formats every file in the selection can end up as, in the first file's wheel order.
    /// A file that already is the format counts as satisfied, so a JPG+PNG selection still
    /// offers both. Several files that can all become PDF also get "1 PDF" (combine).
    /// By type only, so it's instant: `unavailableFormats(for:)` then greys out what a file's content rules out.
    public func formats(for urls: [URL]) -> [Format] {
        var types: [UTType] = []
        for url in urls {
            guard let type = Self.contentType(of: url) else { return [] }
            types.append(type)
        }
        return formats(for: types, offeringOwn: false)
    }

    /// Formats from `formats(for: urls)` that some file in the selection can't become, with the reason
    /// ("no audio track"). Inspects media files (ffprobe, cached per file version, up to 4 at a time), so the wheel
    /// shows first and greys these slices out when the answer arrives. A file's own format is never ruled out.
    public func unavailableFormats(for urls: [URL]) async -> [Format: String] {
        let converters = converters
        var result: [Format: String] = [:]
        await withTaskGroup(of: [Format: String].self) { group in
            var queue = urls.makeIterator()
            func enqueue() {
                guard !Task.isCancelled, let url = queue.next() else { return } // the wheel closed
                group.addTask {
                    let own = Self.contentType(of: url).flatMap(Format.matching)
                    var blocked: [Format: String] = [:]
                    for converter in converters {
                        for (format, reason) in await converter.unavailableOutputs(for: url) where format != own {
                            blocked[format] = blocked[format] ?? reason
                        }
                    }
                    return blocked
                }
            }
            for _ in 0..<4 { enqueue() }
            while let blocked = await group.next() {
                result.merge(blocked) { first, _ in first }
                enqueue()
            }
        }
        return result
    }

    /// `formats(for: urls)` without the unavailable ones: what the CLI lists and the matrix runs.
    public func availableFormats(for urls: [URL]) async -> [Format] {
        let unavailable = await unavailableFormats(for: urls)
        return formats(for: urls).filter { unavailable[$0] == nil }
    }

    /// Formats for promised files (Photos, Mail, Safari), known only by type until they're dropped.
    /// Also offers the files' own format, at its catalog position: the promised file exists nowhere
    /// on disk yet, so "JPG" for a JPEG photo saves it to Downloads as-is.
    public func formats(forTypes types: [UTType]) -> [Format] {
        formats(for: types, offeringOwn: true)
    }

    private func formats(for types: [UTType], offeringOwn: Bool) -> [Format] {
        var candidates: [Format] = []
        var allowedPerFile: [Set<String>] = []
        for type in types {
            var outputs = formats(for: type)
            var allowed = Set(outputs.map(\.id))
            if let own = Format.matching(type) {
                allowed.insert(own.id)
                if offeringOwn, !outputs.isEmpty, !outputs.contains(own) {
                    let rank = { (format: Format) in Format.all.firstIndex(of: format) ?? Format.all.endIndex }
                    outputs.insert(own, at: outputs.firstIndex { rank($0) > rank(own) } ?? outputs.endIndex)
                }
            }
            allowedPerFile.append(allowed)
            candidates += outputs
        }
        var seen = Set<String>()
        var result = candidates.filter { format in
            seen.insert(format.id).inserted
                && allowedPerFile.allSatisfy { $0.contains(format.id) }
                && (offeringOwn || !types.allSatisfy { Format.matching($0) == format })
        }
        if types.count > 1, allowedPerFile.allSatisfy({ $0.contains(Format.pdf.id) }) {
            let index = result.firstIndex(of: .pdf).map { $0 + 1 } ?? result.endIndex
            result.insert(.combinedPDF, at: index)
        }
        return result
    }

    public func isAlready(_ url: URL, _ format: Format) -> Bool {
        Self.contentType(of: url).flatMap(Format.matching) == format
    }

    /// Converts `input` and places the result next to it (or in `directory`) without
    /// overwriting anything. Returns the final URL (a folder for multi-page image exports).
    public func convert(
        _ input: URL,
        to format: Format,
        options: ConversionOptions = .init(),
        into directory: URL? = nil
    ) async throws -> URL {
        if format == .combinedPDF {
            return try await combineToPDF([input], options: options, into: directory)
        }
        guard let type = Self.contentType(of: input),
              let converter = converters.first(where: { $0.outputs(for: type).contains(format) })
        else {
            throw ConversionError.unsupported("\(input.lastPathComponent) to \(format.name)")
        }

        let work = try Self.makeWorkDirectory()
        defer { try? FileManager.default.removeItem(at: work) }

        let baseName = input.deletingPathExtension().lastPathComponent
        let request = ConversionRequest(
            input: input,
            format: format,
            output: work.appendingPathComponent(baseName).appendingPathExtension(format.fileExtension),
            workDirectory: work,
            baseName: baseName,
            options: options
        )
        let produced = try await converter.convert(request)
        // Cancelled while an in-process converter (ImageIO, PDFKit) finished anyway: the result stays in the work
        // folder, which is deleted.
        try Task.checkCancellation()
        return try place(produced, format: format, baseName: baseName, in: directory ?? input.deletingLastPathComponent())
    }

    /// Merges the inputs, in order, into one PDF named "Combined.pdf" next to the first file.
    /// Non-PDF inputs are converted to PDF first.
    public func combineToPDF(_ inputs: [URL], options: ConversionOptions = .init(), into directory: URL? = nil) async throws -> URL {
        guard let first = inputs.first else { throw ConversionError.unsupported("an empty selection") }
        let work = try Self.makeWorkDirectory()
        defer { try? FileManager.default.removeItem(at: work) }

        let combined = PDFDocument()
        for (index, input) in inputs.enumerated() {
            let pdfURL = isAlready(input, .pdf) ? input : try await convert(input, to: .pdf, options: .init(quality: options.quality), into: work)
            guard let document = PDFDocument(url: pdfURL) else { throw ConversionError.unreadable(input.lastPathComponent) }
            guard !document.isLocked else { throw ConversionError.unsupported("password-protected \(input.lastPathComponent)") }
            for pageIndex in 0..<document.pageCount {
                if let page = document.page(at: pageIndex)?.copy() as? PDFPage {
                    combined.insert(page, at: combined.pageCount)
                }
            }
            options.progress?(Double(index + 1) / Double(inputs.count))
        }
        let output = work.appendingPathComponent("Combined.pdf")
        guard combined.pageCount > 0, combined.write(to: output) else { throw ConversionError.encodeFailed("combined PDF") }
        try Task.checkCancellation()
        return try place(output, format: .combinedPDF, baseName: "Combined", in: directory ?? first.deletingLastPathComponent())
    }

    private func place(_ produced: URL, format: Format, baseName: String, in directory: URL) throws -> URL {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: produced.path, isDirectory: &isDirectory) else {
            throw ConversionError.encodeFailed(format.name)
        }
        if isDirectory.boolValue {
            return try OutputNaming.place(produced, in: directory, baseName: "\(baseName) \(format.name)", fileExtension: "")
        }
        return try OutputNaming.place(produced, in: directory, baseName: baseName + format.nameSuffix, fileExtension: format.fileExtension)
    }

    static func makeWorkDirectory() throws -> URL {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("Konvert-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        return work
    }
}

enum OutputNaming {
    /// Moves `item` to `dir/baseName.ext`, or `baseName 2.ext`, `baseName 3.ext`, ... like Finder.
    /// An empty extension names a folder.
    static func place(_ item: URL, in dir: URL, baseName: String, fileExtension: String) throws -> URL {
        let fm = FileManager.default
        for n in 1...10_000 {
            let name = n == 1 ? baseName : "\(baseName) \(n)"
            var destination = dir.appendingPathComponent(name)
            if !fileExtension.isEmpty { destination.appendPathExtension(fileExtension) }
            guard !fm.fileExists(atPath: destination.path) else { continue }
            do {
                try fm.moveItem(at: item, to: destination)
                return destination
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue // lost a race with a parallel conversion; take the next name
            }
        }
        throw ConversionError.encodeFailed(fileExtension)
    }
}
