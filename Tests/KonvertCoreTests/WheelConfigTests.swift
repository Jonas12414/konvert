import CoreGraphics
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import KonvertCore

/// A UserDefaults suite of its own per test, never Konvert's (`online.jonasjancke.konvert`) or the test runner's. The
/// suite name is a path in the test's temp folder, so its plist lands there and not in ~/Library/Preferences.
private final class ThrowawayDefaults {
    let name: String
    let defaults: UserDefaults

    init() throws {
        name = try Fixture.directory().appendingPathComponent("wheel-defaults").path
        defaults = try #require(UserDefaults(suiteName: name))
    }

    deinit {
        defaults.removePersistentDomain(forName: name)
    }
}

/// Settings → Wheel (T17t): order, hide and pin per kind and wheel, stored versioned; the wheel's inner ring; "Use my
/// most-used" from the history.
@Suite struct WheelConfigTests {
    @Test func orderHideAndPinsPersist() throws {
        let store = try ThrowawayDefaults()
        #expect(WheelConfig.load(from: store.defaults) == .essentials, "nothing stored: the wheels as they ship")
        var config = WheelConfig()
        config[.formats, .image] = WheelSlicePrefs(order: ["png", "jpg", "heic"], hidden: ["ico", "icns"])
        config[.tools, .pdf] = WheelSlicePrefs(order: ["split-pages", "compress"], pinned: ["split-pages"])
        config.save(to: store.defaults)

        let loaded = WheelConfig.load(from: store.defaults)
        #expect(loaded == config)
        #expect(loaded[.formats, .image].hidden == ["ico", "icns"])
        #expect(loaded[.tools, .pdf].pinned == ["split-pages"])
        #expect(loaded[.tools, .image] == WheelSlicePrefs(), "an untouched kind is the default")

        // Versioned JSON, sets sorted, untouched kinds left out.
        let data = try #require(store.defaults.data(forKey: WheelConfig.defaultsKey))
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(json.contains(#""version":1"#))
        #expect(json.contains(#""hidden":["icns","ico"]"#))
        #expect(!json.contains(#""video""#))

        // Back to the default: the kind disappears from what's stored.
        config[.formats, .image] = WheelSlicePrefs()
        config.save(to: store.defaults)
        #expect(WheelConfig.load(from: store.defaults).formats.isEmpty)
    }

    @Test func unreadableOrNewerStorageFallsBackSafely() throws {
        let store = try ThrowawayDefaults()
        store.defaults.set(Data("not json".utf8), forKey: WheelConfig.defaultsKey)
        #expect(WheelConfig.load(from: store.defaults) == .essentials)
        // A later version with a kind this one doesn't know: the known kinds still load.
        let later = #"{"version":7,"formats":{"image":{"hidden":["ico"]},"hologram":{"hidden":["x"]}},"tools":{}}"#
        store.defaults.set(Data(later.utf8), forKey: WheelConfig.defaultsKey)
        let loaded = WheelConfig.load(from: store.defaults)
        #expect(loaded[.formats, .image].hidden == ["ico"])
        #expect(loaded.formats.keys.sorted() == ["image"])
    }

    /// The wheels as they ship (2026-11-01): the everyday formats on, the long tail unticked, no kind left without its
    /// only way out; ticking a kind back to everything is stored and stays.
    @Test func theWheelsShipWithTheEverydayFormats() throws {
        for (kind, hidden) in WheelConfig.essentialsHidden {
            for id in hidden { #expect(Format.with(id: id)?.id == id, "\(kind): \(id) is a real format id") }
        }
        #expect(WheelConfig.essentials.tools.isEmpty, "every tool starts ticked")
        let filter = WheelFilter(config: .essentials)
        let engine = ConversionEngine.shared
        func wheel(_ ext: String) throws -> [String] {
            let type = try #require(UTType(filenameExtension: ext))
            return filter.visible(engine.formats(for: type) + engine.packFormats(forTypes: [type]), for: [type]).map(\.id)
        }
        let photo = try wheel("heic")
        for id in ["jpg", "png", "pdf", "zip"] { #expect(photo.contains(id), "a photo keeps \(id)") }
        for id in ["tiff", "bmp", "jp2", "ico", "icns", "gif", "7z", "tar.gz"] { #expect(!photo.contains(id), "a photo starts without \(id)") }
        #expect(try wheel("pdf").contains("jpg"))
        #expect(try wheel("srt").contains("vtt"), "subtitles keep their only conversion")
        #expect(try wheel("zip").contains("extract"))
        #expect(try wheel("docx").contains("pdf"))
        #expect(!(try wheel("docx")).contains("odt"))
        if MediaConverter.available {
            let video = try wheel("mov")
            #expect(video.contains("mp4") && video.contains("mp3"))
            #expect(!video.contains("webm") && !video.contains("mkv"))
            #expect(try wheel("wav").contains("mp3"))
        }

        // "Show all" on photos is stored; the other kinds keep the everyday set.
        let store = try ThrowawayDefaults()
        var config = WheelConfig.load(from: store.defaults)
        config[.formats, .image].hidden = []
        config.save(to: store.defaults)
        let loaded = WheelConfig.load(from: store.defaults)
        #expect(loaded[.formats, .image].hidden.isEmpty)
        #expect(loaded[.formats, .video] == WheelConfig.essentials[.formats, .video])
    }

    /// Before T17t only formats could be hidden, per `FormatKind` (PDFs were documents): taken over once.
    @Test func theOldHiddenFormatsSettingCarriesOver() throws {
        let store = try ThrowawayDefaults()
        store.defaults.set(["image": ["ico", "icns"], "document": ["rtf"], "nonsense": ["jpg"]],
                           forKey: WheelConfig.legacyHiddenFormatsKey)
        let migrated = WheelConfig.load(from: store.defaults)
        #expect(migrated[.formats, .image].hidden == ["ico", "icns"])
        #expect(migrated[.formats, .document].hidden == ["rtf"])
        #expect(migrated[.formats, .pdf].hidden == ["rtf"], "PDFs inherit what documents hid")
        #expect(migrated[.formats, .video] == WheelSlicePrefs())
        #expect(migrated.tools.isEmpty)
        // Once the new setting is saved it wins; the old key stays as it was.
        var changed = migrated
        changed[.formats, .image].setHidden(false, "ico")
        changed.save(to: store.defaults)
        #expect(WheelConfig.load(from: store.defaults)[.formats, .image].hidden == ["icns"])
        #expect(store.defaults.dictionary(forKey: WheelConfig.legacyHiddenFormatsKey) != nil)
    }

    /// A tool added in a later version shows up at the end of a reordered wheel, ticked; one the user hid stays hidden
    /// even after it was gone for a while.
    @Test func aNewToolAppearsAtTheEndUnhidden() {
        let prefs = WheelSlicePrefs(order: ["rotate-right", "compress", "read-qr"], hidden: ["read-qr"])
        #expect(prefs.arranged(["compress", "rotate-right", "read-qr"]) == ["rotate-right", "compress"])
        // "ocr-copy" is new and sits between the others in the registry: it goes last.
        #expect(prefs.arranged(["compress", "ocr-copy", "rotate-right", "read-qr"]) == ["rotate-right", "compress", "ocr-copy"])
        #expect(prefs.listed(["compress", "ocr-copy", "rotate-right", "read-qr"])
            == ["rotate-right", "compress", "read-qr", "ocr-copy"])
        // Read QR missing (not offered for this file), then back: still hidden.
        #expect(prefs.arranged(["compress", "rotate-right"]) == ["rotate-right", "compress"])
        #expect(!prefs.arranged(["read-qr", "compress"]).contains("read-qr"))
        // Never reordered: new tools keep their default place.
        let untouched = WheelSlicePrefs(hidden: ["read-qr"])
        #expect(untouched.arranged(["compress", "ocr-copy", "rotate-right", "read-qr"]) == ["compress", "ocr-copy", "rotate-right"])
    }

    @Test func pinsGoFirst() {
        let prefs = WheelSlicePrefs(order: ["a", "b", "c", "d"], hidden: ["c"], pinned: ["d", "c"])
        #expect(prefs.listed(["a", "b", "c", "d"]) == ["c", "d", "a", "b"])
        #expect(prefs.arranged(["a", "b", "c", "d"]) == ["d", "a", "b"])
    }

    /// Settings' list: drag a row, star a row. Pins stay on top; where a row lands decides its pin.
    @Test func dragAndStarInTheList() {
        let ids = ["a", "b", "c", "d", "e"]
        var prefs = WheelSlicePrefs()
        prefs.move(ids, from: [3], to: 0) // d to the top: no pins yet, so the border is the top
        #expect(prefs.listed(ids) == ["d", "a", "b", "c", "e"])
        #expect(prefs.pinned.isEmpty)

        prefs.setPinned(true, "c", in: ids)
        #expect(prefs.listed(ids) == ["c", "d", "a", "b", "e"])
        prefs.setPinned(true, "e", in: ids)
        #expect(prefs.listed(ids) == ["c", "e", "d", "a", "b"], "a new pin goes to the end of the pinned rows")
        // b dragged among the pinned rows: pinned.
        prefs.move(ids, from: [4], to: 1)
        #expect(prefs.listed(ids) == ["c", "b", "e", "d", "a"])
        #expect(prefs.pinned == ["c", "b", "e"])
        // c dragged below them: unpinned.
        prefs.move(ids, from: [0], to: 5)
        #expect(prefs.listed(ids) == ["b", "e", "d", "a", "c"])
        #expect(prefs.pinned == ["b", "e"])
        // e dragged to the border: stays pinned, last of them.
        prefs.move(ids, from: [1], to: 2)
        #expect(prefs.listed(ids) == ["b", "e", "d", "a", "c"])
        #expect(prefs.pinned == ["b", "e"])
        prefs.setPinned(false, "b", in: ids)
        #expect(prefs.listed(ids) == ["e", "b", "d", "a", "c"], "an unpinned row goes first after the pins")
        // An id not offered right now (ffmpeg missing) keeps its place in the stored order.
        var withGone = WheelSlicePrefs(order: ["x", "a", "b"])
        withGone.move(["a", "b"], from: [1], to: 0)
        #expect(withGone.order == ["b", "a", "x"])
    }

    /// `WheelLayout`: pinned slices are the inner ring (3 to 8, outside never more than 14); none pinned = six inside.
    @Test func pinnedSlicesMakeTheInnerRing() {
        #expect(WheelLayout(sliceCount: 14).rings.map(\.slices) == [0..<6, 6..<14])
        #expect(WheelLayout(sliceCount: 14, pinned: 4).rings.map(\.slices) == [0..<4, 4..<14])
        #expect(WheelLayout(sliceCount: 14, pinned: 8).rings.map(\.slices) == [0..<8, 8..<14])
        #expect(WheelLayout(sliceCount: 14, pinned: 12).rings.map(\.slices) == [0..<8, 8..<14], "at most 8 inside")
        #expect(WheelLayout(sliceCount: 14, pinned: 1).rings.map(\.slices) == [0..<3, 3..<14], "the next ones fill up to 3")
        #expect(WheelLayout(sliceCount: 20, pinned: 3).rings.map(\.slices) == [0..<6, 6..<20], "outside never more than 14")
        // One ring: pins only go first.
        #expect(WheelLayout(sliceCount: 9, pinned: 4).rings.map(\.slices) == [0..<9])
        // The inner ring's slices are where they're drawn.
        let layout = WheelLayout(sliceCount: 13, pinned: 4)
        for index in 0..<13 {
            #expect(layout.slice(at: layout.labelCenter(of: index)) == index, "slice \(index)")
        }
        #expect(layout.slice(at: clock(90, radius: 90)) == 1, "4 inside: 3 o'clock is the second")
    }

    /// The filter applies Settings after the type filter: hidden out, the kind's order, pins first and counted.
    @Test func theWheelFilterAppliesHideOrderAndPins() {
        var config = WheelConfig()
        config[.formats, .image] = WheelSlicePrefs(order: ["webp", "png"], hidden: ["gif"], pinned: ["png"])
        let filter = WheelFilter(config: config)
        let offered: [Format] = [.jpg, .png, .webp, .gif, .zip]
        let photo = filter.formats(offered, for: [.jpeg])
        #expect(photo.items == [.png, .webp, .jpg, .zip])
        #expect(photo.pinned == 1)
        // Videos have their own (default) wheel; PDFs too.
        #expect(filter.formats(offered, for: [.quickTimeMovie]).items == offered)
        #expect(filter.formats(offered, for: [.quickTimeMovie]).pinned == 0)
        // A mixed selection: hidden by any kind, default order, no pins.
        let mixed = filter.formats(offered, for: [.jpeg, .quickTimeMovie])
        #expect(mixed.items == [.jpg, .png, .webp, .zip])
        #expect(mixed.pinned == 0)
        // PDFs are a kind of their own now.
        #expect(WheelKind.of(.pdf) == .pdf)
        #expect(WheelKind.of(UTType(filenameExtension: "docx")!) == .document)
        #expect(WheelKind.of(.folder) == .archive)
        #expect(WheelKind.of(path: "/x/IMG_2041.HEIC") == .image)
        #expect(WheelKind.of(path: "/x/Some folder") == .archive)
    }

    /// The photo tools wheel: two rings since Rename…; six tools hidden (two since Slideshow…, T17x, which only a
    /// multi-selection gets; the three Fit for… slices since T17y) → one ring again. The registry (and so the
    /// CLI and folder rules) still has every tool.
    @Test func hidingTwoPhotoToolsGivesOneRing() {
        let registry = ToolRegistry.shared
        let photo = registry.sampleWheel(for: .image)
        #expect(photo.count == registry.tools.filter { $0.takesAnyFile || $0.applies(to: .image(.jpg)) }.count)
        #expect(photo.contains { $0.id == RenameTool.toolID })
        #expect(WheelLayout(sliceCount: photo.count).rings.count == 2)
        var config = WheelConfig()
        // T17y's Fit for WhatsApp / Mail / size… took the photo wheel to 16.
        let hidden = ["read-qr", "ocr-txt", SlideshowTool.toolID, "fit-whatsapp", "fit-mail", FitTool.customID]
        for id in hidden {
            #expect(photo.contains { $0.id == id })
            config[.tools, .image].setHidden(true, id)
        }
        let arranged = WheelFilter(config: config).tools(photo, for: [.jpeg])
        #expect(arranged.items.count == photo.count - hidden.count)
        #expect(arranged.items.count <= WheelLayout.maxSingleRing)
        #expect(WheelLayout(sliceCount: arranged.items.count, pinned: arranged.pinned).rings.count == 1)
        #expect(registry.tool(id: hidden[0]) != nil, "the registry (CLI, rules) keeps every tool")
        // The PDF's tools are another wheel: untouched.
        let pdf = registry.sampleWheel(for: .pdf)
        #expect(WheelFilter(config: config).tools(pdf, for: [.pdf]).items.map(\.id) == pdf.map(\.id))
    }

    @Test func settingsCatalogsPerKind() {
        let engine = ConversionEngine.shared
        let pdf = engine.catalog(for: WheelKind.pdf)
        #expect(pdf.contains(.jpg) && pdf.contains(.txt) && pdf.contains(.smallerPDF) && pdf.contains(.combinedPDF))
        let documents = engine.catalog(for: WheelKind.document)
        #expect(documents.contains(.pdf) && documents.contains(.docx) && !documents.contains(.smallerPDF))
        #expect(engine.catalog(for: WheelKind.archive) == [.extract, .zip, .sevenZip, .tarGz, .tarXz])
        let registry = ToolRegistry.shared
        let pdfTools = registry.catalog(for: .pdf).map(\.id)
        #expect(pdfTools.contains("split-pages") && pdfTools.contains("rename") && !pdfTools.contains("resize-50"))
        #expect(registry.catalog(for: .document).map(\.id) == ["rename"])
        #expect(registry.catalog(for: .image).map(\.id).contains("png-smaller"), "TIFF/BMP only, still listed")
        // Every sample wheel is a subset of its catalog, in the same order.
        for kind in WheelKind.allCases {
            let catalog = registry.catalog(for: kind).map(\.id)
            #expect(registry.sampleWheel(for: kind).map(\.id) == catalog.filter(registry.sampleWheel(for: kind).map(\.id).contains))
            let formats = Set(engine.catalog(for: kind))
            #expect(engine.sampleWheel(for: kind).allSatisfy(formats.contains), "\(kind)")
        }
    }

    // MARK: "Use my most-used"

    /// A history fixture: a batch of 40 photos to JPG counts once; folder-rule and cancelled runs don't count.
    static func fixtureHistory() -> [HistoryEntry] {
        func run(_ action: HistoryEntry.Action, _ inputs: [String], result: HistoryEntry.Result = .ok,
                 rule: UUID? = nil) -> [HistoryEntry] {
            let batch = UUID()
            return inputs.map { HistoryEntry(batch: batch, action: action, inputs: [$0], result: result, rule: rule) }
        }
        let photos = (1...40).map { "/Users/you/Pictures/IMG_\($0).HEIC" }
        let tool = { (id: String) in HistoryEntry.Action(kind: .tool, id: id, name: id) }
        var entries = run(.format(.jpg), photos)
        for _ in 0..<3 { entries += run(tool("compress"), ["/x/a.jpg"]) }
        for _ in 0..<2 { entries += run(tool("strip-metadata"), ["/x/b.png", "/x/c.png"]) }
        entries += run(tool("ocr-copy"), ["/x/scan.jpg"], result: .failed)
        entries += run(tool("rotate-right"), ["/x/d.jpg"], result: .cancelled)
        for _ in 0..<5 { entries += run(tool("read-qr"), ["/x/e.jpg"], rule: UUID()) }
        for _ in 0..<4 { entries += run(tool("split-pages"), ["/x/Vertrag.pdf"]) }
        entries += run(tool("rename"), ["/x/Folder"])
        entries += run(.format(.png), ["/x/f.heic"])
        entries += run(.format(.png), ["/x/g.heic"])
        return entries
    }

    @Test func usageCountsPicksPerKind() {
        let usage = WheelUsage(Self.fixtureHistory())
        #expect(usage.uses(.formats, .image) == ["jpg": 1, "png": 2])
        #expect(usage.uses(.tools, .image) == ["compress": 3, "strip-metadata": 2, "ocr-copy": 1])
        #expect(usage.uses(.tools, .pdf) == ["split-pages": 4])
        #expect(usage.uses(.tools, .archive) == ["rename": 1])
        #expect(usage.uses(.tools, .video).isEmpty)
    }

    @Test func mostUsedFirstAndPinnedOnTwoRings() {
        let usage = WheelUsage(Self.fixtureHistory()).uses(.tools, .image)
        let ids = ["compress", "resize-50", "rotate-right", "strip-metadata", "read-qr", "ocr-copy", "ocr-txt",
                   "ocr-pdf", "trim", "png-smaller", "rename"]
        let prefs = WheelSlicePrefs(hidden: ["ocr-txt"])
        // Two rings (11 slices): the used ones first, busiest first, and pinned (up to six).
        let two = prefs.usingMostUsed(usage, ids: ids, sliceCount: 11)
        #expect(Array(two.listed(ids).prefix(3)) == ["compress", "strip-metadata", "ocr-copy"])
        #expect(two.pinned == ["compress", "strip-metadata", "ocr-copy"])
        #expect(two.listed(ids).dropFirst(3).elementsEqual(ids.filter { !two.pinned.contains($0) }), "the rest keep their order")
        #expect(two.hidden == ["ocr-txt"])
        #expect(WheelLayout(sliceCount: ids.count, pinned: two.pinned.count).rings.map(\.slices.count) == [3, 8])
        // One ring: the order is enough, no pins.
        let one = prefs.usingMostUsed(usage, ids: ids, sliceCount: 10)
        #expect(Array(one.listed(ids).prefix(3)) == ["compress", "strip-metadata", "ocr-copy"])
        #expect(one.pinned.isEmpty)
        // A hidden slice that was used doesn't come back or count.
        let hiddenUsed = WheelSlicePrefs(hidden: ["compress"]).usingMostUsed(usage, ids: ids, sliceCount: 11)
        #expect(hiddenUsed.pinned == ["strip-metadata", "ocr-copy"])
        #expect(hiddenUsed.hidden == ["compress"])
        // Ties keep the current order; more than six used: six pinned.
        let many = Dictionary(uniqueKeysWithValues: ids.map { ($0, 1) })
        let tied = WheelSlicePrefs().usingMostUsed(many, ids: ids, sliceCount: 11)
        #expect(tied.listed(ids) == ids)
        #expect(tied.pinned == Set(ids.prefix(6)))
        // Nothing used on this wheel yet: unchanged.
        #expect(prefs.usingMostUsed([:], ids: ids, sliceCount: 11) == prefs)
        #expect(prefs.usingMostUsed(["video-only": 9], ids: ids, sliceCount: 11) == prefs)
    }
}
