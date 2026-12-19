import AppKit
import UniformTypeIdentifiers

/// Photos, Mail and Safari drag file *promises*, not file URLs: the drag carries only the promised
/// file types, and the source app writes the files once the drop target asks for them.
public enum FilePromise {
    /// Per-item file name an `NSFilePromiseProvider` suggests ("IMG_0001.HEIC").
    public static let suggestedNameType = NSPasteboard.PasteboardType("com.apple.pasteboard.promised-suggested-file-name")

    /// Raw promised types on a (drag) pasteboard, one per promised file where the source says so.
    /// Modern sources list UTIs, legacy `NSFilesPromisePboardType` sources list extensions or HFS codes.
    public static func promisedTypes(on pasteboard: NSPasteboard) -> [String] {
        let receivers = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver]
        return receivers?.flatMap(\.fileTypes) ?? []
    }

    /// Content types of the files promised on `pasteboard`. Empty when nothing is promised or one
    /// of the promised files can't be identified (then no wheel, same as an unknown file).
    public static func contentTypes(on pasteboard: NSPasteboard) -> [UTType] {
        let promised = promisedTypes(on: pasteboard)
        guard !promised.isEmpty else { return [] }
        let types = contentTypes(forPromised: promised)
        guard types.isEmpty else { return types }
        // Reading the suggested names asks the source app for them, so only when the types alone don't do.
        let names = pasteboard.pasteboardItems?.compactMap { $0.string(forType: suggestedNameType) } ?? []
        return contentTypes(forPromised: promised, suggestedNames: names)
    }

    /// Maps every promised type; empty if any can't be mapped. `suggestedNames` are used positionally,
    /// only when there is one per promised type.
    public static func contentTypes(forPromised promised: [String], suggestedNames: [String] = []) -> [UTType] {
        let names: [String?] = suggestedNames.count == promised.count ? suggestedNames : promised.map { _ in nil }
        var types: [UTType] = []
        for (raw, name) in zip(promised, names) {
            guard let type = contentType(forPromised: raw, suggestedName: name) else { return [] }
            types.append(type)
        }
        return types
    }

    /// One promised type → UTType. Accepts a UTI ("public.jpeg"), a file extension ("jpg", ".JPG"),
    /// an HFS type code ("'JPEG'"), or a MIME type ("image/jpeg"). A vague or unknown type ("public.data",
    /// dynamic `dyn.` types) falls back to the suggested file name's extension, else nil.
    public static func contentType(forPromised raw: String, suggestedName: String? = nil) -> UTType? {
        if let type = identify(raw), !isVague(type) { return type }
        guard let ext = suggestedName.map({ ($0 as NSString).pathExtension }), !ext.isEmpty,
              let type = identify("." + ext), !isVague(type)
        else { return nil }
        return type
    }

    static func identify(_ raw: String) -> UTType? {
        let string = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !string.isEmpty else { return nil }
        let type: UTType?
        if string.count == 6, string.hasPrefix("'"), string.hasSuffix("'") {
            type = UTType(tag: String(string.dropFirst().dropLast()), tagClass: UTTagClass(rawValue: "com.apple.ostype"),
                          conformingTo: nil)
        } else if string.contains("/") {
            type = UTType(mimeType: string)
        } else if string.hasPrefix(".") {
            type = UTType(filenameExtension: String(string.dropFirst()))
        } else if let declared = UTType(string), declared.isDeclared {
            type = declared
        } else {
            type = UTType(filenameExtension: string)
        }
        guard let type, !type.isDynamic else { return nil }
        return type
    }

    /// Says nothing about what the file will be.
    static func isVague(_ type: UTType) -> Bool {
        [UTType.item, .data, .content, .compositeContent].contains(type)
    }
}
