import Foundation
import UniformTypeIdentifiers

public enum FormatKind: String, Sendable, CaseIterable {
    case image, document, audio, video, archive, data
}

/// An output format a file can be converted to. `id` doubles as the file extension.
public struct Format: Hashable, Sendable, Identifiable, CustomStringConvertible {
    public let id: String
    public let name: String
    public let typeIdentifier: String
    public let kind: FormatKind

    public init(id: String, name: String, typeIdentifier: String, kind: FormatKind) {
        self.id = id
        self.name = name
        self.typeIdentifier = typeIdentifier
        self.kind = kind
    }

    public var fileExtension: String { id }
    public var utType: UTType? { UTType(typeIdentifier) }
    public var description: String { id }

    public static func == (lhs: Format, rhs: Format) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

public extension Format {
    static let jpg = Format(id: "jpg", name: "JPG", typeIdentifier: "public.jpeg", kind: .image)
    static let png = Format(id: "png", name: "PNG", typeIdentifier: "public.png", kind: .image)
    static let heic = Format(id: "heic", name: "HEIC", typeIdentifier: "public.heic", kind: .image)
    static let webp = Format(id: "webp", name: "WebP", typeIdentifier: "org.webmproject.webp", kind: .image)
    static let tiff = Format(id: "tiff", name: "TIFF", typeIdentifier: "public.tiff", kind: .image)
    static let gif = Format(id: "gif", name: "GIF", typeIdentifier: "com.compuserve.gif", kind: .image)
    static let bmp = Format(id: "bmp", name: "BMP", typeIdentifier: "com.microsoft.bmp", kind: .image)
    static let jp2 = Format(id: "jp2", name: "JPEG 2000", typeIdentifier: "public.jpeg-2000", kind: .image)
    static let ico = Format(id: "ico", name: "ICO", typeIdentifier: "com.microsoft.ico", kind: .image)
    static let icns = Format(id: "icns", name: "ICNS", typeIdentifier: "com.apple.icns", kind: .image)
    static let pdf = Format(id: "pdf", name: "PDF", typeIdentifier: "com.adobe.pdf", kind: .document)
    static let docx = Format(id: "docx", name: "DOCX", typeIdentifier: "org.openxmlformats.wordprocessingml.document", kind: .document)
    static let rtf = Format(id: "rtf", name: "RTF", typeIdentifier: "public.rtf", kind: .document)
    static let odt = Format(id: "odt", name: "ODT", typeIdentifier: "org.oasis-open.opendocument.text", kind: .document)
    static let txt = Format(id: "txt", name: "TXT", typeIdentifier: "public.plain-text", kind: .document)
    static let html = Format(id: "html", name: "HTML", typeIdentifier: "public.html", kind: .document)

    /// Every known format, in the order the wheel shows them (most used first).
    static let all: [Format] = [.jpg, .png, .heic, .webp, .pdf, .tiff, .gif, .ico, .icns, .bmp, .jp2,
                                .docx, .rtf, .odt, .txt, .html]

    static func with(id: String) -> Format? {
        all.first { $0.id == id.lowercased() } ?? (id.lowercased() == "jpeg" ? .jpg : nil)
    }

    /// The format a file of this type already is, if Konvert knows it.
    static func matching(_ type: UTType) -> Format? {
        all.first { $0.typeIdentifier == type.identifier }
    }
}
