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
    public func formats(for urls: [URL]) -> [Format] {
        var files: [(type: UTType, blocked: Set<Format>)] = []
        for url in urls {
            guard let type = Self.contentType(of: url) else { return [] }
            files.append((type, converters.reduce(into: Set<Format>()) { $0.formUnion($1.unavailableOutputs(for: url)) }))
        }
        return formats(for: files, offeringOwn: false)
    }

    /// Formats for promised files (Photos, Mail, Safari), known only by type until they're dropped.
    /// Also offers the files' own format, at its catalog position: the promised file exists nowhere
    /// on disk yet, so "JPG" for a JPEG photo saves it to Downloads as-is.
    public func formats(forTypes types: [UTType]) -> [Format] {
        formats(for: types.map { ($0, []) }, offeringOwn: true)
    }

    private func formats(for files: [(type: UTType, blocked: Set<Format>)], offeringOwn: Bool) -> [Format] {
        var candidates: [Format] = []
        var allowedPerFile: [Set<String>] = []
        for file in files {
            var outputs = formats(for: file.type).filter { !file.blocked.contains($0) }
            var allowed = Set(outputs.map(\.id))
            if let own = Format.matching(file.type) {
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
                && (offeringOwn || !files.allSatisfy { Format.matching($0.type) == format })
        }
        if files.count > 1, allowedPerFile.allSatisfy({ $0.contains(Format.pdf.id) }) {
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
