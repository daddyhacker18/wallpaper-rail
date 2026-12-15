// Draws the app icon: two screens hung from a picture rail, one sunset carried across both.
// Every size is drawn from the same shapes rather than scaled down, so small ones stay crisp.
//   swift tools/make-icon.swift && iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

func gradient(_ c: CGContext, _ stops: [(CGFloat, CGColor)], from a: CGPoint, to b: CGPoint) {
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map(\.1) as CFArray,
                       locations: stops.map(\.0))!
    c.drawLinearGradient(g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

// The macOS icon shape: a rounded square filling 824 of the 1024.
func squircle() -> CGPath {
    CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
}

func polygon(_ pts: [(CGFloat, CGFloat)]) -> CGPath {
    let p = CGMutablePath()
    p.addLines(between: pts.map { CGPoint(x: $0.0, y: $0.1) })
    p.closeSubpath()
    return p
}

let screens = [CGRect(x: 142, y: 452, width: 360, height: 260), CGRect(x: 522, y: 452, width: 360, height: 260)]

// The one picture both screens show, in the icon's own coordinates so it runs on across the gap.
func sunset(_ c: CGContext) {
    gradient(c, [(0, rgb(0x4B3F8F)), (0.55, rgb(0xE0707A)), (0.8, rgb(0xFF9A5C)), (1, rgb(0xFFCB74))],
             from: CGPoint(x: 0, y: 466), to: CGPoint(x: 0, y: 690))
    let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                          colors: [rgb(0xFFD98A, 0.7), rgb(0xFFD98A, 0)] as CFArray, locations: [0, 1])!
    c.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 612), startRadius: 0,
                         endCenter: CGPoint(x: 512, y: 612), endRadius: 190, options: [])
    c.setFillColor(rgb(0xFFEDB3))
    c.fillEllipse(in: CGRect(x: 512 - 70, y: 612 - 70, width: 140, height: 140))
    c.setFillColor(rgb(0x9C4E78))
    c.addPath(polygon([(130, 645), (215, 596), (300, 630), (395, 566), (470, 618), (560, 584), (650, 634),
                       (745, 574), (825, 612), (900, 588), (900, 720), (130, 720)]))
    c.fillPath()
    c.setFillColor(rgb(0x35264A))
    c.addPath(polygon([(130, 676), (240, 644), (330, 668), (430, 632), (530, 672), (620, 646), (720, 676),
                       (805, 650), (900, 666), (900, 720), (130, 720)]))
    c.fillPath()
}

func draw(_ c: CGContext, _ size: CGFloat) {
    let k = size / 1024
    c.translateBy(x: 0, y: size)
    c.scaleBy(x: k, y: -k)          // from here on: 1024 square, y downwards

    // The shape's own shadow, as other Mac icons have. (Shadow sizes ignore the scaling.)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -10 * k), blur: 24 * k, color: rgb(0, 0.35))
    c.addPath(squircle()); c.setFillColor(rgb(0x2E3F5E)); c.fillPath()
    c.restoreGState()

    c.saveGState()
    c.addPath(squircle()); c.clip()

    // The wall: plain above the rail, striped paper below it.
    gradient(c, [(0, rgb(0x52689A)), (1, rgb(0x465B86))], from: CGPoint(x: 0, y: 100), to: CGPoint(x: 0, y: 250))
    c.setFillColor(rgb(0x2C3C5C)); c.fill(CGRect(x: 0, y: 290, width: 1024, height: 734))
    c.setFillColor(rgb(0x33456A))
    for x in stride(from: CGFloat(-10), to: 1024, by: 64) { c.fill(CGRect(x: x, y: 290, width: 30, height: 734)) }
    gradient(c, [(0, rgb(0, 0)), (1, rgb(0, 0.28))], from: CGPoint(x: 0, y: 290), to: CGPoint(x: 0, y: 924))

    // The picture rail, with the shadow it casts.
    gradient(c, [(0, rgb(0, 0.38)), (1, rgb(0, 0))], from: CGPoint(x: 0, y: 290), to: CGPoint(x: 0, y: 318))
    c.saveGState(); c.clip(to: CGRect(x: 0, y: 248, width: 1024, height: 44))
    gradient(c, [(0, rgb(0xFFF4D8)), (0.15, rgb(0xF0E1BC)), (1, rgb(0xC2A878))],
             from: CGPoint(x: 0, y: 248), to: CGPoint(x: 0, y: 292))
    c.restoreGState()
    c.setFillColor(rgb(0xA88D5E)); c.fill(CGRect(x: 0, y: 270, width: 1024, height: 4))

    // Picture cord from each hook down behind its screen.
    for s in screens {
        c.setStrokeColor(rgb(0xE2D2A6)); c.setLineWidth(6); c.setLineCap(.round)
        c.move(to: CGPoint(x: s.midX, y: 326)); c.addLine(to: CGPoint(x: s.midX - 128, y: s.minY + 24))
        c.move(to: CGPoint(x: s.midX, y: 326)); c.addLine(to: CGPoint(x: s.midX + 128, y: s.minY + 24))
        c.strokePath()
    }
    // Brass hooks over the rail.
    for s in screens {
        c.setStrokeColor(rgb(0xD7A846)); c.setLineCap(.round)
        c.setLineWidth(12); c.move(to: CGPoint(x: s.midX, y: 242)); c.addLine(to: CGPoint(x: s.midX, y: 306)); c.strokePath()
        c.setLineWidth(7); c.strokeEllipse(in: CGRect(x: s.midX - 11, y: 304, width: 22, height: 22))
    }

    // The screens, and the one sunset across them.
    for s in screens {
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -16 * k), blur: 30 * k, color: rgb(0, 0.5))
        c.addPath(CGPath(roundedRect: s, cornerWidth: 22, cornerHeight: 22, transform: nil))
        c.setFillColor(rgb(0x0F1218)); c.fillPath()
        c.restoreGState()

        let inner = s.insetBy(dx: 14, dy: 14)
        c.saveGState()
        c.addPath(CGPath(roundedRect: inner, cornerWidth: 10, cornerHeight: 10, transform: nil)); c.clip()
        sunset(c)
        gradient(c, [(0, rgb(0xFFFFFF, 0.14)), (0.45, rgb(0xFFFFFF, 0))],
                 from: CGPoint(x: inner.minX, y: inner.minY), to: CGPoint(x: inner.midX, y: inner.maxY))
        c.restoreGState()
    }
    c.restoreGState()
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/AppIcon.iconset")
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = base * scale
        let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        draw(c, CGFloat(px))
        let name = "icon_\(base)x\(base)\(scale == 2 ? "@2x" : "").png"
        let dest = CGImageDestinationCreateWithURL(out.appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, c.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
    }
}
print("Drew \(out.path)")
