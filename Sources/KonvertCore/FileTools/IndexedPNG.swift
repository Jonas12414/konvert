import CoreGraphics
import Foundation

/// A minimal palette PNG encoder (colour type 3). ImageIO writes indexed PNGs only from an indexed CGImage, whose
/// colour table has no alpha, so translucent palettes (tRNS) need our own writer. Deflate comes from the Compression
/// framework (`DeflateStream`, raw DEFLATE wrapped in a zlib header + Adler-32), CRC-32 from `Zip.swift`.
/// Rows use filter 0 (none), as libpng and pngquant do for palette images. 1/2/4-bit pixels when the palette is small.
enum IndexedPNG {
    struct Options {
        /// Written as an sRGB chunk when the colour space is sRGB, else as an iCCP chunk with its profile.
        var colorSpace: CGColorSpace?
        /// Dots per inch (pHYs): a Retina screenshot's 144 keeps it at its point size in Preview.
        var dpi: (x: Double, y: Double)?
    }

    static func encode(width: Int, height: Int, palette: [PaletteQuantizer.Color], indices: [UInt8],
                       options: Options = Options()) throws -> Data {
        guard !palette.isEmpty, palette.count <= 256, indices.count == width * height, width > 0, height > 0 else {
            throw ConversionError.encodeFailed("PNG")
        }
        // Translucent entries first, so tRNS can stop at the last of them.
        let order = palette.indices.sorted { (palette[$0].a < 255 ? 0 : 1, $0) < (palette[$1].a < 255 ? 0 : 1, $1) }
        var newIndex = [UInt8](repeating: 0, count: palette.count)
        for (new, old) in order.enumerated() { newIndex[old] = UInt8(new) }
        let sorted = order.map { palette[$0] }

        let depth = palette.count <= 2 ? 1 : palette.count <= 4 ? 2 : palette.count <= 16 ? 4 : 8
        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        var header = Data()
        header.appendBE(UInt32(width))
        header.appendBE(UInt32(height))
        header.append(contentsOf: [UInt8(depth), 3, 0, 0, 0]) // palette, deflate, adaptive filtering, no interlace
        png.appendChunk("IHDR", header)

        if let space = options.colorSpace {
            if space.name == CGColorSpace.sRGB {
                png.appendChunk("sRGB", Data([0])) // perceptual
            } else if let icc = space.copyICCData() as Data? {
                var chunk = Data("ICC profile".utf8)
                chunk.append(contentsOf: [0, 0]) // name terminator, compression method 0
                chunk.append(try zlib(icc))
                png.appendChunk("iCCP", chunk)
            }
        }
        if let dpi = options.dpi, dpi.x > 0, dpi.y > 0 {
            var chunk = Data()
            chunk.appendBE(UInt32((dpi.x / 0.0254).rounded()))
            chunk.appendBE(UInt32((dpi.y / 0.0254).rounded()))
            chunk.append(1) // metres
            png.appendChunk("pHYs", chunk)
        }
        png.appendChunk("PLTE", Data(sorted.flatMap { [$0.r, $0.g, $0.b] }))
        if let lastTranslucent = sorted.lastIndex(where: { $0.a < 255 }) {
            png.appendChunk("tRNS", Data(sorted[...lastTranslucent].map(\.a)))
        }

        // Scanlines: a filter byte (0) and the row's indices packed MSB first.
        let rowBytes = (width * depth + 7) / 8
        var raw = [UInt8](repeating: 0, count: (rowBytes + 1) * height)
        raw.withUnsafeMutableBufferPointer { outBuffer in
            indices.withUnsafeBufferPointer { pixelBuffer in
                newIndex.withUnsafeBufferPointer { mapBuffer in
                    guard let out = outBuffer.baseAddress, let pixels = pixelBuffer.baseAddress,
                          let map = mapBuffer.baseAddress else { return }
                    let perByte = 8 / depth
                    var y = 0
                    while y < height {
                        let row = out + y * (rowBytes + 1) + 1
                        let source = pixels + y * width
                        var x = 0
                        if depth == 8 {
                            while x < width {
                                row[x] = map[Int(source[x])]
                                x += 1
                            }
                        } else {
                            while x < width {
                                row[x / perByte] |= map[Int(source[x])] << (8 - depth * (x % perByte + 1))
                                x += 1
                            }
                        }
                        y += 1
                    }
                }
            }
        }
        png.appendChunk("IDAT", try zlib(Data(raw)))
        png.appendChunk("IEND", Data())
        return png
    }

    /// zlib stream: header, raw DEFLATE (Compression's COMPRESSION_ZLIB), Adler-32 of the input.
    static func zlib(_ data: Data) throws -> Data {
        var out = Data([0x78, 0x9C])
        let stream = try DeflateStream(encode: true)
        _ = try data.withUnsafeBytes { input in
            try stream.process(input, final: true) { chunk in out.append(contentsOf: chunk) }
        }
        out.appendBE(adler32(data))
        return out
    }

    static func adler32(_ data: Data) -> UInt32 {
        var a: UInt32 = 1, b: UInt32 = 0
        data.withUnsafeBytes { buffer in
            guard let bytes = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            var offset = 0
            while offset < buffer.count {
                // 5552 bytes is the most that can't overflow before the modulo (zlib's NMAX).
                let end = min(offset + 5552, buffer.count)
                var i = offset
                while i < end {
                    a &+= UInt32(bytes[i])
                    b &+= a
                    i += 1
                }
                a %= 65521
                b %= 65521
                offset = end
            }
        }
        return b << 16 | a
    }
}

private extension Data {
    mutating func appendBE(_ value: UInt32) {
        append(contentsOf: [UInt8(value >> 24), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)])
    }

    mutating func appendChunk(_ type: String, _ body: Data) {
        appendBE(UInt32(body.count))
        let typeBytes = Data(type.utf8)
        append(typeBytes)
        append(body)
        var crc: UInt32 = 0
        typeBytes.withUnsafeBytes { crc = CRC32.update(crc, $0) }
        body.withUnsafeBytes { crc = CRC32.update(crc, $0) }
        appendBE(crc)
    }
}
