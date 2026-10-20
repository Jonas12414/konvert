import AppKit
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import KonvertCore

/// Finder services: the files a request carries (pasteboard → URLs) and the Info.plist entries that declare them.
@Suite struct FinderServiceTests {
    @MainActor
    private func withPasteboard(_ body: (NSPasteboard) -> Void) {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("konvert-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        body(pasteboard)
    }

    /// Two files and a folder in a fresh temp folder.
    private func selection() throws -> [URL] {
        let dir = try Fixture.directory()
        let photo = try Fixture.image(.jpg, name: "Photo 1", in: dir)
        let pdf = dir.appendingPathComponent("Brief.pdf")
        try Data("%PDF-1.4\n".utf8).write(to: pdf)
        let folder = dir.appendingPathComponent("Scans", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return [photo, pdf, folder]
    }

    private func paths(_ urls: [URL]) -> [String] { urls.map(\.standardizedFileURL.path) }

    @MainActor @Test func finderFileURLsComeBackInOrder() throws {
        let files = try selection()
        withPasteboard { pasteboard in
            #expect(pasteboard.writeObjects(files.map { $0 as NSURL }))
            let urls = ServicePasteboard.fileURLs(on: pasteboard)
            #expect(paths(urls) == paths(files))
            #expect(urls.allSatisfy { $0.isFileURL })
        }
    }

    @MainActor @Test func theLegacyFilenamesListIsReadToo() throws {
        let files = try selection()
        withPasteboard { pasteboard in
            pasteboard.declareTypes([ServicePasteboard.filenamesType], owner: nil)
            #expect(pasteboard.setPropertyList(files.map(\.path), forType: ServicePasteboard.filenamesType))
            #expect(paths(ServicePasteboard.fileURLs(on: pasteboard)) == paths(files))
        }
    }

    @MainActor @Test func bothFormsAtOnceDontDuplicateFiles() throws {
        let files = try selection()
        withPasteboard { pasteboard in
            #expect(pasteboard.writeObjects(files.map { $0 as NSURL }))
            pasteboard.addTypes([ServicePasteboard.filenamesType], owner: nil)
            // The legacy list repeats the selection (with a trailing slash on the folder) plus the photo again.
            let legacy = files.map(\.path) + [files[2].path + "/", files[0].path]
            #expect(pasteboard.setPropertyList(legacy, forType: ServicePasteboard.filenamesType))
            #expect(paths(ServicePasteboard.fileURLs(on: pasteboard)) == paths(files))
        }
    }

    @MainActor @Test func fileReferenceURLsBecomePaths() throws {
        let photo = try selection()[0]
        // Swift's URL bridging turns a reference URL back into a path, so keep it an NSURL throughout.
        let reference = try #require((photo as NSURL).perform(#selector(NSURL.fileReferenceURL))?
            .takeUnretainedValue() as? NSURL)
        #expect(reference.absoluteString?.contains("/.file/id=") == true)
        withPasteboard { pasteboard in
            #expect(pasteboard.writeObjects([reference]))
            let urls = ServicePasteboard.fileURLs(on: pasteboard)
            #expect(paths(urls) == [photo.standardizedFileURL.path])
            #expect(urls.first?.absoluteString.contains("/.file/id=") == false)
        }
    }

    @MainActor @Test func missingFilesWebLinksAndEmptyPathsAreDropped() throws {
        let files = try selection()
        let gone = files[0].deletingLastPathComponent().appendingPathComponent("deleted meanwhile.jpg")
        withPasteboard { pasteboard in
            #expect(pasteboard.writeObjects([files[0] as NSURL, gone as NSURL, NSURL(string: "https://example.com/a.jpg")!]))
            pasteboard.addTypes([ServicePasteboard.filenamesType], owner: nil)
            pasteboard.setPropertyList(["", gone.path, files[1].path], forType: ServicePasteboard.filenamesType)
            #expect(paths(ServicePasteboard.fileURLs(on: pasteboard)) == paths([files[0], files[1]]))
        }
    }

    /// A service gets real files. Photos-style promises on the pasteboard are neither read as files nor called in.
    @MainActor @Test func filePromisesAndPlainTextYieldNoFiles() throws {
        let delegate = RecordingPromiseDelegate()
        withPasteboard { pasteboard in
            #expect(pasteboard.writeObjects([NSFilePromiseProvider(fileType: UTType.jpeg.identifier, delegate: delegate)]))
            #expect(ServicePasteboard.fileURLs(on: pasteboard).isEmpty)
        }
        #expect(delegate.writes == 0, "the promise was never called in")
        withPasteboard { pasteboard in
            pasteboard.setString("Convert with Konvert", forType: .string)
            #expect(ServicePasteboard.fileURLs(on: pasteboard).isEmpty)
        }
        withPasteboard { pasteboard in
            #expect(ServicePasteboard.fileURLs(on: pasteboard).isEmpty)
        }
    }

    @Test func servicesHaveDistinctMessagesAndTitles() {
        let services = KonvertService.allCases
        #expect(services.count == 3)
        #expect(Set(services.map(\.message)).count == services.count)
        #expect(Set(services.map(\.menuTitle)).count == services.count)
        for service in services {
            #expect(KonvertService(message: service.message) == service)
            #expect(service.selectorName == "\(service.message):userData:error:")
            #expect(!service.fileTypes.isEmpty)
            for identifier in service.fileTypes {
                #expect(UTType(identifier) != nil, "\(identifier)")
            }
        }
        #expect(KonvertService(message: "nope") == nil)
        #expect(KonvertService.convert.menuTitle == "Convert with Konvert…")
        #expect(KonvertService.tools.menuTitle == "Konvert Tools…")
        #expect(KonvertService.copyText.menuTitle == "Konvert: Copy Text (OCR)")
        // Finder offers a service for a selection whose items conform to one of its types.
        #expect(UTType.folder.conforms(to: UTType(KonvertService.convert.fileTypes[0])!))
        #expect(UTType.heic.conforms(to: .image) && UTType.quickTimeMovie.conforms(to: .movie))
    }

    /// The Info.plist that Scripts/package_app.sh writes declares exactly these services, enabled by default and
    /// without activating Konvert (Finder stays in front, the wheel takes the keys).
    @Test func packagedInfoPlistDeclaresEveryService() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let script = try String(contentsOf: root.appendingPathComponent("Scripts/package_app.sh"), encoding: .utf8)
        let start = try #require(script.range(of: "<<PLIST\n"))
        let end = try #require(script.range(of: "\nPLIST\n", range: start.upperBound..<script.endIndex))
        var template = String(script[start.upperBound..<end.lowerBound])
        // Shell expansions as package_app.sh does them, with fixed values.
        template = template.replacingOccurrences(of: "${APP_NAME}", with: "Konvert")
        template = template.replacingOccurrences(of: #"\$\([^)]*\)"#, with: "abc1234", options: .regularExpression)
        template = template.replacingOccurrences(of: #"\$\{[A-Z_]+\}"#, with: "1", options: .regularExpression)

        let plist = try #require(try PropertyListSerialization.propertyList(from: Data(template.utf8), format: nil)
            as? [String: Any])
        #expect(plist["CFBundleExecutable"] as? String == "Konvert")
        let entries = try #require(plist["NSServices"] as? [[String: Any]])
        #expect(entries.count == KonvertService.allCases.count)
        for service in KonvertService.allCases {
            let entry = try #require(entries.first { $0["NSMessage"] as? String == service.message }, "\(service)")
            #expect((entry["NSMenuItem"] as? [String: String])?["default"] == service.menuTitle)
            #expect(entry["NSPortName"] as? String == "Konvert", "the app's name, so the request reaches it")
            #expect(entry["NSSendFileTypes"] as? [String] == service.fileTypes)
            #expect(entry["NSRequiredContext"] is [String: Any], "\(service): without a context it starts switched off")
            #expect(entry["NSShouldActivateForServiceRequest"] as? Bool == false)
            #expect(entry["NSReturnTypes"] == nil, "nothing goes back into Finder's selection")
        }
    }
}

final class RecordingPromiseDelegate: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
    private(set) var writes = 0

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { "IMG_0001.jpg" }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping ((any Error)?) -> Void) {
        writes += 1
        completionHandler(nil)
    }
}
