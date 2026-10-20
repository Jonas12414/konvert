import Foundation

/// What the installed ffmpeg can encode and filter, from `ffmpeg -encoders` and `ffmpeg -filters`. Probed once per
/// process (like `MediaProbeCache` probes a file once) and cached; slices whose encoder is missing are hidden, not
/// greyed out: a Homebrew ffmpeg has libvpx-vp9, libopus and libsvtav1, a minimal LGPL build may not.
/// Tests inject a fake list (`MediaConverter(capabilities:)`, `ImageConverter(capabilities:)`).
public struct FFmpegCapabilities: Sendable, Equatable {
    public var encoders: Set<String>
    public var filters: Set<String>

    public init(encoders: Set<String>, filters: Set<String>) {
        self.encoders = encoders
        self.filters = filters
    }

    /// No ffmpeg at all.
    public static let empty = FFmpegCapabilities(encoders: [], filters: [])

    /// The installed ffmpeg's, probed on first use (two short runs, ~0.1 s). Never probed for files that aren't images
    /// or media: the converters ask only after their type check, so a `konvert-cli` child converting a PDF never runs it.
    /// The app warms it up at launch (`warmUp()`), so the first wheel doesn't wait.
    public static let shared: FFmpegCapabilities = probe()

    /// Probes in the background, so the first image or video wheel finds the answer ready.
    public static func warmUp() {
        Task.detached(priority: .utility) { _ = shared }
    }

    /// WebM = VP9 + Opus.
    public var webm: Bool { encoders.contains("libvpx-vp9") && encoders.contains("libopus") }
    /// AVIF stills and GIF → animated AVIF through SVT-AV1 (ffmpeg's `avif` muxer).
    public var avif: Bool { encoders.contains("libsvtav1") }
    /// An H.264 encoder for re-encodes (MKV when the codecs can't be copied, SDR MP4).
    public var h264: Bool { encoders.contains("h264_videotoolbox") || encoders.contains("libx264") }
    /// How HLG/PQ video becomes SDR, if this ffmpeg can do it at all.
    public var toneMapping: ToneMapping? {
        if filters.contains("scale_vt"), filters.contains("hwupload") { return .videoToolbox }
        if filters.contains("zscale"), filters.contains("tonemap") { return .zscale }
        return nil
    }
    public var sdrMP4: Bool { toneMapping != nil && h264 }

    // MARK: probing

    static func probe() -> FFmpegCapabilities {
        guard let ffmpeg = Tools.path("ffmpeg") else { return .empty }
        return FFmpegCapabilities(encoders: parseEncoders(run(ffmpeg, ["-hide_banner", "-encoders"])),
                                  filters: parseFilters(run(ffmpeg, ["-hide_banner", "-filters"])))
    }

    /// ` V....D libx264   libx264 H.264 …` → "libx264". Flags are six characters of `VASFXBD.`.
    static func parseEncoders(_ output: String) -> Set<String> {
        var names = Set<String>()
        for line in output.split(separator: "\n") {
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            // The legend (" V..... = Video") has the same shape, with "=" for a name.
            guard fields.count >= 2, fields[0].count == 6, fields[1] != "=",
                  fields[0].allSatisfy({ "VASFXBD.".contains($0) }) else { continue }
            names.insert(String(fields[1]))
        }
        return names
    }

    /// ` TS colorspace   V->V   Convert …` or ` .. scale_vt   V->V   …` → the name; the third field is the in → out pads.
    static func parseFilters(_ output: String) -> Set<String> {
        var names = Set<String>()
        for line in output.split(separator: "\n") {
            let fields = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard fields.count >= 3, fields[2].contains("->"), fields[0].allSatisfy({ "TSC.".contains($0) }) else { continue }
            names.insert(String(fields[1]))
        }
        return names
    }

    /// Runs ffmpeg synchronously (this backs a `static let`, which can't await) and returns stdout. posix_spawn and a
    /// blocking read on this thread, nothing from GCD or Foundation's Process: while the probe runs, every other thread
    /// that asks waits on the `static let`, and a probe that needed a GCD worker could then starve with them (seen in
    /// the test suite: a 20 s stall). Gives up (and kills ffmpeg) after 10 s without output.
    private static func run(_ executable: String, _ arguments: [String]) -> String {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return "" }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, fds[1], 1)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addclose(&actions, fds[0])
        posix_spawn_file_actions_addclose(&actions, fds[1])
        let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = ProcessInfo.processInfo.environment.map { strdup("\($0)=\($1)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, executable, &actions, nil, argv, envp)
        close(fds[1])
        guard spawned == 0 else {
            close(fds[0])
            return ""
        }
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var reader = pollfd(fd: fds[0], events: Int16(POLLIN), revents: 0)
        while true {
            let ready = poll(&reader, 1, 10_000)
            if ready == 0 {
                kill(pid, SIGKILL)
                break
            }
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            let count = read(fds[0], &buffer, buffer.count)
            if count > 0 {
                output.append(contentsOf: buffer[0..<count])
            } else if count == 0 || errno != EINTR {
                break
            }
        }
        close(fds[0])
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1, errno == EINTR {}
        return String(decoding: output, as: UTF8.self)
    }
}

/// HLG/PQ → BT.709 SDR in ffmpeg. VideoToolbox (`scale_vt`, VTPixelTransferSession) does Apple's own tone mapping,
/// the same as Photos and QuickTime's "export as SDR"; zscale + tonemap (Hable) is the portable fallback for an
/// ffmpeg built with zimg. Neither: the SDR slice is hidden and HDR sources are encoded without tone mapping.
public enum ToneMapping: Sendable, Equatable {
    case videoToolbox
    case zscale

    /// Options before `-i`: the hardware device `hwupload` needs.
    var inputOptions: [String] {
        switch self {
        case .videoToolbox: ["-init_hw_device", "videotoolbox=konvert", "-filter_hw_device", "konvert"]
        case .zscale: []
        }
    }

    /// The filter chain from decoded HDR frames to BT.709 SDR. `software`: end in plain yuv420p frames for a software
    /// encoder (VP9) or more filters (GIF palette); else VideoToolbox frames may go straight to h264_videotoolbox.
    func filter(software: Bool) -> String {
        switch self {
        case .videoToolbox:
            let tag = "color_matrix=bt709:color_primaries=bt709:color_transfer=bt709"
            return "format=p010le,hwupload,scale_vt=\(tag)" + (software ? ",hwdownload,format=p010le,format=yuv420p" : "")
        case .zscale:
            return "zscale=t=linear:npl=100,format=gbrpf32le,zscale=p=bt709,tonemap=tonemap=hable:desat=0,"
                + "zscale=t=bt709:m=bt709:r=tv,format=yuv420p"
        }
    }

    /// BT.709 tags on the output stream, so players don't guess.
    static let outputTags = ["-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709"]
}
