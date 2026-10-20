import Foundation

/// pngquant-class palette quantization in pure Swift, for lossy PNG (no pngquant/libimagequant binary).
/// 1. Histogram of the image's colours (runs of equal pixels counted at once; past 262,144 colours the histogram
///    falls back to 6- then 5-bit buckets holding their mean colour).
/// 2. Median cut in a perceptual space: alpha-premultiplied RGBA with libimagequant's channel weights
///    (A 0.625, R 0.5, G 1, B 0.45), always splitting the box with the most weighted error along its widest channel.
/// 3. Three rounds of k-means (Lloyd) on the histogram to move each palette colour to the centre of what it covers;
///    an entry that mostly stands for one colour (a flat background) then takes exactly that colour.
/// 4. Remap with serpentine Floyd–Steinberg dithering whose strength fades to zero at edges, so text and UI lines
///    stay crisp while gradients don't band. An image with at most 256 colours gets an exact palette: lossless.
enum PaletteQuantizer {
    struct Color: Equatable, Sendable {
        var r: UInt8, g: UInt8, b: UInt8, a: UInt8
    }

    struct Result: Sendable {
        /// At most `maxColors` straight-alpha colours.
        var palette: [Color]
        /// One palette index per pixel, rows top to bottom.
        var indices: [UInt8]
        /// The image had no more colours than the palette holds: the result is lossless.
        var exact: Bool
    }

    static let weightA: Float = 0.625, weightR: Float = 0.5, weightG: Float = 1, weightB: Float = 0.45
    /// k-means rounds after the median cut.
    static let refinementRounds = 3
    /// Largest per-channel error carried to the neighbours, so a run of misses can't snowball into streaks.
    static let maxCarriedError: Float = 40

    static func quantize(_ bitmap: RGBABitmap, maxColors: Int = 256, dither: Bool = true) -> Result {
        let maxColors = min(max(maxColors, 2), 256)
        let full = Histogram(bitmap)
        if let exact = full.exactColors, exact.count <= maxColors {
            return exactPalette(bitmap, colors: exact)
        }
        // Median cut and k-means work on at most `workingLimit` colours (a gradient has 200,000+).
        let histogram = full.reduced(limit: Histogram.workingLimit)
        var palette = medianCut(histogram, maxColors: maxColors)
        for _ in 0..<refinementRounds {
            palette = refine(palette, histogram)
        }
        palette = snapToDominant(palette, histogram)
        let colors = palette.map(\.color)
        let indices = remap(bitmap, palette: colors, dither: dither)
        return Result(palette: colors, indices: indices, exact: false)
    }

    // MARK: weighted space

    /// A colour in the comparison space: premultiplied by alpha, scaled by the channel weights, 0...1 per channel.
    struct Vector: Equatable {
        var a: Float, r: Float, g: Float, b: Float

        init(a: Float, r: Float, g: Float, b: Float) {
            self.a = a; self.r = r; self.g = g; self.b = b
        }

        /// From straight 0...255 values.
        init(r: Float, g: Float, b: Float, a: Float) {
            let alpha = a / 255
            self.a = alpha * PaletteQuantizer.weightA
            self.r = r / 255 * alpha * PaletteQuantizer.weightR
            self.g = g / 255 * alpha * PaletteQuantizer.weightG
            self.b = b / 255 * alpha * PaletteQuantizer.weightB
        }

        @inline(__always) func distance(to o: Vector) -> Float {
            let da = a - o.a, dr = r - o.r, dg = g - o.g, db = b - o.b
            return da * da + dr * dr + dg * dg + db * db
        }

        /// Back to straight 8-bit RGBA.
        var color: Color {
            let alpha = min(max(a / PaletteQuantizer.weightA, 0), 1)
            guard alpha > 0.5 / 255 else { return Color(r: 0, g: 0, b: 0, a: 0) }
            func channel(_ value: Float, _ weight: Float) -> UInt8 {
                UInt8(min(max((value / weight / alpha * 255).rounded(), 0), 255))
            }
            return Color(r: channel(r, PaletteQuantizer.weightR), g: channel(g, PaletteQuantizer.weightG),
                         b: channel(b, PaletteQuantizer.weightB), a: UInt8((alpha * 255).rounded()))
        }

        func component(_ axis: Int) -> Float {
            switch axis {
            case 0: a
            case 1: r
            case 2: g
            default: b
            }
        }
    }

    // MARK: histogram

    struct Histogram {
        /// Colours (bucket means when bucketed) in the weighted space, and how many pixels each stands for.
        var vectors: [Vector] = []
        var weights: [Float] = []
        /// Every distinct colour with its pixel count, when there are few enough to keep them exactly.
        var exactColors: [UInt32]?

        static let exactLimit = 262_144
        static let workingLimit = 16_384

        init(vectors: [Vector], weights: [Float]) {
            self.vectors = vectors
            self.weights = weights
        }

        /// The same pixels in fewer, coarser colours (each a weighted mean), 5 bits per channel, else 4, else 3.
        func reduced(limit: Int) -> Histogram {
            guard vectors.count > limit else { return self }
            struct Sum { var a: Float = 0, r: Float = 0, g: Float = 0, b: Float = 0, w: Float = 0 }
            for bits in [5, 4, 3] {
                let levels = Float((1 << bits) - 1)
                var sums: [UInt32: Sum] = [:]
                for i in vectors.indices {
                    let v = vectors[i], w = weights[i]
                    let qa = UInt32(v.a / PaletteQuantizer.weightA * levels + 0.5)
                    let qr = UInt32(v.r / PaletteQuantizer.weightR * levels + 0.5)
                    let qg = UInt32(v.g / PaletteQuantizer.weightG * levels + 0.5)
                    let qb = UInt32(v.b / PaletteQuantizer.weightB * levels + 0.5)
                    let key = qa << (3 * bits) | qr << (2 * bits) | qg << bits | qb
                    var sum = sums[key] ?? Sum()
                    sum.a += v.a * w; sum.r += v.r * w; sum.g += v.g * w; sum.b += v.b * w; sum.w += w
                    sums[key] = sum
                }
                guard sums.count <= limit || bits == 3 else { continue }
                var result = Histogram(vectors: [], weights: [])
                for sum in sums.values {
                    result.vectors.append(Vector(a: sum.a / sum.w, r: sum.r / sum.w, g: sum.g / sum.w, b: sum.b / sum.w))
                    result.weights.append(sum.w)
                }
                return result
            }
            return self
        }

        /// Fully transparent pixels all count as one colour (0, 0, 0, 0).
        @inline(__always) static func key(_ p: UnsafePointer<UInt8>) -> UInt32 {
            let a = UInt32(p[3])
            if a == 0 { return 0 }
            return UInt32(p[0]) | UInt32(p[1]) << 8 | UInt32(p[2]) << 16 | a << 24
        }

        init(_ bitmap: RGBABitmap) {
            let count = bitmap.width * bitmap.height
            var exact: [UInt32: UInt32] = [:]
            var overflow = false
            bitmap.pixels.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress, count > 0 else { return }
                var run = Self.key(base), length: UInt32 = 1
                for i in 1..<count {
                    let k = Self.key(base + i * 4)
                    if k == run {
                        length += 1
                        continue
                    }
                    exact[run, default: 0] += length
                    run = k
                    length = 1
                    if exact.count > Self.exactLimit {
                        overflow = true
                        return
                    }
                }
                exact[run, default: 0] += length
            }
            if !overflow {
                exactColors = Array(exact.keys)
                vectors.reserveCapacity(exact.count)
                weights.reserveCapacity(exact.count)
                for (key, n) in exact {
                    vectors.append(Self.vector(key))
                    weights.append(Float(n))
                }
                return
            }
            // Too many colours to keep exactly (a photo): bucket them, 6 bits per channel, else 5.
            for shift in [UInt32(2), 3] {
                if bucket(bitmap, shift: shift, limit: 65_536) { return }
            }
        }

        /// Buckets by the top `8 - shift` bits per channel, keeping each bucket's mean colour. False when there are
        /// more buckets than `limit` (unless this is the coarsest pass).
        private mutating func bucket(_ bitmap: RGBABitmap, shift: UInt32, limit: Int) -> Bool {
            struct Sum { var r: UInt64 = 0, g: UInt64 = 0, b: UInt64 = 0, a: UInt64 = 0, n: UInt64 = 0 }
            var sums: [UInt32: Sum] = [:]
            let count = bitmap.width * bitmap.height
            let mask = (UInt32(0xFF) >> shift) << shift
            bitmap.pixels.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                for i in 0..<count {
                    let p = base + i * 4
                    let a = p[3]
                    let key = a == 0 ? 0
                        : (UInt32(p[0]) & mask) | (UInt32(p[1]) & mask) << 8 | (UInt32(p[2]) & mask) << 16 | (UInt32(a) & mask) << 24
                    var sum = sums[key] ?? Sum()
                    sum.r += UInt64(p[0]); sum.g += UInt64(p[1]); sum.b += UInt64(p[2]); sum.a += UInt64(a); sum.n += 1
                    sums[key] = sum
                }
            }
            if sums.count > limit, shift < 3 { return false }
            vectors = []
            weights = []
            for sum in sums.values {
                let n = Float(sum.n)
                vectors.append(Vector(r: Float(sum.r) / n, g: Float(sum.g) / n, b: Float(sum.b) / n, a: Float(sum.a) / n))
                weights.append(n)
            }
            return true
        }

        static func vector(_ key: UInt32) -> Vector {
            Vector(r: Float(key & 0xFF), g: Float(key >> 8 & 0xFF), b: Float(key >> 16 & 0xFF), a: Float(key >> 24))
        }
    }

    static func color(_ key: UInt32) -> Color {
        Color(r: UInt8(key & 0xFF), g: UInt8(key >> 8 & 0xFF), b: UInt8(key >> 16 & 0xFF), a: UInt8(key >> 24))
    }

    /// Few enough colours: each gets its own entry, every pixel keeps its exact colour.
    static func exactPalette(_ bitmap: RGBABitmap, colors: [UInt32]) -> Result {
        var index: [UInt32: UInt8] = [:]
        for (i, key) in colors.enumerated() { index[key] = UInt8(i) }
        let count = bitmap.width * bitmap.height
        var indices = [UInt8](repeating: 0, count: count)
        bitmap.pixels.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            indices.withUnsafeMutableBufferPointer { out in
                var lastKey = UInt32.max, last: UInt8 = 0
                for i in 0..<count {
                    let key = Histogram.key(base + i * 4)
                    if key != lastKey {
                        last = index[key] ?? 0
                        lastKey = key
                    }
                    out[i] = last
                }
            }
        }
        return Result(palette: colors.map(color), indices: indices, exact: true)
    }

    // MARK: median cut

    private struct Box {
        var range: Range<Int>
        var mean: Vector
        /// Weighted squared error of the box's colours around its mean (what a split reduces); 0 = can't split.
        var error: Float
        var axis: Int
    }

    static func axisWeight(_ axis: Int) -> Float {
        switch axis {
        case 0: weightA
        case 1: weightR
        case 2: weightG
        default: weightB
        }
    }

    /// Median cut without sorting: a box is split at the weighted median of its widest channel, found from a 256-bin
    /// histogram of that channel, by partitioning in place. Linear per split, so a 30,000-colour histogram is cheap.
    static func medianCut(_ histogram: Histogram, maxColors: Int) -> [Vector] {
        let n = histogram.vectors.count
        guard n > 0 else { return [Vector(a: weightA, r: 0, g: 0, b: 0)] }
        var order = Array(0..<n)
        return histogram.vectors.withUnsafeBufferPointer { vectorBuffer in
            histogram.weights.withUnsafeBufferPointer { weightBuffer in
                order.withUnsafeMutableBufferPointer { orderBuffer in
                    let vectors = vectorBuffer.baseAddress!, weights = weightBuffer.baseAddress!, order = orderBuffer.baseAddress!

                    func makeBox(_ range: Range<Int>) -> Box {
                        var total: Float = 0, sa: Float = 0, sr: Float = 0, sg: Float = 0, sb: Float = 0
                        var i = range.lowerBound
                        while i < range.upperBound {
                            let v = vectors[order[i]], w = weights[order[i]]
                            total += w; sa += v.a * w; sr += v.r * w; sg += v.g * w; sb += v.b * w
                            i += 1
                        }
                        let mean = total > 0 ? Vector(a: sa / total, r: sr / total, g: sg / total, b: sb / total)
                            : vectors[order[range.lowerBound]]
                        var va: Float = 0, vr: Float = 0, vg: Float = 0, vb: Float = 0
                        i = range.lowerBound
                        while i < range.upperBound {
                            let v = vectors[order[i]], w = weights[order[i]]
                            let da = v.a - mean.a, dr = v.r - mean.r, dg = v.g - mean.g, db = v.b - mean.b
                            va += da * da * w; vr += dr * dr * w; vg += dg * dg * w; vb += db * db * w
                            i += 1
                        }
                        var axis = 0, widest = va
                        if vr > widest { axis = 1; widest = vr }
                        if vg > widest { axis = 2; widest = vg }
                        if vb > widest { axis = 3 }
                        return Box(range: range, mean: mean, error: range.count > 1 ? va + vr + vg + vb : 0, axis: axis)
                    }

                    @inline(__always) func bin(_ index: Int, _ axis: Int, _ scale: Float) -> Int {
                        min(max(Int(vectors[index].component(axis) * scale), 0), 255)
                    }

                    var boxes = [makeBox(0..<n)]
                    var bins = [Float](repeating: 0, count: 256)
                    while boxes.count < maxColors {
                        var pick = -1, largest: Float = 0
                        for (k, box) in boxes.enumerated() where box.error > largest {
                            pick = k
                            largest = box.error
                        }
                        guard pick >= 0 else { break }
                        let box = boxes[pick], axis = box.axis, scale = 255 / axisWeight(axis)
                        for k in 0..<256 { bins[k] = 0 }
                        var half: Float = 0
                        for i in box.range {
                            bins[bin(order[i], axis, scale)] += weights[order[i]]
                            half += weights[order[i]]
                        }
                        half /= 2
                        // The bin holding the weighted median; both sides must keep something.
                        var cut = -1, running: Float = 0, lastFilled = -1, filled = 0
                        for k in 0..<256 where bins[k] > 0 {
                            filled += 1
                            lastFilled = k
                            running += bins[k]
                            if cut < 0, running >= half { cut = k }
                        }
                        if cut == lastFilled {
                            cut = (0..<lastFilled).last { bins[$0] > 0 } ?? -1
                        }
                        guard filled > 1, cut >= 0 else {
                            boxes[pick].error = 0 // one shade on its widest channel: nothing left to split
                            continue
                        }
                        var low = box.range.lowerBound, high = box.range.upperBound - 1
                        while low <= high {
                            if bin(order[low], axis, scale) <= cut {
                                low += 1
                            } else {
                                let swapped = order[low]
                                order[low] = order[high]
                                order[high] = swapped
                                high -= 1
                            }
                        }
                        boxes[pick] = makeBox(box.range.lowerBound..<low)
                        boxes.append(makeBox(low..<box.range.upperBound))
                    }
                    return boxes.map(\.mean)
                }
            }
        }
    }

    /// One k-means round: every histogram colour goes to its nearest palette entry, each entry moves to the
    /// weighted mean of what it got. An entry that got nothing stays put.
    static func refine(_ palette: [Vector], _ histogram: Histogram) -> [Vector] {
        let search = NearestSearch(palette)
        var sums = [(a: Float, r: Float, g: Float, b: Float, w: Float)](repeating: (0, 0, 0, 0, 0), count: palette.count)
        for i in histogram.vectors.indices {
            let v = histogram.vectors[i], w = histogram.weights[i]
            let k = search.nearest(v)
            sums[k].a += v.a * w; sums[k].r += v.r * w; sums[k].g += v.g * w; sums[k].b += v.b * w; sums[k].w += w
        }
        return palette.indices.map { k in
            let s = sums[k]
            return s.w > 0 ? Vector(a: s.a / s.w, r: s.r / s.w, g: s.g / s.w, b: s.b / s.w) : palette[k]
        }
    }

    /// A palette entry whose share of the image is mostly one colour (a flat background, a button, a sidebar) takes
    /// exactly that colour, so flat areas come out exact instead of a level off.
    static func snapToDominant(_ palette: [Vector], _ histogram: Histogram) -> [Vector] {
        let search = NearestSearch(palette)
        var totals = [Float](repeating: 0, count: palette.count)
        var bestWeight = [Float](repeating: 0, count: palette.count)
        var best = palette
        for i in histogram.vectors.indices {
            let k = search.nearest(histogram.vectors[i]), w = histogram.weights[i]
            totals[k] += w
            if w > bestWeight[k] {
                bestWeight[k] = w
                best[k] = histogram.vectors[i]
            }
        }
        return palette.indices.map { k in bestWeight[k] >= totals[k] * 0.5 && totals[k] > 0 ? best[k] : palette[k] }
    }

    // MARK: nearest colour

    /// Nearest palette entry: entries sorted by the heaviest channel (green), the search walks outwards from the
    /// query's green and stops once green alone is further than the best match.
    struct NearestSearch {
        /// Palette entries sorted by green: g, a, r, b per entry.
        let table: [Float]
        let original: [Int]

        init(_ palette: [Vector]) {
            let order = palette.indices.sorted { palette[$0].g < palette[$1].g }
            table = order.flatMap { [palette[$0].g, palette[$0].a, palette[$0].r, palette[$0].b] }
            original = order
        }

        func nearest(_ q: Vector) -> Int {
            let count = original.count
            let best = table.withUnsafeBufferPointer { buffer -> Int in
                guard let t = buffer.baseAddress else { return 0 }
                // First entry whose green is ≥ the query's.
                var lo = 0, hi = count
                while lo < hi {
                    let mid = (lo + hi) / 2
                    if t[mid * 4] < q.g { lo = mid + 1 } else { hi = mid }
                }
                var best = Float.greatestFiniteMagnitude, bestIndex = 0
                var up = lo, down = lo - 1
                while up < count || down >= 0 {
                    if up < count {
                        let e = t + up * 4
                        let dg = e[0] - q.g
                        let dgg = dg * dg
                        if dgg >= best {
                            up = count
                        } else {
                            let da = e[1] - q.a, dr = e[2] - q.r, db = e[3] - q.b
                            let d = dgg + da * da + dr * dr + db * db
                            if d < best { best = d; bestIndex = up }
                            up += 1
                        }
                    }
                    if down >= 0 {
                        let e = t + down * 4
                        let dg = q.g - e[0]
                        let dgg = dg * dg
                        if dgg >= best {
                            down = -1
                        } else {
                            let da = e[1] - q.a, dr = e[2] - q.r, db = e[3] - q.b
                            let d = dgg + da * da + dr * dr + db * db
                            if d < best { best = d; bestIndex = down }
                            down -= 1
                        }
                    }
                }
                return bestIndex
            }
            return original[best]
        }
    }

    // MARK: remap

    /// Palette index per pixel. With `dither`, serpentine Floyd–Steinberg; the error a pixel passes on is scaled by
    /// how smooth its neighbourhood is (edges of text, icons and lines get none, so they stay crisp). Raw pointers and
    /// a last-colour shortcut: this runs once per pixel (5 MP for a Retina screenshot).
    static func remap(_ bitmap: RGBABitmap, palette: [Color], dither: Bool) -> [UInt8] {
        let width = bitmap.width, height = bitmap.height, count = width * height
        let search = NearestSearch(palette.map { Vector(r: Float($0.r), g: Float($0.g), b: Float($0.b), a: Float($0.a)) })
        var cache: [UInt32: UInt8] = [:]
        var indices = [UInt8](repeating: 0, count: count)
        let strength = dither ? ditherStrength(bitmap) : [Float](repeating: 0, count: count)
        // Error carried along this row and into the next, 4 floats per pixel plus a pixel of padding on each side.
        let rowFloats = (width + 2) * 4
        var errors = [Float](repeating: 0, count: rowFloats * 2)
        let paletteRGBA = palette.flatMap { [Float($0.r), Float($0.g), Float($0.b), Float($0.a)] }
        let limit = maxCarriedError

        bitmap.pixels.withUnsafeBufferPointer { pixelBuffer in
            indices.withUnsafeMutableBufferPointer { outBuffer in
                strength.withUnsafeBufferPointer { strengthBuffer in
                    errors.withUnsafeMutableBufferPointer { errorBuffer in
                        paletteRGBA.withUnsafeBufferPointer { paletteBuffer in
                            guard let px = pixelBuffer.baseAddress, let out = outBuffer.baseAddress,
                                  let strengths = strengthBuffer.baseAddress, let pal = paletteBuffer.baseAddress,
                                  var current = errorBuffer.baseAddress else { return }
                            var next = current + rowFloats
                            var lastKey = UInt32.max, lastIndex: UInt8 = 0
                            var y = 0
                            while y < height {
                                let leftToRight = y & 1 == 0
                                let ahead = leftToRight ? 4 : -4
                                var step = 0
                                while step < width {
                                    let x = leftToRight ? step : width - 1 - step
                                    let p = y * width + x
                                    let src = px + p * 4
                                    let s = strengths[p]
                                    let diffuse = s > 0 && src[3] > 0
                                    var r = Float(src[0]), g = Float(src[1]), b = Float(src[2]), a = Float(src[3])
                                    let e = current + (x + 1) * 4
                                    if diffuse {
                                        r = min(max(r + e[0] * s, 0), 255)
                                        g = min(max(g + e[1] * s, 0), 255)
                                        b = min(max(b + e[2] * s, 0), 255)
                                        a = min(max(a + e[3] * s, 0), 255)
                                    }
                                    let ra = UInt32(a.rounded())
                                    let key = ra == 0 ? 0
                                        : UInt32(r.rounded()) | UInt32(g.rounded()) << 8 | UInt32(b.rounded()) << 16 | ra << 24
                                    let index: UInt8
                                    if key == lastKey {
                                        index = lastIndex
                                    } else if let hit = cache[key] {
                                        index = hit
                                    } else {
                                        index = UInt8(search.nearest(Vector(r: r, g: g, b: b, a: a)))
                                        cache[key] = index
                                    }
                                    lastKey = key
                                    lastIndex = index
                                    out[p] = index
                                    if diffuse {
                                        // Floyd–Steinberg: 7/16 ahead, 3/16 behind below, 5/16 below, 1/16 ahead below.
                                        let chosen = pal + Int(index) * 4
                                        let below = next + (x + 1) * 4
                                        let er = min(max((r - chosen[0]) * s, -limit), limit)
                                        let eg = min(max((g - chosen[1]) * s, -limit), limit)
                                        let eb = min(max((b - chosen[2]) * s, -limit), limit)
                                        let ea = min(max((a - chosen[3]) * s, -limit), limit)
                                        e[ahead] += er * 0.4375; e[ahead + 1] += eg * 0.4375
                                        e[ahead + 2] += eb * 0.4375; e[ahead + 3] += ea * 0.4375
                                        below[-ahead] += er * 0.1875; below[-ahead + 1] += eg * 0.1875
                                        below[-ahead + 2] += eb * 0.1875; below[-ahead + 3] += ea * 0.1875
                                        below[0] += er * 0.3125; below[1] += eg * 0.3125
                                        below[2] += eb * 0.3125; below[3] += ea * 0.3125
                                        below[ahead] += er * 0.0625; below[ahead + 1] += eg * 0.0625
                                        below[ahead + 2] += eb * 0.0625; below[ahead + 3] += ea * 0.0625
                                    }
                                    step += 1
                                }
                                swap(&current, &next)
                                next.update(repeating: 0, count: rowFloats)
                                y += 1
                            }
                        }
                    }
                }
            }
        }
        return indices
    }

    /// 0...1 per pixel: 1 in smooth areas (gradients, photos), fading to 0 where the luma or alpha jumps by more than
    /// a few levels to a neighbour (edges of glyphs, lines, icons).
    static func ditherStrength(_ bitmap: RGBABitmap) -> [Float] {
        let width = bitmap.width, height = bitmap.height, count = width * height
        var luma = [Float](repeating: 0, count: count)
        var strength = [Float](repeating: 1, count: count)
        let soft: Float = 6, hard: Float = 24
        bitmap.pixels.withUnsafeBufferPointer { pixelBuffer in
            luma.withUnsafeMutableBufferPointer { lumaBuffer in
                strength.withUnsafeMutableBufferPointer { strengthBuffer in
                    guard let p = pixelBuffer.baseAddress, let l = lumaBuffer.baseAddress,
                          let out = strengthBuffer.baseAddress else { return }
                    var i = 0
                    while i < count {
                        let q = p + i * 4
                        let a = Float(q[3]) / 255
                        l[i] = (0.299 * Float(q[0]) + 0.587 * Float(q[1]) + 0.114 * Float(q[2])) * a + 127.5 * (1 - a)
                        i += 1
                    }
                    var y = 0
                    while y < height {
                        var x = 0
                        while x < width {
                            let i = y * width + x
                            let v = l[i]
                            var edge: Float = 0
                            if x > 0 { edge = max(edge, abs(v - l[i - 1])) }
                            if x + 1 < width { edge = max(edge, abs(v - l[i + 1])) }
                            if y > 0 { edge = max(edge, abs(v - l[i - width])) }
                            if y + 1 < height { edge = max(edge, abs(v - l[i + width])) }
                            out[i] = edge <= soft ? 1 : edge >= hard ? 0 : (hard - edge) / (hard - soft)
                            x += 1
                        }
                        y += 1
                    }
                }
            }
        }
        return strength
    }
}
