import Foundation

// The OCR tools: photographed letters and scanned PDFs → text. Vision on-device (`OCR`), nothing leaves the Mac.
// PDFs run in the isolated `konvert-cli` child like every PDF tool, with per-page progress (`ChildProgress`).

/// "Text (OCR)": the recognized text as `<name>.txt` next to the original. PDF pages that already have text are read.
public struct OCRTextTool: Tool {
    public let id = "ocr-txt"
    public let name = "Text (OCR)"
    public let nameSuffix = ""

    public init() {}

    public func applies(to input: ToolInput) -> Bool { OCR.applies(to: input) }

    public func run(_ request: ToolRequest) async throws -> ToolOutcome {
        let text = try await OCR.text(in: request.input, progress: request.options.progress)
        let output = request.workDirectory
            .appendingPathComponent(request.input.deletingPathExtension().lastPathComponent).appendingPathExtension("txt")
        try (text + "\n").write(to: output, atomically: false, encoding: .utf8)
        return .file(output)
    }
}

/// "Copy text": the same text, to the clipboard (like Read QR, the app copies what the tool returns).
public struct CopyTextTool: Tool {
    public static let toolID = "ocr-copy"
    public let id = CopyTextTool.toolID
    public let name = "Copy text"
    public let nameSuffix = ""

    public init() {}

    public func applies(to input: ToolInput) -> Bool { OCR.applies(to: input) }

    public func run(_ request: ToolRequest) async throws -> ToolOutcome {
        .text(try await OCR.text(in: request.input, progress: request.options.progress))
    }
}

/// "Searchable PDF": `<name> (OCR).pdf`, looking like the input, with an invisible text layer on the recognized lines.
public struct SearchablePDFTool: Tool {
    public let id = "ocr-pdf"
    public let name = "Searchable PDF"
    public let nameSuffix = " (OCR)"

    public init() {}

    public func applies(to input: ToolInput) -> Bool { OCR.applies(to: input) }

    public func run(_ request: ToolRequest) async throws -> ToolOutcome {
        let output = request.workDirectory
            .appendingPathComponent(request.input.deletingPathExtension().lastPathComponent).appendingPathExtension("pdf")
        try await SearchablePDF.make(from: request.input, to: output, quality: request.options.quality,
                                     progress: request.options.progress)
        return .file(output)
    }
}

/// What the app puts on the clipboard for a text result, and what its toast says.
public enum CopiedText {
    /// Read QR: one code per line. Copy text: the files' texts with a blank line between them.
    public static func clipboard(_ texts: [String], toolID: String) -> String {
        texts.joined(separator: toolID == CopyTextTool.toolID ? "\n\n" : "\n")
    }

    /// Copy text: "Copied 1,234 characters: <first line>". Read QR: the code itself, or how many were copied.
    public static func toast(_ texts: [String], toolID: String) -> String {
        guard let first = texts.first else { return "Copied" }
        let all = clipboard(texts, toolID: toolID)
        if toolID == CopyTextTool.toolID {
            let firstLine = all.split(whereSeparator: \.isNewline)
                .first { !$0.hasPrefix("--- page ") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            let files = texts.count == 1 ? "" : " from \(texts.count) files"
            return "Copied \(all.count.formatted()) characters\(files): \(preview(firstLine, limit: 48))"
        }
        if texts.count == 1, !first.contains("\n") { return "Copied: \(preview(first, limit: 60))" }
        return "Copied \(all.split(separator: "\n").count) codes"
    }

    static func preview(_ text: String, limit: Int) -> String {
        text.count > limit ? text.prefix(limit - 3) + "…" : text
    }
}
