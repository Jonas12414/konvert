@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// T17s: when a file was made, for `{date}`, `{time}` and "sort by date": the photo's EXIF capture date, else a
/// video's QuickTime creation date, else a PDF's creation date, else the file's own creation date.
public enum CaptureDate {
    public enum Source: String, Sendable, Codable {
        case exif = "EXIF"
        case quickTime = "QuickTime"
        case pdf = "PDF"
        case file
    }

    /// Reads only metadata (ImageIO properties, AVAsset metadata, the PDF's info dictionary), never pixels or pages.
    public static func of(_ url: URL) async -> (date: Date, source: Source) {
        let type = ConversionEngine.contentType(of: url)
        if let type, type.conforms(to: .image), let date = exif(url) { return (date, .exif) }
        if let type, type.conforms(to: .audiovisualContent), let date = await quickTime(url) { return (date, .quickTime) }
        if let type, type.conforms(to: .pdf), let date = pdf(url) { return (date, .pdf) }
        return (fileCreation(url), .file)
    }

    /// EXIF DateTimeOriginal, else DateTimeDigitized: "2026:10:12 18:41:07", the camera's wall clock. Read as local time
    /// so `{time}` gives back what the camera showed (any OffsetTimeOriginal is ignored on purpose).
    public static func exif(_ url: URL, timeZone: TimeZone = .current) -> Date? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] else { return nil }
        for key in [kCGImagePropertyExifDateTimeOriginal, kCGImagePropertyExifDateTimeDigitized] {
            if let text = exif[key] as? String, let date = parseEXIF(text, timeZone: timeZone) { return date }
        }
        return nil
    }

    static func parseEXIF(_ text: String, timeZone: TimeZone) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        // "0000:00:00 00:00:00" (cameras without a clock) doesn't parse: no date.
        return formatter.date(from: text.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)))
    }

    /// The movie's creation date (`com.apple.quicktime.creationdate` or the movie header).
    static func quickTime(_ url: URL) async -> Date? {
        let asset = AVURLAsset(url: url)
        guard let item = try? await asset.load(.creationDate) else { return nil }
        if let date = try? await item.load(.dateValue) { return date }
        // Some files carry it as text only: ISO 8601.
        guard let text = try? await item.load(.stringValue) else { return nil }
        return ISO8601DateFormatter().date(from: text)
    }

    /// The info dictionary's /CreationDate ("D:20261012184107+01'00'").
    static func pdf(_ url: URL) -> Date? {
        guard let document = CGPDFDocument(url as CFURL), let info = document.info else { return nil }
        var string: CGPDFStringRef?
        guard CGPDFDictionaryGetString(info, "CreationDate", &string), let string,
              let date = CGPDFStringCopyDate(string) else { return nil }
        return date as Date
    }

    static func fileCreation(_ url: URL) -> Date {
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return values?.creationDate ?? values?.contentModificationDate ?? Date()
    }
}
