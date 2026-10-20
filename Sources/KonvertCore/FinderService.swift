import AppKit
import Foundation

/// The Finder services Konvert offers: right-click files → Services (Quick Actions on some macOS versions). The
/// fallback way in when the ⇧-drag gesture doesn't fire. Declared in the packaged app's Info.plist (`NSServices`,
/// written by Scripts/package_app.sh; `FinderServiceTests` keeps the two in step) and answered by the app's
/// `NSApp.servicesProvider`, one method per service named `<message>:userData:error:`.
public enum KonvertService: String, CaseIterable, Sendable {
    /// "Convert with Konvert…": the format wheel at the mouse, picked by click or keyboard.
    case convert
    /// "Konvert Tools…": the ⇧⌥ tools wheel, the same way.
    case tools
    /// "Konvert: Copy Text (OCR)": no wheel; the selection's text goes to the clipboard.
    case copyText

    /// `NSMessage`: the provider method's name without its arguments.
    public var message: String {
        switch self {
        case .convert: "convertFiles"
        case .tools: "showTools"
        case .copyText: "copyText"
        }
    }

    /// `NSMenuItem` → `default`: the title in Finder's menu.
    public var menuTitle: String {
        switch self {
        case .convert: "Convert with Konvert…"
        case .tools: "Konvert Tools…"
        case .copyText: "Konvert: Copy Text (OCR)"
        }
    }

    /// `NSSendFileTypes`: the files Finder offers the service for. Converting takes anything (files and folders);
    /// the tools take images, PDFs, video and audio; OCR images and PDFs.
    public var fileTypes: [String] {
        switch self {
        case .convert: ["public.item"]
        case .tools: ["public.image", "com.adobe.pdf", "public.movie", "public.audio"]
        case .copyText: ["public.image", "com.adobe.pdf"]
        }
    }

    /// The provider method's Objective-C selector.
    public var selectorName: String { message + ":userData:error:" }

    public init?(message: String) {
        guard let service = Self.allCases.first(where: { $0.message == message }) else { return nil }
        self = service
    }
}

/// The files a service request carries. Finder writes one `public.file-url` per selected item; older senders write
/// the legacy `NSFilenamesPboardType` path list instead (or as well). Order is kept; duplicates, non-file URLs and
/// items that don't exist (any more) are dropped; file reference URLs (`file:///.file/id=…`) become paths.
/// File promises are never called in: a service request names real files, and calling a promise would make the
/// sender write copies somewhere.
public enum ServicePasteboard {
    public static let filenamesType = NSPasteboard.PasteboardType("NSFilenamesPboardType")

    public static func fileURLs(on pasteboard: NSPasteboard) -> [URL] {
        var urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if let paths = pasteboard.propertyList(forType: filenamesType) as? [String] {
            urls += paths.filter { !$0.isEmpty }.map { URL(fileURLWithPath: $0) }
        }
        var seen = Set<String>()
        return urls.compactMap { url in
            guard url.isFileURL else { return nil }
            let file = ((url as NSURL).filePathURL ?? url).standardizedFileURL
            guard FileManager.default.fileExists(atPath: file.path), seen.insert(file.path).inserted else { return nil }
            return file
        }
    }
}
