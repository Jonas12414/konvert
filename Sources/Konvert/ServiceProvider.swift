import AppKit
import KonvertCore

/// Answers the Finder services declared in Info.plist (`NSServices`, see `KonvertService`): right-click files →
/// Services → "Convert with Konvert…", "Konvert Tools…", "Konvert: Copy Text (OCR)". The way in that doesn't depend
/// on the global ⇧-drag gesture. Each method is named after its entry's `NSMessage`; AppKit calls them on the main
/// thread with the selection on `pasteboard` (file URLs, read by `ServicePasteboard`).
/// Set as `NSApp.servicesProvider` at launch; `NSUpdateDynamicServices()` then has the system re-read the entries.
@MainActor
final class ServiceProvider: NSObject {
    private weak var model: AppModel?

    init(model: AppModel?) {
        self.model = model
    }

    @objc func convertFiles(_ pasteboard: NSPasteboard, userData: String?,
                            error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        handle(.convert, pasteboard)
    }

    @objc func showTools(_ pasteboard: NSPasteboard, userData: String?,
                         error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        handle(.tools, pasteboard)
    }

    @objc func copyText(_ pasteboard: NSPasteboard, userData: String?,
                        error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        handle(.copyText, pasteboard)
    }

    /// Problems go to Konvert's toast rather than `error`: Finder would show the error string in an alert.
    private func handle(_ service: KonvertService, _ pasteboard: NSPasteboard) {
        let urls = ServicePasteboard.fileURLs(on: pasteboard)
        Log.drag.notice("service \(service.message, privacy: .public): \(urls.count) file(s) (types: \(pasteboard.types?.map(\.rawValue) ?? [], privacy: .public))")
        model?.runService(service, on: urls)
    }
}
