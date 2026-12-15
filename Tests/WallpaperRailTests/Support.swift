import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
@testable import WallpaperRail

// An image known only by its size, as the gallery knows one after reading its header.
func image(_ w: Int, _ h: Int, at path: String = "/tmp/test/image.jpg", folder: String = "/tmp/test", pair: Bool = false) -> WallImage {
    WallImage(folder: Folder(name: "Test", path: folder, use: .any), name: (path as NSString).lastPathComponent,
              modified: .distantPast, url: URL(fileURLWithPath: path),
              pairURL: pair ? URL(fileURLWithPath: path + ".right") : nil, w: w, h: h)
}

// A screen, sized in points and pixels, at a place on the desk.
func screen(_ key: String, x: Double = 0, w: Double = 2560, h: Double = 1440, scale: Double = 2, inSpan: Bool = false) -> LayoutScreen {
    LayoutScreen(key: key, name: key, pxW: Int(w * scale), pxH: Int(h * scale), x: x, y: 0, w: w, h: h,
                 builtin: false, folder: nil, inSpan: inSpan)
}

// Two 5K monitors side by side, sharing one wallpaper or not.
func twoMonitors(spanning: Bool) -> Layout {
    Layout(name: "Desk", signature: "a+b",
           screens: [screen("a", inSpan: spanning), screen("b", x: 2560, inSpan: spanning)], span: spanning)
}

// A folder made for a test and removed after it.
final class TempFolder {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("WallpaperRailTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    // A real image file of a given size, in a folder within this one if asked.
    @discardableResult func image(_ name: String, _ w: Int, _ h: Int, in sub: String? = nil, orientation: Int = 1) throws -> URL {
        let dir = sub.map { url.appendingPathComponent($0) } ?? url
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(name)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let type = file.pathExtension.lowercased() == "png" ? UTType.png : UTType.jpeg
        let dest = CGImageDestinationCreateWithURL(file as CFURL, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
        return file
    }

    func file(_ name: String, in sub: String? = nil) throws {
        let dir = sub.map { url.appendingPathComponent($0) } ?? url
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("not an image".utf8).write(to: dir.appendingPathComponent(name))
    }
}

