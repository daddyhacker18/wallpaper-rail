import AppKit

// The menu bar icon, after the app icon: two screens hung from a picture rail, one line of
// hills running across both and the sun in one. A template, so macOS colours it to suit a
// light or dark menu bar. Drawn rather than scaled down, so it stays crisp.
enum MenuBarIcon {
    static func image() -> NSImage {
        let img = NSImage(size: NSSize(width: 22, height: 18), flipped: true) { _ in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            c.setFillColor(.black); c.setStrokeColor(.black)
            c.setLineCap(.round); c.setLineJoin(.round)
            // The rail, and a picture cord from it to each screen.
            c.addPath(CGPath(roundedRect: CGRect(x: 0.5, y: 1, width: 21, height: 1.7), cornerWidth: 0.85, cornerHeight: 0.85, transform: nil))
            c.fillPath()
            let screens = [CGRect(x: 0.75, y: 6, width: 9.75, height: 10.5), CGRect(x: 11.5, y: 6, width: 9.75, height: 10.5)]
            let shapes = screens.map { CGPath(roundedRect: $0, cornerWidth: 1.7, cornerHeight: 1.7, transform: nil) }
            c.setLineWidth(1.3)
            for s in screens {
                c.move(to: CGPoint(x: s.minX + 2.6, y: s.minY)); c.addLine(to: CGPoint(x: s.midX, y: 3)); c.addLine(to: CGPoint(x: s.maxX - 2.6, y: s.minY))
                c.strokePath()
            }
            shapes.forEach(c.addPath); c.fillPath()
            // Cut out of the screens: the hills across both, and the sun.
            c.setBlendMode(.clear)
            shapes.forEach(c.addPath); c.clip()
            c.fillEllipse(in: CGRect(x: 14.2, y: 8.2, width: 3.6, height: 3.6))
            c.setLineWidth(1.25)
            c.move(to: CGPoint(x: 0, y: 14.4))
            for p in [(3.8, 12.2), (7.6, 13.8), (12.4, 11.6), (17, 13.6), (22, 12)] { c.addLine(to: CGPoint(x: p.0, y: p.1)) }
            c.strokePath()
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "Wallpaper Rail"
        return img
    }
}
