import Foundation
import UniformTypeIdentifiers

/// What a tool hands back: a new file or folder (in the work directory, placed by the registry), the same with a line
/// for the toast ("removed 2 of 10 pages"), or text (Read QR).
public enum ToolOutcome: Sendable, Equatable {
    case file(URL)
    case text(String)
    /// A file or folder plus a short note the toast and the history show after its name.
    case noted(URL, String)

    /// The file or folder made, if any.
    public var file: URL? {
        switch self {
        case .file(let url), .noted(let url, _): url
        case .text: nil
        }
    }

    public var note: String? {
        if case .noted(_, let note) = self { note } else { nil }
    }
}

public struct ToolRequest: Sendable {
    /// The file, or the first of `inputs` for a tool that takes the whole selection (it names the result).
    public let input: URL
    /// Every input, in the order the tool uses them (`Tool.ordered`): `[input]` unless the tool `combinesSelection`.
    public let inputs: [URL]
    /// Suggested result path inside `workDirectory`, with the input's own extension. A tool may write
    /// elsewhere in `workDirectory`; the registry moves whatever `.file` it returns.
    public let output: URL
    /// Private scratch folder for this run, deleted afterwards.
    public let workDirectory: URL
    public let options: ConversionOptions

    public init(input: URL, inputs: [URL]? = nil, output: URL, workDirectory: URL, options: ConversionOptions) {
        self.input = input
        self.inputs = inputs ?? [input]
        self.output = output
        self.workDirectory = workDirectory
        self.options = options
    }
}

/// One operation on a file: compress, resize, strip metadata, rotate, trim borders (the file keeps its kind), smaller
/// PNG, read a QR code, recognize text (OCR: text, a searchable PDF), trim a clip (Trim…, with a window), change its speed,
/// the PDF page chores (split, rotate 180°, remove blank pages, reverse, extract images) and Fit for… (T17y).
/// The ⇧⌥ wheel shows tools the way the ⇧ wheel shows formats (`Converter`).
/// Not to be confused with `Tools`, the runner for helper executables (ffmpeg, cwebp, ...).
public protocol Tool: Sendable {
    /// Stable id for the CLI (`konvert-cli tool <id>`) and the child-process protocol.
    var id: String { get }
    /// Label on the wheel and in toasts.
    var name: String { get }
    /// Appended to the result's base name: `photo (compressed).jpg`.
    var nameSuffix: String { get }
    /// Whether this tool is offered for a file of this kind. Type only, so it also works for promised files
    /// (Photos, Mail) that don't exist on disk yet.
    func applies(to input: ToolInput) -> Bool
    /// Whether this tool is offered for this file. Must be fast (wheel latency): type and header checks only.
    /// Defaults to `applies(to: ToolInput.of(url))`.
    func applies(to url: URL) -> Bool
    /// Opens a window before it runs (Trim…: in/out points): the app asks first, then runs it with what was chosen in
    /// `ConversionOptions`. Offered for one file at a time and never for promised files or folder rules. Default false.
    var isInteractive: Bool { get }
    /// An interactive tool with one window for the whole selection (Rename…), rather than one file at a time (Trim…).
    /// Default false.
    var opensForSelection: Bool { get }
    /// Offered for any file or folder, whatever its type (Rename…). Default false: images, PDFs, video, audio.
    var takesAnyFile: Bool { get }
    /// Takes the whole selection at once and makes one file of it (Scans → searchable PDF, T17v): `run` gets every
    /// input in `request.inputs`, the batch is one history entry, a folder rule runs it once per batch. Default false.
    var combinesSelection: Bool { get }
    /// The fewest files the tool is offered for (Slideshow, T17x: 2). Default 1.
    var minimumSelection: Int { get }
    /// The inputs in the order a combining tool uses them; the first names the result and decides where it goes.
    /// Default: as selected.
    func ordered(_ inputs: [URL]) -> [URL]
    /// The wheel's label for a selection of `count` files ("Scan → searchable PDF" for one). Default `name`.
    func label(for count: Int) -> String
    /// Writes the result into `request.workDirectory` and returns it, or returns text.
    /// Throws `ConversionError.nothingToGain` when the result would be pointless (no smaller, already that size).
    func run(_ request: ToolRequest) async throws -> ToolOutcome
}

public extension Tool {
    func applies(to url: URL) -> Bool {
        ToolInput.of(url).map(applies(to:)) ?? false
    }

    var isInteractive: Bool { false }
    var opensForSelection: Bool { false }
    var takesAnyFile: Bool { false }
    var combinesSelection: Bool { false }
    var minimumSelection: Int { 1 }
    func ordered(_ inputs: [URL]) -> [URL] { inputs }
    func label(for count: Int) -> String { name }
}

public final class ToolRegistry: Sendable {
    /// Wheel order.
    public static let shared = ToolRegistry(tools: [
        CompressTool(), SmallerPNGTool(),
        ResizeTool(.half), ResizeTool(.maxSide(2048)), ResizeTool(.maxSide(1080)),
        ResizeTool(.videoHeight(1080)), ResizeTool(.videoHeight(720)),
        // PDFs: the page chores on the inner ring (Compress, Split, Rotate ↻, Rotate 180°, Remove blanks, Reverse),
        // the rest outside. Split, Rotate 180°, Remove blanks, Reverse and Extract images take PDFs only.
        SplitPagesTool(),
        RotateTool(), RotateTool(.half),
        RemoveBlankPagesTool(), ReversePagesTool(),
        ExtractImagesTool(),
        StripMetadataTool(),
        TrimTool(),
        MediaTrimTool(), SpeedTool(0.5), SpeedTool(1.5), SpeedTool(2),
        // T17y: Fit for… WhatsApp / Mail (only for files that don't fit yet) / a typed size. After Trim…, so a video's
        // inner ring keeps it.
        FitTool(.whatsapp), FitTool(.mail), FitTool(.custom),
        ReadQRTool(),
        CopyTextTool(), OCRTextTool(), SearchablePDFTool(),
        // T17v: the whole selection → one searchable PDF.
        ScanPDFTool(),
        // T17x: two or more photos/clips → one MP4 or GIF.
        SlideshowTool(),
        // T17s: any selection, last on the wheel.
        RenameTool(),
    ])

    public let tools: [any Tool]
    let probes: MediaProbeCache

    public init(tools: [any Tool], probes: MediaProbeCache = .shared) {
        self.tools = tools
        self.probes = probes
    }

    public func tool(id: String) -> (any Tool)? {
        tools.first { $0.id == id.lowercased() }
    }

    /// Tools that apply to every file in the selection, in wheel order. A tool with a window (Trim…) only for one file,
    /// unless its window takes the whole selection (Rename…).
    public func tools(for urls: [URL]) -> [any Tool] {
        guard !urls.isEmpty else { return [] }
        return tools.filter { tool in
            (!tool.isInteractive || tool.opensForSelection || urls.count == 1) && urls.count >= tool.minimumSelection
                && urls.allSatisfy(tool.applies(to:))
        }
    }

    /// Tools from `tools(for: urls)` that some file can't take, by id, with the reason for the greyed-out slice.
    /// Every video tool works on the picture, so an audio-only MP4/MOV rules them all out. Probes like
    /// `ConversionEngine.unavailableFormats(for:)` (cached, while the wheel is already visible).
    public func unavailableTools(for urls: [URL]) async -> [String: String] {
        var result: [String: String] = [:]
        for url in urls where ToolInput.of(url) == .video {
            guard let streams = await probes.streams(for: url), !streams.hasVideo else { continue }
            // Rename… takes any file, picture or not.
            // Only what the wheel offers (Fit for WhatsApp isn't, for a file that already fits).
            for tool in tools where tool.applies(to: .video) && !tool.takesAnyFile && urls.count >= tool.minimumSelection
                && tool.applies(to: url) {
                result[tool.id] = "no video track"
            }
        }
        return result
    }

    /// Tools for promised files (Photos, Mail, Safari), known only by type until they're dropped. No tools with a
    /// window: the file only arrives during the drop.
    public func tools(forTypes types: [UTType]) -> [any Tool] {
        let inputs = types.map(ToolInput.of(type:))
        guard !inputs.isEmpty, !inputs.contains(nil) else { return [] }
        return tools.filter { tool in
            !tool.isInteractive && inputs.count >= tool.minimumSelection && inputs.allSatisfy { tool.applies(to: $0!) }
        }
    }

    /// Runs `tool` on `input` and places a file result next to it (or in `directory`) as
    /// `<name><nameSuffix>.<ext>`, never overwriting anything.
    public func run(_ tool: any Tool, on input: URL, options: ConversionOptions = .init(),
                    into directory: URL? = nil) async throws -> ToolOutcome {
        try await run(tool, on: [input], options: options, into: directory)
    }

    /// Runs a tool that `combinesSelection` once on all of `inputs` (any other tool gets only the first): one result,
    /// named after the first input in the tool's order, placed next to it (or in `directory`).
    public func run(_ tool: any Tool, on inputs: [URL], options: ConversionOptions = .init(),
                    into directory: URL? = nil) async throws -> ToolOutcome {
        let inputs = tool.combinesSelection ? tool.ordered(inputs) : Array(inputs.prefix(1))
        guard let input = inputs.first else { throw ConversionError.unsupported("an empty selection") }
        // By type only: size checks (a 2048 px tool on a smaller photo, which a promised file can't be checked for
        // in advance) are the tool's to report as "nothing to gain".
        for file in inputs where !(tool.takesAnyFile || ToolInput.of(file).map(tool.applies(to:)) ?? false) {
            throw ConversionError.unsupported("\(file.lastPathComponent) with \(tool.name)")
        }
        let work = try ConversionEngine.makeWorkDirectory()
        defer { try? FileManager.default.removeItem(at: work) }

        let baseName = input.deletingPathExtension().lastPathComponent
        let request = ToolRequest(input: input, inputs: inputs,
                                  output: work.appendingPathComponent(baseName).appendingPathExtension(input.pathExtension),
                                  workDirectory: work, options: options)
        let outcome = try await tool.run(request)
        guard let produced = outcome.file else { return outcome }
        guard FileManager.default.fileExists(atPath: produced.path) else { throw ConversionError.encodeFailed(tool.name) }
        try Task.checkCancellation() // the work folder (and the finished result in it) is deleted
        // A folder (Split pages, Extract images) has no extension: "<name> pages".
        let placed = try OutputNaming.place(produced, in: directory ?? input.deletingLastPathComponent(),
                                            baseName: baseName + tool.nameSuffix, fileExtension: produced.pathExtension)
        return outcome.note.map { .noted(placed, $0) } ?? .file(placed)
    }

    /// Like `run`, but PDFs (PDFKit can hang or crash on hostile files) go through a `konvert-cli tool ... --json`
    /// child that is killed after `timeout` without progress, like `ConversionEngine.convertIsolated`. The child's
    /// per-page progress (OCR) reaches `options.progress`.
    public func runIsolated(
        _ tool: any Tool,
        on input: URL,
        options: ConversionOptions = .init(),
        into directory: URL? = nil,
        helper: String = "konvert-cli",
        timeout: TimeInterval = ConversionEngine.isolatedTimeout,
        forceIsolation: Bool = false
    ) async throws -> ToolOutcome {
        try await runIsolated(tool, on: [input], options: options, into: directory, helper: helper, timeout: timeout,
                              forceIsolation: forceIsolation)
    }

    /// `runIsolated` for a tool that `combinesSelection`: one child for all of `inputs` when any of them is a PDF.
    public func runIsolated(
        _ tool: any Tool,
        on inputs: [URL],
        options: ConversionOptions = .init(),
        into directory: URL? = nil,
        helper: String = "konvert-cli",
        timeout: TimeInterval = ConversionEngine.isolatedTimeout,
        forceIsolation: Bool = false
    ) async throws -> ToolOutcome {
        let inputs = tool.combinesSelection ? inputs : Array(inputs.prefix(1))
        guard forceIsolation || inputs.contains(where: ConversionEngine.needsIsolation), Tools.path(helper) != nil else {
            return try await run(tool, on: inputs, options: options, into: directory)
        }
        var args = ["tool", tool.id] + inputs.map(\.path) + ["--quality", String(options.quality), "--json"]
        if !options.scanCleanup { args.append("--no-cleanup") }
        // Fit to size… (T17y): the size typed in travels with the tool id.
        if let fit = tool as? FitTool, fit.preset == .custom { args += ["--target", String(fit.bytes)] }
        if let directory { args += ["--out", directory.path] }
        let label = inputs.count == 1 ? inputs[0].lastPathComponent : "\(inputs.count) files"
        let result = try await ConversionEngine.shared.runChildProcess(args, tool: helper, timeout: timeout, label: label,
                                                                       progress: options.progress)
        if let output = result.output {
            let url = URL(fileURLWithPath: output)
            return result.note.map { .noted(url, $0) } ?? .file(url)
        }
        if let text = result.text { return .text(text) }
        throw ConversionError.isolatedFailure(file: label, reason: "no result from converter")
    }
}

/// What a tool sees of a file: decided by type, without opening it.
public enum ToolInput: Equatable, Sendable {
    /// Any image ImageIO reads; the format is nil when it isn't one Konvert writes (RAW, HEIF, ...).
    case image(Format?)
    case pdf
    /// MOV/MP4/M4V: containers ffmpeg can write back as the same kind with H.264/HEVC + AAC.
    case video
    case audio

    static let videoExtensions: Set<String> = ["mov", "mp4", "m4v"]
    static let audioExtensions: Set<String> = ["mp3", "m4a", "wav", "aiff", "aif", "flac"]

    /// By the file's type and extension (the output keeps the extension, which picks ffmpeg's muxer).
    public static func of(_ url: URL) -> ToolInput? {
        guard let type = ConversionEngine.contentType(of: url) else { return nil }
        return of(type, fileExtension: url.pathExtension)
    }

    /// For a promised file: the type's usual extension stands in for the file's.
    public static func of(type: UTType) -> ToolInput? {
        of(type, fileExtension: type.preferredFilenameExtension ?? "")
    }

    static func of(_ type: UTType, fileExtension: String) -> ToolInput? {
        if type.conforms(to: .pdf) { return .pdf }
        let ext = fileExtension.lowercased()
        if type.conforms(to: .movie) || type.conforms(to: .video) {
            return videoExtensions.contains(ext) && MediaConverter.available ? .video : nil
        }
        if type.conforms(to: .audio) {
            return audioExtensions.contains(ext) && MediaConverter.available ? .audio : nil
        }
        if type.conforms(to: .image), ImageConverter.readableTypes.contains(type.identifier) {
            return .image(Format.matching(type))
        }
        return nil
    }

    /// The image format, when the file is an image Konvert can write back in its own format.
    public var editableImage: Format? {
        guard case .image(let format?) = self, ImageOps.editable.contains(format) else { return nil }
        return format
    }
}
