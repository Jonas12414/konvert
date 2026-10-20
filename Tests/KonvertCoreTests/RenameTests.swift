import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import KonvertCore

/// T17s Rename…: template tokens, find & replace, case, validation, conflicts, the renames on disk (chains, swaps,
/// case-only, cross-folder, rollback), one history entry and its Undo, capture dates from generated EXIF/PDF fixtures.
/// Serialized (CLAUDE.md): it renames files on disk; nothing here encodes media.
@Suite(.serialized)
struct RenameTests {
    let utc = TimeZone(identifier: "UTC")!
    /// 2026-10-12 18:41:07 UTC.
    let lisbonEvening = Date(timeIntervalSince1970: 1_791_830_467)

    func item(_ name: String, in folder: String = "/tmp/rename-fixture", date: Date? = nil,
              isFolder: Bool = false, isPackage: Bool = false) -> RenameItem {
        RenameItem(url: URL(fileURLWithPath: folder).appendingPathComponent(name), isFolder: isFolder, isPackage: isPackage,
                   date: date ?? lisbonEvening, dateSource: .exif)
    }

    func names(_ plan: RenamePlan) -> [String] { plan.rows.map(\.newName) }

    func plan(_ items: [RenameItem], _ spec: RenameSpec, locale: String = "en_US_POSIX",
              existing: Set<String> = []) -> RenamePlan {
        RenamePlan.make(items, spec: spec, locale: Locale(identifier: locale), timeZone: utc,
                        exists: { existing.contains($0.path) })
    }

    @discardableResult
    func file(_ name: String, in dir: URL, _ text: String = "x") throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    func listing(_ dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
    }

    // MARK: template

    @Test func tokensParseAndPad() throws {
        let template = try RenameTemplate("{date:yyyy-MM-dd} Lisbon {n:2} ({name}.{ext} in {folder}) {{x}}")
        #expect(template.usesCounter && template.usesDate)
        #expect(template.parts.contains(.counter(width: 2)) && template.parts.contains(.date("yyyy-MM-dd")))
        let values = RenameTemplate.Values(name: "IMG_2041", ext: "HEIC", folder: "Holiday", counter: 7, date: lisbonEvening)
        let formatters = RenameTemplate.Formatters(locale: Locale(identifier: "en_US_POSIX"), timeZone: utc)
        #expect(template.render(values, formatters: formatters) == "2026-10-12 Lisbon 07 (IMG_2041.HEIC in Holiday) {x}")

        #expect(try RenameTemplate("{n:3}").render(values, formatters: formatters) == "007")
        #expect(try RenameTemplate("{N}").render(values, formatters: formatters) == "7")
        var big = values
        big.counter = 1234
        #expect(try RenameTemplate("{n:2}").render(big, formatters: formatters) == "1234")
        #expect(try RenameTemplate("{date}_{time}").render(values, formatters: formatters) == "2026-10-12_18.41.07")
        #expect(try RenameTemplate("plain").usesCounter == false)

        #expect(throws: RenameTemplate.ParseError.unknownToken("bogus")) { try RenameTemplate("{bogus}") }
        #expect(throws: RenameTemplate.ParseError.unclosed) { try RenameTemplate("a {n") }
        #expect(throws: RenameTemplate.ParseError.strayBrace) { try RenameTemplate("a } b") }
        #expect(throws: RenameTemplate.ParseError.badCounter("x")) { try RenameTemplate("{n:x}") }
        #expect(throws: RenameTemplate.ParseError.badCounter("0")) { try RenameTemplate("{n:0}") }
        #expect(throws: RenameTemplate.ParseError.emptyFormat("date")) { try RenameTemplate("{date:}") }
        #expect(throws: RenameTemplate.ParseError.unknownToken("name:x")) { try RenameTemplate("{name:x}") }
    }

    @Test func datesFollowTheLocaleButStayGregorian() throws {
        let values = RenameTemplate.Values(name: "a", ext: "jpg", folder: "f", counter: 1, date: lisbonEvening)
        let template = try RenameTemplate("{date:d. MMMM yyyy} {date:EEE}")
        func render(_ locale: String) -> String {
            template.render(values, formatters: RenameTemplate.Formatters(locale: Locale(identifier: locale), timeZone: utc))
        }
        #expect(render("de_DE") == "12. Oktober 2026 Mo.")
        #expect(render("en_US") == "12. October 2026 Mon")
        // Thai uses the Buddhist calendar (2569) by default: a file name wants the Gregorian year.
        #expect(try RenameTemplate("{date}").render(values, formatters: .init(locale: Locale(identifier: "th_TH"), timeZone: utc))
            == "2026-10-12")
        // The time zone decides the wall clock.
        let lisbon = RenameTemplate.Formatters(locale: Locale(identifier: "en_US_POSIX"), timeZone: TimeZone(identifier: "Europe/Lisbon")!)
        #expect(try RenameTemplate("{time:HHmm}").render(values, formatters: lisbon) == "1941")
    }

    @Test func templateModeCountsInSortOrder() {
        let early = Date(timeIntervalSince1970: 1_791_800_000)
        let late = Date(timeIntervalSince1970: 1_791_900_000)
        let items = [item("IMG 10.jpg", date: early), item("IMG 2.jpg", date: late), item("IMG 1.jpg", date: late)]
        // Name: Finder's order (2 before 10).
        #expect(names(plan(items, .template("Lisbon {n:2}"))) == ["Lisbon 01.jpg", "Lisbon 02.jpg", "Lisbon 03.jpg"])
        #expect(plan(items, .template("Lisbon {n:2}")).rows.map(\.oldName) == ["IMG 1.jpg", "IMG 2.jpg", "IMG 10.jpg"])
        // Date, then name for equal dates.
        #expect(plan(items, .template("{n}", sort: .date)).rows.map(\.oldName) == ["IMG 10.jpg", "IMG 1.jpg", "IMG 2.jpg"])
        // As selected, from another start.
        #expect(names(plan(items, .template("{name} {n:3}", start: 0, sort: .selection)))
            == ["IMG 10 000.jpg", "IMG 2 001.jpg", "IMG 1 002.jpg"])
        // A bad template renames nothing and says why.
        let bad = plan(items, .template("{date"))
        #expect(bad.error == "A “{” isn't closed" && !bad.canRename && bad.rows.allSatisfy { !$0.isChange })
    }

    // MARK: find & replace, case

    @Test func findAndReplacePlainAndRegex() {
        let items = [item("IMG_2041.HEIC"), item("img_2042 copy.HEIC")]
        #expect(names(plan(items, .replace("IMG_", with: "Lisbon "))) == ["Lisbon 2041.HEIC", "Lisbon 2042 copy.HEIC"])
        #expect(names(plan(items, .replace("IMG_", with: "Lisbon ", caseSensitive: true))) == ["Lisbon 2041.HEIC", "img_2042 copy.HEIC"])
        #expect(names(plan(items, .replace(#"^img_(\d+)( copy)?$"#, with: "Photo $1", regex: true)))
            == ["Photo 2041.HEIC", "Photo 2042.HEIC"])
        // Only the base name: the extension is never matched.
        #expect(names(plan([item("heic.heic")], .replace("heic", with: "x"))) == ["x.heic"])
        let broken = plan(items, .replace("([", with: "", regex: true))
        #expect(broken.error != nil && !broken.canRename)
        // Nothing to find: nothing changes.
        #expect(plan(items, .replace("", with: "x")).changes == 0)
    }

    @Test func caseModes() {
        let items = [item("my_HOLIDAY  photo-é.JPG")]
        let german = Locale(identifier: "de_DE")
        func name(_ spec: RenameSpec) -> String { RenamePlan.make(items, spec: spec, locale: german, exists: { _ in false }).rows[0].newName }
        #expect(name(.changeCase(.lower)) == "my_holiday  photo-é.JPG")
        #expect(name(.changeCase(.upper)) == "MY_HOLIDAY  PHOTO-É.JPG")
        #expect(name(.changeCase(.title, trimSpaces: true, underscoresToSpaces: true)) == "My Holiday Photo-É.JPG")
        #expect(name(.changeCase(.sentence, underscoresToSpaces: true)) == "My holiday  photo-é.JPG")
        #expect(name(.changeCase(.unchanged, trimSpaces: true)) == "my_HOLIDAY photo-é.JPG")
        #expect(RenameText.changeCase("  2nd take ", .title, trimSpaces: true, underscoresToSpaces: false) == "2nd Take")
    }

    @Test func extensionHandling() {
        let items = [item("A.JPEG"), item("Notes.rtfd", isPackage: true), item("Trip 1.5", isFolder: true), item("README")]
        #expect(names(plan(items, .template("{name}"))) == ["A.JPEG", "Notes.rtfd", "README", "Trip 1.5"])
        var spec = RenameSpec.template("{name}", sort: .selection)
        spec.fileExtension = .lowercase
        #expect(names(plan(items, spec)) == ["A.jpeg", "Notes.rtfd", "Trip 1.5", "README"])
        spec.fileExtension = .change(".jpg")
        // A package keeps its extension, a folder has none to change, a file without one gets it.
        #expect(names(plan(items, spec)) == ["A.jpg", "Notes.rtfd", "Trip 1.5", "README.jpg"])
        spec.fileExtension = .change("j/pg")
        #expect(plan(items, spec).error == "An extension is one word, e.g. jpg")
    }

    // MARK: validation, conflicts

    @Test func invalidNamesAreRejected() {
        func problem(_ template: String, for name: String = "photo.jpg") -> RenameRow.Problem? {
            plan([item(name)], .template(template)).rows[0].problem
        }
        #expect(problem("a/b") == .invalid("contains “/”"))
        #expect(problem("12:30") == .invalid("contains “:”"))
        #expect(problem("{time:HH:mm}") == .invalid("contains “:”"))
        #expect(problem(String(repeating: "a", count: 251)) == nil) // 251 + ".jpg" = 255 bytes: fine
        #expect(problem(String(repeating: "a", count: 252)) == .invalid("longer than 255 bytes"))
        // Bytes, not characters: "ä" is two in UTF-8.
        #expect(problem(String(repeating: "ä", count: 125)) == nil) // 250 + 4
        #expect(problem(String(repeating: "ä", count: 126)) == .invalid("longer than 255 bytes")) // 252 + 4
        #expect(problem(".hidden") == .invalid("a leading “.” would hide it"))
        #expect(problem(".env2", for: ".env") == nil)
        #expect(plan([item("photo.jpg")], .replace("photo", with: "")).rows[0].problem == .invalid("empty name"))
        #expect(plan([item("photo.jpg")], .template("")).error == "Type a template, e.g. {date} {n:2}")
        #expect(plan([item("x", isFolder: true)], .template("..")).rows[0].problem == .invalid("“..” isn't a name"))
        #expect(plan([item("photo.jpg")], .replace("photo", with: "a\nb")).rows[0].problem == .invalid("contains a control character"))
        #expect(!plan([item("photo.jpg")], .template("a/b")).canRename)
    }

    @Test func conflictsBlockUntilNumbered() {
        let folder = "/tmp/rename-fixture"
        let items = [item("a.jpg"), item("b.jpg"), item("c.jpg")]
        // "Trip.jpg" exists and isn't part of the batch.
        let taken = plan(items, .template("Trip", sort: .selection), existing: ["\(folder)/Trip.jpg"])
        #expect(taken.rows.map(\.problem) == Array(repeating: .conflict("already exists"), count: 3))
        #expect(taken.conflicts == 3 && !taken.canRename)
        // Finder's " 2": the first free numbers, around the taken one.
        var spec = RenameSpec.template("Trip", sort: .selection)
        spec.numberConflicts = true
        let numbered = plan(items, spec, existing: ["\(folder)/Trip.jpg", "\(folder)/Trip 3.jpg"])
        #expect(names(numbered) == ["Trip 2.jpg", "Trip 4.jpg", "Trip 5.jpg"])
        #expect(numbered.rows.allSatisfy(\.numbered) && numbered.canRename)

        // A name held by a file of the batch that moves away is free: a chain, a swap, a case-only change.
        let chain = plan([item("1.jpg"), item("2.jpg")], .template("{n}", start: 2), existing: ["\(folder)/1.jpg", "\(folder)/2.jpg"])
        #expect(names(chain) == ["2.jpg", "3.jpg"] && chain.canRename)
        let swap = plan([item("2.jpg"), item("1.jpg")], .template("{n}", sort: .selection),
                        existing: ["\(folder)/1.jpg", "\(folder)/2.jpg"])
        #expect(names(swap) == ["1.jpg", "2.jpg"] && swap.canRename)
        let caseOnly = plan([item("IMG.JPG")], .changeCase(.lower), existing: ["\(folder)/IMG.JPG", "\(folder)/img.jpg"])
        var lower = RenameSpec.changeCase(.lower)
        lower.fileExtension = .lowercase
        let caseOnlyExt = plan([item("IMG.JPG")], lower, existing: ["\(folder)/IMG.JPG", "\(folder)/img.jpg"])
        #expect(names(caseOnly) == ["img.JPG"] && caseOnly.canRename)
        #expect(names(caseOnlyExt) == ["img.jpg"] && caseOnlyExt.canRename)
        // An unchanged file keeps its name; another can't take it.
        let keep = plan([item("Trip.jpg"), item("x.jpg")], .template("Trip", sort: .selection))
        #expect(keep.rows[0].problem == nil && !keep.rows[0].isChange && keep.rows[1].problem == .conflict("another file gets this name"))
        // Same new name in two folders: no conflict, each stays in its folder.
        let cross = plan([item("a.jpg", in: "/tmp/one"), item("a.jpg", in: "/tmp/two")], .template("Trip"))
        #expect(cross.canRename && cross.moves.map(\.to.path).sorted() == ["/tmp/one/Trip.jpg", "/tmp/two/Trip.jpg"])
        // APFS ignores case: "trip.JPG" next to "Trip.jpg" is taken.
        #expect(plan([item("x.jpg")], .template("trip"), existing: ["\(folder)/trip.jpg"]).conflicts == 1)
    }

    // MARK: on disk

    @Test func renamesOnDiskAndUndoRenamesBack() async throws {
        let dir = try Fixture.directory()
        let urls = try ["IMG_2041.HEIC", "IMG_2042.HEIC", "IMG_2043.HEIC"].map { try file($0, in: dir, $0) }
        let items = await RenameItem.load(urls, dates: false)
        let plan = RenamePlan.make(items, spec: .template("Lisbon {n:2}"), timeZone: utc)
        #expect(plan.canRename && plan.moves.count == 3)
        let outcome = RenameBatch.apply(plan.moves)
        #expect(outcome.error == nil && outcome.done.count == 3)
        #expect(try listing(dir) == ["Lisbon 01.HEIC", "Lisbon 02.HEIC", "Lisbon 03.HEIC"])
        #expect(try String(contentsOf: dir.appendingPathComponent("Lisbon 02.HEIC"), encoding: .utf8) == "IMG_2042.HEIC")
        #expect(outcome.toast == "Renamed 3 files")

        // One history entry for the batch, through the log and back.
        // Whole seconds: the log stores ISO 8601.
        let entry = RenameBatch.entry(plan.moves, outcome: outcome, time: Date(timeIntervalSince1970: 1_760_950_000))
        #expect(entry.renamed.count == 3 && entry.outputs.isEmpty && entry.isUndoable && entry.action.id == "rename")
        let log = HistoryLog(file: try Fixture.directory().appendingPathComponent("history.jsonl"))
        let logged = try await log.append([entry])
        #expect(logged == [entry])
        let run = try #require(HistoryRun.runs(await log.load()).first)
        #expect(run.title == "Rename: 3 files" && run.canUndo)
        #expect(run.revealCandidates.map(\.lastPathComponent) == ["Lisbon 01.HEIC", "Lisbon 02.HEIC", "Lisbon 03.HEIC"])

        let trash = try FolderTrash()
        let report = await HistoryUndo.undo(run.entries, trash: trash)
        #expect(report.renamedBack.count == 3 && report.isClean && report.undone == [entry.id])
        #expect(report.toast == "Renamed 3 files back")
        #expect(try listing(dir) == ["IMG_2041.HEIC", "IMG_2042.HEIC", "IMG_2043.HEIC"])
        #expect(try listing(trash.folder).isEmpty) // Undo of a rename never touches the Trash
        let marked = try await log.markUndone(report.undone)
        #expect(await HistoryUndo.undo(marked, trash: trash).alreadyUndone)
    }

    @Test func undoLeavesChangedFilesAndTakenNamesAlone() async throws {
        let dir = try Fixture.directory()
        let a = try file("a.txt", in: dir, "a")
        let b = try file("b.txt", in: dir, "b")
        let moves = [RenameMove(from: a, to: dir.appendingPathComponent("A1.txt")),
                     RenameMove(from: b, to: dir.appendingPathComponent("B1.txt"))]
        let outcome = RenameBatch.apply(moves)
        let entry = RenameBatch.entry(moves, outcome: outcome)
        // A1 was edited since; "b.txt" is a new file now.
        try Data("edited, longer".utf8).write(to: dir.appendingPathComponent("A1.txt"))
        try file("b.txt", in: dir, "new")
        let report = await HistoryUndo.undo([entry], trash: try FolderTrash())
        #expect(report.renamedBack.isEmpty)
        #expect(Set(report.skipped.map(\.name)) == ["A1.txt", "B1.txt"])
        #expect(report.skipped.first { $0.name == "B1.txt" }?.reason == "not renamed back: “b.txt” is taken")
        #expect(try listing(dir) == ["A1.txt", "B1.txt", "b.txt"])
    }

    @Test func chainsSwapsAndCaseOnlyOnDisk() async throws {
        let dir = try Fixture.directory()
        let one = try file("1.txt", in: dir, "one")
        let two = try file("2.txt", in: dir, "two")
        // Swap: 2 → 1, 1 → 2.
        let swap = RenamePlan.make(await RenameItem.load([two, one], dates: false), spec: .template("{n}", sort: .selection))
        #expect(swap.canRename)
        let swapped = RenameBatch.apply(swap.moves)
        #expect(swapped.error == nil)
        #expect(try String(contentsOf: one, encoding: .utf8) == "two" && String(contentsOf: two, encoding: .utf8) == "one")
        #expect(try listing(dir) == ["1.txt", "2.txt"]) // no temporary name left behind
        // Undo swaps back.
        let report = await HistoryUndo.undo([RenameBatch.entry(swap.moves, outcome: swapped)], trash: try FolderTrash())
        #expect(report.renamedBack.count == 2 && report.isClean)
        #expect(try String(contentsOf: one, encoding: .utf8) == "one")
        // Case only.
        let upper = try file("IMG.JPG", in: dir)
        var lower = RenameSpec.changeCase(.lower)
        lower.fileExtension = .lowercase
        let caseOnly = RenamePlan.make(await RenameItem.load([upper], dates: false), spec: lower)
        #expect(caseOnly.canRename)
        #expect(RenameBatch.apply(caseOnly.moves).error == nil)
        #expect(try listing(dir).contains("img.jpg"))
    }

    @Test func crossFolderBatchStaysInItsFolders() async throws {
        let root = try Fixture.directory()
        let one = root.appendingPathComponent("Porto", isDirectory: true)
        let two = root.appendingPathComponent("Lisbon", isDirectory: true)
        try FileManager.default.createDirectory(at: one, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: two, withIntermediateDirectories: true)
        let files = [try file("a.txt", in: one), try file("b.txt", in: two), try file("c.txt", in: one)]
        let plan = RenamePlan.make(await RenameItem.load(files, dates: false),
                                   spec: .template("{folder} {n:2}", sort: .selection))
        #expect(plan.canRename)
        #expect(RenameBatch.apply(plan.moves).error == nil)
        // The counter runs over the whole batch.
        #expect(try listing(one) == ["Porto 01.txt", "Porto 03.txt"])
        #expect(try listing(two) == ["Lisbon 02.txt"])
    }

    @Test func aFailedBatchIsRolledBack() throws {
        let dir = try Fixture.directory()
        let a = try file("a.txt", in: dir)
        let missing = dir.appendingPathComponent("gone.txt")
        let outcome = RenameBatch.apply([RenameMove(from: a, to: dir.appendingPathComponent("A.txt")),
                                         RenameMove(from: missing, to: dir.appendingPathComponent("G.txt"))])
        #expect(outcome.error?.hasPrefix("Nothing renamed") == true && outcome.done.isEmpty)
        #expect(try listing(dir) == ["a.txt"])
        // A name taken since the preview: nothing at all is renamed, nothing overwritten.
        let b = try file("b.txt", in: dir, "b")
        try file("B1.txt", in: dir, "someone else's")
        let late = RenameBatch.apply([RenameMove(from: a, to: dir.appendingPathComponent("A1.txt")),
                                      RenameMove(from: b, to: dir.appendingPathComponent("B1.txt"))])
        #expect(late.error == "Nothing renamed: “B1.txt” is taken now" && late.done.isEmpty)
        #expect(try listing(dir) == ["B1.txt", "a.txt", "b.txt"])
        #expect(try String(contentsOf: dir.appendingPathComponent("B1.txt"), encoding: .utf8) == "someone else's")
    }

    // MARK: capture dates

    /// A JPEG with EXIF DateTimeOriginal, written with ImageIO.
    static func exifJPEG(_ name: String, taken: String, in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let context = try #require(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let properties: [CFString: Any] = [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: taken]]
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), properties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    /// A one-page PDF with this /CreationDate in its info dictionary, xref and all.
    static func pdf(_ name: String, created: String, in dir: URL) throws -> URL {
        let objects = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
                       "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] >>", "<< /CreationDate (\(created)) >>"]
        var text = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(text.utf8.count)
            text += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = text.utf8.count
        text += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { text += String(format: "%010d 00000 n \n", offset) }
        text += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R /Info 4 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        let url = dir.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func capturedDatesComeFromEXIFThenPDFThenTheFile() async throws {
        let dir = try Fixture.directory()
        let later = try Self.exifJPEG("A later.jpg", taken: "2026:10:12 18:41:07", in: dir)
        let earlier = try Self.exifJPEG("B earlier.jpg", taken: "2026:10:11 09:05:00", in: dir)
        let noDate = try Fixture.image(.png, name: "C plain", in: dir)

        let exif = try #require(CaptureDate.exif(later, timeZone: utc))
        #expect(exif == lisbonEvening)
        #expect(await CaptureDate.of(later).source == .exif)
        #expect(await CaptureDate.of(noDate).source == .file)

        // PDFKit and CGPDFContext stamp "now" on write: a scan from 2023 is written by hand.
        let pdfURL = try Self.pdf("D scan.pdf", created: "D:20231114221320Z", in: dir)
        let pdf = await CaptureDate.of(pdfURL)
        #expect(pdf.source == .pdf && pdf.date == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(PDFDocument(url: pdfURL)?.pageCount == 1)

        // Sorted by date taken, named by it: the local wall clock the camera wrote.
        let items = await RenameItem.load([later, earlier])
        let plan = RenamePlan.make(items, spec: .template("{date} {time:HHmm} {n}", sort: .date),
                                   locale: Locale(identifier: "en_US_POSIX"))
        #expect(names(plan) == ["2026-10-11 0905 1.jpg", "2026-10-12 1841 2.jpg"])
        #expect(plan.rows.allSatisfy { $0.item.dateSource == .exif })
    }

    // MARK: folder rules

    @Test func renameRuleTakesTheNextFreeNumberAndNeverLoops() async throws {
        let dir = try Fixture.directory()
        // Three scans from 2023-11-14 and one renamed earlier.
        let scans = try ["scan_b.pdf", "scan_a.pdf", "scan_c.pdf"].map { try Self.pdf($0, created: "D:20231114221320Z", in: dir) }
        try file("Scan 2023-11-14 01.pdf", in: dir)
        let rule = FolderRule(folder: dir, filter: RuleFilter(namePattern: "scan*"), action: RuleActions.rename,
                              output: .subfolder("ignored"), original: .trash, renameTemplate: "Scan {date} {n:2}")
        #expect(rule.problem() == nil && rule.renames)
        #expect(rule.title == "scan* → Rename “Scan {date} {n:2}”" && !rule.detail.contains("ignored"))
        let trash = try FolderTrash()
        let run = await RuleRunner.run(rule, on: scans, trash: trash)
        #expect(run.result.errors.isEmpty && run.result.outputs.count == 3)
        #expect(try listing(dir) == ["Scan 2023-11-14 01.pdf", "Scan 2023-11-14 02.pdf", "Scan 2023-11-14 03.pdf",
                                     "Scan 2023-11-14 04.pdf"])
        // Same date: by name. The originals stay (renamed, never trashed); no subfolder.
        #expect(run.result.outputs.map(\.lastPathComponent).first == "Scan 2023-11-14 02.pdf")
        #expect(try listing(trash.folder).isEmpty)
        #expect(run.toast == "Renamed 3 PDFs in \(dir.lastPathComponent)")
        #expect(run.entries.count == 1 && run.entries[0].renamed.count == 3 && run.entries[0].rule == rule.id)

        // The renamed files still match "scan*", but they're Konvert's now: no second run (from the run or the history).
        var loopGuard = LoopGuard()
        loopGuard.remember(run.entries)
        let matcher = RuleMatcher()
        for output in run.result.outputs {
            #expect(matcher.skipReason(output, for: rule, loopGuard: loopGuard, includingOld: true) == .madeByKonvert)
        }
        #expect(matcher.existingFiles(for: rule, loopGuard: loopGuard).files.map(\.lastPathComponent) == ["Scan 2023-11-14 01.pdf"])
        // A rename from the window doesn't make a file Konvert's.
        var manual = run.entries[0]
        manual.rule = nil
        var windowGuard = LoopGuard()
        windowGuard.remember([manual])
        #expect(!windowGuard.isKonvertOutput(run.result.outputs[0]))

        // Undo renames them back.
        let report = await HistoryUndo.undo(run.entries, trash: trash)
        #expect(report.renamedBack.count == 3)
        #expect(try listing(dir) == ["Scan 2023-11-14 01.pdf", "scan_a.pdf", "scan_b.pdf", "scan_c.pdf"])

        // Without {n}: Finder's " 2". A rule without a template can't be saved; neither can a bad one.
        let plain = FolderRule(folder: dir, action: RuleActions.rename, renameTemplate: "Scan {date}")
        let again = await RuleRunner.run(plain, on: [dir.appendingPathComponent("scan_a.pdf"), dir.appendingPathComponent("scan_b.pdf")],
                                         trash: trash)
        #expect(again.result.outputs.map(\.lastPathComponent) == ["Scan 2023-11-14.pdf", "Scan 2023-11-14 2.pdf"])
        #expect(FolderRule(folder: dir, action: RuleActions.rename).problem() == "Type a rename template, e.g. Scan {date} {n:2}")
        #expect(FolderRule(folder: dir, action: RuleActions.rename, renameTemplate: "{bad}").problem()?.hasPrefix("Unknown token") == true)
        // Stored and read back with the template.
        let decoded = try JSONDecoder().decode(FolderRule.self, from: JSONEncoder().encode(rule))
        #expect(decoded == rule && decoded.renameTemplate == "Scan {date} {n:2}")
    }

    /// `KONVERT_RENAME_SAMPLES=<dir> Scripts/test.sh --filter writesRenameSamplesWhenAsked`: generated files to run
    /// `konvert-cli rename … --dry-run` on: holiday photos with EXIF dates (out of order), scans with PDF creation dates,
    /// messy names, a second folder and a name that's already taken.
    @Test func writesRenameSamplesWhenAsked() throws {
        guard let folder = ProcessInfo.processInfo.environment["KONVERT_RENAME_SAMPLES"] else { return }
        let root = URL(fileURLWithPath: folder, isDirectory: true)
        let trip = root.appendingPathComponent("Lisbon trip", isDirectory: true)
        let porto = root.appendingPathComponent("Porto", isDirectory: true)
        let scans = root.appendingPathComponent("Scans", isDirectory: true)
        for dir in [trip, porto, scans] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        for (name, taken) in [("IMG_2043.JPG", "2026:10:12 19:02:44"), ("IMG_2041.JPG", "2026:10:11 09:05:00"),
                              ("IMG_2042.JPG", "2026:10:12 18:41:07"), ("IMG_2044.jpeg", "2026:10:13 11:20:31")] {
            _ = try Self.exifJPEG(name, taken: taken, in: trip)
        }
        _ = try Self.exifJPEG("IMG_3001.JPG", taken: "2026:10:14 16:10:00", in: porto)
        _ = try Self.exifJPEG("2026-10-12 Lisbon 02.jpg", taken: "2026:10:12 08:00:00", in: trip)
        _ = try Self.pdf("scan_0001.pdf", created: "D:20261002091500+02'00'", in: scans)
        _ = try Self.pdf("scan_0002.pdf", created: "D:20261015174200+02'00'", in: scans)
        try file("Meeting_notes_final_FINAL.txt", in: scans)
        try file("my_HOLIDAY  packing list.txt", in: scans)
    }

    // MARK: the tool

    @Test func renameIsOfferedForAnySelectionButNeverForPromisesOrRules() async throws {
        let dir = try Fixture.directory()
        let txt = try file("notes.txt", in: dir)
        let photo = try Fixture.image(.jpg, name: "photo", in: dir)
        let folder = dir.appendingPathComponent("Folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let registry = ToolRegistry.shared
        #expect(registry.tools(for: [txt]).map(\.id) == ["rename"])
        #expect(registry.tools(for: [txt, photo, folder]).map(\.id) == ["rename"])
        #expect(registry.tools(for: [photo, photo]).map(\.id).last == "rename")
        #expect(!registry.tools(forTypes: [.jpeg]).map(\.id).contains("rename"))
        #expect(!RuleActions.tools().map(\.id).contains("rename"))
        // Without the window there's nothing to do: the matrix skips it.
        let tool = try #require(registry.tool(id: "rename"))
        await #expect(throws: ConversionError.self) { try await registry.run(tool, on: txt) }
    }
}
