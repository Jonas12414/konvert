import CoreGraphics
import Foundation
import ImageIO
import PDFKit

/// "Extract images" (T17q): the PDF's embedded raster images, at their own resolution, into a folder `<name> images/`
/// (`<name> p01-1.jpg`, `<name> p03-2.png`, …: page, then the image's place on it). JPEG and JPEG 2000 streams are
/// copied byte for byte (`.jpg`, `.jp2`); other images are decoded (colour space, bit depth, palette, soft mask) and
/// written as PNG. An image used on several pages (a logo) is written once. Images smaller than `minSide` (spacers,
/// patterns) and inline images (inside the content stream, rare) are left out.
/// A PDF without embedded images (text, vector drawings) gets every page rendered at 300 dpi instead.
public struct ExtractImagesTool: Tool {
    public let id = "extract-images"
    public let name = "Extract images"
    /// The result is a folder: "<name> images".
    public let nameSuffix = " images"

    static let fallbackDPI: CGFloat = 300

    public init() {}

    public func applies(to input: ToolInput) -> Bool { input == .pdf }

    public func run(_ request: ToolRequest) async throws -> ToolOutcome {
        let name = request.input.lastPathComponent
        guard let document = CGPDFDocument(request.input as CFURL) else { throw ConversionError.unreadable(name) }
        guard document.isUnlocked else { throw ConversionError.unsupported("password-protected \(name)") }
        let count = document.numberOfPages
        guard count > 0 else { throw ConversionError.nothingToGain("\(name) has no pages") }
        let base = request.input.deletingPathExtension().lastPathComponent
        let folder = request.workDirectory.appendingPathComponent("images", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        var extractor = PDFImageExtractor()
        var written = 0
        for number in 1...count {
            try Task.checkCancellation()
            guard let page = document.page(at: number) else { continue }
            for (index, image) in extractor.newImages(on: page).enumerated() {
                let stem = "\(base) p\(PDFPages.number(number, of: count))-\(index + 1)"
                try image.write(into: folder, stem: stem)
                written += 1
            }
            request.options.progress?(Double(number) / Double(count) / 2)
        }
        if written > 0 {
            request.options.progress?(1)
            var note = written == 1 ? "1 image" : "\(written) images"
            if extractor.undecodable > 0 { note += ", \(extractor.undecodable) couldn't be read" }
            return .noted(folder, note)
        }

        // Nothing embedded (or nothing readable): the pages themselves, at print resolution.
        let pages = try PDFPages.open(request.input)
        for index in 0..<pages.pageCount {
            try Task.checkCancellation()
            guard let page = pages.page(at: index) else { continue }
            let file = folder.appendingPathComponent("\(base) p\(PDFPages.number(index + 1, of: pages.pageCount))")
                .appendingPathExtension("png")
            try Imaging.encode(try PDFConverter.renderImage(page, dpi: Self.fallbackDPI), as: .png, quality: 1, to: file)
            request.options.progress?(0.5 + Double(index + 1) / Double(pages.pageCount) / 2)
        }
        let what = pages.pageCount == 1 ? "the page" : "\(pages.pageCount) pages"
        let why = extractor.undecodable == 0 ? "no embedded images"
            : extractor.undecodable == 1 ? "1 image couldn't be read" : "\(extractor.undecodable) images couldn't be read"
        return .noted(folder, "\(why): \(what) at \(Int(Self.fallbackDPI)) dpi")
    }
}

/// One image found in a PDF.
enum ExtractedImage {
    /// The stream's bytes as stored: a JPEG ("jpg") or JPEG 2000 ("jp2") file.
    case encoded(Data, fileExtension: String)
    case decoded(CGImage)

    func write(into folder: URL, stem: String) throws {
        switch self {
        case .encoded(let data, let fileExtension):
            try data.write(to: folder.appendingPathComponent(stem).appendingPathExtension(fileExtension))
        case .decoded(let image):
            // PNG holds grey and RGB; CMYK (and anything else) is converted to sRGB first.
            let model = image.colorSpace?.model
            let png = model == .rgb || model == .monochrome ? image : try PDFImageExtractor.toSRGB(image)
            try Imaging.encode(png, as: .png, quality: 1, to: folder.appendingPathComponent(stem).appendingPathExtension("png"))
        }
    }
}

/// Walks pages' resources (and the form XObjects inside them) for image XObjects, through CoreGraphics' CGPDF API.
struct PDFImageExtractor {
    /// Smaller images are spacers or pattern tiles, not pictures.
    static let minSide = 8

    /// Streams already handled (an image or form shared by several pages), by address.
    private var seen: Set<Int> = []
    /// Image streams found but not decodable (Lab, DeviceN, 2-bit RGB, …).
    private(set) var undecodable = 0

    /// The images on `page` not met on an earlier page, in resource-name order (Im1, Im2, Im10).
    mutating func newImages(on page: CGPDFPage) -> [ExtractedImage] {
        guard let resources = Self.resources(of: page) else { return [] }
        var found: [ExtractedImage] = []
        collect(resources, into: &found, depth: 0)
        return found
    }

    /// The page's /Resources, inherited from the page tree when the page has none of its own.
    static func resources(of page: CGPDFPage) -> CGPDFDictionaryRef? {
        var node = page.dictionary
        for _ in 0..<32 {
            guard let current = node else { return nil }
            var resources: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(current, "Resources", &resources) { return resources }
            var parent: CGPDFDictionaryRef?
            node = CGPDFDictionaryGetDictionary(current, "Parent", &parent) ? parent : nil
        }
        return nil
    }

    private mutating func collect(_ resources: CGPDFDictionaryRef, into found: inout [ExtractedImage], depth: Int) {
        guard depth < 8 else { return }
        var xobjects: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(resources, "XObject", &xobjects), let xobjects else { return }
        let entries = StreamEntries()
        CGPDFDictionaryApplyBlock(xobjects, { key, object, _ in
            var stream: CGPDFStreamRef?
            if CGPDFObjectGetValue(object, .stream, &stream), let stream { entries.items.append((String(cString: key), stream)) }
            return true
        }, nil)
        let sorted = entries.items.sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
        for (_, stream) in sorted {
            guard seen.insert(unsafeBitCast(stream, to: Int.self)).inserted, let dictionary = CGPDFStreamGetDictionary(stream) else { continue }
            switch Self.name(dictionary, "Subtype") {
            case "Image":
                switch Self.image(stream, dictionary, resources) {
                case .some(.some(let image)): found.append(image)
                case .some(.none): continue // too small to be a picture
                case .none: undecodable += 1
                }
            case "Form":
                var formResources: CGPDFDictionaryRef?
                if CGPDFDictionaryGetDictionary(dictionary, "Resources", &formResources), let formResources {
                    collect(formResources, into: &found, depth: depth + 1)
                }
            default:
                continue
            }
        }
    }

    /// nil: couldn't be read. `.some(nil)`: an image too small to keep.
    static func image(_ stream: CGPDFStreamRef, _ dictionary: CGPDFDictionaryRef,
                      _ resources: CGPDFDictionaryRef) -> ExtractedImage?? {
        var width: CGPDFInteger = 0, height: CGPDFInteger = 0
        guard CGPDFDictionaryGetInteger(dictionary, "Width", &width), CGPDFDictionaryGetInteger(dictionary, "Height", &height),
              width > 0, height > 0 else { return nil }
        guard width >= minSide, height >= minSide else { return .some(nil) }
        var format = CGPDFDataFormat.raw
        guard let data = CGPDFStreamCopyData(stream, &format) as Data? else { return nil }
        switch format {
        case .jpegEncoded: return .encoded(data, fileExtension: "jpg")
        case .JPEG2000: return .encoded(data, fileExtension: "jp2")
        case .raw:
            return decode(data, dictionary, resources, width: width, height: height).map { .decoded($0) }
        @unknown default:
            return nil
        }
    }

    // MARK: decoding raw samples

    static func decode(_ data: Data, _ dictionary: CGPDFDictionaryRef, _ resources: CGPDFDictionaryRef?,
                       width: Int, height: Int) -> CGImage? {
        var isMask: CGPDFBoolean = 0
        _ = CGPDFDictionaryGetBoolean(dictionary, "ImageMask", &isMask)
        var bitsPerComponent: CGPDFInteger = 8
        let space: PDFColorSpace
        if isMask != 0 {
            // A stencil: 0 paints (black), 1 leaves the page (white); /Decode [1 0] swaps them.
            bitsPerComponent = 1
            space = .gray
        } else {
            _ = CGPDFDictionaryGetInteger(dictionary, "BitsPerComponent", &bitsPerComponent)
            var object: CGPDFObjectRef?
            guard CGPDFDictionaryGetObject(dictionary, "ColorSpace", &object), let object,
                  let resolved = PDFColorSpace(object, resources: resources) else { return nil }
            space = resolved
        }
        let image: CGImage?
        switch space {
        case .indexed(let base, let highest, let lookup):
            image = expandIndexed(data, width: width, height: height, bitsPerComponent: bitsPerComponent, base: base,
                                  highest: highest, lookup: lookup)
        default:
            image = makeImage(data, width: width, height: height, bitsPerComponent: bitsPerComponent, space: space,
                              decode: decodeArray(dictionary, count: 2 * space.components))
        }
        guard let image else { return nil }
        // A soft mask (/SMask): the image's alpha, possibly at another size.
        var maskStream: CGPDFStreamRef?
        guard isMask == 0, CGPDFDictionaryGetStream(dictionary, "SMask", &maskStream), let maskStream,
              let maskDictionary = CGPDFStreamGetDictionary(maskStream) else { return image }
        var maskWidth: CGPDFInteger = 0, maskHeight: CGPDFInteger = 0, maskBits: CGPDFInteger = 8
        var format = CGPDFDataFormat.raw
        guard CGPDFDictionaryGetInteger(maskDictionary, "Width", &maskWidth),
              CGPDFDictionaryGetInteger(maskDictionary, "Height", &maskHeight),
              let maskData = CGPDFStreamCopyData(maskStream, &format) as Data?, format == .raw else { return image }
        _ = CGPDFDictionaryGetInteger(maskDictionary, "BitsPerComponent", &maskBits)
        guard let mask = makeImage(maskData, width: maskWidth, height: maskHeight, bitsPerComponent: maskBits, space: .gray,
                                   decode: nil) else { return image }
        return applyAlpha(mask, to: image) ?? image
    }

    static func makeImage(_ data: Data, width: Int, height: Int, bitsPerComponent: Int, space: PDFColorSpace,
                          decode: [CGFloat]?) -> CGImage? {
        let components = space.components
        guard let colorSpace = space.cgSpace, [1, 2, 4, 8, 16].contains(bitsPerComponent),
              components == 1 || bitsPerComponent >= 8 else { return nil } // CoreGraphics: colour needs 8 or 16 bits
        let bitsPerPixel = bitsPerComponent * components
        let bytesPerRow = (width * bitsPerPixel + 7) / 8
        guard data.count >= bytesPerRow * height,
              let provider = CGDataProvider(data: data.prefix(bytesPerRow * height) as CFData) else { return nil }
        var info = CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue)
        if bitsPerComponent == 16 { info.insert(.byteOrder16Big) } // PDF samples are big-endian
        let make = { (decode: UnsafePointer<CGFloat>?) in
            CGImage(width: width, height: height, bitsPerComponent: bitsPerComponent, bitsPerPixel: bitsPerPixel,
                    bytesPerRow: bytesPerRow, space: colorSpace, bitmapInfo: info, provider: provider, decode: decode,
                    shouldInterpolate: false, intent: .defaultIntent)
        }
        guard let decode, decode.count == 2 * components else { return make(nil) }
        return decode.withUnsafeBufferPointer { make($0.baseAddress) }
    }

    /// Palette images: each 1/2/4/8-bit index → its colour from the lookup table, 8 bits per component.
    static func expandIndexed(_ data: Data, width: Int, height: Int, bitsPerComponent: Int, base: PDFColorSpace,
                              highest: Int, lookup: [UInt8]) -> CGImage? {
        let bits = bitsPerComponent, components = base.components
        guard [1, 2, 4, 8].contains(bits), base.cgSpace != nil else { return nil }
        let rowBytes = (width * bits + 7) / 8
        guard data.count >= rowBytes * height else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * components)
        data.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
            pixels.withUnsafeMutableBufferPointer { target in
                let mask = (1 << bits) - 1
                for y in 0..<height {
                    for x in 0..<width {
                        let bit = x * bits
                        let byte = Int(source[y * rowBytes + bit / 8])
                        let index = bits == 8 ? byte : (byte >> (8 - bits - bit % 8)) & mask
                        let entry = min(index, highest) * components
                        for c in 0..<components {
                            target[(y * width + x) * components + c] = entry + c < lookup.count ? lookup[entry + c] : 0
                        }
                    }
                }
            }
        }
        return makeImage(Data(pixels), width: width, height: height, bitsPerComponent: 8, space: base, decode: nil)
    }

    /// The image over its soft mask: straight RGBA in sRGB (or the image's own RGB space).
    static func applyAlpha(_ mask: CGImage, to image: CGImage) -> CGImage? {
        let width = image.width, height = image.height
        let own = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
        guard let space = own ?? CGColorSpace(name: CGColorSpace.sRGB),
              let color = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let alpha = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        color.draw(image, in: rect)
        alpha.interpolationQuality = .high
        alpha.draw(mask, in: rect)
        guard let rgba = color.data?.assumingMemoryBound(to: UInt8.self),
              let a = alpha.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        for i in 0..<(width * height) {
            let value = UInt16(a[i])
            for c in 0..<3 { rgba[i * 4 + c] = UInt8((UInt16(rgba[i * 4 + c]) * value + 127) / 255) }
            rgba[i * 4 + 3] = UInt8(value)
        }
        return color.makeImage()
    }

    /// CMYK and other spaces PNG can't hold, drawn into sRGB.
    static func toSRGB(_ image: CGImage) throws -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw ConversionError.encodeFailed("PNG") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let converted = context.makeImage() else { throw ConversionError.encodeFailed("PNG") }
        return converted
    }

    // MARK: CGPDF helpers

    static func name(_ dictionary: CGPDFDictionaryRef, _ key: String) -> String? {
        var value: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(dictionary, key, &value), let value else { return nil }
        return String(cString: value)
    }

    static func decodeArray(_ dictionary: CGPDFDictionaryRef, count: Int) -> [CGFloat]? {
        var array: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(dictionary, "Decode", &array), let array, CGPDFArrayGetCount(array) == count else { return nil }
        return (0..<count).map { index in
            var value: CGPDFReal = 0
            return CGPDFArrayGetNumber(array, index, &value) ? value : (index % 2 == 0 ? 0 : 1)
        }
    }
}

/// The XObject entries of one resource dictionary, filled from `CGPDFDictionaryApplyBlock`.
private final class StreamEntries {
    var items: [(String, CGPDFStreamRef)] = []
}

/// The colour spaces Konvert decodes raw image samples in.
indirect enum PDFColorSpace {
    case gray, rgb, cmyk
    /// /ICCBased with its profile (or the device space for its component count when CoreGraphics refuses the profile).
    case icc(CGColorSpace, components: Int)
    /// /Indexed: `highest` = hival; `lookup` holds (highest + 1) × base components bytes.
    case indexed(base: PDFColorSpace, highest: Int, lookup: [UInt8])

    var components: Int {
        switch self {
        case .gray: 1
        case .rgb: 3
        case .cmyk: 4
        case .icc(_, let components): components
        case .indexed: 1
        }
    }

    var cgSpace: CGColorSpace? {
        switch self {
        case .gray: CGColorSpaceCreateDeviceGray()
        case .rgb: CGColorSpaceCreateDeviceRGB()
        case .cmyk: CGColorSpaceCreateDeviceCMYK()
        case .icc(let space, _): space
        case .indexed: nil
        }
    }

    /// From an image's /ColorSpace: a device name, a name defined in the resources' /ColorSpace, or an array
    /// ([/ICCBased stream], [/CalRGB …], [/Indexed base hival lookup]). Lab, Separation and DeviceN aren't decoded.
    init?(_ object: CGPDFObjectRef, resources: CGPDFDictionaryRef?, depth: Int = 0) {
        guard depth < 4 else { return nil }
        var name: UnsafePointer<CChar>?
        if CGPDFObjectGetValue(object, .name, &name), let name {
            switch String(cString: name) {
            case "DeviceGray", "G", "CalGray": self = .gray
            case "DeviceRGB", "RGB", "CalRGB": self = .rgb
            case "DeviceCMYK", "CMYK": self = .cmyk
            case let other:
                var spaces: CGPDFDictionaryRef?
                var defined: CGPDFObjectRef?
                guard let resources, CGPDFDictionaryGetDictionary(resources, "ColorSpace", &spaces), let spaces,
                      CGPDFDictionaryGetObject(spaces, other, &defined), let defined,
                      let resolved = PDFColorSpace(defined, resources: resources, depth: depth + 1) else { return nil }
                self = resolved
            }
            return
        }
        var array: CGPDFArrayRef?
        var family: UnsafePointer<CChar>?
        guard CGPDFObjectGetValue(object, .array, &array), let array, CGPDFArrayGetName(array, 0, &family), let family
        else { return nil }
        switch String(cString: family) {
        case "CalGray", "DeviceGray": self = .gray
        case "CalRGB", "DeviceRGB": self = .rgb
        case "DeviceCMYK": self = .cmyk
        case "ICCBased":
            var stream: CGPDFStreamRef?
            guard CGPDFArrayGetStream(array, 1, &stream), let stream, let dictionary = CGPDFStreamGetDictionary(stream) else {
                return nil
            }
            var count: CGPDFInteger = 0
            guard CGPDFDictionaryGetInteger(dictionary, "N", &count), [1, 3, 4].contains(count) else { return nil }
            var format = CGPDFDataFormat.raw
            if let profile = CGPDFStreamCopyData(stream, &format), format == .raw,
               let space = CGColorSpace(iccData: profile), space.numberOfComponents == count {
                self = .icc(space, components: count)
            } else {
                self = count == 1 ? .gray : count == 3 ? .rgb : .cmyk
            }
        case "Indexed", "I":
            var baseObject: CGPDFObjectRef?
            var highest: CGPDFInteger = 0
            guard CGPDFArrayGetObject(array, 1, &baseObject), let baseObject,
                  let base = PDFColorSpace(baseObject, resources: resources, depth: depth + 1), base.cgSpace != nil,
                  CGPDFArrayGetInteger(array, 2, &highest), (0...255).contains(highest) else { return nil }
            var lookup: [UInt8] = []
            var string: CGPDFStringRef?
            var stream: CGPDFStreamRef?
            if CGPDFArrayGetString(array, 3, &string), let string, let bytes = CGPDFStringGetBytePtr(string) {
                lookup = Array(UnsafeBufferPointer(start: bytes, count: CGPDFStringGetLength(string)))
            } else if CGPDFArrayGetStream(array, 3, &stream), let stream {
                var format = CGPDFDataFormat.raw
                guard let data = CGPDFStreamCopyData(stream, &format) as Data?, format == .raw else { return nil }
                lookup = Array(data)
            } else {
                return nil
            }
            self = .indexed(base: base, highest: highest, lookup: lookup)
        default:
            return nil
        }
    }
}
