import Foundation
import UniformTypeIdentifiers

public enum FormatKind: String, Sendable, CaseIterable {
    case image, document, audio, video, archive, data
}

/// An output format a file can be converted to.
public struct Format: Hashable, Sendable, Identifiable, CustomStringConvertible {
    public let id: String
    /// Label on the wheel.
    public let name: String
    public let typeIdentifier: String
    public let kind: FormatKind
    public let fileExtension: String
    /// Appended to the output's base name, so e.g. a compressed PDF doesn't look like a duplicate.
    public let nameSuffix: String

    public init(id: String, name: String, typeIdentifier: String, kind: FormatKind,
                fileExtension: String? = nil, nameSuffix: String = "") {
        self.id = id
        self.name = name
        self.typeIdentifier = typeIdentifier
        self.kind = kind
        self.fileExtension = fileExtension ?? id
        self.nameSuffix = nameSuffix
    }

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
    /// AV1 still (or animated, from a GIF) via ffmpeg's libsvtav1: ImageIO reads AVIF but can't write it.
    static let avif = Format(id: "avif", name: "AVIF", typeIdentifier: "public.avif", kind: .image)

    static let pdf = Format(id: "pdf", name: "PDF", typeIdentifier: "com.adobe.pdf", kind: .document)
    static let smallerPDF = Format(id: "pdf-smaller", name: "Smaller", typeIdentifier: "com.adobe.pdf", kind: .document,
                                   fileExtension: "pdf", nameSuffix: " (smaller)")
    /// Several files → one PDF. Only offered for multi-file selections.
    static let combinedPDF = Format(id: "pdf-combined", name: "1 PDF", typeIdentifier: "com.adobe.pdf", kind: .document,
                                    fileExtension: "pdf")
    static let docx = Format(id: "docx", name: "DOCX", typeIdentifier: "org.openxmlformats.wordprocessingml.document", kind: .document)
    static let rtf = Format(id: "rtf", name: "RTF", typeIdentifier: "public.rtf", kind: .document)
    static let odt = Format(id: "odt", name: "ODT", typeIdentifier: "org.oasis-open.opendocument.text", kind: .document)
    static let txt = Format(id: "txt", name: "TXT", typeIdentifier: "public.plain-text", kind: .document)
    static let html = Format(id: "html", name: "HTML", typeIdentifier: "public.html", kind: .document)

    static let mp4 = Format(id: "mp4", name: "MP4", typeIdentifier: "public.mpeg-4", kind: .video)
    static let mov = Format(id: "mov", name: "MOV", typeIdentifier: "com.apple.quicktime-movie", kind: .video)
    /// HLG/PQ (iPhone HDR) video tone-mapped to BT.709 SDR H.264, for players that show HDR washed out or too dark.
    /// After `.mp4` in `all`, so `matching(_:)` still finds MP4 for an MP4 file.
    static let sdrMP4 = Format(id: "mp4-sdr", name: "SDR MP4", typeIdentifier: "public.mpeg-4", kind: .video,
                               fileExtension: "mp4", nameSuffix: " (SDR)")
    /// VP9 + Opus: the small one for the web.
    static let webm = Format(id: "webm", name: "WebM", typeIdentifier: "org.webmproject.webm", kind: .video)
    /// Matroska: a remux when the codecs allow it. macOS declares no type for it; this is the one players use.
    static let mkv = Format(id: "mkv", name: "MKV", typeIdentifier: "org.matroska.mkv", kind: .video)
    static let mp3 = Format(id: "mp3", name: "MP3", typeIdentifier: "public.mp3", kind: .audio)
    static let m4a = Format(id: "m4a", name: "M4A", typeIdentifier: "com.apple.m4a-audio", kind: .audio)
    static let wav = Format(id: "wav", name: "WAV", typeIdentifier: "com.microsoft.waveform-audio", kind: .audio)
    static let aiff = Format(id: "aiff", name: "AIFF", typeIdentifier: "public.aiff-audio", kind: .audio)
    static let flac = Format(id: "flac", name: "FLAC", typeIdentifier: "org.xiph.flac", kind: .audio)

    /// Every known format. Each converter decides its own wheel order; this list is the catalog.
    static let all: [Format] = [
        .jpg, .png, .heic, .webp, .avif, .tiff, .gif, .bmp, .jp2, .ico, .icns,
        .pdf, .smallerPDF, .combinedPDF, .docx, .rtf, .odt, .txt, .html,
        .mp4, .sdrMP4, .mov, .webm, .mkv, .mp3, .m4a, .wav, .aiff, .flac, .csv, .xlsx, .json, .srt, .vtt,
        .extract, .zip, .sevenZip, .tarGz, .tarXz,
    ]

    static func with(id: String) -> Format? {
        let id = id.lowercased()
        return all.first { $0.id == id }
            ?? ["jpeg": .jpg, "tif": .tiff, "htm": .html, "aif": .aiff, "tgz": .tarGz, "txz": .tarXz, "7zip": .sevenZip,
                "webvtt": .vtt, "unzip": .extract, "sdr": .sdrMP4, "matroska": .mkv][id]
    }

    /// The format a file of this type already is, if Konvert knows it.
    static func matching(_ type: UTType) -> Format? {
        all.first { $0.typeIdentifier == type.identifier }
    }
}
