// Decanter's app icon, drawn in code. Writes Resources/AppIcon.icns, plus a 1024-pixel PNG beside it.
//   swift Scripts/make-icon.swift                 → Resources/AppIcon.icns
//   swift Scripts/make-icon.swift Other.icns
import AppKit

/// The icon as a PNG, `pixels` wide and high. Everything below is drawn on a 1024-point canvas.
func drawIcon(pixels: Int) -> Data {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else { fatalError("Couldn't make a \(pixels)px canvas") }
    let previous = NSGraphicsContext.current
    NSGraphicsContext.current = context
    defer { NSGraphicsContext.current = previous }
    let cg = context.cgContext
    cg.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)

    // Apple's icon layout: an 824-point rounded square in the middle of the canvas, lifted by a shadow.
    let tilePath = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                          cornerWidth: 185, cornerHeight: 185, transform: nil)
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: CGColor(gray: 0, alpha: 0.35))
    cg.addPath(tilePath)
    cg.setFillColor(CGColor(gray: 0, alpha: 1))
    cg.fillPath()
    cg.restoreGState()

    // Background: midnight → deep plum, like a cellar at night.
    cg.saveGState()
    cg.addPath(tilePath)
    cg.clip()
    let colors = [NSColor(srgbRed: 0.06, green: 0.07, blue: 0.16, alpha: 1).cgColor,
                  NSColor(srgbRed: 0.24, green: 0.08, blue: 0.24, alpha: 1).cgColor,
                  NSColor(srgbRed: 0.46, green: 0.12, blue: 0.28, alpha: 1).cgColor] as CFArray
    let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 0.65, 1])!
    cg.drawLinearGradient(grad, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    // Soft glow behind the glass.
    let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                          colors: [NSColor(srgbRed: 1, green: 0.45, blue: 0.55, alpha: 0.35).cgColor,
                                   NSColor(srgbRed: 1, green: 0.45, blue: 0.55, alpha: 0).cgColor] as CFArray,
                          locations: [0, 1])!
    cg.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 400), startRadius: 0,
                          endCenter: CGPoint(x: 512, y: 400), endRadius: 380, options: [])
    cg.restoreGState()

    // The decanter, set a little low so the stopper sits inside the tile: flat base, round body,
    // long neck, flared lip.
    cg.translateBy(x: 0, y: -60)
    let glass = CGMutablePath()
    glass.move(to: CGPoint(x: 352, y: 232))
    glass.addLine(to: CGPoint(x: 672, y: 232))
    glass.addCurve(to: CGPoint(x: 790, y: 452), control1: CGPoint(x: 760, y: 232), control2: CGPoint(x: 800, y: 340))
    glass.addCurve(to: CGPoint(x: 566, y: 652), control1: CGPoint(x: 780, y: 570), control2: CGPoint(x: 600, y: 600))
    glass.addLine(to: CGPoint(x: 566, y: 770))
    glass.addCurve(to: CGPoint(x: 612, y: 808), control1: CGPoint(x: 566, y: 790), control2: CGPoint(x: 600, y: 796))
    glass.addLine(to: CGPoint(x: 412, y: 808))
    glass.addCurve(to: CGPoint(x: 458, y: 770), control1: CGPoint(x: 424, y: 796), control2: CGPoint(x: 458, y: 790))
    glass.addLine(to: CGPoint(x: 458, y: 652))
    glass.addCurve(to: CGPoint(x: 234, y: 452), control1: CGPoint(x: 424, y: 600), control2: CGPoint(x: 244, y: 570))
    glass.addCurve(to: CGPoint(x: 352, y: 232), control1: CGPoint(x: 224, y: 340), control2: CGPoint(x: 264, y: 232))
    glass.closeSubpath()

    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: NSColor.black.withAlphaComponent(0.45).cgColor)
    cg.addPath(glass)
    cg.setFillColor(NSColor.white.withAlphaComponent(0.10).cgColor)
    cg.fillPath()
    cg.restoreGState()

    // Wine inside, with a gently curved surface.
    cg.saveGState()
    cg.addPath(glass)
    cg.clip()
    let wine = CGMutablePath()
    wine.move(to: CGPoint(x: 200, y: 200))
    wine.addLine(to: CGPoint(x: 200, y: 470))
    wine.addCurve(to: CGPoint(x: 824, y: 470), control1: CGPoint(x: 400, y: 505), control2: CGPoint(x: 624, y: 435))
    wine.addLine(to: CGPoint(x: 824, y: 200))
    wine.closeSubpath()
    cg.addPath(wine)
    cg.clip()
    let wineGrad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                              colors: [NSColor(srgbRed: 0.98, green: 0.36, blue: 0.46, alpha: 1).cgColor,
                                       NSColor(srgbRed: 0.62, green: 0.06, blue: 0.24, alpha: 1).cgColor] as CFArray,
                              locations: [0, 1])!
    cg.drawLinearGradient(wineGrad, start: CGPoint(x: 512, y: 500), end: CGPoint(x: 512, y: 232), options: [])
    cg.restoreGState()

    // Glass outline and a highlight down the left side.
    cg.addPath(glass)
    cg.setLineWidth(16)
    cg.setLineJoin(.round)
    cg.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
    cg.strokePath()
    cg.setLineCap(.round)
    cg.setLineWidth(18)
    cg.setStrokeColor(NSColor.white.withAlphaComponent(0.45).cgColor)
    cg.move(to: CGPoint(x: 300, y: 330))
    cg.addCurve(to: CGPoint(x: 352, y: 560), control1: CGPoint(x: 278, y: 420), control2: CGPoint(x: 300, y: 510))
    cg.strokePath()
    cg.move(to: CGPoint(x: 486, y: 680))
    cg.addLine(to: CGPoint(x: 486, y: 760))
    cg.strokePath()

    // Stopper.
    cg.setFillColor(NSColor.white.withAlphaComponent(0.95).cgColor)
    cg.fill(CGRect(x: 488, y: 806, width: 48, height: 26))
    cg.fillEllipse(in: CGRect(x: 466, y: 822, width: 92, height: 92))

    context.flushGraphics()
    return bitmap.representation(using: .png, properties: [:])!
}

/// An .icns file: "icns" and the file's length, then one block per size (a four-letter type, the
/// block's length, and a PNG). Lengths are 32-bit big-endian and include their 8-byte headers.
func block(_ type: String, _ contents: Data) -> Data {
    var length = UInt32(8 + contents.count).bigEndian
    return Data(type.utf8) + Data(bytes: &length, count: 4) + contents
}

let sizes: [(type: String, pixels: Int)] = [
    ("icp4", 16), ("icp5", 32), ("icp6", 64), ("ic07", 128), ("ic08", 256), ("ic09", 512), ("ic10", 1024),
    ("ic11", 32), ("ic12", 64), ("ic13", 256), ("ic14", 512),    // the Retina versions of 16 to 512
]
var pngs: [Int: Data] = [:]
for pixels in Set(sizes.map(\.pixels)) { pngs[pixels] = drawIcon(pixels: pixels) }
let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "Resources/AppIcon.icns")
try block("icns", sizes.map { block($0.type, pngs[$0.pixels]!) }.reduce(Data(), +)).write(to: output)
try pngs[1024]!.write(to: output.deletingPathExtension().appendingPathExtension("png"))
print("Wrote \(output.path)")
