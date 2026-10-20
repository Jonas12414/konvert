import Foundation
import Testing
@testable import KonvertCore

/// What the watcher's runner was called with, in order.
actor RunLog {
    private(set) var runs: [[String]] = []

    func add(_ files: [URL]) { runs.append(files.map(\.lastPathComponent)) }
    var fileCount: Int { runs.reduce(0) { $0 + $1.count } }
}

/// T17o: folder rules. Every folder, rules file and "Trash" here is a test folder of its own: no test watches, reads or
/// writes a real user folder, the real rules file or the real Trash.
@Suite(.serialized)
struct RuleTests {
    private func names(in dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { !$0.hasPrefix(".") }.sorted()
    }

    /// Polls until `condition` holds or `timeout` passes.
    private func wait(_ timeout: TimeInterval, until condition: () throws -> Bool) async throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if try condition() { return true }
            try await Task.sleep(for: .milliseconds(100))
        }
        return try condition()
    }

    /// Makes files elsewhere and moves them in at once, the way a finished download or a Finder move arrives.
    private func drop(_ make: (URL) throws -> [URL], into folder: URL) throws {
        let staging = try Fixture.directory()
        for file in try make(staging) {
            try FileManager.default.moveItem(at: file, to: folder.appendingPathComponent(file.lastPathComponent))
        }
    }

    private func heicRule(_ folder: URL, output: RuleOutput = .nextToOriginal, original: FolderRule.Original = .keep,
                          created: Date = Date().addingTimeInterval(-60)) -> FolderRule {
        FolderRule(folder: folder, filter: RuleFilter(extensions: ["heic"]), action: .format(.jpg), output: output,
                   original: original, created: created)
    }

    // MARK: model and storage

    @Test func rulesRoundTripThroughAnInjectedFile() throws {
        let dir = try Fixture.directory()
        let store = RuleStore(file: dir.appendingPathComponent("Konvert/rules.json"))
        #expect(try store.load().isEmpty) // no file: no rules, there are no defaults

        let shots = FolderRule(folder: dir, filter: RuleFilter(extensions: ["png"], namePattern: "Screenshot*, Bildschirmfoto*"),
                               action: .tool(CompressTool()), original: .trash)
        let photos = heicRule(dir, output: .subfolder("Converted"))
        var off = FolderRule(folder: dir, filter: RuleFilter(kinds: [.pdfs]), action: .tool(SearchablePDFTool()),
                             onlyNewFiles: false)
        off.isEnabled = false
        try store.save([shots, photos, off])
        #expect(try store.load() == [shots, photos, off])

        let attributes = try FileManager.default.attributesOfItem(atPath: store.file.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let json = try String(contentsOf: store.file, encoding: .utf8)
        #expect(json.contains("\"version\" : 1"))
        #expect(json.contains("\"place\" : \"subfolder\"") && json.contains("\"name\" : \"Converted\""))
        #expect(json.contains("\"id\" : \"ocr-pdf\"") && json.contains("\"original\" : \"trash\""))

        // Unreadable: load throws instead of handing back nothing, and the file can be set aside before saving.
        try Data("{not json".utf8).write(to: store.file)
        #expect(throws: (any Error).self) { try store.load() }
        let aside = try #require(try store.setAside())
        #expect(aside.lastPathComponent.hasPrefix("rules (unreadable "))
        #expect(!FileManager.default.fileExists(atPath: store.file.path))
        #expect(try store.load().isEmpty)
    }

    @Test func ruleKeepsItsFolderCanonicalAndCreationWhole() throws {
        let dir = try Fixture.directory()
        let rule = heicRule(dir, created: Date(timeIntervalSince1970: 1_760_950_000.75))
        #expect(rule.folder.hasPrefix("/private/var/") && rule.folder.hasSuffix(dir.lastPathComponent)) // as FSEvents reports
        #expect(rule.created == Date(timeIntervalSince1970: 1_760_950_000))
        #expect(rule.outputDirectory.path == rule.folder)
        #expect(heicRule(dir, output: .subfolder("Converted")).outputDirectory.lastPathComponent == "Converted")
        #expect(rule.title == "HEIC → JPG")
        #expect(FolderRule(folder: dir, filter: RuleFilter(extensions: ["png"], namePattern: "Screenshot*"),
                           action: .tool(CompressTool())).title == "Screenshot* · PNG → Compress")
        #expect(FolderRule(folder: dir, action: .tool(SearchablePDFTool())).title == "Any file → Searchable PDF")
    }

    @Test func filterMatchesKindsExtensionsAndNamePatterns() {
        let heic = RuleFilter(extensions: RuleFilter.extensions(from: " .HEIC, heif;jpg  heic"))
        #expect(heic.extensions == ["heic", "heif", "jpg"])
        #expect(heic.matches(URL(fileURLWithPath: "/x/IMG_2041.HEIC")))
        #expect(heic.matches(URL(fileURLWithPath: "/x/IMG_2041.heif")))
        #expect(!heic.matches(URL(fileURLWithPath: "/x/IMG_2041.png")))

        let shots = RuleFilter(extensions: ["png"], namePattern: "Screenshot*, Bildschirmfoto*")
        #expect(shots.matches(URL(fileURLWithPath: "/x/Screenshot 2026-10-20 at 09.41.12.png")))
        #expect(shots.matches(URL(fileURLWithPath: "/x/screenshot.PNG"))) // case-insensitive
        #expect(shots.matches(URL(fileURLWithPath: "/x/Bildschirmfoto 2026-10-20 um 09.41.12.png")))
        #expect(!shots.matches(URL(fileURLWithPath: "/x/diagram.png")))
        #expect(!shots.matches(URL(fileURLWithPath: "/x/Screenshot.jpg")))

        let images = RuleFilter(kinds: [.images])
        #expect(images.matches(URL(fileURLWithPath: "/x/a.heic")) && images.matches(URL(fileURLWithPath: "/x/a.webp")))
        #expect(!images.matches(URL(fileURLWithPath: "/x/a.pdf")))
        let pdfs = RuleFilter(kinds: [.pdfs], namePattern: "Scan*")
        #expect(pdfs.matches(URL(fileURLWithPath: "/x/Scan 12.pdf")) && !pdfs.matches(URL(fileURLWithPath: "/x/Invoice.pdf")))
        #expect(RuleFilter(kinds: [.documents]).matches(URL(fileURLWithPath: "/x/Brief.docx")))
        #expect(!RuleFilter(kinds: [.documents]).matches(URL(fileURLWithPath: "/x/Brief.pdf")))
        #expect(RuleFilter().matches(URL(fileURLWithPath: "/x/anything.bin"))) // the action decides
        #expect(RuleFilter(namePattern: "a/b").problem != nil)
    }

    @Test func actionsComeFromTheWheelCatalog() throws {
        let images = RuleActions.formats(for: [.image])
        #expect(images.contains(.jpg) && images.contains(.png) && images.contains(.pdf))
        #expect(!images.contains(.combinedPDF)) // a rule handles files one by one
        let tools = RuleActions.tools().map(\.id)
        #expect(tools.contains("compress") && tools.contains("ocr-pdf") && tools.contains("rotate-right"))
        #expect(!tools.contains("read-qr") && !tools.contains("ocr-copy")) // clipboard only
        #expect(RuleActions.formats(for: []).count >= images.count)

        let dir = try Fixture.directory()
        #expect(heicRule(dir).problem() == nil)
        #expect(FolderRule(folder: dir, action: .format(.combinedPDF)).problem() != nil)
        #expect(FolderRule(folder: dir, action: .tool(ReadQRTool())).problem() != nil)
        #expect(FolderRule(folder: dir, action: HistoryEntry.Action(kind: .tool, id: "nope", name: "Nope")).problem() != nil)
        #expect(heicRule(dir, output: .subfolder("a/b")).problem() != nil)
        #expect(heicRule(dir, output: .subfolder(" ")).problem() != nil)
        #expect(heicRule(dir, output: .subfolder(".hidden")).problem() != nil)
        #expect(heicRule(dir, output: .subfolder("Converted")).problem() == nil)
    }

    // MARK: settling

    @Test func settleWaitsForAGrowingFileToStopForTwoSeconds() {
        var detector = SettleDetector()
        let file = URL(fileURLWithPath: "/x/IMG_1.HEIC")
        let t0 = Date(timeIntervalSince1970: 1_000)
        var size: Int64 = 100
        let probe = { (_: URL) in SettleDetector.Snapshot(size: size, modified: size) }
        detector.add(file, at: t0)
        // Growing every second: never settles.
        for second in 0...4 {
            size += 4096
            #expect(detector.poll(at: t0.addingTimeInterval(Double(second)), probe: probe).isEmpty)
        }
        // Stopped at t0+4: 1.9 s later still waiting, 2 s later done.
        #expect(detector.poll(at: t0.addingTimeInterval(5.9), probe: probe).isEmpty)
        #expect(detector.poll(at: t0.addingTimeInterval(6), probe: probe) == [file])
        #expect(detector.isEmpty)
    }

    @Test func settleSkipsPartialDownloadsEmptyBusyAndVanishedFiles() {
        var detector = SettleDetector(quietPeriod: 2, maxWait: 30)
        let t0 = Date(timeIntervalSince1970: 1_000)
        for name in ["photo.heic.crdownload", "photo.HEIC.download", "clip.mov.part", ".DS_Store", "~$Brief.docx"] {
            detector.add(URL(fileURLWithPath: "/x/\(name)"), at: t0)
        }
        #expect(detector.isEmpty)

        let empty = URL(fileURLWithPath: "/x/empty.heic")
        let copying = URL(fileURLWithPath: "/x/copying.heic")
        let gone = URL(fileURLWithPath: "/x/gone.heic")
        for url in [empty, copying, gone] { detector.add(url, at: t0) }
        var finderDone = false
        let probe = { (url: URL) -> SettleDetector.Snapshot? in
            switch url {
            case empty: SettleDetector.Snapshot(size: 0, modified: 1)
            case copying: SettleDetector.Snapshot(size: 9000, modified: 1, busy: !finderDone)
            default: nil
            }
        }
        #expect(detector.poll(at: t0, probe: probe).isEmpty)
        #expect(Set(detector.waiting) == [empty, copying]) // the vanished one is dropped
        #expect(detector.poll(at: t0.addingTimeInterval(10), probe: probe).isEmpty) // busy and empty never settle
        finderDone = true
        #expect(detector.poll(at: t0.addingTimeInterval(11), probe: probe).isEmpty) // changed: the 2 s start again
        #expect(detector.poll(at: t0.addingTimeInterval(13), probe: probe) == [copying])
        #expect(detector.poll(at: t0.addingTimeInterval(31), probe: probe).isEmpty)
        #expect(detector.isEmpty) // the empty file was given up after maxWait
    }

    @Test func settleOnARealFileThatGrows() throws {
        let file = try Fixture.directory().appendingPathComponent("IMG_9.HEIC")
        let handle = try { () throws -> FileHandle in
            FileManager.default.createFile(atPath: file.path, contents: nil)
            return try FileHandle(forWritingTo: file)
        }()
        defer { try? handle.close() }
        var detector = SettleDetector()
        let t0 = Date(timeIntervalSince1970: 1_000)
        detector.add(file, at: t0)
        // Simulated clock, real file: a chunk per simulated second, then nothing.
        for second in 0..<3 {
            try handle.write(contentsOf: Data(repeating: 7, count: 50_000))
            #expect(detector.poll(at: t0.addingTimeInterval(Double(second)), probe: SettleDetector.Snapshot.of).isEmpty)
        }
        #expect(detector.poll(at: t0.addingTimeInterval(3.5), probe: SettleDetector.Snapshot.of).isEmpty)
        #expect(detector.poll(at: t0.addingTimeInterval(4), probe: SettleDetector.Snapshot.of) == [file])
    }

    // MARK: loop protection and matching

    @Test func loopGuardKnowsOutputsFromTheHistoryEvenRenamed() throws {
        let dir = try Fixture.directory()
        let output = dir.appendingPathComponent("IMG_1.jpg")
        try Data("jpg".utf8).write(to: output)
        let result = BatchResult(outputs: [output], items: [BatchItem(inputs: [dir.appendingPathComponent("IMG_1.HEIC")],
                                                                      outputs: [output], status: .ok)])
        var loopGuard = LoopGuard()
        #expect(!loopGuard.isKonvertOutput(output))
        loopGuard.remember(HistoryEntry.make(result, action: .format(.jpg)))
        #expect(loopGuard.isKonvertOutput(output))
        #expect(loopGuard.isKonvertOutput(URL(fileURLWithPath: output.path.replacingOccurrences(of: "/private/var/", with: "/var/"))))
        let renamed = dir.appendingPathComponent("Holiday.jpg")
        try FileManager.default.moveItem(at: output, to: renamed)
        #expect(loopGuard.isKonvertOutput(renamed)) // same device + inode
        let other = dir.appendingPathComponent("other.jpg")
        try Data("jpg".utf8).write(to: other)
        #expect(!loopGuard.isKonvertOutput(other))
    }

    @Test func matcherSaysWhyAFileIsntForARule() throws {
        let dir = try Fixture.directory()
        let matcher = RuleMatcher()
        let rule = heicRule(dir, output: .subfolder("Converted"))
        let heic = try Fixture.image(.heic, name: "IMG_1", in: dir)
        #expect(matcher.skipReason(heic, for: rule, loopGuard: LoopGuard()) == nil)

        let png = try Fixture.image(.png, name: "diagram", in: dir)
        #expect(matcher.skipReason(png, for: rule, loopGuard: LoopGuard()) == .filter)
        // A JPG rule never takes a JPG (it already is one), even with an "any file" filter.
        let anyToJPG = FolderRule(folder: dir, action: .format(.jpg), created: Date().addingTimeInterval(-60))
        let jpg = try Fixture.image(.jpg, name: "already", in: dir)
        #expect(matcher.skipReason(jpg, for: anyToJPG, loopGuard: LoopGuard()) == .notApplicable)
        let hidden = dir.appendingPathComponent(".IMG_2.HEIC")
        try Data().write(to: hidden)
        #expect(matcher.skipReason(hidden, for: rule, loopGuard: LoopGuard()) == .ignored)
        let partial = dir.appendingPathComponent("IMG_3.HEIC.crdownload")
        try Data("x".utf8).write(to: partial)
        #expect(matcher.skipReason(partial, for: rule, loopGuard: LoopGuard()) == .ignored)

        // Its output folder and subfolders in general are never looked at.
        let converted = dir.appendingPathComponent("Converted", isDirectory: true)
        try FileManager.default.createDirectory(at: converted, withIntermediateDirectories: true)
        let inside = try Fixture.image(.heic, name: "IMG_4", in: converted)
        #expect(matcher.skipReason(inside, for: rule, loopGuard: LoopGuard()) == .inOutputFolder)
        #expect(matcher.skipReason(inside, for: heicRule(dir), loopGuard: LoopGuard()) == .notInFolder)

        // Already converted: its JPG is where the rule would put it.
        try Data("jpg".utf8).write(to: converted.appendingPathComponent("IMG_1.jpg"))
        #expect(matcher.skipReason(heic, for: rule, loopGuard: LoopGuard()) == .alreadyConverted)

        // Made by Konvert: known to the loop guard, or carrying the tool's suffix.
        var loopGuard = LoopGuard()
        loopGuard.remember(outputs: [heic])
        #expect(matcher.skipReason(heic, for: heicRule(dir), loopGuard: loopGuard) == .madeByKonvert)
        let rotate = FolderRule(folder: dir, filter: RuleFilter(extensions: ["png"]), action: .tool(RotateTool()),
                                created: Date().addingTimeInterval(-60))
        #expect(matcher.skipReason(png, for: rotate, loopGuard: LoopGuard()) == nil)
        let rotated = try Fixture.image(.png, name: "diagram (rotated)", in: dir)
        let rotated2 = try Fixture.image(.png, name: "diagram (rotated) 2", in: dir)
        #expect(matcher.skipReason(rotated, for: rotate, loopGuard: LoopGuard()) == .madeByKonvert)
        #expect(matcher.skipReason(rotated2, for: rotate, loopGuard: LoopGuard()) == .madeByKonvert)
        // ...and "diagram.png" now has its rotated copy.
        #expect(matcher.skipReason(png, for: rotate, loopGuard: LoopGuard()) == .alreadyConverted)

        // Only new files: an old file is skipped by the watcher, not by "Run on existing files now".
        let newer = heicRule(dir, created: Date().addingTimeInterval(3600))
        let fresh = try Fixture.image(.heic, name: "IMG_5", in: dir)
        #expect(matcher.skipReason(fresh, for: newer, loopGuard: LoopGuard()) == .olderThanRule)
        #expect(matcher.skipReason(fresh, for: newer, loopGuard: LoopGuard(), includingOld: true) == nil)
        var anyAge = newer
        anyAge.onlyNewFiles = false
        #expect(matcher.skipReason(fresh, for: anyAge, loopGuard: LoopGuard()) == nil)

        // The count "Run on existing files now" shows.
        let existing = matcher.existingFiles(for: heicRule(dir), loopGuard: LoopGuard())
        #expect(existing.files.map(\.lastPathComponent) == ["IMG_1.heic", "IMG_5.heic"])
        #expect(existing.alreadyConverted == 0)
        let intoConverted = matcher.existingFiles(for: rule, loopGuard: LoopGuard())
        #expect(intoConverted.files.map(\.lastPathComponent) == ["IMG_5.heic"] && intoConverted.alreadyConverted == 1)
    }

    @Test func powerPolicyPausesOnLowBatteryAndLowPowerMode() {
        let policy = PowerPolicy()
        #expect(policy.pauseReason(PowerState(onBattery: false, batteryPercent: 5, lowPowerMode: false)) == nil)
        #expect(policy.pauseReason(PowerState(onBattery: true, batteryPercent: 20, lowPowerMode: false)) == nil)
        #expect(policy.pauseReason(PowerState(onBattery: true, batteryPercent: 19, lowPowerMode: false)) == "on battery at 19 %")
        #expect(policy.pauseReason(PowerState(onBattery: true, batteryPercent: nil, lowPowerMode: false)) == nil)
        #expect(policy.pauseReason(PowerState(onBattery: false, batteryPercent: 90, lowPowerMode: true)) == "Low Power Mode")
        let never = PowerPolicy(batteryBelow: nil, inLowPowerMode: false)
        #expect(never.pauseReason(PowerState(onBattery: true, batteryPercent: 3, lowPowerMode: true)) == nil)
        _ = PowerState.current() // reads IOKit without crashing (any Mac)
    }

    // MARK: running a rule

    @Test func runnerMovesOriginalsToTheTrashAndUndoPutsThemBack() async throws {
        let dir = try Fixture.directory()
        let trash = try FolderTrash()
        let rule = heicRule(dir, original: .trash)
        let inputs = try (1...2).map { try Fixture.image(.heic, name: "IMG_\($0)", in: dir) }
        let fake = dir.appendingPathComponent("IMG_3.heic")
        try Data("not a photo".utf8).write(to: fake)

        let run = await RuleRunner.run(rule, on: inputs + [fake], trash: trash, maxParallel: 2,
                                       now: { Date(timeIntervalSince1970: 1_760_950_000) }) // whole seconds, as the log keeps
        #expect(run.result.outputs.map(\.lastPathComponent).sorted() == ["IMG_1.jpg", "IMG_2.jpg"])
        #expect(run.trashed.map(\.lastPathComponent) == ["IMG_1.heic", "IMG_2.heic"])
        #expect(try trash.names() == ["IMG_1.heic", "IMG_2.heic"]) // the failed one keeps its original
        #expect(try names(in: dir) == ["IMG_1.jpg", "IMG_2.jpg", "IMG_3.heic"])
        #expect(run.entries.count == 3 && run.entries.allSatisfy { $0.rule == rule.id })
        #expect(run.entries.flatMap(\.trashedInputs).map { URL(fileURLWithPath: $0.path).lastPathComponent } == ["IMG_1.heic", "IMG_2.heic"])
        #expect(run.toast?.hasPrefix("\(dir.lastPathComponent) rule: 2 done, 1 failed: ") == true)

        // The log keeps the trashed originals; a line without them (an ordinary run) still reads.
        let log = HistoryLog(file: try Fixture.directory().appendingPathComponent("history.jsonl"))
        try await log.append(run.entries)
        #expect(await HistoryLog(file: log.file).load() == run.entries)

        // Recent says a rule did it.
        let recent = try #require(HistoryRun.runs(run.entries).first)
        #expect(recent.isRuleRun && recent.menuTitle(now: Date(timeIntervalSince1970: 1_760_950_030))
            == "3 files → JPG · 1 of 3 failed · by a rule · just now")
        #expect(recent.canUndo)

        // Undo: the JPGs go to the Trash, the originals come back from it.
        let undoTrash = try FolderTrash()
        let report = await HistoryUndo.undo(run.entries, trash: undoTrash)
        #expect(report.trashed.map(\.lastPathComponent).sorted() == ["IMG_1.jpg", "IMG_2.jpg"])
        #expect(report.restored.map(\.lastPathComponent).sorted() == ["IMG_1.heic", "IMG_2.heic"])
        #expect(report.toast == "Moved 2 files to the Trash, restored 2 originals")
        #expect(try names(in: dir) == ["IMG_1.heic", "IMG_2.heic", "IMG_3.heic"])
        #expect(try trash.names().isEmpty)
    }

    @Test func undoLeavesAnOriginalAloneWhenItsPlaceIsTaken() async throws {
        let dir = try Fixture.directory()
        let trash = try FolderTrash()
        let input = try Fixture.image(.heic, name: "IMG_7", in: dir)
        let run = await RuleRunner.run(heicRule(dir, original: .trash), on: [input], trash: trash)
        #expect(run.toast == "IMG_7.heic → JPG in \(dir.lastPathComponent) · original in the Trash")
        try Data("new".utf8).write(to: input) // something new under the old name
        let report = await HistoryUndo.undo(run.entries, trash: try FolderTrash())
        #expect(report.restored.isEmpty && report.trashed.map(\.lastPathComponent) == ["IMG_7.jpg"])
        #expect(report.skipped.map(\.name) == ["IMG_7.heic"])
        #expect(try trash.names() == ["IMG_7.heic"]) // still recoverable from the Trash
    }

    @Test func runnerToastsNameTheBatch() async throws {
        let dir = try Fixture.directory()
        let inputs = try (1...3).map { try Fixture.image(.heic, name: "IMG_\($0)", in: dir) }
        let run = await RuleRunner.run(heicRule(dir, output: .subfolder("Converted")), on: inputs, trash: try FolderTrash())
        #expect(run.toast == "3 photos → JPG in \(dir.lastPathComponent)/Converted")
        #expect(try names(in: dir.appendingPathComponent("Converted")) == ["IMG_1.jpg", "IMG_2.jpg", "IMG_3.jpg"])
        #expect(run.entries.allSatisfy { $0.place == "Converted" && $0.trashedInputs.isEmpty })
        #expect(RuleRun.describe([URL(fileURLWithPath: "/x/Screenshot 1.png"), URL(fileURLWithPath: "/x/Screenshot 2.png")])
            == "2 screenshots")
        #expect(RuleRun.describe([URL(fileURLWithPath: "/x/a.png"), URL(fileURLWithPath: "/x/b.gif")]) == "2 images")
        #expect(RuleRun.describe([URL(fileURLWithPath: "/x/a.pdf"), URL(fileURLWithPath: "/x/b.docx")]) == "2 files")
    }

    // MARK: the watcher on a temp folder

    private func watcher(log: RunLog, trash: FolderTrash, timing: RuleWatcher.Timing = .init(quietPeriod: 0.5, pollInterval: 0.2,
                                                                                            latency: 0.1, batchWait: 2))
        -> RuleWatcher {
        RuleWatcher(timing: timing) { rule, files in
            await log.add(files)
            let run = await RuleRunner.run(rule, on: files, trash: trash, maxParallel: 2)
            return run.result.outputs
        }
    }

    @Test func watcherConvertsThreeDroppedPhotosOnceAndNeverItsOwnOutputs() async throws {
        let folder = try Fixture.directory()
        let log = RunLog()
        let watcher = watcher(log: log, trash: try FolderTrash())
        defer { watcher.stop() }
        // Two rules on one folder: the JPGs the first one makes are no new JPGs for the second.
        let compressJPGs = FolderRule(folder: folder, filter: RuleFilter(extensions: ["jpg"]), action: .tool(CompressTool()),
                                      created: Date().addingTimeInterval(-60))
        watcher.setRules([heicRule(folder), compressJPGs])
        #expect(watcher.watchedFolders == [RulePaths.canonical(folder).path])

        try drop({ staging in try (1...3).map { try Fixture.image(.heic, name: "IMG_\($0)", in: staging) } }, into: folder)
        let converted = try await wait(20) { try names(in: folder).filter { $0.hasSuffix(".jpg") }.count == 3 }
        #expect(converted)
        // Long enough for any output to have settled and been looked at.
        try await Task.sleep(for: .seconds(2.5))
        #expect(try names(in: folder) == ["IMG_1.heic", "IMG_1.jpg", "IMG_2.heic", "IMG_2.jpg", "IMG_3.heic", "IMG_3.jpg"])
        #expect(await log.runs == [["IMG_1.heic", "IMG_2.heic", "IMG_3.heic"]]) // one batch, nothing re-triggered
    }

    @Test func watcherLeavesSubfoldersAndToolOutputsAlone() async throws {
        let folder = try Fixture.directory()
        let log = RunLog()
        let watcher = watcher(log: log, trash: try FolderTrash())
        defer { watcher.stop() }
        // Rotate's output is a PNG in the same folder, matching the rule's own filter.
        let rotate = FolderRule(folder: folder, filter: RuleFilter(extensions: ["png"]), action: .tool(RotateTool()),
                                created: Date().addingTimeInterval(-60))
        watcher.setRules([rotate, heicRule(folder, output: .subfolder("Converted"))])
        try drop({ staging in [try Fixture.image(.png, name: "diagram", in: staging),
                               try Fixture.image(.heic, name: "IMG_1", in: staging)] }, into: folder)
        let done = try await wait(20) {
            try names(in: folder).contains("diagram (rotated).png")
                && FileManager.default.fileExists(atPath: folder.appendingPathComponent("Converted/IMG_1.jpg").path)
        }
        #expect(done)
        // A HEIC put into the output folder by hand is not picked up either.
        let converted = folder.appendingPathComponent("Converted", isDirectory: true)
        try FileManager.default.createDirectory(at: converted, withIntermediateDirectories: true)
        _ = try Fixture.image(.heic, name: "IMG_2", in: converted)
        try await Task.sleep(for: .seconds(2.5))
        #expect(try names(in: folder) == ["Converted", "IMG_1.heic", "diagram (rotated).png", "diagram.png"])
        #expect(try names(in: folder.appendingPathComponent("Converted")) == ["IMG_1.jpg", "IMG_2.heic"])
        #expect(await log.fileCount == 2)
    }

    @Test func watcherHoldsFilesWhileOnLowBatteryAndRunsThemAfter() async throws {
        let folder = try Fixture.directory()
        let log = RunLog()
        let watcher = watcher(log: log, trash: try FolderTrash())
        defer { watcher.stop() }
        watcher.setRules([heicRule(folder)])
        watcher.hold("on battery at 15 %")
        try drop({ staging in [try Fixture.image(.heic, name: "IMG_1", in: staging)] }, into: folder)
        try await Task.sleep(for: .seconds(2))
        #expect(await log.runs.isEmpty)
        watcher.hold(nil)
        #expect(try await wait(20) { try names(in: folder).contains("IMG_1.jpg") })
    }

    @Test func runNowConvertsExistingFilesAndPausedRulesWatchNothing() async throws {
        let folder = try Fixture.directory()
        let old = try (1...2).map { try Fixture.image(.heic, name: "Old_\($0)", in: folder) }
        let log = RunLog()
        let watcher = watcher(log: log, trash: try FolderTrash())
        defer { watcher.stop() }
        let rule = heicRule(folder, created: Date().addingTimeInterval(3600)) // "only new files": the old ones aren't
        watcher.setRules([rule])
        let existing = RuleMatcher().existingFiles(for: rule, loopGuard: watcher.currentLoopGuard)
        #expect(existing.files.map(\.lastPathComponent) == old.map(\.lastPathComponent))
        watcher.runNow(rule, files: existing.files)
        #expect(try await wait(20) { try names(in: folder).filter { $0.hasSuffix(".jpg") }.count == 2 })
        #expect(RuleMatcher().existingFiles(for: rule, loopGuard: watcher.currentLoopGuard).files.isEmpty)

        // Pause all = no rules: nothing is watched, a new file stays as it is.
        watcher.setRules([])
        #expect(watcher.watchedFolders.isEmpty)
        _ = try Fixture.image(.heic, name: "New_1", in: folder)
        try await Task.sleep(for: .seconds(1.5))
        #expect(!(try names(in: folder).contains("New_1.jpg")))
        #expect(await log.fileCount == 2)
    }
}
