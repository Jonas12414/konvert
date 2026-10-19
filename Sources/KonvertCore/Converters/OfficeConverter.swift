import Foundation
import UniformTypeIdentifiers

/// PowerPoint / Excel / OpenDocument decks and sheets via LibreOffice, only when it is installed.
/// Without `/Applications/LibreOffice.app` the converter offers nothing, so no slices and no errors.
/// Outputs: PDF (all), CSV (sheets; first sheet only, as LibreOffice does), PNG per slide (decks, via PDF).
/// Word/ODT → PDF also runs here, called by `DocumentConverter`, which keeps its text layout as the fallback.
public struct OfficeConverter: Converter {
    /// `KONVERT_SOFFICE` overrides the path, e.g. `open --env KONVERT_SOFFICE=/missing build/Konvert.app` shows
    /// the app as if LibreOffice weren't installed. Child `konvert-cli` processes inherit the variable.
    public static let sofficeDefaultPath: String = {
        if let override = ProcessInfo.processInfo.environment["KONVERT_SOFFICE"], !override.isEmpty { return override }
        return "/Applications/LibreOffice.app/Contents/MacOS/soffice"
    }()
    public static let defaultTimeout: TimeInterval = 120

    public let sofficePath: String
    public let timeout: TimeInterval

    public init(sofficePath: String = OfficeConverter.sofficeDefaultPath, timeout: TimeInterval = OfficeConverter.defaultTimeout) {
        self.sofficePath = sofficePath
        self.timeout = timeout
    }

    public var isAvailable: Bool { FileManager.default.isExecutableFile(atPath: sofficePath) }

    public static var isInstalled: Bool { OfficeConverter().isAvailable }

    static let deckExtensions = ["pptx", "ppt", "odp"]
    static let sheetExtensions = ["xlsx", "xls", "ods"]

    private static func matches(_ type: UTType, _ extensions: [String]) -> Bool {
        extensions.contains { UTType(filenameExtension: $0).map(type.conforms(to:)) == true }
            || (type.preferredFilenameExtension.map(extensions.contains) ?? false)
    }

    static func isDeck(_ type: UTType) -> Bool { matches(type, deckExtensions) }
    static func isSheet(_ type: UTType) -> Bool { matches(type, sheetExtensions) }

    public func outputs(for type: UTType) -> [Format] {
        guard isAvailable else { return [] }
        if Self.isDeck(type) { return [.pdf, .png] }
        if Self.isSheet(type) { return [.pdf, .csv] }
        return []
    }

    public func convert(_ request: ConversionRequest) async throws -> URL {
        guard isAvailable else { throw ConversionError.toolMissing("LibreOffice") }
        switch request.format {
        case .pdf:
            return try await run(request, target: "pdf", result: request.output)
        case .csv:
            return try await run(request, target: "csv:Text - txt - csv (StarCalc):44,34,76,1", result: request.output)
        case .png:
            let pdf = request.workDirectory.appendingPathComponent("\(request.baseName).slides.pdf")
            _ = try await run(request, target: "pdf", result: pdf)
            let pages = ConversionRequest(input: pdf, format: .png, output: request.output,
                                          workDirectory: request.workDirectory, baseName: request.baseName,
                                          options: request.options)
            return try await PDFConverter().convert(pages)
        default:
            throw ConversionError.unsupported("\(request.input.lastPathComponent) to \(request.format.name)")
        }
    }

    /// Runs one headless soffice conversion with a private profile and moves its single output to `result`.
    private func run(_ request: ConversionRequest, target: String, result: URL) async throws -> URL {
        let fm = FileManager.default
        let scratch = request.workDirectory.appendingPathComponent("lo-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let profile = scratch.appendingPathComponent("lo-profile", isDirectory: true)
        let outdir = scratch.appendingPathComponent("out", isDirectory: true)
        try fm.createDirectory(at: outdir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: scratch) }

        let arguments = ["-env:UserInstallation=\(profile.absoluteString)", "--headless", "--norestore", "--nolockcheck",
                         "--convert-to", target, "--outdir", outdir.path, request.input.path]
        do {
            try await Tools.run(sofficePath, arguments, timeout: timeout)
        } catch ConversionError.timedOut {
            Self.killLeftovers(profile: profile)
            throw ConversionError.timedOut(tool: "LibreOffice", seconds: timeout)
        } catch {
            Self.killLeftovers(profile: profile)
            throw error
        }
        guard let produced = (try? fm.contentsOfDirectory(at: outdir, includingPropertiesForKeys: nil))?.first else {
            throw ConversionError.toolFailed(tool: "LibreOffice", message: "no output for \(request.input.lastPathComponent)")
        }
        try fm.moveItem(at: produced, to: result)
        return result
    }

    /// soffice may leave `soffice.bin` running after the launcher is killed; match it by its private profile.
    private static func killLeftovers(profile: URL) {
        let pkill = Process()
        pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        pkill.arguments = ["-9", "-f", profile.path]
        try? pkill.run()
        pkill.waitUntilExit()
    }
}

public extension Format {
    static let csv = Format(id: "csv", name: "CSV", typeIdentifier: "public.comma-separated-values-text", kind: .data)
}
