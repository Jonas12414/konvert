import Foundation
import Testing
import UniformTypeIdentifiers
@testable import KonvertCore

/// Archives (T17k): `/usr/bin/tar` and `/usr/bin/ditto` only. Fixtures, including hostile archives, are built here.
/// Serialized: dozens of tar/ditto runs at once starve the timing tests (promise timeouts) elsewhere in the suite.
@Suite(.serialized) struct ArchiveConverterTests {
    let engine = ConversionEngine.shared
    let fm = FileManager.default

    /// Daten/ with a nested folder, umlaut names, an empty folder and a relative symlink.
    func folder(in dir: URL? = nil) throws -> URL {
        let root = try (dir ?? Fixture.directory()).appendingPathComponent("Daten", isDirectory: true)
        try fm.createDirectory(at: root.appendingPathComponent("Unterordner/Tiefer", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("Leer", isDirectory: true), withIntermediateDirectories: true)
        try Data("Grüße aus Köln\n".utf8).write(to: root.appendingPathComponent("Grüße.txt"))
        try Data("ä".utf8).write(to: root.appendingPathComponent("Unterordner/Tiefer/Ärger ß.md"))
        try Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 * 7) }).write(to: root.appendingPathComponent("Unterordner/bin.dat"))
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("Unterordner/link.txt").path, withDestinationPath: "../Grüße.txt")
        return root
    }

    /// Relative path → "file:<bytes>", "dir", "link:<target>", NFC-normalized so ZIP's and APFS's forms compare equal.
    func tree(_ root: URL) throws -> [String: String] {
        var result: [String: String] = [:]
        let base = root.resolvingSymlinksInPath().path
        guard let walker = fm.enumerator(atPath: base) else { return result }
        for case let relative as String in walker {
            let path = base + "/" + relative
            let key = relative.precomposedStringWithCanonicalMapping
            let attributes = try fm.attributesOfItem(atPath: path)
            switch attributes[.type] as? FileAttributeType {
            case .typeSymbolicLink: result[key] = "link:" + (try fm.destinationOfSymbolicLink(atPath: path)).precomposedStringWithCanonicalMapping
            case .typeDirectory: result[key] = "dir"
            default: result[key] = "file:" + (try Data(contentsOf: URL(fileURLWithPath: path))).base64EncodedString()
            }
        }
        return result
    }

    /// Fixtures are written like Konvert writes archives, without Finder metadata: files here carry xattrs
    /// (`com.apple.provenance`), which bsdtar would add as `._` entries ahead of the ones a test names.
    func tar(_ arguments: [String], in directory: URL) async throws {
        let clean = arguments.first == "-c" ? ["--no-mac-metadata"] : []
        try await Tools.run(ArchiveConverter.tarPath, ["-C", directory.path] + clean + arguments,
                            environment: SafeExtraction.environment)
    }

    // MARK: wheel

    @Test func wheelSlicesForArchivesFilesAndFolders() throws {
        let zip = UTType(filenameExtension: "zip")!
        #expect(engine.formats(for: zip) == [.extract, .sevenZip, .tarGz, .tarXz])
        #expect(engine.formats(for: UTType(filenameExtension: "rar")!) == [.extract, .zip, .sevenZip, .tarGz, .tarXz])
        #expect(engine.packFormats(forTypes: [zip]).isEmpty)
        #expect(engine.packFormats(forTypes: [.folder]) == [.zip, .sevenZip, .tarGz, .tarXz])
        #expect(engine.packFormats(forTypes: [.pdf, zip]) == [.zip, .sevenZip, .tarGz, .tarXz])
        let tgz = try Fixture.directory().appendingPathComponent("backup.tar.gz")
        try Data().write(to: tgz)
        #expect(ConversionEngine.contentType(of: tgz)?.identifier == "org.gnu.gnu-zip-tar-archive")
        #expect(engine.formats(for: [tgz]) == [.extract, .zip, .sevenZip, .tarXz])
        #expect(engine.isAlready(tgz, .tarGz))
        #expect(ArchiveConverter.baseName(of: tgz) == "backup")
        #expect(!ArchiveConverter.isArchive(UTType(filenameExtension: "docx")!))
        #expect(!ArchiveConverter.isArchive(UTType(filenameExtension: "gz")!))
        #expect(Format.with(id: "tgz") == .tarGz)
        #expect(ArchiveConverter().limit(for: tgz) == ArchiveConverter.minExpandedBytes)
    }

    // MARK: round trips

    @Test(arguments: [Format.zip, .sevenZip, .tarGz, .tarXz])
    func folderRoundTrips(_ format: Format) async throws {
        let source = try folder()
        let expected = try tree(source)
        #expect(expected["Leer"] == "dir")
        #expect(expected["Unterordner/link.txt"] == "link:../Grüße.txt")
        let archive = try await engine.convert(source, to: format)
        #expect(archive.lastPathComponent == "Daten." + format.fileExtension)
        // Extract next to a copy of the archive in an empty folder: one top-level folder comes back as itself.
        let place = try Fixture.directory()
        let copy = place.appendingPathComponent(archive.lastPathComponent)
        try fm.copyItem(at: archive, to: copy)
        let extracted = try await engine.convert(copy, to: .extract)
        #expect(extracted.lastPathComponent == "Daten")
        #expect(try tree(extracted) == expected)
        // Again: Finder-style " 2", never overwriting.
        let second = try await engine.convert(copy, to: .extract)
        #expect(second.lastPathComponent == "Daten 2")
    }

    @Test func convertsBetweenArchiveFormats() async throws {
        let source = try folder()
        let expected = try tree(source)
        var archive = try await engine.convert(source, to: .zip)
        for format in [Format.sevenZip, .tarGz, .zip, .tarXz, .sevenZip] {
            archive = try await engine.convert(archive, to: format, into: try Fixture.directory())
            #expect(archive.lastPathComponent == "Daten." + format.fileExtension)
        }
        let extracted = try await engine.convert(archive, to: .extract, into: try Fixture.directory())
        #expect(try tree(extracted) == expected)
    }

    @Test func zipIsFinderCompatible() async throws {
        let source = try folder()
        let zip = try await engine.convert(source, to: .zip)
        // Finder's Archive Utility format: ditto reads it back with resource-fork handling.
        let out = try Fixture.directory()
        try await Tools.run(ArchiveConverter.dittoPath, ["-x", "-k", zip.path, out.path])
        #expect(try tree(out.appendingPathComponent("Daten")) == tree(source))
    }

    @Test func severalItemsBecomeOneArchive() async throws {
        let dir = try Fixture.directory()
        let source = try folder(in: dir)
        let pdf = dir.appendingPathComponent("report.pdf")
        try Data("%PDF-1.4".utf8).write(to: pdf)
        let other = try Fixture.directory().appendingPathComponent("report.pdf") // same name, other folder
        try Data("second".utf8).write(to: other)
        // A single file keeps its extension, like Finder's Compress.
        let made = try await engine.convert(pdf, to: .zip)
        #expect(made.lastPathComponent == "report.pdf.zip")
        let existingZip = dir.appendingPathComponent("old.zip")
        try fm.moveItem(at: made, to: existingZip)

        for format in [Format.zip, .sevenZip, .tarGz] {
            let inputs = [source, pdf, other, existingZip]
            #expect(engine.packsTogether(inputs, as: format))
            #expect(engine.inputs(inputs, toConvertTo: format) == inputs, "the ZIP among them goes in too")
            let result = await engine.convertAll(inputs, to: format)
            #expect(result.errors.isEmpty, "\(result.errors)")
            let archive = try #require(result.outputs.first)
            #expect(result.outputs.count == 1)
            #expect(archive.deletingPathExtension().lastPathComponent.hasPrefix("Archive"))
            let out = try Fixture.directory()
            let extracted = try await engine.convert(archive, to: .extract, into: out)
            let names = Set(try fm.contentsOfDirectory(atPath: extracted.path))
            #expect(names == ["Daten", "report.pdf", "report 2.pdf", "old.zip"])
        }
        // Archives only: each is converted on its own.
        #expect(!engine.packsTogether([existingZip, existingZip], as: .sevenZip))
    }

    @Test func aSingleFileArchiveExtractsToThatFile() async throws {
        let dir = try Fixture.directory()
        let note = dir.appendingPathComponent("Notiz.txt")
        try Data("hi".utf8).write(to: note)
        let zip = try await engine.convert(note, to: .zip)
        let out = try Fixture.directory()
        let extracted = try await engine.convert(zip, to: .extract, into: out)
        #expect(extracted.lastPathComponent == "Notiz.txt")
        #expect(try Data(contentsOf: extracted) == Data("hi".utf8))
        #expect(try await engine.convert(zip, to: .extract, into: out).lastPathComponent == "Notiz 2.txt")
    }

    /// RAR can't be written with what macOS ships; a stored RAR 4 archive built byte by byte proves bsdtar reads it.
    @Test func readsRAR() async throws {
        let rar = try Fixture.directory().appendingPathComponent("Paket.rar")
        try Self.storedRAR(name: "Grüße.txt", data: Data("aus dem RAR\n".utf8)).write(to: rar)
        #expect(engine.formats(for: [rar]).first == .extract)
        let extracted = try await engine.convert(rar, to: .extract, into: try Fixture.directory())
        #expect(extracted.lastPathComponent.precomposedStringWithCanonicalMapping == "Grüße.txt")
        #expect(try Data(contentsOf: extracted) == Data("aus dem RAR\n".utf8))
        let zip = try await engine.convert(rar, to: .zip, into: try Fixture.directory())
        #expect(zip.lastPathComponent == "Paket.zip")
    }

    static func storedRAR(name: String, data: Data) -> Data {
        func crc16(_ bytes: Data) -> UInt16 { UInt16(truncatingIfNeeded: CRC32.checksum(bytes)) }
        var out = Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00])
        var main = Data([0x73])
        main.appendLE(UInt16(0)) // flags
        main.appendLE(UInt16(13)) // header size
        main.append(contentsOf: [0, 0, 0, 0, 0, 0])
        out.appendLE(crc16(main))
        out.append(main)
        let nameBytes = Data(name.utf8)
        var file = Data([0x74])
        file.appendLE(UInt16(0x8000 | 0x0200)) // long block, Unicode name
        file.appendLE(UInt16(32 + nameBytes.count))
        file.appendLE(UInt32(data.count)) // packed
        file.appendLE(UInt32(data.count)) // unpacked
        file.append(3) // Unix
        file.appendLE(CRC32.checksum(data))
        file.appendLE(UInt32(0x5354_0000)) // DOS time 2021-10-20
        file.append(20) // version 2.0
        file.append(0x30) // stored
        file.appendLE(UInt16(nameBytes.count))
        file.appendLE(UInt32(0o100644))
        file.append(nameBytes)
        out.appendLE(crc16(file))
        out.append(file)
        out.append(data)
        var end = Data([0x7B])
        end.appendLE(UInt16(0x4000))
        end.appendLE(UInt16(7))
        out.appendLE(crc16(end))
        out.append(end)
        return out
    }

    // MARK: guards

    /// Nothing may appear next to the archive, nor anywhere outside the place it was extracted to.
    func expectRefused(_ archive: URL, reason: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let place = archive.deletingLastPathComponent()
        let before = Set(try fm.contentsOfDirectory(atPath: place.path))
        do {
            let result = try await engine.convert(archive, to: .extract)
            Issue.record("extracted to \(result.path)", sourceLocation: sourceLocation)
        } catch {
            #expect(error.localizedDescription.contains(reason), "\(error.localizedDescription)", sourceLocation: sourceLocation)
        }
        #expect(Set(try fm.contentsOfDirectory(atPath: place.path)) == before, sourceLocation: sourceLocation)
        // Converting to another format extracts first, so it is refused as well.
        await #expect(throws: (any Error).self, sourceLocation: sourceLocation) {
            _ = try await engine.convert(archive, to: archive.pathExtension == "zip" ? .sevenZip : .zip)
        }
    }

    @Test(arguments: ["zip", "tar", "7z"])
    func traversalIsRefused(_ format: String) async throws {
        let dir = try Fixture.directory()
        let work = dir.appendingPathComponent("src", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        try Data("evil".utf8).write(to: work.appendingPathComponent("evil"))
        try Data("fine".utf8).write(to: work.appendingPathComponent("fine"))
        let archive = dir.appendingPathComponent("trav.\(format)")
        let formatFlag = ["zip": ["--format", "zip"], "tar": [], "7z": ["--format", "7zip"]][format]!
        // "fine" first: a stream that is already writing must stop and leave nothing behind.
        try await tar(["-c", "-P", "-f", archive.path] + formatFlag + ["-s", ",^evil$,../evil,", "fine", "evil"], in: work)
        let listing = try await Tools.capture(ArchiveConverter.tarPath, ["-tf", archive.path], environment: SafeExtraction.environment)
        #expect(listing.contains("../evil"))
        try await expectRefused(archive, reason: "../evil points outside the folder")
        #expect(!fm.fileExists(atPath: dir.appendingPathComponent("evil").path))
        #expect(!fm.fileExists(atPath: dir.deletingLastPathComponent().appendingPathComponent("evil").path))
    }

    @Test func absolutePathsAreRefused() async throws {
        let dir = try Fixture.directory()
        try Data("evil".utf8).write(to: dir.appendingPathComponent("evil"))
        let target = "/tmp/konvert-absolute-\(UUID().uuidString)"
        let archive = dir.appendingPathComponent("abs.tar")
        try await tar(["-c", "-P", "-f", archive.path, "-s", ",^evil$,\(target),", "evil"], in: dir)
        try await expectRefused(archive, reason: "absolute path \(target)")
        #expect(!fm.fileExists(atPath: target))
    }

    @Test func symlinkEscapesAreRefused() async throws {
        // An absolute link, a relative link climbing out, a chain whose links look fine one by one, and a file written
        // through an (internal) link.
        let cases: [(name: String, links: [(String, String)], files: [String], reason: String)] = [
            ("absolute", [("esc", "/etc")], [], "link esc points to /etc"),
            ("climb", [("sub/up", "../../outside")], ["sub/keep"], "points outside the folder"),
            ("chain", [("d/l1", ".."), ("l2", "d/l1/..")], ["d/keep"], "link l2 points outside the folder"),
            ("through", [("link", "real")], ["real/x", "link/evil"], "is a link"),
        ]
        for item in cases {
            let dir = try Fixture.directory()
            let src = dir.appendingPathComponent("src", isDirectory: true)
            for file in item.files where !file.hasPrefix("link/") {
                try fm.createDirectory(at: src.appendingPathComponent(file).deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("x".utf8).write(to: src.appendingPathComponent(file))
            }
            for (path, target) in item.links {
                try fm.createDirectory(at: src.appendingPathComponent(path).deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.createSymbolicLink(atPath: src.appendingPathComponent(path).path, withDestinationPath: target)
            }
            let archive = dir.appendingPathComponent("\(item.name).tar")
            var names = item.links.map(\.0) + item.files.filter { !$0.hasPrefix("link/") }
            var rename: [String] = []
            if item.name == "through" {
                // "real/x" is stored a second time as "link/evil", after the link.
                try Data("x".utf8).write(to: src.appendingPathComponent("real/evil"))
                names = ["real/x", "link", "real/evil"]
                rename = ["-s", ",^real/evil$,link/evil,"]
            }
            try await tar(["-c", "-f", archive.path] + rename + names, in: src)
            try await expectRefused(archive, reason: item.reason)
        }
    }

    @Test func linksInsideTheFolderAreFine() async throws {
        let dir = try Fixture.directory()
        let src = dir.appendingPathComponent("App", isDirectory: true)
        try fm.createDirectory(at: src.appendingPathComponent("Versions/A"), withIntermediateDirectories: true)
        try Data("bin".utf8).write(to: src.appendingPathComponent("Versions/A/App"))
        try fm.createSymbolicLink(atPath: src.appendingPathComponent("Versions/Current").path, withDestinationPath: "A")
        try fm.createSymbolicLink(atPath: src.appendingPathComponent("App").path, withDestinationPath: "Versions/Current/App")
        let zip = try await engine.convert(src, to: .zip)
        let extracted = try await engine.convert(zip, to: .extract, into: try Fixture.directory())
        #expect(try tree(extracted) == tree(src))
        #expect(try String(contentsOf: extracted.appendingPathComponent("App"), encoding: .utf8) == "bin")
    }

    @Test func expansionCapStopsZipBombs() async throws {
        let dir = try Fixture.directory()
        let zeros = dir.appendingPathComponent("zeros.bin")
        try Data(count: 51_000_000).write(to: zeros)
        let bomb = try await engine.convert(zeros, to: .zip)
        let size = Int64(FileSize.total(of: bomb))
        #expect(size < 200_000, "51 MB of zeros pack to ~50 KB, a ratio of 1000:1")
        // 100 × ~50 KB is 5 MB, so the 50 MB floor is the cap here: the 51 MB file trips it.
        #expect(ArchiveConverter().limit(for: bomb) == ArchiveConverter.minExpandedBytes)
        try await expectRefused(bomb, reason: "zip bomb guard")

        // The same cap through an explicit limit, on an honest archive: 1 byte too few.
        let text = dir.appendingPathComponent("text.txt")
        try Data(repeating: UInt8(ascii: "a"), count: 1000).write(to: text)
        let small = try await engine.convert(text, to: .tarGz)
        let tight = ConversionEngine(converters: [ArchiveConverter(expansionLimit: 999)])
        await #expect(throws: ConversionError.self) { _ = try await tight.convert(small, to: .extract, into: try Fixture.directory()) }
        let exact = ConversionEngine(converters: [ArchiveConverter(expansionLimit: 1000)])
        _ = try await exact.convert(small, to: .extract, into: try Fixture.directory())
        // 100× between the floor and 20 GB.
        #expect(ArchiveConverter.limit(forArchiveSize: 0) == 50_000_000)
        #expect(ArchiveConverter.limit(forArchiveSize: 1_000_000) == 100_000_000)
        #expect(ArchiveConverter.limit(forArchiveSize: 199_000_000) == 19_900_000_000)
        #expect(ArchiveConverter.limit(forArchiveSize: 300_000_000_000) == 20_000_000_000)
    }

    @Test func emptyAndBrokenArchives() async throws {
        let dir = try Fixture.directory()
        let empty = dir.appendingPathComponent("empty.tar")
        try Data(count: 10240).write(to: empty)
        await #expect(throws: ConversionError.self) { _ = try await engine.convert(empty, to: .extract) }
        let broken = dir.appendingPathComponent("broken.zip")
        try Data("PK\u{3}\u{4}not really a zip".utf8).write(to: broken)
        do {
            _ = try await engine.convert(broken, to: .extract)
            Issue.record("expected a failure")
        } catch {
            #expect(error.localizedDescription == "Couldn't read broken.zip")
        }
        #expect(try fm.contentsOfDirectory(atPath: dir.path).sorted() == ["broken.zip", "empty.tar"])
    }

    @Test func passwordProtectedArchivesSaySo() async throws {
        let dir = try Fixture.directory()
        try Data("geheim".utf8).write(to: dir.appendingPathComponent("note.txt"))
        let archive = dir.appendingPathComponent("locked.zip")
        try await tar(["-c", "--format", "zip", "--options", "zip:encryption=zipcrypt", "--passphrase", "pw", "-f", archive.path,
                       "note.txt"], in: dir)
        do {
            _ = try await engine.convert(archive, to: .extract)
            Issue.record("expected a failure")
        } catch {
            #expect(error.localizedDescription == "Can't convert password-protected locked.zip")
        }
    }

    @Test func cancellingStopsTheExtraction() async throws {
        let dir = try Fixture.directory()
        let big = dir.appendingPathComponent("big.bin")
        try Data(count: 4_000_000).write(to: big)
        let archive = try await engine.convert(big, to: .tarGz)
        let out = try Fixture.directory()
        // Cancelled before bsdtar starts or while it streams: either way nothing is placed.
        let task = Task { try await ConversionEngine(converters: [ArchiveConverter(expansionLimit: 1 << 40)])
            .convert(archive, to: .extract, into: out) }
        task.cancel()
        await #expect(throws: (any Error).self) { _ = try await task.value }
        #expect(try fm.contentsOfDirectory(atPath: out.path).isEmpty)
    }

    /// A modification time of 2^63 - 1 seconds crashed the app (the Double doesn't fit an Int).
    @Test func absurdModificationTimesDontCrash() async throws {
        func block(_ name: String, type: Character, _ content: String) -> Data {
            var header = [UInt8](repeating: 0, count: 512)
            func put(_ text: String, at offset: Int) { header.replaceSubrange(offset..<(offset + text.utf8.count), with: text.utf8) }
            put(name, at: 0)
            put("0000644", at: 100)
            put("0000000", at: 108)
            put("0000000", at: 116)
            put(String(format: "%011o", content.utf8.count), at: 124)
            put("00000000000", at: 136)
            put("        ", at: 148)
            put(String(type), at: 156)
            put("ustar\u{0}00", at: 257)
            put(String(format: "%06o\u{0} ", header.reduce(0) { $0 + Int($1) }), at: 148)
            let padding = Int(TarStreamWriter.padding(Int64(content.utf8.count)))
            return Data(header) + Data(content.utf8) + Data(count: padding)
        }
        let dir = try Fixture.directory()
        let archive = dir.appendingPathComponent("time.tar")
        try (block("pax", type: "x", "29 mtime=9223372036854775807\n") + block("a.txt", type: "0", "hi") + Data(count: 1024))
            .write(to: archive)
        let file = try await engine.convert(archive, to: .extract)
        #expect(try String(contentsOf: file, encoding: .utf8) == "hi")

        #expect(TarStreamWriter.timeSpec(1_700_000_000.9).tv_sec == 1_700_000_000)
        #expect(TarStreamWriter.timeSpec(-5).tv_sec == -5)
        for absurd in [Double(Int64.max), -1e300, .infinity, .nan] { #expect(TarStreamWriter.timeSpec(absurd).tv_sec == 0) }
    }

    // MARK: tar stream parsing

    @Test func tarHeaderFields() {
        var field = ArraySlice(Array("0000644\0".utf8))
        #expect(TarStreamWriter.number(field) == 0o644)
        field = ArraySlice([0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x01, 0x00])
        #expect(TarStreamWriter.number(field) == 256)
        let record = " path=Daten/Grüße.txt\n"
        let length = record.utf8.count + 2 // its own two digits
        #expect(TarStreamWriter.parsePax(Array("\(length)\(record)".utf8))["path"] == "Daten/Grüße.txt")
        #expect(TarStreamWriter.padding(512) == 0)
        #expect(TarStreamWriter.padding(1) == 511)
    }
}
