import Foundation
import Testing
@testable import KonvertCore

/// Stands in for the Trash: moves items into a folder of the test's own (one slot each, so names stay as they were).
/// No test reaches the real Trash: the app's `NSWorkspace.recycle` implementation isn't in KonvertCore.
struct FolderTrash: TrashCan {
    let folder: URL

    init() throws {
        folder = try Fixture.directory().appendingPathComponent("Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func recycle(_ urls: [URL]) async -> TrashResult {
        var moved: [URL: URL] = [:]
        var failure: String?
        for url in urls {
            do {
                let slot = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: slot, withIntermediateDirectories: false)
                let target = slot.appendingPathComponent(url.lastPathComponent)
                try FileManager.default.moveItem(at: url, to: target)
                moved[url] = target
            } catch {
                failure = error.localizedDescription
            }
        }
        return TrashResult(moved: moved, error: failure)
    }

    /// What's in this "Trash", by name.
    func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .flatMap { try FileManager.default.contentsOfDirectory(atPath: $0.path) }.sorted()
    }

    func text(of name: String) throws -> String? {
        for slot in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            let file = slot.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: file.path) { return try String(contentsOf: file, encoding: .utf8) }
        }
        return nil
    }
}

/// T17n: the history log, Undo (to a Trash shim) and the Recent menu's lines. Every file lives in a test folder: the
/// log is always an injected path, never ~/Library/Application Support/Konvert.
@Suite(.serialized)
struct HistoryTests {
    let time = Date(timeIntervalSince1970: 1_760_950_000) // whole seconds: the log stores ISO 8601

    private func names(in dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
    }

    private func write(_ text: String, to url: URL) throws -> URL {
        try Data(text.utf8).write(to: url)
        return url
    }

    private func lines(of file: URL) throws -> [Substring] {
        try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
    }

    private func entry(_ input: String, action: HistoryEntry.Action = .format(.jpg), batch: UUID = UUID(),
                       result: HistoryEntry.Result = .ok, message: String? = nil, promised: Bool = false,
                       at time: Date? = nil) -> HistoryEntry {
        HistoryEntry(time: time ?? self.time, batch: batch, action: action, inputs: input.isEmpty ? [] : [input],
                     result: result, message: message, promised: promised)
    }

    // MARK: log

    @Test func logRoundTrip() async throws {
        let dir = try Fixture.directory()
        let input = try write("hello", to: dir.appendingPathComponent("Brief.txt"))
        let output = try write("%PDF-fake", to: dir.appendingPathComponent("Brief.pdf"))
        let failed = dir.appendingPathComponent("Notes.docx")
        let result = BatchResult(outputs: [output], errors: ["Couldn't convert Notes.docx"], items: [
            BatchItem(inputs: [input], outputs: [output], status: .ok),
            BatchItem(inputs: [failed], status: .failed("Couldn't convert Notes.docx")),
        ])
        let entries = HistoryEntry.make(result, action: .format(.pdf), batch: UUID(), time: time)
        #expect(entries.count == 2)
        #expect(entries[0].outputs.map(\.path) == [output.path])
        let identity = try #require(entries[0].outputs.first?.file)
        let attributes = try FileManager.default.attributesOfItem(atPath: output.path)
        #expect(identity.size == 9)
        #expect(identity.inode == (attributes[.systemFileNumber] as? NSNumber)?.uint64Value)
        #expect(!identity.isFolder)

        let file = dir.appendingPathComponent("Application Support/Konvert/history.jsonl")
        let log = HistoryLog(file: file)
        try await log.append(entries)
        let undoneAt = time.addingTimeInterval(60)
        try await log.markUndone([entries[0].id], at: undoneAt)

        var expected = entries
        expected[0].undone = undoneAt
        #expect(await HistoryLog(file: file).load() == expected)
        #expect(expected[1].result == .failed && expected[1].message == "Couldn't convert Notes.docx")

        // JSON lines, readable only by the user.
        let written = try lines(of: file)
        #expect(written.count == 3)
        #expect(written[0].contains(#""type":"run""#) && written[0].contains(output.path))
        #expect(written[2].contains(#""type":"undone""#))
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)

        // A write cut short (a crash) loses only its own line; the next run starts on a new line.
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"type":"run","entry":{"id""#.utf8))
        try handle.close()
        let afterCrash = HistoryLog(file: file)
        #expect(await afterCrash.load() == expected)
        let next = entry(input.path, action: .tool(CompressTool()), message: "Brief.txt is already as small as it gets")
        try await afterCrash.append([next])
        #expect(await HistoryLog(file: file).load() == expected + [next])

        // Clear history empties the file.
        try await afterCrash.clear()
        #expect(try Data(contentsOf: file).isEmpty)
        #expect(await HistoryLog(file: file).load().isEmpty)
    }

    @Test func logIsCappedAndRotated() async throws {
        let dir = try Fixture.directory()
        let file = dir.appendingPathComponent("history.jsonl")
        let log = HistoryLog(file: file, maxEntries: 5)
        var all: [HistoryEntry] = []
        for index in 0..<12 {
            all.append(entry("/Users/you/Pictures/\(index).png"))
            #expect(try await log.append([all[index]]) == Array(all.suffix(5)))
            #expect(try lines(of: file).count <= 10, "rotated once it passes twice the cap")
        }
        #expect(try !String(contentsOf: file, encoding: .utf8).contains("/0.png"), "rotated out of the file too")
        #expect(await HistoryLog(file: file, maxEntries: 5).load() == Array(all.suffix(5)))

        // An undo mark survives a rotation: it's folded into its entry.
        let undoneAt = time.addingTimeInterval(30)
        try await log.markUndone([all[11].id], at: undoneAt)
        for index in 12..<16 {
            all.append(entry("/Users/you/Pictures/\(index).png"))
            try await log.append([all[index]])
        }
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(!text.contains(#""type":"undone""#), "rotated since the mark")
        let reloaded = await HistoryLog(file: file, maxEntries: 5).load()
        #expect(reloaded.map(\.id) == all.suffix(5).map(\.id))
        #expect(reloaded.first?.undone == undoneAt)

        // The byte cap: rotated down to half of it, newest kept.
        let small = dir.appendingPathComponent("small.jsonl")
        let capped = HistoryLog(file: small, maxBytes: 2_000)
        var newest: HistoryEntry?
        for index in 0..<30 {
            let long = entry("/Users/you/Documents/" + String(repeating: "x", count: 80) + "/\(index).pdf")
            newest = long
            try await capped.append([long])
            let size = try #require(try FileManager.default.attributesOfItem(atPath: small.path)[.size] as? Int)
            #expect(size <= 2_000)
        }
        let kept = await HistoryLog(file: small, maxBytes: 2_000).load()
        #expect(kept.count < 30 && kept.last == newest)
    }

    // MARK: undo

    @Test func undoMovesExactlyTheRunsOutputsToTheTrash() async throws {
        let dir = try Fixture.directory()
        let a = try Fixture.image(.png, name: "a", in: dir)
        let b = try Fixture.image(.png, name: "b", in: dir)
        _ = try Fixture.image(.jpg, name: "a", in: dir) // made before, with the name a's output would have liked
        let result = await ConversionEngine.shared.convertAll([a, b], to: .jpg)
        #expect(result.errors.isEmpty)
        #expect(result.items.map(\.inputs) == [[a], [b]])

        let entries = HistoryEntry.make(result, action: .format(.jpg))
        #expect(Set(entries.flatMap(\.outputs).map { URL(fileURLWithPath: $0.path).lastPathComponent }) == ["a 2.jpg", "b.jpg"])
        let trash = try FolderTrash()
        let report = await HistoryUndo.undo(entries, trash: trash)
        #expect(try trash.names() == ["a 2.jpg", "b.jpg"])
        #expect(try names(in: dir) == ["a.jpg", "a.png", "b.png"], "the inputs and the older a.jpg stay")
        #expect(report.toast == "Moved 2 files to the Trash")
        #expect(report.isClean)
        #expect(Set(report.undone) == Set(entries.map(\.id)))

        // Once the log marks them, there's nothing left to undo.
        let marked = entries.map { entry in
            var entry = entry
            entry.undone = time
            return entry
        }
        let again = await HistoryUndo.undo(marked, trash: trash)
        #expect(again.toast == "Already undone")
        #expect(try trash.names() == ["a 2.jpg", "b.jpg"])
    }

    @Test func aChangedOrMovedOutputIsLeftAlone() async throws {
        let dir = try Fixture.directory()
        let source = dir.appendingPathComponent("Report.pdf")
        let kept = try write("jpeg", to: dir.appendingPathComponent("kept.jpg"))
        let edited = try write("jpeg", to: dir.appendingPathComponent("edited.jpg"))
        let sameSize = try write("jpeg", to: dir.appendingPathComponent("same size.jpg"))
        let moved = try write("jpeg", to: dir.appendingPathComponent("moved.jpg"))
        let pages = dir.appendingPathComponent("Report JPG", isDirectory: true)
        try FileManager.default.createDirectory(at: pages, withIntermediateDirectories: true)
        _ = try write("page", to: pages.appendingPathComponent("Report 1.jpg"))
        let result = BatchResult(items: [kept, edited, sameSize, moved, pages].map {
            BatchItem(inputs: [source], outputs: [$0], status: .ok)
        })
        let entries = HistoryEntry.make(result, action: .format(.jpg))
        #expect(entries.flatMap(\.outputs).count == 5)
        #expect(entries[4].outputs[0].file.isFolder && entries[4].outputs[0].file.size == 4)

        // Since then: one edited (longer), one rewritten with the same size, one moved away, a page added.
        let later = Date().addingTimeInterval(5)
        try Data("jpeg, edited".utf8).write(to: edited)
        try Data("JPEG".utf8).write(to: sameSize)
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: sameSize.path)
        try FileManager.default.moveItem(at: moved, to: dir.appendingPathComponent("elsewhere.jpg"))
        _ = try write("page", to: pages.appendingPathComponent("Report 2.jpg"))

        let trash = try FolderTrash()
        let report = await HistoryUndo.undo(entries, trash: trash)
        #expect(try trash.names() == ["kept.jpg"])
        #expect(report.trashed.map(\.lastPathComponent) == ["kept.jpg"])
        #expect(report.skipped == [
            .init(name: "edited.jpg", reason: "changed since"),
            .init(name: "same size.jpg", reason: "changed since"),
            .init(name: "moved.jpg", reason: "moved or deleted since"),
            .init(name: "Report JPG", reason: "changed since"),
        ])
        #expect(report.toast == "Moved kept.jpg to the Trash · left alone: edited.jpg (changed since) and 3 more")
        #expect(!report.isClean)
        #expect(try names(in: dir) == ["Report JPG", "edited.jpg", "elsewhere.jpg", "same size.jpg"])
        #expect(try String(contentsOf: edited, encoding: .utf8) == "jpeg, edited")

        // Only changed files: nothing happens, and the toast says why.
        let only = HistoryEntry.make(BatchResult(items: [BatchItem(inputs: [source], outputs: [edited], status: .ok)]),
                                     action: .format(.jpg))
        try Data("jpeg, edited twice".utf8).write(to: edited)
        let nothing = await HistoryUndo.undo(only, trash: trash)
        #expect(nothing.toast == "Nothing undone: edited.jpg was changed since")
        #expect(try trash.names() == ["kept.jpg"])
    }

    @Test func batchUndoRevertsTheWholeBatch() async throws {
        let dir = try Fixture.directory()
        let photos = try (1...3).map { try Fixture.image(.png, name: "IMG_\($0)", in: dir) }
        let broken = try write("not a png", to: dir.appendingPathComponent("IMG_4.png"))
        let result = await ConversionEngine.shared.convertAll(photos + [broken], to: .jpg)
        #expect(result.outputs.count == 3 && result.errors.count == 1)
        #expect(result.items.map(\.inputs) == (photos + [broken]).map { [$0] })

        let log = HistoryLog(file: dir.appendingPathComponent("history.jsonl"))
        let logged = try await log.append(HistoryEntry.make(result, action: .format(.jpg), time: time))
        let runs = HistoryRun.runs(logged)
        #expect(runs.count == 1)
        let run = try #require(runs.first)
        #expect(run.title == "4 files → JPG")
        #expect(run.menuTitle(now: time.addingTimeInterval(130)) == "4 files → JPG · 1 of 4 failed · 2 min ago")
        #expect(run.error == result.errors.first)
        #expect(run.canUndo && run.canRetry)
        #expect(run.retryCandidates.map(\.path) == [broken.path])

        let trash = try FolderTrash()
        let report = await HistoryUndo.undo(run.entries, trash: trash)
        #expect(try trash.names() == ["IMG_1.jpg", "IMG_2.jpg", "IMG_3.jpg"])
        #expect(try names(in: dir) == ["IMG_1.png", "IMG_2.png", "IMG_3.png", "IMG_4.png", "history.jsonl"])
        #expect(report.toast == "Moved 3 files to the Trash")
        #expect(report.undone.count == 3, "the failed entry made nothing to undo")

        let marked = try await log.markUndone(report.undone)
        let after = try #require(HistoryRun.runs(marked).first)
        #expect(!after.canUndo)
        #expect(after.status == "1 of 4 failed · undone")
        #expect(after.canRetry)
    }

    @Test func anInPlaceToolsOriginalIsPutBack() async throws {
        let dir = try Fixture.directory()
        let store = PreImageStore(folder: dir.appendingPathComponent("pre-images", isDirectory: true))
        let rotate = HistoryEntry.Action(kind: .tool, id: "rotate-in-place", name: "Rotate")

        /// What an in-place tool would do: keep the original, then replace the file.
        func runInPlace(on file: URL, writing text: String) throws -> [HistoryEntry] {
            let copy = try store.preserve(file)
            try Data(text.utf8).write(to: file, options: .atomic)
            let item = BatchItem(inputs: [file], status: .ok, replaced: [Replacement(original: file, preImage: copy)])
            return HistoryEntry.make(BatchResult(items: [item]), action: rotate)
        }

        let photo = try write("original", to: dir.appendingPathComponent("photo.txt"))
        let entries = try runInPlace(on: photo, writing: "rotated!")
        #expect(entries[0].isUndoable)
        let trash = try FolderTrash()
        let report = await HistoryUndo.undo(entries, trash: trash)
        #expect(try String(contentsOf: photo, encoding: .utf8) == "original")
        #expect(try trash.text(of: "photo.txt") == "rotated!", "the changed version is in the Trash, not deleted")
        #expect(report.restored.map(\.lastPathComponent) == ["photo.txt"] && report.trashed.isEmpty)
        #expect(report.toast == "Restored photo.txt")

        // Changed again after the tool: left alone, nothing put back.
        let scan = try write("scan", to: dir.appendingPathComponent("scan.txt"))
        let scanEntries = try runInPlace(on: scan, writing: "scan, rotated")
        try Data("scan, rotated, annotated".utf8).write(to: scan)
        let skipped = await HistoryUndo.undo(scanEntries, trash: trash)
        #expect(skipped.toast == "Nothing undone: scan.txt was changed since")
        #expect(try String(contentsOf: scan, encoding: .utf8) == "scan, rotated, annotated")

        // After a restart the copies are gone (the app clears them at launch): Undo says so and changes nothing.
        let note = try write("note", to: dir.appendingPathComponent("note.txt"))
        let noteEntries = try runInPlace(on: note, writing: "note, rotated")
        store.clear()
        let gone = await HistoryUndo.undo(noteEntries, trash: trash)
        #expect(gone.skipped.map(\.name) == ["note.txt"] && gone.skipped[0].reason.contains("gone"))
        #expect(try String(contentsOf: note, encoding: .utf8) == "note, rotated")
        #expect(try trash.names() == ["photo.txt"])
    }

    // MARK: batch items and the Recent menu

    @Test func toolRunsReportEveryInput() async throws {
        let dir = try Fixture.directory()
        let small = try Fixture.image(.png, name: "small", in: dir)
        let other = try Fixture.image(.png, name: "other", in: dir)
        let shrink = await ToolRegistry.shared.runAll(ResizeTool(.maxSide(2048)), on: [small])
        #expect(shrink.items == [BatchItem(inputs: [small], status: .skipped(shrink.skipped[0]))])
        let entries = HistoryEntry.make(shrink, action: .tool(ResizeTool(.maxSide(2048))))
        #expect(entries[0].result == .ok && entries[0].message == shrink.skipped[0] && !entries[0].isUndoable)
        #expect(HistoryRun.runs(entries)[0].status == "nothing to gain")

        let rotated = await ToolRegistry.shared.runAll(RotateTool(), on: [small, other])
        #expect(rotated.items.map(\.inputs) == [[small], [other]])
        #expect(rotated.items.map(\.outputs) == rotated.outputs.map { [$0] })
        #expect(rotated.items.map(\.status) == [.ok, .ok])
    }

    @Test func recentMenuLines() {
        let now = time
        #expect(HistoryRun.relative(now.addingTimeInterval(-5), now: now) == "just now")
        #expect(HistoryRun.relative(now.addingTimeInterval(-150), now: now) == "2 min ago")
        #expect(HistoryRun.relative(now.addingTimeInterval(-3 * 3600 - 10), now: now) == "3 h ago")
        #expect(HistoryRun.relative(now.addingTimeInterval(-30 * 3600), now: now) == "yesterday")
        #expect(HistoryRun.relative(now.addingTimeInterval(-4 * 86400), now: now) == "4 days ago")

        let heic = entry("/Users/you/Pictures/IMG_2041.HEIC", at: now.addingTimeInterval(-120))
        let compress = entry("/Users/you/Desktop/shot.png", action: .tool(CompressTool()),
                             message: "shot.png is already as small as it gets", at: now.addingTimeInterval(-60))
        let combineBatch = UUID()
        var combine = entry("", action: .format(.combinedPDF), batch: combineBatch, at: now.addingTimeInterval(-50))
        combine.inputs = ["/a/1.jpg", "/a/2.jpg", "/a/3.jpg"]
        let failed = entry("/Users/you/Documents/Quarterly report.docx", action: .format(.pdf), result: .failed,
                           message: "Couldn't convert Quarterly report.docx (took too long)", at: now.addingTimeInterval(-3 * 3600))
        let promised = entry("/private/var/folders/x/Konvert-promised-1/IMG_0007.HEIC", result: .failed, message: "Couldn't read",
                             promised: true, at: now.addingTimeInterval(-10))
        let missing = entry("", result: .failed, message: "The dragged file didn't arrive in time", promised: true, at: now)
        let cancelled = entry("/Users/you/Movies/clip.mov", action: .format(.mp4), result: .cancelled, at: now)

        let runs = HistoryRun.runs([failed, heic, compress, combine, promised, missing, cancelled])
        #expect(runs.map(\.title) == [
            "clip.mov → MP4", "the dragged file → JPG", "IMG_0007.HEIC → JPG", "3 files → 1 PDF", "Compress: shot.png",
            "IMG_2041.HEIC → JPG", "Quarterly report.docx → PDF",
        ], "newest first")
        #expect(runs[5].menuTitle(now: now) == "IMG_2041.HEIC → JPG · 2 min ago")
        #expect(runs[4].menuTitle(now: now) == "Compress: shot.png · nothing to gain · 1 min ago")
        #expect(runs[6].menuTitle(now: now) == "Quarterly report.docx → PDF · failed · 3 h ago")
        #expect(runs[6].error == "Couldn't convert Quarterly report.docx (took too long)")
        #expect(runs[6].canRetry && !runs[6].canUndo)
        #expect(runs[6].revealCandidates.map(\.path) == ["/Users/you/Documents/Quarterly report.docx"])
        #expect(!runs[2].canRetry && runs[2].revealCandidates.isEmpty, "promised copies are gone: no Retry, nothing to reveal")
        #expect(runs[0].menuTitle(now: now) == "clip.mov → MP4 · cancelled · just now" && runs[0].canRetry)

        // One run per drop: a batch's entries stay together.
        let batch = UUID()
        let drop = (1...40).map { entry("/Users/you/Pictures/IMG_\($0).HEIC", batch: batch, at: now) }
        let grouped = HistoryRun.runs([heic] + drop)
        #expect(grouped.count == 2 && grouped[0].entries.count == 40 && grouped[0].title == "40 files → JPG")
    }
}
