import CoreGraphics
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import KonvertCore

/// A point `radius` from the centre, `degrees` clockwise from 12 o'clock (y up, like the wheel view).
func clock(_ degrees: CGFloat, radius: CGFloat) -> CGPoint {
    let radians = (90 - degrees) * .pi / 180
    return CGPoint(x: cos(radians) * radius, y: sin(radians) * radius)
}

@Suite struct WheelLayoutTests {
    @Test func upToTenSlicesIsOneRingMoreIsTwo() {
        #expect(WheelLayout(sliceCount: 0).sliceCount == 0)
        #expect(WheelLayout(sliceCount: 10).rings.map(\.slices) == [0..<10])
        #expect(WheelLayout(sliceCount: 11).rings.map(\.slices) == [0..<6, 6..<11])
        #expect(WheelLayout(sliceCount: 20).rings.map(\.slices) == [0..<6, 6..<20])
        #expect(WheelLayout(sliceCount: 31).sliceCount == WheelLayout.maxSlices)
        // The view is the outer ring plus the margin that still counts as a hit.
        let two = WheelLayout(sliceCount: 12)
        #expect(two.diameter == 2 * (two.outerRadius + WheelLayout.hitMargin))
        #expect(two.rings[0].outerRadius < two.rings[1].innerRadius)
    }

    @Test func sliceZeroIsAtTwelveThenClockwise() {
        let layout = WheelLayout(sliceCount: 4)
        #expect(layout.slice(at: clock(0, radius: 100)) == 0)
        #expect(layout.slice(at: clock(90, radius: 100)) == 1) // 3 o'clock
        #expect(layout.slice(at: clock(180, radius: 100)) == 2)
        #expect(layout.slice(at: clock(270, radius: 100)) == 3)
        // Slice 0 spans 12 o'clock ± 45°.
        #expect(layout.slice(at: clock(-44, radius: 100)) == 0)
        #expect(layout.slice(at: clock(44, radius: 100)) == 0)
        #expect(layout.slice(at: clock(46, radius: 100)) == 1)
        #expect(layout.slice(at: clock(-46, radius: 100)) == 3)
    }

    @Test func centreHoleCancelsAndTheMarginStillHits() {
        let layout = WheelLayout(sliceCount: 8)
        #expect(layout.slice(at: .zero) == nil)
        #expect(layout.slice(at: clock(0, radius: layout.holeRadius - 1)) == nil)
        #expect(layout.slice(at: clock(0, radius: layout.holeRadius + 1)) == 0)
        // Beyond the drawn wheel, up to the edge of the view: still the slice at that angle. The view's corners aren't.
        #expect(layout.slice(at: clock(0, radius: layout.outerRadius + WheelLayout.hitMargin - 1)) == 0)
        #expect(layout.slice(at: clock(45, radius: layout.outerRadius + 30)) == 1)
        #expect(layout.slice(at: clock(0, radius: layout.outerRadius + WheelLayout.hitMargin + 1)) == nil)
        #expect(layout.slice(at: CGPoint(x: layout.diameter / 2, y: layout.diameter / 2)) == nil)
    }

    @Test func everySlicesLabelCentreHitsThatSlice() {
        for count in 1...WheelLayout.maxSlices {
            let layout = WheelLayout(sliceCount: count)
            for index in 0..<count {
                #expect(layout.slice(at: layout.labelCenter(of: index)) == index, "\(count) slices, slice \(index)")
            }
        }
    }

    @Test func twoRingsSplitByRadius() {
        let layout = WheelLayout(sliceCount: 12) // 6 inside, 6 outside
        let inner = layout.rings[0], outer = layout.rings[1]
        #expect(layout.slice(at: clock(0, radius: inner.labelRadius)) == 0)
        #expect(layout.slice(at: clock(0, radius: outer.labelRadius)) == 6)
        #expect(layout.slice(at: clock(60, radius: inner.labelRadius)) == 1)
        #expect(layout.slice(at: clock(60, radius: outer.labelRadius)) == 7)
        #expect(layout.slice(at: clock(300, radius: outer.labelRadius)) == 11)
        // The gap between the rings goes to the nearer ring.
        let boundary = (inner.outerRadius + outer.innerRadius) / 2
        #expect(layout.slice(at: clock(0, radius: boundary - 0.5)) == 0)
        #expect(layout.slice(at: clock(0, radius: boundary + 0.5)) == 6)
        // Outer ring slices are centred at 12 o'clock too: slice 6 spans ±30°.
        #expect(layout.slice(at: clock(29, radius: outer.labelRadius)) == 6)
        #expect(layout.slice(at: clock(31, radius: outer.labelRadius)) == 7)
    }

    /// The point of two rings: no slice gets thinner than a full 10-slice wheel's, however many formats there are.
    @Test func slicesStayWideEnoughToHit() {
        func narrowestChord(_ layout: WheelLayout) -> CGFloat {
            layout.rings.map { ring in
                let point = layout.labelCenter(of: ring.slices.lowerBound)
                return 2 * hypot(point.x, point.y) * sin(ring.step / 2)
            }.min() ?? 0
        }
        let tenOnOneRing = narrowestChord(WheelLayout(sliceCount: 10))
        #expect(tenOnOneRing > 60)
        for count in 11...WheelLayout.maxSlices {
            #expect(narrowestChord(WheelLayout(sliceCount: count)) >= tenOnOneRing, "\(count) slices")
        }
    }
}

@Suite struct SliceArmingTests {
    @Test func aSliceArmsAfterTheDwell() {
        var arming = SliceArming(dwell: 0.15)
        var changed = arming.update(hovering: 0, at: 10)
        #expect(!changed)
        #expect(arming.armed == nil && arming.pending == 0)
        #expect(abs((arming.armsAt ?? 0) - 10.15) < 1e-9)
        changed = arming.update(hovering: 0, at: 10.1)
        #expect(!changed)
        changed = arming.update(hovering: 0, at: 10.16)
        #expect(changed)
        #expect(arming.armed == 0 && arming.pending == nil && arming.armsAt == nil)
    }

    @Test func sweepingAcrossSlicesArmsNothing() {
        var arming = SliceArming(dwell: 0.15)
        for (step, slice) in [0, 1, 2, 3].enumerated() {
            arming.update(hovering: slice, at: Double(step) * 0.05)
        }
        #expect(arming.armed == nil)
    }

    /// Jonas aimed for JPG and got GIF: a drop that slips onto a neighbour while the button goes up keeps the slice
    /// the cursor rested on, until the neighbour has had its own dwell.
    @Test func aSlipOntoTheNeighbourKeepsTheArmedSlice() {
        var arming = SliceArming(dwell: 0.15)
        arming.update(hovering: 0, at: 0)
        arming.update(hovering: 0, at: 0.5)
        #expect(arming.armed == 0)
        arming.update(hovering: 1, at: 1.0)
        arming.update(hovering: 1, at: 1.1) // the drop
        #expect(arming.armed == 0 && arming.pending == 1)
        arming.update(hovering: 1, at: 1.16)
        #expect(arming.armed == 1)
        // Back and forth within the dwell: the armed slice never changes.
        arming.update(hovering: 2, at: 2.0)
        arming.update(hovering: 1, at: 2.05)
        #expect(arming.armed == 1 && arming.pending == nil)
    }

    @Test func theCentreHoleDisarmsAtOnce() {
        var arming = SliceArming(dwell: 0.15)
        arming.update(hovering: 3, at: 0)
        arming.update(hovering: 3, at: 0.2)
        #expect(arming.armed == 3)
        let changed = arming.update(hovering: nil, at: 0.21)
        #expect(changed)
        #expect(arming.armed == nil && arming.pending == nil)
    }

    @Test func greyedOutSlicesNeverArm() {
        var arming = SliceArming(dwell: 0.15)
        arming.update(hovering: 2, enabled: false, at: 0)
        arming.update(hovering: 2, enabled: false, at: 1)
        #expect(arming.armed == nil)
        #expect(arming.armsAt == nil, "nothing left to wait for")
        // Moving from an armed slice onto a greyed-out one disarms only after the dwell, like any other move.
        arming.update(hovering: 0, at: 2)
        arming.update(hovering: 0, at: 2.2)
        arming.update(hovering: 2, enabled: false, at: 3)
        #expect(arming.armed == 0)
        arming.update(hovering: 2, enabled: false, at: 3.2)
        #expect(arming.armed == nil)
    }

    @Test func aSliceGreyedOutWhileArmedDisarms() {
        var arming = SliceArming(dwell: 0.15)
        arming.update(hovering: 4, at: 0)
        arming.update(hovering: 4, at: 0.2)
        let changed = arming.update(hovering: 4, enabled: false, at: 0.3) // the probe answered: no audio track
        #expect(changed)
        #expect(arming.armed == nil)
    }
}

@Suite struct GestureTests {
    @Test func shiftShowsFormatsAndShiftOptionTools() {
        let gesture = GestureModifier.shift
        #expect(gesture.mode(for: [.shift]) == .formats)
        #expect(gesture.mode(for: [.shift, .option]) == .tools)
        #expect(gesture.mode(for: [.shift, .control]) == .formats)
        #expect(gesture.mode(for: []) == nil)
        #expect(gesture.mode(for: [.option]) == nil)
        #expect(gesture.mode(for: [.control]) == nil)
    }

    /// Next to Tangerine (which reacts to ⇧), Konvert waits for ⇧⌃; the tools stay one ⌥ away.
    @Test func shiftControlLeavesPlainShiftAlone() {
        let gesture = GestureModifier.shiftControl
        #expect(gesture.mode(for: [.shift]) == nil)
        #expect(gesture.mode(for: [.shift, .option]) == nil)
        #expect(gesture.mode(for: [.shift, .control]) == .formats)
        #expect(gesture.mode(for: [.shift, .control, .option]) == .tools)
        #expect(gesture.mode(for: [.control]) == nil)
        #expect(gesture.symbol == "⇧⌃")
        #expect(GestureModifier(rawValue: gesture.rawValue) == gesture)
    }
}

@Suite struct WheelFilterTests {
    @Test func hiddenFormatsArePerKindOfDraggedFile() {
        var filter = WheelFilter()
        filter.setHidden(true, .gif, for: .image)
        filter.setHidden(true, .ico, for: .image)
        let offered: [Format] = [.jpg, .gif, .ico, .mp4]
        #expect(filter.visible(offered, for: [.png]) == [.jpg, .mp4])
        // GIF stays for videos.
        #expect(filter.visible(offered, for: [.quickTimeMovie]) == offered)
        // A mixed selection hides what any of its kinds hides.
        #expect(filter.visible(offered, for: [.quickTimeMovie, .heic]) == [.jpg, .mp4])
        filter.setHidden(false, .gif, for: .image)
        #expect(filter.visible(offered, for: [.png]) == [.jpg, .gif, .mp4])
    }

    @Test func draggedFilesSortIntoKinds() {
        #expect(WheelFilter.sourceKind(of: .png) == .image)
        #expect(WheelFilter.sourceKind(of: .heic) == .image)
        #expect(WheelFilter.sourceKind(of: .quickTimeMovie) == .video)
        #expect(WheelFilter.sourceKind(of: .mpeg4Movie) == .video)
        #expect(WheelFilter.sourceKind(of: .mp3) == .audio)
        #expect(WheelFilter.sourceKind(of: .pdf) == .document)
        #expect(WheelFilter.sourceKind(of: .plainText) == .document)
        #expect(WheelFilter.sourceKind(of: UTType(filenameExtension: "docx")!) == .document)
        #expect(WheelFilter.sourceKind(of: UTType(filenameExtension: "srt")!) == .document)
        #expect(WheelFilter.sourceKind(of: UTType(filenameExtension: "csv")!) == .data)
        #expect(WheelFilter.sourceKind(of: UTType(filenameExtension: "xlsx")!) == .data)
        #expect(WheelFilter.sourceKind(of: UTType(filenameExtension: "json")!) == .data)
        #expect(WheelFilter.sourceKind(of: UTType(filenameExtension: "zip")!) == .archive)
        #expect(WheelFilter.sourceKind(of: UTType(filenameExtension: "rar")!) == .archive)
        #expect(WheelFilter.sourceKind(of: .folder) == .archive)
    }

    /// "→ ZIP / 7z / TAR.GZ" go to any file's wheel, after its own formats and only while it stays one ring.
    @Test func archiveSlicesKeepOneRing() {
        let engine = ConversionEngine.shared
        let filter = WheelFilter()
        func wheel(_ types: [UTType]) -> [Format] {
            filter.visible(engine.formats(for: types[0]) + engine.packFormats(forTypes: types), for: types)
        }
        let csv = UTType(filenameExtension: "csv")!, zip = UTType(filenameExtension: "zip")!
        #expect(wheel([csv]) == [.xlsx, .json, .pdf, .zip, .sevenZip, .tarGz])
        #expect(wheel([.folder]) == [.zip, .sevenZip, .tarGz, .tarXz])
        #expect(wheel([zip]) == [.extract, .sevenZip, .tarGz, .tarXz])
        // A photo's ten formats fill the ring (eleven with AVIF: two rings): no archive slices.
        let photo = wheel([.jpeg])
        #expect(photo.count == (FFmpegCapabilities.shared.avif && MediaConverter.available ? 11 : 10))
        #expect(photo.allSatisfy { !$0.isPack })
        // Nine formats leave room for one.
        let nine: [Format] = [.jpg, .png, .heic, .webp, .tiff, .gif, .bmp, .jp2, .ico]
        #expect(filter.visible(nine + ArchiveConverter.packFormats, for: [.png]) == nine + [.zip])
        // A mixed selection with nothing in common: one archive of everything.
        #expect(filter.visible(ArchiveConverter.packFormats, for: [.pdf, zip]) == [.zip, .sevenZip, .tarGz])
        // Hidden in Settings for that kind: gone.
        var hidden = WheelFilter()
        hidden.setHidden(true, .sevenZip, for: .data)
        #expect(hidden.visible([.xlsx, .json, .pdf] + ArchiveConverter.packFormats, for: [csv]) == [.xlsx, .json, .pdf, .zip, .tarGz])
        #expect(WheelLayout(sliceCount: wheel([csv]).count).rings.count == 1)
    }

    @Test func settingsListsWhatTheWheelCanOffer() {
        let engine = ConversionEngine.shared
        let images = engine.catalog(for: FormatKind.image)
        for format in [Format.jpg, .png, .heic, .gif, .pdf, .combinedPDF] {
            #expect(images.contains(format), "\(format)")
        }
        #expect(images == Format.all.filter(images.contains), "catalog order")
        let documents = engine.catalog(for: FormatKind.document)
        for format in [Format.pdf, .txt, .smallerPDF, .combinedPDF, .docx] {
            #expect(documents.contains(format), "\(format)")
        }
        #expect(engine.catalog(for: FormatKind.archive) == [.extract, .zip, .sevenZip, .tarGz, .tarXz])
        #expect(engine.catalog(for: FormatKind.data) == [.pdf, .csv, .xlsx, .json, .zip, .sevenZip, .tarGz])
        #expect(documents.contains(.srt) && documents.contains(.vtt))
        if MediaConverter.available {
            let ffmpeg = FFmpegCapabilities.shared
            let video: [Format] = [.gif, .mp4] + (ffmpeg.sdrMP4 ? [.sdrMP4] : []) + [.mov] + (ffmpeg.webm ? [.webm] : [])
                + (ffmpeg.h264 ? [.mkv] : []) + [.mp3, .m4a, .wav, .zip, .sevenZip, .tarGz]
            #expect(engine.catalog(for: FormatKind.video) == video)
            #expect(images.contains(.avif) == ffmpeg.avif)
            #expect(engine.catalog(for: FormatKind.audio) == [.mp3, .m4a, .wav, .aiff, .flac, .zip, .sevenZip, .tarGz])
        }
    }
}

@Suite struct FileSizeTests {
    @Test func filesAndFoldersAddUp() throws {
        let dir = try Fixture.directory()
        let a = dir.appendingPathComponent("a.bin"), folder = dir.appendingPathComponent("pages", isDirectory: true)
        try Data(count: 1500).write(to: a)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(count: 1000).write(to: folder.appendingPathComponent("1.jpg"))
        try Data(count: 500).write(to: folder.appendingPathComponent("2.jpg"))
        #expect(FileSize.total(of: a) == 1500)
        #expect(FileSize.total(of: folder) == 1500)
        #expect(FileSize.total(of: [a, folder]) == 3000)
        #expect(FileSize.total(of: dir.appendingPathComponent("missing")) == 0)
        #expect(FileSize.formatted(2_400_000) == ByteCountFormatter.string(fromByteCount: 2_400_000, countStyle: .file))
    }
}

/// The done toast's "in Documents › KAS" line.
@Suite struct OutputLocationTests {
    @Test func namesTheFolderTheFilesWentTo() throws {
        let home = try Fixture.directory()
        let kas = home.appendingPathComponent("Documents/KAS", isDirectory: true)
        try FileManager.default.createDirectory(at: kas, withIntermediateDirectories: true)
        let downloads = home.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)

        #expect(OutputLocation.describe([kas.appendingPathComponent("Bericht.pdf")], home: home) == "in Documents › KAS")
        #expect(OutputLocation.describe([downloads.appendingPathComponent("IMG_1.jpg"),
                                         downloads.appendingPathComponent("IMG_2.jpg")], home: home) == "in Downloads")
        // A folder output (Split pages) counts by the folder it's in.
        #expect(OutputLocation.describe([kas.appendingPathComponent("Bericht pages", isDirectory: true)], home: home)
                == "in Documents › KAS")
        #expect(OutputLocation.describe([kas.appendingPathComponent("a.pdf"), downloads.appendingPathComponent("b.pdf")],
                                        home: home) == "in 2 folders")
        #expect(OutputLocation.describe([home.appendingPathComponent("x.pdf")], home: home) == "in your home folder")
        #expect(OutputLocation.describe([], home: home) == nil)
    }
}
