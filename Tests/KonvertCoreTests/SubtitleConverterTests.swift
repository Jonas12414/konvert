import Foundation
import Testing
import UniformTypeIdentifiers
@testable import KonvertCore

/// SRT ↔ VTT (T17k).
@Suite struct SubtitleConverterTests {
    let engine = ConversionEngine.shared

    /// SRT as Konvert writes it: LF, a blank line between cues, styling VTT also has.
    static let srt = [
        "1", "00:00:01,000 --> 00:00:02,500", "<i>Hallo</i> Welt",
        "",
        "2", "00:00:03,040 --> 00:00:05,000", "Tom & Jerry <b>laufen</b>", "zwei Zeilen: Grüße",
        "",
        "3", "01:02:03,004 --> 01:02:04,000", "a < b, <u>unterstrichen</u>",
    ].joined(separator: "\n") + "\n"

    func write(_ text: String, as ext: String, encoding: String.Encoding = .utf8) throws -> URL {
        let url = try Fixture.directory().appendingPathComponent("movie").appendingPathExtension(ext)
        try #require(text.data(using: encoding)).write(to: url)
        return url
    }

    @Test func wheelOffersTheOtherFormat() throws {
        #expect(engine.formats(for: [try write(Self.srt, as: "srt")]) == [.vtt])
        #expect(engine.formats(for: [try write("WEBVTT\n", as: "vtt")]).first == .srt)
        #expect(Format.with(id: "webvtt") == .vtt)
    }

    @Test func srtToVTTToSRTIsByteEqual() async throws {
        let vtt = try await engine.convert(try write(Self.srt, as: "srt"), to: .vtt)
        let text = try String(contentsOf: vtt, encoding: .utf8)
        #expect(text == [
            "WEBVTT", "",
            "1", "00:00:01.000 --> 00:00:02.500", "<i>Hallo</i> Welt", "",
            "2", "00:00:03.040 --> 00:00:05.000", "Tom &amp; Jerry <b>laufen</b>", "zwei Zeilen: Grüße", "",
            "3", "01:02:03.004 --> 01:02:04.000", "a &lt; b, <u>unterstrichen</u>",
        ].joined(separator: "\n") + "\n")
        let back = try await engine.convert(vtt, to: .srt, into: try Fixture.directory())
        #expect(try String(contentsOf: back, encoding: .utf8) == Self.srt)
    }

    @Test func srtStylingVTTDoesntKnowIsDropped() async throws {
        let srt = "1\r\n00:00:01,5 --> 00:00:02,000 X1:10 X2:20\r\n{\\an8}<font color=\"#ff0000\">Rot</font> <B>fett</B>\r\n\r\n"
        let vtt = try await engine.convert(try write(srt, as: "srt", encoding: .windowsCP1252), to: .vtt)
        #expect(try String(contentsOf: vtt, encoding: .utf8) == "WEBVTT\n\n1\n00:00:01.500 --> 00:00:02.000\nRot <b>fett</b>\n")
    }

    @Test func vttOnlyFeaturesAreDroppedForSRT() async throws {
        let vtt = """
        WEBVTT - with a title
        Kind: captions

        NOTE written by hand
        over two lines

        STYLE
        ::cue { color: yellow }

        intro
        00:01.000 --> 00:02.000 align:start position:10%
        <v Anna>Hallo</v> <c.yellow>gelb</c> &amp; <i.loud>laut</i>

        00:00:03.000 --> 00:00:04.000
        <ruby>漢<rt>kan</rt></ruby> &lt;3 &nbsp;ok<00:00:03.500> weiter

        """
        let srt = try await engine.convert(try write(vtt, as: "vtt"), to: .srt)
        #expect(try String(contentsOf: srt, encoding: .utf8) == [
            "1", "00:00:01,000 --> 00:00:02,000", "Hallo gelb & <i>laut</i>",
            "",
            "2", "00:00:03,000 --> 00:00:04,000", "漢kan <3 \u{00A0}ok weiter",
        ].joined(separator: "\n") + "\n")
    }

    @Test func timestamps() {
        #expect(Subtitles.timestamp("01:02:03,004") == 3_723_004)
        #expect(Subtitles.timestamp("02:03.5") == 123_500)
        #expect(Subtitles.timestamp("100:00:00.000") == 360_000_000)
        #expect(Subtitles.timestamp("nonsense") == nil)
        #expect(Subtitles.format(3_723_004, separator: ",") == "01:02:03,004")
        #expect(Subtitles.format(360_000_000, separator: ".") == "100:00:00.000")
    }
}
