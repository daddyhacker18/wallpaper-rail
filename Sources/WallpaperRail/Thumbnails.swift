import AppKit
import ImageIO
import UniformTypeIdentifiers

// Lets only a few decodes run at once, so fast scrolling through a big folder can't pile up
// hundreds of them.
actor Gate {
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []
    init(_ n: Int) { free = n }
    func enter() async {
        if free > 0 { free -= 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }
    func leave() {
        if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() }
    }
}

// Small copies for the grid, and screen-sized ones for the preview. Thumbnails are kept in
// ~/Library/Caches and remade only when the image changes.
enum Thumbnailer {
    // Each kept with the file's date and size when it was made, so an edited or replaced
    // file gets a new one.
    private final class Entry { let image: NSImage, stamp: String; init(_ i: NSImage, _ s: String) { image = i; stamp = s } }
    // Held by size, not number: one of a wide 8K picture takes most of a megabyte once
    // drawn. Those let go are read back from ~/Library/Caches quickly.
    private static let memory: NSCache<NSString, Entry> = {
        let c = NSCache<NSString, Entry>(); c.totalCostLimit = Settings.shared.storage.thumbMemory; return c
    }()
    // As the Storage tab sets it.
    static func applyLimit() { memory.totalCostLimit = Settings.shared.storage.thumbMemory }
    private static let dir = Library.caches.appendingPathComponent("thumbs")
    private static let small = Gate(4)
    private static let large = Gate(2)

    // What is in memory, at once and unchecked: to draw something while `thumb` checks it.
    static func cached(_ url: URL) -> NSImage? { memory.object(forKey: url.path as NSString)?.image }

    // The file's date and size: a file copied over another keeps an older date, but rarely
    // the same size too.
    private static func stamp(_ url: URL) -> String {
        let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        return "\(Int(v?.contentModificationDate?.timeIntervalSince1970 ?? 0))-\(v?.fileSize ?? 0)"
    }

    // Returns nil if the caller was cancelled while waiting, as a scrolled-away cell is.
    static func thumb(for url: URL) async -> NSImage? {
        let s = await Task.detached(priority: .utility) { stamp(url) }.value
        if let hit = memory.object(forKey: url.path as NSString), hit.stamp == s { return hit.image }
        await small.enter()
        if Task.isCancelled { await small.leave(); return nil }
        let img = await Task.detached(priority: .utility) { load(url, stamp: s) }.value
        await small.leave()
        if let img { memory.setObject(Entry(img, s), forKey: url.path as NSString, cost: bytes(img)) }
        return img
    }

    private static func bytes(_ img: NSImage) -> Int {
        let r = img.representations.first
        return max(1, (r?.pixelsWide ?? Int(img.size.width)) * (r?.pixelsHigh ?? Int(img.size.height)) * 4)
    }

    // The gallery closed: nothing needs them in memory until it opens again.
    static func forget() { memory.removeAllObjects() }

    static func preview(for url: URL) async -> NSImage? {
        await large.enter()
        if Task.isCancelled { await large.leave(); return nil }
        let img = await Task.detached(priority: .userInitiated) {
            downsample(url, maxPixel: 3200).map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
        }.value
        await large.leave()
        return img
    }

    private static func load(_ url: URL, stamp: String) -> NSImage? {
        let fm = FileManager.default
        // Named for the file as it is now, so a changed file never finds the old one.
        let file = dir.appendingPathComponent(Library.hash(url.path + "|" + stamp) + ".jpg")
        if let img = NSImage(contentsOf: file) {
            // Marked used, at most daily, so tidying keeps those still looked at.
            if let m = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, Date().timeIntervalSince(m) > 86400 {
                try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            }
            return img
        }

        guard let cg = downsample(url, maxPixel: 720) else { return nil }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if let dest = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
            CGImageDestinationFinalize(dest)
        }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    private static func downsample(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
}
