import AppKit
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import KonvertCore

/// Promise type → UTType, the wheel offered for promised files, and reading promises off a pasteboard.
@Suite struct FilePromiseTypeTests {
    let engine = ConversionEngine.shared

    @Test func promisedUTIsMapDirectly() {
        #expect(FilePromise.contentType(forPromised: "public.jpeg") == .jpeg)
        #expect(FilePromise.contentType(forPromised: "public.heic") == .heic)
        #expect(FilePromise.contentType(forPromised: "com.adobe.pdf") == .pdf)
        #expect(FilePromise.contentType(forPromised: "com.apple.quicktime-movie") == .quickTimeMovie)
        #expect(FilePromise.contentType(forPromised: " public.png\n") == .png)
    }

    @Test func legacyExtensionsHFSCodesAndMIMETypesMap() {
        #expect(FilePromise.contentType(forPromised: "jpg") == .jpeg)
        #expect(FilePromise.contentType(forPromised: ".JPG") == .jpeg)
        #expect(FilePromise.contentType(forPromised: "heic") == .heic)
        #expect(FilePromise.contentType(forPromised: "pdf") == .pdf)
        #expect(FilePromise.contentType(forPromised: "'JPEG'") == .jpeg)
        #expect(FilePromise.contentType(forPromised: "'PDF '") == .pdf)
        #expect(FilePromise.contentType(forPromised: "image/png") == .png)
    }

    @Test func vagueOrUnknownTypesFallBackToTheSuggestedName() {
        #expect(FilePromise.contentType(forPromised: "public.data", suggestedName: "IMG_0001.HEIC") == .heic)
        #expect(FilePromise.contentType(forPromised: "public.item", suggestedName: "Invoice 2026.pdf") == .pdf)
        let dynamic = UTType(filenameExtension: "konvert-unknown")!.identifier
        #expect(dynamic.hasPrefix("dyn."))
        #expect(FilePromise.contentType(forPromised: dynamic, suggestedName: "scan.png") == .png)
        // A concrete promised type wins over the name.
        #expect(FilePromise.contentType(forPromised: "public.jpeg", suggestedName: "IMG_0001.HEIC") == .jpeg)
    }

    @Test func unknownTypesWithoutAUsableNameAreNil() {
        for raw in ["", "   ", "public.data", "com.example.not-a-type", "konvert-unknown", "'ZZZZ'"] {
            #expect(FilePromise.contentType(forPromised: raw) == nil, "\(raw)")
        }
        #expect(FilePromise.contentType(forPromised: "public.data", suggestedName: "README") == nil)
        #expect(FilePromise.contentType(forPromised: "public.data", suggestedName: "archive.konvert-unknown") == nil)
    }

    @Test func oneUnidentifiablePromiseHidesTheWheel() {
        #expect(FilePromise.contentTypes(forPromised: ["public.jpeg", "jpg"]) == [.jpeg, .jpeg])
        #expect(FilePromise.contentTypes(forPromised: ["public.jpeg", "public.data"]).isEmpty)
        #expect(FilePromise.contentTypes(forPromised: []).isEmpty)
        // Suggested names are matched by position, only when there is one per promised file.
        #expect(FilePromise.contentTypes(forPromised: ["public.jpeg", "public.data"], suggestedNames: ["a.jpg", "b.pdf"])
            == [.jpeg, .pdf])
        #expect(FilePromise.contentTypes(forPromised: ["public.jpeg", "public.data"], suggestedNames: ["b.pdf"]).isEmpty)
    }

    @MainActor @Test func readsAPromiseProviderOffAPasteboard() throws {
        let delegate = NamingDelegate(name: "IMG_0001.heic")
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("konvert-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        #expect(pasteboard.writeObjects([NSFilePromiseProvider(fileType: UTType.heic.identifier, delegate: delegate),
                                         NSFilePromiseProvider(fileType: UTType.pdf.identifier, delegate: delegate)]))
        #expect(FilePromise.promisedTypes(on: pasteboard) == ["public.heic", "com.adobe.pdf"])
        #expect(FilePromise.contentTypes(on: pasteboard) == [.heic, .pdf])
    }

    @MainActor @Test func readsLegacyPromisesOffAPasteboard() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("konvert-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let legacy = NSPasteboard.PasteboardType("Apple files promise pasteboard type")
        pasteboard.declareTypes([legacy], owner: nil)
        pasteboard.setPropertyList(["jpg", "'PDF '"], forType: legacy)
        #expect(FilePromise.contentTypes(on: pasteboard) == [.jpeg, .pdf])
    }

    @MainActor @Test func pasteboardWithoutPromisesYieldsNothing() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("konvert-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("just text", forType: .string)
        #expect(FilePromise.promisedTypes(on: pasteboard).isEmpty)
        #expect(FilePromise.contentTypes(on: pasteboard).isEmpty)
    }

    @Test func promisedFilesAlsoOfferTheirOwnFormatAtItsCatalogPosition() {
        let jpeg = engine.formats(forTypes: [.jpeg])
        #expect(jpeg.first == .jpg, "a JPEG from Photos can be saved to Downloads as JPG")
        #expect(jpeg.contains(.png) && jpeg.contains(.heic) && jpeg.contains(.pdf))

        let heic = engine.formats(forTypes: [.heic])
        #expect(Array(heic.prefix(3)) == [.jpg, .png, .heic])

        #expect(engine.formats(forTypes: [.pdf]) == [.jpg, .png, .pdf, .smallerPDF, .txt])
        #expect(engine.formats(forTypes: [.jpeg, .heic]).contains(.combinedPDF))
        #expect(engine.formats(forTypes: [.data]).isEmpty)
        #expect(engine.formats(forTypes: []).isEmpty)
    }

    @Test func fileURLWheelsStillLeaveOutTheOwnFormat() throws {
        let formats = engine.formats(for: [try Fixture.image(.jpg)])
        #expect(!formats.contains(.jpg))
        #expect(formats.first == .png)
    }
}

/// Receive → convert → write to Downloads → delete the temp copies, with fake promise sources.
@Suite struct PromisedDropTests {
    let engine = ConversionEngine.shared

    @Test func promisedPhotoBecomesAJPGInDownloadsAndTheTempCopyIsDeleted() async throws {
        let (scratch, downloads) = try folders()
        let photo = try Fixture.image(.png, name: "IMG_0001")
        let drop = try PromisedDrop(source: FixtureSource(files: [photo]), scratchRoot: scratch)
        #expect(drop.folder.deletingLastPathComponent() == scratch)

        let counter = Counter()
        let result = await drop.run(to: .jpg, into: downloads, engine: engine) { await counter.set($0) }

        #expect(result.errors.isEmpty)
        #expect(result.outputs == [downloads.appendingPathComponent("IMG_0001.jpg")])
        #expect(try imageType(result.outputs[0]) == UTType.jpeg.identifier)
        #expect(await counter.value == 1)
        #expect(!FileManager.default.fileExists(atPath: drop.folder.path), "temp copies must be deleted")
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path).isEmpty)
        #expect(FileManager.default.fileExists(atPath: photo.path), "the source's own file is untouched")
    }

    @Test func takenNamesInDownloadsAreNeverOverwritten() async throws {
        let (scratch, downloads) = try folders()
        let existing = downloads.appendingPathComponent("IMG_0001.jpg")
        try Data("Jonas's own file".utf8).write(to: existing)

        let drop = try PromisedDrop(source: FixtureSource(files: [try Fixture.image(.png, name: "IMG_0001")]), scratchRoot: scratch)
        let result = await drop.run(to: .jpg, into: downloads, engine: engine)

        #expect(result.outputs.map(\.lastPathComponent) == ["IMG_0001 2.jpg"])
        #expect(try Data(contentsOf: existing) == Data("Jonas's own file".utf8))
    }

    @Test func fileAlreadyInTheWantedFormatIsMovedAsIs() async throws {
        let (scratch, downloads) = try folders()
        let photo = try Fixture.image(.jpg, name: "photo")
        try Data("older photo.jpg".utf8).write(to: downloads.appendingPathComponent("photo.jpg"))

        let drop = try PromisedDrop(source: FixtureSource(files: [photo]), scratchRoot: scratch)
        let result = await drop.run(to: .jpg, into: downloads, engine: engine)

        #expect(result.errors.isEmpty)
        #expect(result.outputs.map(\.lastPathComponent) == ["photo 2.jpg"])
        #expect(try Data(contentsOf: result.outputs[0]) == Data(contentsOf: photo), "not re-encoded")
        #expect(!FileManager.default.fileExists(atPath: drop.folder.path))
    }

    @Test func mailPDFAttachmentBecomesAFolderOfJPGPages() async throws {
        let (scratch, downloads) = try folders()
        let pdf = try Fixture.directory().appendingPathComponent("Invoice.pdf")
        try writePDF(pages: 2, to: pdf)

        let drop = try PromisedDrop(source: FixtureSource(files: [pdf]), scratchRoot: scratch)
        let result = await drop.run(to: .jpg, into: downloads, engine: engine)

        #expect(result.errors.isEmpty)
        #expect(result.outputs.map(\.lastPathComponent) == ["Invoice JPG"])
        let pages = try FileManager.default.contentsOfDirectory(atPath: result.outputs[0].path).sorted()
        #expect(pages == ["Invoice 1.jpg", "Invoice 2.jpg"])
        #expect(!FileManager.default.fileExists(atPath: drop.folder.path))
    }

    @Test func severalPromisedImagesCombineIntoOnePDF() async throws {
        let (scratch, downloads) = try folders()
        let dir = try Fixture.directory()
        let files = [try Fixture.image(.png, name: "a", in: dir), try Fixture.image(.jpg, name: "b", in: dir)]

        let drop = try PromisedDrop(source: FixtureSource(files: files), scratchRoot: scratch)
        let result = await drop.run(to: .combinedPDF, into: downloads, engine: engine)

        #expect(result.outputs.map(\.lastPathComponent) == ["Combined.pdf"])
        #expect(PDFDocument(url: result.outputs[0])?.pageCount == 2)
    }

    @Test func sourceErrorsAreReportedAndTheTempFolderIsDeleted() async throws {
        let (scratch, downloads) = try folders()
        let drop = try PromisedDrop(source: FixtureSource(files: [], failures: 1), scratchRoot: scratch)
        let result = await drop.run(to: .jpg, into: downloads, engine: engine)

        #expect(result.outputs.isEmpty)
        #expect(result.errors == ["Photos cancelled the export"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: downloads.path).isEmpty)
    }

    /// The real timer: the wait ends after the timeout passed in, not the 3 minutes the app waits.
    @Test(.timeLimit(.minutes(1))) func filesThatNeverArriveTimeOut() async throws {
        let (scratch, downloads) = try folders()
        let drop = try PromisedDrop(source: FixtureSource(files: [], unwritten: 1), scratchRoot: scratch)
        let clock = ContinuousClock()
        let start = clock.now
        let result = await drop.run(to: .jpg, into: downloads, engine: engine, deadline: .after(.milliseconds(200)))

        // Only a lower bound: a busy machine may resume the timer late, but never early.
        #expect(clock.now - start >= .milliseconds(200))
        #expect(result.outputs.isEmpty)
        #expect(result.errors == ["The dragged file didn't arrive in time"])
        #expect(!FileManager.default.fileExists(atPath: drop.folder.path))
    }

    @Test(.timeLimit(.minutes(1))) func partialDeliveryConvertsWhatArrived() async throws {
        let (scratch, downloads) = try folders()
        let (arrivals, arrived) = AsyncStream<Void>.makeStream()
        let source = FixtureSource(files: [try Fixture.image(.png, name: "arrived")], unwritten: 1,
                                   delivered: { arrived.finish() })
        let drop = try PromisedDrop(source: source, scratchRoot: scratch)
        // The deadline passes once the first file was delivered, not after a fixed time: a 2 s timeout raced the
        // delivery and lost on a busy machine. The unwritten file never arrives, so it is what the deadline cuts off.
        let result = await drop.run(to: .jpg, into: downloads, engine: engine,
                                    deadline: PromisedDrop.Deadline { for await _ in arrivals {} })

        #expect(result.outputs.map(\.lastPathComponent) == ["arrived.jpg"])
        #expect(result.errors == ["1 of 2 dragged files didn't arrive in time"])
        #expect(!FileManager.default.fileExists(atPath: drop.folder.path))
    }

    @Test func filesDeliveredDuringTheDropItselfAreNotMissed() async throws {
        let (scratch, downloads) = try folders()
        let source = FixtureSource(files: [try Fixture.image(.png, name: "sync")], synchronous: true)
        let drop = try PromisedDrop(source: source, scratchRoot: scratch)
        let result = await drop.run(to: .png, into: downloads, engine: engine, deadline: .after(.seconds(5)))
        #expect(result == BatchResult(outputs: [downloads.appendingPathComponent("sync.png")]))
    }

    @Test func tempFolderIsPrivateAndDiscardRemovesIt() throws {
        let (scratch, _) = try folders()
        let drop = try PromisedDrop(source: FixtureSource(files: [], unwritten: 1), scratchRoot: scratch)
        let permissions = try FileManager.default.attributesOfItem(atPath: drop.folder.path)[.posixPermissions] as? Int
        #expect(permissions == 0o700)
        drop.discard()
        #expect(!FileManager.default.fileExists(atPath: drop.folder.path))
    }

    @Test func convertAllCollectsOutputsAndErrors() async throws {
        let dir = try Fixture.directory()
        let good = try Fixture.image(.png, name: "good", in: dir)
        let broken = dir.appendingPathComponent("broken.png")
        try Data("not a png".utf8).write(to: broken)

        let result = await engine.convertAll([good, broken], to: .jpg)
        #expect(result.outputs == [dir.appendingPathComponent("good.jpg")])
        #expect(result.errors == ["Couldn't read broken.png"])
        #expect(await engine.convertAll([], to: .jpg) == BatchResult())
    }

    // MARK: fixtures

    func folders() throws -> (scratch: URL, downloads: URL) {
        let root = try Fixture.directory()
        let scratch = root.appendingPathComponent("tmp", isDirectory: true)
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        for dir in [scratch, downloads] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        return (scratch, downloads)
    }

    func imageType(_ url: URL) throws -> String? {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return CGImageSourceGetType(source) as String?
    }

    func writePDF(pages: Int, to url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 200, height: 120)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        for page in 0..<pages {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(red: page == 0 ? 1 : 0, green: 0.3, blue: 0.6, alpha: 1))
            context.fill(box.insetBy(dx: 20, dy: 20))
            context.endPDFPage()
        }
        context.closePDF()
    }
}

/// Stands in for Photos or Mail: writes copies of `files` into the drop folder, like a promise provider.
struct FixtureSource: FilePromiseSource {
    var files: [URL]
    /// Promised files that fail ("cancelled").
    var failures = 0
    /// Promised files that are never written.
    var unwritten = 0
    /// Deliver inside `receive`, before it returns (some sources do).
    var synchronous = false
    /// Called once everything that will arrive was delivered (`deliver` returned for each).
    var delivered: (@Sendable () -> Void)?

    var promisedCount: Int { files.count + failures + unwritten }

    struct Cancelled: LocalizedError {
        var errorDescription: String? { "Photos cancelled the export" }
    }

    func receive(into folder: URL, deliver: @escaping @Sendable (Result<URL, any Error>) -> Void) {
        let files = files, failures = failures, delivered = delivered
        let write: @Sendable () -> Void = {
            for _ in 0..<failures { deliver(.failure(Cancelled())) }
            for file in files {
                deliver(Result {
                    let copy = folder.appendingPathComponent(file.lastPathComponent)
                    try FileManager.default.copyItem(at: file, to: copy)
                    return copy
                })
            }
            delivered?()
        }
        guard !synchronous else { return write() }
        // A queue of its own, like the app's receivers. Not `DispatchQueue.global()`: while the parallel suite keeps
        // every core busy, that pool had no thread for it for ~2.6 s, which every promised-drop test waited out.
        DispatchQueue(label: "konvert-test.promise-source").asyncAfter(deadline: .now() + 0.05, execute: write)
    }
}

final class NamingDelegate: NSObject, NSFilePromiseProviderDelegate {
    let name: String
    init(name: String) { self.name = name }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { name }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping ((any Error)?) -> Void) {
        completionHandler(nil)
    }
}

actor Counter {
    var value = 0
    func set(_ value: Int) { self.value = value }
}
