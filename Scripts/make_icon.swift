// Draws the app icon (a format wheel on an indigo→blue squircle) as a 1024 px PNG.
// Scripts/make_icon.sh turns it into Resources/AppIcon.icns with konvert-cli itself.
import AppKit

let side: CGFloat = 1024
let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "AppIcon.png")

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: Int(side), height: Int(side), bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)

// Apple's grid: 824 pt artwork centred on a 1024 canvas, corner radius ≈ 22.4 %.
let art = CGRect(x: 100, y: 100, width: 824, height: 824)
let squircle = NSBezierPath(roundedRect: art, xRadius: 185, yRadius: 185)

NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowBlurRadius = 28
shadow.shadowOffset = NSSize(width: 0, height: -12)
shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
shadow.set()
NSColor.black.setFill()
squircle.fill()
NSGraphicsContext.restoreGraphicsState()

NSGradient(colors: [NSColor(srgbRed: 0.36, green: 0.33, blue: 0.96, alpha: 1),
                    NSColor(srgbRed: 0.16, green: 0.58, blue: 0.93, alpha: 1)])!
    .draw(in: squircle, angle: -60)

let center = CGPoint(x: side / 2, y: side / 2)
let outer: CGFloat = 300, inner: CGFloat = 132, slices = 6
let step = 2 * CGFloat.pi / CGFloat(slices), gap: CGFloat = 0.06
for index in 0..<slices {
    let mid = CGFloat.pi / 2 - CGFloat(index) * step
    let start = (mid - step / 2 + gap) * 180 / .pi, end = (mid + step / 2 - gap) * 180 / .pi
    let path = NSBezierPath()
    path.appendArc(withCenter: center, radius: outer, startAngle: start, endAngle: end, clockwise: false)
    path.appendArc(withCenter: center, radius: inner, startAngle: end, endAngle: start, clockwise: true)
    path.close()
    NSColor.white.withAlphaComponent(index == 1 ? 1 : 0.32).setFill()
    path.fill()
}
NSColor.white.setFill()
NSBezierPath(ovalIn: CGRect(x: center.x - 58, y: center.y - 58, width: 116, height: 116)).fill()

let image = context.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
try rep.representation(using: .png, properties: [:])!.write(to: output)
print("wrote \(output.path)")
