// Draws the DMG window background (660 × 400 pt) at 1x and 2x: a calm indigo → blue tint like the app icon, an
// arrow from the app's slot to the Applications slot and one line of instructions.
// Scripts/make_dmg.sh runs it through Scripts/swift.sh and joins both PNGs into one HiDPI TIFF (tiffutil).
// Usage: make_dmg_background.swift <out.png> <out@2x.png> [app name]
// Slot centres (Finder coordinates, top-left origin) must match the AppleScript in make_dmg.sh: app {165, 200},
// Applications {495, 200}.
import AppKit

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count >= 2 else {
    FileHandle.standardError.write("usage: make_dmg_background.swift <out.png> <out@2x.png> [app name]\n".data(using: .utf8)!)
    exit(2)
}
let outputs = [(URL(fileURLWithPath: arguments[0]), CGFloat(1)), (URL(fileURLWithPath: arguments[1]), CGFloat(2))]
let appName = arguments.count > 2 ? arguments[2] : "Konvert"

let size = CGSize(width: 660, height: 400)
let appSlot = CGPoint(x: 165, y: 200), applicationsSlot = CGPoint(x: 495, y: 200)

/// Finder's top-left coordinates → AppKit's bottom-left.
func flipped(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x, y: size.height - point.y) }

func draw(scale: CGFloat, to url: URL) throws {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                            bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x: scale, y: scale)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)

    // A light wash of the icon's indigo → blue, so the icons and Finder's black labels stay readable.
    let canvas = NSRect(origin: .zero, size: size)
    NSGradient(colors: [NSColor(srgbRed: 0.93, green: 0.93, blue: 1.00, alpha: 1),
                        NSColor(srgbRed: 0.89, green: 0.95, blue: 1.00, alpha: 1)])!
        .draw(in: canvas, angle: -30)

    // Soft halos behind the two icon slots (128 pt icons).
    for slot in [appSlot, applicationsSlot] {
        let centre = flipped(slot)
        let halo = NSRect(x: centre.x - 92, y: centre.y - 92, width: 184, height: 184)
        NSColor(srgbRed: 0.36, green: 0.33, blue: 0.96, alpha: 0.07).setFill()
        NSBezierPath(roundedRect: halo, xRadius: 40, yRadius: 40).fill()
    }

    // The arrow between the slots: a gradient stroke with a rounded head.
    let start = flipped(CGPoint(x: appSlot.x + 92, y: appSlot.y))
    let end = flipped(CGPoint(x: applicationsSlot.x - 92, y: applicationsSlot.y))
    let indigo = NSColor(srgbRed: 0.36, green: 0.33, blue: 0.96, alpha: 0.85)
    let blue = NSColor(srgbRed: 0.16, green: 0.58, blue: 0.93, alpha: 0.85)
    let shaft = NSBezierPath()
    shaft.move(to: start)
    shaft.curve(to: CGPoint(x: end.x - 14, y: end.y), controlPoint1: CGPoint(x: start.x + 40, y: start.y + 22),
                controlPoint2: CGPoint(x: end.x - 54, y: end.y + 22))
    shaft.lineWidth = 6
    shaft.lineCapStyle = .round
    NSGraphicsContext.saveGraphicsState()
    let outline = shaft.cgPath.copy(strokingWithWidth: 6, lineCap: .round, lineJoin: .round, miterLimit: 10)
    context.addPath(outline)
    context.clip()
    NSGradient(colors: [indigo, blue])!.draw(in: NSRect(x: start.x, y: start.y - 30, width: end.x - start.x, height: 60),
                                            angle: 0)
    NSGraphicsContext.restoreGraphicsState()
    let head = NSBezierPath()
    head.move(to: CGPoint(x: end.x + 4, y: end.y))
    head.line(to: CGPoint(x: end.x - 18, y: end.y + 13))
    head.line(to: CGPoint(x: end.x - 18, y: end.y - 13))
    head.close()
    head.lineJoinStyle = .round
    head.lineWidth = 3
    blue.setFill()
    blue.setStroke()
    head.fill()
    head.stroke()

    // One line of instructions under the icons and their labels.
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    let text = NSAttributedString(string: "Drag \(appName) to Applications to install", attributes: [
        .font: NSFont.systemFont(ofSize: 15, weight: .medium),
        .foregroundColor: NSColor(srgbRed: 0.20, green: 0.21, blue: 0.36, alpha: 0.9),
        .paragraphStyle: paragraph,
    ])
    text.draw(in: NSRect(x: 0, y: 62, width: size.width, height: 24))

    let image = context.makeImage()!
    let rep = NSBitmapImageRep(cgImage: image)
    rep.size = size  // 72 dpi at 1x, 144 dpi at 2x: tiffutil -cathidpicheck pairs them by that
    try rep.representation(using: .png, properties: [:])!.write(to: url)
    print("wrote \(url.path) (\(Int(size.width * scale))×\(Int(size.height * scale)) px)")
}

for (url, scale) in outputs {
    try draw(scale: scale, to: url)
}
