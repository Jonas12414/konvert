import Foundation

/// Structural similarity (SSIM) between two images of the same size, the way ffmpeg's `ssim` filter (and x264)
/// computes it: 8×8 windows on a 4-pixel grid, per channel, averaged over R, G and B. Both images are composited
/// over white first, so a transparent pixel's hidden colour doesn't count. 1 = identical; lossy PNG must stay ≥ 0.95.
enum ImageQuality {
    static func ssim(_ a: RGBABitmap, _ b: RGBABitmap) -> Double {
        precondition(a.width == b.width && a.height == b.height, "SSIM needs equal sizes")
        let width = a.width, height = a.height
        guard width >= 8, height >= 8 else { return a.pixels == b.pixels ? 1 : 0 }
        var total = 0.0
        for channel in 0..<3 {
            total += ssim(plane(a, channel), plane(b, channel), width: width, height: height)
        }
        return total / 3
    }

    /// One colour channel over white, 0...255.
    static func plane(_ bitmap: RGBABitmap, _ channel: Int) -> [Int32] {
        let count = bitmap.width * bitmap.height
        var out = [Int32](repeating: 0, count: count)
        bitmap.pixels.withUnsafeBufferPointer { pixelBuffer in
            out.withUnsafeMutableBufferPointer { outBuffer in
                guard let p = pixelBuffer.baseAddress, let o = outBuffer.baseAddress else { return }
                var i = 0
                while i < count {
                    let a = Int32(p[i * 4 + 3])
                    o[i] = (Int32(p[i * 4 + channel]) * a + 255 * (255 - a) + 127) / 255
                    i += 1
                }
            }
        }
        return out
    }

    /// x264's integer SSIM: sums over 4×4 blocks, windows of 2×2 blocks.
    static func ssim(_ x: [Int32], _ y: [Int32], width: Int, height: Int) -> Double {
        let bw = width / 4, bh = height / 4
        // Per 4×4 block: Σx, Σy, Σx² + Σy², Σxy.
        var s1 = [Int64](repeating: 0, count: bw * bh), s2 = s1, ss = s1, s12 = s1
        x.withUnsafeBufferPointer { xBuffer in
            y.withUnsafeBufferPointer { yBuffer in
                s1.withUnsafeMutableBufferPointer { s1Buffer in
                    s2.withUnsafeMutableBufferPointer { s2Buffer in
                        ss.withUnsafeMutableBufferPointer { ssBuffer in
                            s12.withUnsafeMutableBufferPointer { s12Buffer in
                                guard let xp = xBuffer.baseAddress, let yp = yBuffer.baseAddress, let a1 = s1Buffer.baseAddress,
                                      let a2 = s2Buffer.baseAddress, let aa = ssBuffer.baseAddress,
                                      let a12 = s12Buffer.baseAddress else { return }
                                var row = 0
                                while row < bh * 4 {
                                    let line = row * width, blocks = (row / 4) * bw
                                    var column = 0
                                    while column < bw * 4 {
                                        let a = Int64(xp[line + column]), b = Int64(yp[line + column])
                                        let k = blocks + column / 4
                                        a1[k] += a; a2[k] += b; aa[k] += a * a + b * b; a12[k] += a * b
                                        column += 1
                                    }
                                    row += 1
                                }
                            }
                        }
                    }
                }
            }
        }
        let c1 = 0.01 * 0.01 * 255 * 255 * 64, c2 = 0.03 * 0.03 * 255 * 255 * 64 * 63
        var total = 0.0
        var windows = 0
        for by in 0..<max(bh - 1, 0) {
            for bx in 0..<max(bw - 1, 0) {
                let i = by * bw + bx, j = i + bw
                let f1 = Double(s1[i] + s1[i + 1] + s1[j] + s1[j + 1]), f2 = Double(s2[i] + s2[i + 1] + s2[j] + s2[j + 1])
                let sumSquares = Double(ss[i] + ss[i + 1] + ss[j] + ss[j + 1])
                let sumProducts = Double(s12[i] + s12[i + 1] + s12[j] + s12[j + 1])
                let variance = sumSquares * 64 - f1 * f1 - f2 * f2
                let covariance = sumProducts * 64 - f1 * f2
                total += (2 * f1 * f2 + c1) * (2 * covariance + c2) / ((f1 * f1 + f2 * f2 + c1) * (variance + c2))
                windows += 1
            }
        }
        return windows > 0 ? total / Double(windows) : 1
    }
}
