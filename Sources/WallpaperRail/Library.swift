import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

// What a connected screen is.
enum ScreenKind: String { case builtin, portrait, landscape }

// The shape of a folder's images. The app guesses it when a folder is added and the user can
// correct it; where the images are then shown is decided per screen in a layout.
enum FolderUse: String, Codable, CaseIterable, Identifiable {
    case landscape, portrait, builtin, span, any
    var id: String { rawValue }
    var label: String {
        switch self {
        case .landscape: return "Landscape (16:9)"
        case .portrait: return "Portrait"
        case .builtin: return "MacBook (16:10)"
        case .span: return "Very wide, for spanning"
        case .any: return "Mixed shapes"
        }
    }
    var ratio: CGFloat {
        switch self {
        case .landscape, .any: return 16.0 / 9.0
        case .portrait: return 9.0 / 16.0
        case .builtin: return 16.0 / 10.0
        case .span: return 32.0 / 9.0
        }
    }
    func fits(_ k: ScreenKind) -> Bool {
        switch self {
        case .landscape: return k == .landscape
        case .portrait: return k == .portrait
        case .builtin: return k == .builtin
        case .any: return true
        case .span: return false
        }
    }
}

// A folder the user has added, and the folders inside it if chosen. Images too wide for one screen
// are cut across the spanning screens when set; `left` and `right` folders of ready-made
// halves with matching file names are used as they are.
struct Folder: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var path: String
    var use: FolderUse
    var auto = true         // take part in automatic changes
    var source: UUID? = nil // the online source that fills it, if one does
    var subfolders: Bool? = nil  // the folders inside it too; off unless chosen

    var url: URL { URL(fileURLWithPath: path) }
    var exists: Bool { FileManager.default.fileExists(atPath: path) }
}

struct WallImage: Identifiable, Hashable {
    let folder: Folder
    let name: String
    let modified: Date
    let url: URL            // the image, or its left half in a ready-split folder
    let pairURL: URL?       // the right half in a ready-split folder
    var w = 0               // size in pixels; both halves together for a ready-split pair
    var h = 0
    var id: String { url.path }

    // Whether this image would work on a target: little of it lost when it is cropped to
    // cover, and not enlarged much. Judged image by image, so a folder can hold any mixture.
    func fits(_ t: FitTarget) -> Bool {
        if pairURL != nil && !t.spanning { return false }   // ready-made halves only make sense spanned
        guard w > 0, h > 0, t.w > 0, t.h > 0 else { return true }   // size unknown: don't hide it
        let mine = Double(w) / Double(h), theirs = Double(t.w) / Double(t.h)
        let kept = min(mine / theirs, theirs / mine)        // share of the image left after cropping
        let enlarged = max(Double(t.w) / Double(w), Double(t.h) / Double(h))
        // Apple's own wallpapers are squares made to be cropped to any screen.
        let enough = folder.path == Library.systemWallpapers ? 0 : 0.85
        return kept >= enough && enlarged <= 1.5
    }
}

// The colours an image can be filtered by.
enum Hue: Int, CaseIterable, Identifiable {
    case red, orange, yellow, green, teal, blue, purple, pink, dark, light, grey
    var id: Int { rawValue }
    var isChromatic: Bool { rawValue < Hue.dark.rawValue }
    var name: String {
        ["Red", "Orange", "Yellow", "Green", "Teal", "Blue", "Purple", "Pink", "Mostly Dark", "Mostly Light", "Grey or Black and White"][rawValue]
    }
}

// How big an image is, by its longer side.
enum SizeTier: String, CaseIterable, Identifiable {
    case k8 = "8K and Larger", k5 = "5K and Larger", k4 = "4K and Larger", small = "Smaller than 4K"
    var id: String { rawValue }
    func matches(_ img: WallImage) -> Bool {
        let long = max(img.w, img.h)
        switch self {
        case .k8: return long >= 7680
        case .k5: return long >= 5120
        case .k4: return long >= 3840
        case .small: return long > 0 && long < 3840
        }
    }
}
// Where an image is going: one screen, or the area the spanning screens cover together.
struct FitTarget: Equatable {
    var w: Int
    var h: Int
    var spanning: Bool
    var name: String
    var ratio: CGFloat { h > 0 ? CGFloat(w) / CGFloat(h) : 16.0 / 9.0 }
}

// How the app trades space and memory for speed, chosen on the Storage tab.
struct StoragePlan: Equatable {
    let cacheLimit: Int         // bytes of thumbnails and wallpapers made for the screens
    let renderDays: Double      // a wallpaper made for the screens, kept this long unused
    let thumbDays: Double       // a thumbnail, likewise
    let thumbMemory: Int        // bytes of thumbnails held in memory
    let keepsGallery: Bool      // the gallery stays loaded when closed, to open again at once
    let name: String
    let summary: String

    static let levels = [
        StoragePlan(cacheLimit: 500_000_000, renderDays: 3, thumbDays: 14, thumbMemory: 75_000_000, keepsGallery: false,
                    name: "Save Space", summary: "Up to 500 MB, unused files cleared sooner"),
        StoragePlan(cacheLimit: 1_000_000_000, renderDays: 7, thumbDays: 30, thumbMemory: 150_000_000, keepsGallery: false,
                    name: "Balanced", summary: "Up to 1 GB, a balance of space and speed"),
        StoragePlan(cacheLimit: 5_000_000_000, renderDays: 30, thumbDays: 90, thumbMemory: 300_000_000, keepsGallery: true,
                    name: "Faster", summary: "Up to 5 GB, and the gallery stays loaded"),
    ]
}

final class Settings {
    static let shared = Settings()
    private let d = UserDefaults.standard

    // These two belong to the layout for whichever screens are connected, so a desk with
    // two monitors and the laptop on its own can each behave differently.
    var every: Int {            // minutes, 0 = off
        get { Layouts.current().every }
        set { Layouts.updateCurrent { $0.every = newValue } }
    }
    var span: Bool {            // one image across the spanning screens
        get { Layouts.current().span }
        set { Layouts.updateCurrent { $0.span = newValue } }
    }
    // What happens when screens are connected or disconnected: "keep" puts what was showing
    // on the new screens, "remember" what those screens showed last time, "next" moves on.
    var whenScreensChange: String {
        get { d.string(forKey: "whenScreensChange") ?? "keep" }
        set { d.set(newValue, forKey: "whenScreensChange") }
    }
    var onScreens: Bool {       // a new set when screens change
        get { d.object(forKey: "onScreens") as? Bool ?? true }
        set { d.set(newValue, forKey: "onScreens") }
    }
    // Folders belong to a layout; these are the ones for the screens connected now.
    var folders: [Folder] {
        get { Layouts.current().folders }
        set { Layouts.updateCurrent { $0.folders = newValue } }
    }
    // From before folders were kept per layout.
    var legacyFolders: [Folder] {
        (d.data(forKey: "folders")).flatMap { try? JSONDecoder().decode([Folder].self, from: $0) } ?? []
    }
    // Collections are shared by every layout. They used to belong to one each; the first
    // read gathers those together.
    // Both are read constantly while the gallery draws, so they are kept decoded.
    private var collectionCache: [Collection]?, favouriteCache: [CollectionEntry]?, hiddenCache: [CollectionEntry]?
    private let cacheLock = NSLock()
    var collections: [Collection] {
        get {
            cacheLock.lock(); defer { cacheLock.unlock() }
            if let c = collectionCache { return c }
            var list: [Collection]
            let data = d.data(forKey: "collections")
            if let data, let saved = try? JSONDecoder().decode([Collection].self, from: data) { list = saved }
            else {
                if let data { Library.keepUnreadable(data, key: "collections") }
                var seen = Set<UUID>()
                list = Layouts.all.flatMap { $0.collections ?? [] }.filter { seen.insert($0.id).inserted }
                d.set(try? JSONEncoder().encode(list), forKey: "collections")
            }
            collectionCache = list
            return list
        }
        set {
            cacheLock.lock(); collectionCache = newValue; cacheLock.unlock()
            d.set(try? JSONEncoder().encode(newValue), forKey: "collections")
        }
    }
    var favourites: [CollectionEntry] {     // the Favourites collection, shared by every layout
        get {
            cacheLock.lock(); defer { cacheLock.unlock() }
            if let f = favouriteCache { return f }
            let data = d.data(forKey: "favourites")
            let decoded = data.flatMap { try? JSONDecoder().decode([CollectionEntry].self, from: $0) }
            if let data, decoded == nil { Library.keepUnreadable(data, key: "favourites") }
            let list = decoded ?? []
            favouriteCache = list
            return list
        }
        set {
            cacheLock.lock(); favouriteCache = newValue; cacheLock.unlock()
            d.set(try? JSONEncoder().encode(newValue), forKey: "favourites")
        }
    }
    var hidden: [CollectionEntry] {     // kept out of the gallery and out of play, in every layout
        get {
            cacheLock.lock(); defer { cacheLock.unlock() }
            if let h = hiddenCache { return h }
            let data = d.data(forKey: "hidden")
            let decoded = data.flatMap { try? JSONDecoder().decode([CollectionEntry].self, from: $0) }
            if let data, decoded == nil { Library.keepUnreadable(data, key: "hidden") }
            let list = decoded ?? []
            hiddenCache = list
            return list
        }
        set {
            cacheLock.lock(); hiddenCache = newValue; cacheLock.unlock()
            d.set(try? JSONEncoder().encode(newValue), forKey: "hidden")
        }
    }
    var hiddenIDs: Set<String> { Set(hidden.map(\.path)) }
    var splitSources: [String: String] {   // a cut half's path -> the wide image it came from
        get {
            cacheLock.lock(); defer { cacheLock.unlock() }
            if let s = splitCache { return s }
            let s = d.dictionary(forKey: "splitSources") as? [String: String] ?? [:]
            splitCache = s
            return s
        }
        set {
            cacheLock.lock(); splitCache = newValue; cacheLock.unlock()
            d.set(newValue, forKey: "splitSources")
            Library.forgetImageIDs()
        }
    }
    private var splitCache: [String: String]?
    // Forget made files that match, as when they have been tidied away.
    func forgetMade(where gone: (String) -> Bool) {
        cacheLock.lock()
        var map = splitCache ?? (d.dictionary(forKey: "splitSources") as? [String: String] ?? [:])
        let before = map.count
        map = map.filter { !gone($0.key) }
        splitCache = map
        if map.count != before { d.set(map, forKey: "splitSources") }
        cacheLock.unlock()
        if map.count != before { Library.forgetImageIDs() }
    }
    // Note files made from an image. Renders run on several threads at once, so this reads
    // and writes under one lock, and only saves when something is new.
    func noteMade(_ files: [URL], from source: URL) {
        cacheLock.lock()
        var map = splitCache ?? (d.dictionary(forKey: "splitSources") as? [String: String] ?? [:])
        let new = files.filter { map[$0.path] != source.path }
        for u in new { map[u.path] = source.path }
        splitCache = map
        if !new.isEmpty { d.set(map, forKey: "splitSources") }
        cacheLock.unlock()
        if !new.isEmpty { Library.forgetImageIDs() }
    }
    var launchedBefore: Bool {
        get { d.bool(forKey: "launchedBefore") }
        set { d.set(newValue, forKey: "launchedBefore") }
    }
    var lastEvery: Int? {       // the interval last chosen, which a new layout starts with
        get { d.object(forKey: "lastEvery") as? Int }
        set { d.set(newValue, forKey: "lastEvery") }
    }
    var sort: String? {
        get { d.string(forKey: "sort") }
        set { d.set(newValue, forKey: "sort") }
    }
    var loginItemPath: String? {    // where the app was when added to login items
        get { d.string(forKey: "loginItemPath") }
        set { d.set(newValue, forKey: "loginItemPath") }
    }
    var quitNoticeShown: Bool {
        get { d.bool(forKey: "quitNoticeShown") }
        set { d.set(newValue, forKey: "quitNoticeShown") }
    }
    // How space and memory are traded for speed, from the Storage tab's slider: 0 saves
    // space, 1 balances them, 2 is faster.
    var storageLevel: Int {
        get { min(max((d.object(forKey: "storageLevel") as? Int) ?? 1, 0), StoragePlan.levels.count - 1) }
        set { d.set(newValue, forKey: "storageLevel") }
    }
    var storage: StoragePlan { StoragePlan.levels[storageLevel] }
    // Pictures from sources made no bigger than the screens need, unless kept full size.
    var fitDownloads: Bool {
        get { (d.object(forKey: "fitDownloads") as? Bool) ?? true }
        set { d.set(newValue, forKey: "fitDownloads") }
    }
}

enum Library {
    // Saved settings that couldn't be read, perhaps written by a different version, kept
    // under another name before anything is saved over them, so they can be recovered.
    static func keepUnreadable(_ data: Data, key: String) {
        let aside = key + ".unreadable"
        guard UserDefaults.standard.data(forKey: aside) == nil else { return }
        UserDefaults.standard.set(data, forKey: aside)
        log("couldn't read the saved \(key); kept a copy as \(aside)")
    }

    // The wallpapers that come with macOS. Those it downloads when chosen in System Settings
    // live where other apps can't read them; the ones here are ordinary image files.
    static let systemWallpapers = "/System/Library/Desktop Pictures"
    static var systemFolder: Folder { Folder(name: "macOS Wallpapers", path: systemWallpapers, use: .any) }

    static let exts: Set<String> = ["jpg", "jpeg", "png", "heic", "webp", "tif", "tiff"]
    private static let fm = FileManager.default

    // Everything the app keeps for itself lives here, on this Mac only.
    static let support: URL = {
        let u = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Wallpapers")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static let caches = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Caches/" + (Bundle.main.bundleIdentifier ?? "Wallpaper Rail"))

    // The user's own home folder. Sandboxed, NSHomeDirectory() is the app's container instead,
    // so this is where the Pictures folder is found.
    static let home: String = {
        guard let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir else { return NSHomeDirectory() }
        return String(cString: dir)
    }()
    // A path to show, with the home folder as ~.
    static func tilde(_ path: String) -> String {
        path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    // Settings from before the app had its own ID and ran sandboxed. macOS moves the old file
    // into the app's container on its first run there (Resources/container-migration.plist);
    // copied across once, before anything reads them. True if it was set to open at login.
    static func carryOverOldSettings() -> Bool {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "carriedOver") else { return false }
        d.set(true, forKey: "carriedOver")
        let file = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Preferences/com.giles.wallpapers.plist")
        guard let old = carryOver(from: file, into: d) else { return false }
        try? FileManager.default.removeItem(at: file)       // read once, not needed again
        log("carried over \(old.count) settings from before")
        return old["loginItemPath"] != nil
    }
    // The settings in an old preferences file copied in, except macOS's own and any set
    // already. What the file held, or nil if there was none to read.
    static func carryOver(from file: URL, into d: UserDefaults) -> [String: Any]? {
        carryOver(from: file, has: { d.object(forKey: $0) != nil }, set: { d.set($1, forKey: $0) })
    }
    static func carryOver(from file: URL, has: (String) -> Bool, set: (String, Any) -> Void) -> [String: Any]? {
        guard let data = try? Data(contentsOf: file),
              let old = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        for (k, v) in old where !k.hasPrefix("NS") && !has(k) { set(k, v) }
        return old
    }

    static func hash(_ s: String) -> String {   // FNV-1a, for cache file names
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    static func images(in dir: URL) -> [URL] {
        let all = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
        return all.filter { exts.contains($0.pathExtension.lowercased()) }
    }

    // Every image in a folder, and with `deep` in the folders inside it. Of ready-made halves,
    // the left ones only, wherever they are: each stands for the pair.
    static func imagesWithin(_ dir: URL, deep: Bool) -> [URL] {
        guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [URL] = []
        for case let u as URL in e {
            if (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                let ownHalves = isHalves(u, "left", "right") && e.level == 1
                if isHalves(u, "right", "left") || (!deep && !ownHalves) { e.skipDescendants() }
            } else if exts.contains(u.pathExtension.lowercased()) {
                out.append(u)
            }
        }
        return out
    }

    // A `left` or `right` folder beside the other: one side of ready-made pairs.
    private static func isHalves(_ dir: URL, _ side: String, _ other: String) -> Bool {
        dir.lastPathComponent == side && fm.fileExists(atPath: dir.deletingLastPathComponent().appendingPathComponent(other).path)
    }

    // The right half of an image in a `left` folder of ready-made halves.
    static func pairURL(for u: URL) -> URL? {
        let parent = u.deletingLastPathComponent()
        guard parent.lastPathComponent == "left" else { return nil }
        let right = parent.deletingLastPathComponent().appendingPathComponent("right")
        return fm.fileExists(atPath: right.path) ? right.appendingPathComponent(u.lastPathComponent) : nil
    }

    static func items(_ f: Folder) -> [WallImage] {
        let out = imagesWithin(f.url, deep: f.subfolders == true).map { u -> WallImage in
            let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let pair = pairURL(for: u)
            let s = size(of: u, modified: m)
            return WallImage(folder: f, name: u.lastPathComponent, modified: m, url: u, pairURL: pair,
                             w: pair != nil ? s.w * 2 : s.w, h: s.h)
        }
        saveSizes()
        return out
    }

    // One image by its path, wherever it lives: used for collections, which point at files.
    static func image(atPath p: String, known: [Folder]) -> WallImage? { Perf.measure("image(atPath:)") { imageNow(p, known) } }
    private static func imageNow(_ p: String, _ known: [Folder]) -> WallImage? {
        guard fm.fileExists(atPath: p) else { return nil }
        let u = URL(fileURLWithPath: p), parent = u.deletingLastPathComponent()
        let owner = known.first { p.hasPrefix($0.path + "/") } ?? Folder(name: parent.lastPathComponent, path: parent.path, use: .any)
        let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        let pair = pairURL(for: u)
        let s = size(of: u, modified: m)
        return WallImage(folder: owner, name: u.lastPathComponent, modified: m, url: u, pairURL: pair, w: pair != nil ? s.w * 2 : s.w, h: s.h)
    }

    // MARK: Image sizes — read once from each file's header and remembered, so a folder of
    // thousands is only slow the first time.

    private static var sizeIndex: [String: [Double]] = [:]      // path -> [modified, width, height]
    private static var sizesLoaded = false, sizesDirty = false
    private static let sizeLock = NSLock()
    // v2: sizes as seen, turned where the file says to turn it.
    private static var sizesURL: URL { support.appendingPathComponent("sizes-v2.json") }

    static func size(of url: URL, modified: Date) -> (w: Int, h: Int) {
        let stamp = modified.timeIntervalSince1970
        sizeLock.lock()
        loadSizes()
        if let e = sizeIndex[url.path], e.count == 3, e[0] == stamp { sizeLock.unlock(); return (Int(e[1]), Int(e[2])) }
        sizeLock.unlock()
        let s = pixelSize(url) ?? (0, 0)
        sizeLock.lock()
        sizeIndex[url.path] = [stamp, Double(s.w), Double(s.h)]
        sizesDirty = true
        sizeLock.unlock()
        return s
    }

    private static func loadSizes() {    // call with the lock held
        guard !sizesLoaded else { return }
        sizesLoaded = true
        if let d = try? Data(contentsOf: sizesURL), let idx = try? JSONDecoder().decode([String: [Double]].self, from: d) { sizeIndex = idx }
    }

    // Sizes and colours remembered for files that are gone, taken out. Off the main thread.
    static func pruneIndexes() {
        sizeLock.lock(); loadSizes(); let sizePaths = Array(sizeIndex.keys); sizeLock.unlock()
        let goneSizes = stale(sizePaths)
        if !goneSizes.isEmpty {
            sizeLock.lock(); goneSizes.forEach { sizeIndex[$0] = nil }; sizesDirty = true; sizeLock.unlock()
            saveSizes()
        }
        hueLock.lock(); loadHues(); let huePaths = Array(hueIndex.keys); hueLock.unlock()
        let goneHues = stale(huePaths)
        if !goneHues.isEmpty {
            hueLock.lock(); goneHues.forEach { hueIndex[$0] = nil }; huesDirty = true; hueLock.unlock()
            saveHues()
        }
        if !goneSizes.isEmpty || !goneHues.isEmpty { log("forgot \(goneSizes.count) sizes and \(goneHues.count) colours of files now gone") }
    }
    // Of these paths, the files that are gone: not those on a disk that isn't connected,
    // which come back when it is.
    static func stale(_ paths: [String], exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [String] {
        var disks: [String: Bool] = [:]
        return paths.filter { p in
            guard !exists(p) else { return false }
            guard p.hasPrefix("/Volumes/"), let name = p.dropFirst(9).split(separator: "/").first else { return true }
            let disk = "/Volumes/" + name
            if disks[disk] == nil { disks[disk] = exists(disk) }
            return disks[disk] == true
        }
    }

    // The most pixels any wallpaper needs on its longer side: the widest of the screens, or
    // of the screens spanned together, in every layout. What pictures from sources are made
    // to fit.
    static func largestScreenSide() -> Int {
        let sides = Layouts.all.flatMap { l in
            l.screens.map { max($0.pxW, $0.pxH) } + [l.spanPixels.map { max($0.w, $0.h) } ?? 0]
        }
        return max(sides.max() ?? 0, 2560)
    }

    // A downloaded or copied picture moved into place, made no bigger than `longest` pixels
    // on its longer side when given, in the same format. Smaller ones are moved as they are.
    static func place(_ src: URL, at dest: URL, longest: Int?) throws {
        if let longest, let s = pixelSize(src), max(s.w, s.h) > longest, shrink(src, to: dest, longest: longest) { return }
        try fm.moveItem(at: src, to: dest)
    }
    // Read at the smaller size, not decoded in full, then written once.
    static func shrink(_ src: URL, to dest: URL, longest: Int) -> Bool {
        guard let source = CGImageSourceCreateWithURL(src as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                                                       kCGImageSourceThumbnailMaxPixelSize: longest] as CFDictionary),
              let out = CGImageDestinationCreateWithURL(dest as CFURL, type, 1, nil) else { return false }
        CGImageDestinationAddImage(out, cg, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(out)
    }

    // The everyday name for an image's shape: "16:9", "32:9", or the ratio as a number.
    static func shapeName(w: Int, h: Int) -> String {
        guard w > 0, h > 0 else { return "" }
        let r = Double(w) / Double(h)
        let named: [(Double, String)] = [(32.0 / 9, "32:9"), (21.0 / 9, "21:9"), (2.39, "21:9"), (16.0 / 9, "16:9"), (16.0 / 10, "16:10"),
                                         (1.5, "3:2"), (4.0 / 3, "4:3"), (1.25, "5:4"), (1, "1:1"), (9.0 / 16, "9:16"), (10.0 / 16, "10:16"),
                                         (2.0 / 3, "2:3"), (0.75, "3:4")]
        return named.first { abs($0.0 / r - 1) < 0.025 }?.1 ?? String(format: "%.2f:1", r)
    }

    // MARK: Dominant colours — worked out once per image from a tiny copy, and remembered.

    private static var hueIndex: [String: [Double]] = [:]       // path -> [modified, bitmask of Hue]
    private static var huesLoaded = false, huesDirty = false
    private static let hueLock = NSLock()
    private static var huesURL: URL { support.appendingPathComponent("colours.json") }

    private static func loadHues() {     // call with the lock held
        guard !huesLoaded else { return }
        huesLoaded = true
        if let d = try? Data(contentsOf: huesURL), let idx = try? JSONDecoder().decode([String: [Double]].self, from: d) { hueIndex = idx }
    }

    // The colours an image is known to be made of, or nil if it hasn't been looked at yet.
    static func hues(of img: WallImage) -> Int? {
        hueLock.lock(); defer { hueLock.unlock() }
        loadHues()
        guard let e = hueIndex[img.url.path], e.count == 2, e[0] == img.modified.timeIntervalSince1970 else { return nil }
        return Int(e[1])
    }

    // Look at every image not yet known. Slow the first time through a big library, so it is
    // run in the background and reports how far it has got.
    static func indexHues(_ images: [WallImage], progress: (Int, Int) -> Void) {
        let todo = images.filter { hues(of: $0) == nil }
        guard !todo.isEmpty else { return }
        for (i, img) in todo.enumerated() {
            let mask = analyse(img.url)
            hueLock.lock()
            hueIndex[img.url.path] = [img.modified.timeIntervalSince1970, Double(mask)]
            huesDirty = true
            hueLock.unlock()
            if i % 25 == 24 || i == todo.count - 1 { progress(i + 1, todo.count) }
            if i % 200 == 199 { saveHues() }
        }
        saveHues()
    }

    private static func saveHues() {
        hueLock.lock()
        let dirty = huesDirty, copy = hueIndex
        huesDirty = false
        hueLock.unlock()
        if dirty, let d = try? JSONEncoder().encode(copy) { try? d.write(to: huesURL, options: .atomic) }
    }

    // Which colours make up an image: any hue covering a fair share of it, the strongest hue
    // even when most of the image is dark, and dark, light or grey when they dominate.
    private static func analyse(_ url: URL) -> Int {
        let n = 28
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let small = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                       kCGImageSourceThumbnailMaxPixelSize: 64] as CFDictionary),
              let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = { ctx.draw(small, in: CGRect(x: 0, y: 0, width: n, height: n)); return ctx.data }() else { return 0 }
        let px = data.assumingMemoryBound(to: UInt8.self)
        var counts = [Int](repeating: 0, count: Hue.allCases.count)
        for i in 0..<(n * n) {
            let r = Double(px[i * 4]) / 255, g = Double(px[i * 4 + 1]) / 255, b = Double(px[i * 4 + 2]) / 255
            let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
            let sat = mx == 0 ? 0 : d / mx
            let hue: Hue
            if mx < 0.16 { hue = .dark }
            else if sat < 0.16 { hue = mx > 0.82 ? .light : .grey }
            else {
                var h = d == 0 ? 0 : (mx == r ? (g - b) / d : (mx == g ? 2 + (b - r) / d : 4 + (r - g) / d)) * 60
                if h < 0 { h += 360 }
                switch h {
                case ..<15, 345...: hue = .red
                case ..<45: hue = .orange
                case ..<70: hue = .yellow
                case ..<165: hue = .green
                case ..<200: hue = .teal
                case ..<255: hue = .blue
                case ..<290: hue = .purple
                default: hue = .pink
                }
            }
            counts[hue.rawValue] += 1
        }
        let total = Double(n * n)
        var mask = 0
        let chromatic = Hue.allCases.filter(\.isChromatic)
        for h in chromatic where Double(counts[h.rawValue]) / total >= 0.15 { mask |= 1 << h.rawValue }
        if let top = chromatic.max(by: { counts[$0.rawValue] < counts[$1.rawValue] }), Double(counts[top.rawValue]) / total >= 0.06 {
            mask |= 1 << top.rawValue
        }
        for h in [Hue.dark, .light, .grey] where Double(counts[h.rawValue]) / total >= 0.4 { mask |= 1 << h.rawValue }
        // A soft, colourless image with no clear majority still gets its largest share, so
        // every image can be found under something.
        if mask == 0, let top = Hue.allCases.max(by: { counts[$0.rawValue] < counts[$1.rawValue] }) { mask = 1 << top.rawValue }
        return mask
    }

    static func saveSizes() {
        sizeLock.lock()
        let dirty = sizesDirty, copy = sizeIndex
        sizesDirty = false
        sizeLock.unlock()
        if dirty, let d = try? JSONEncoder().encode(copy) { try? d.write(to: sizesURL, options: .atomic) }
    }

    // Which image a wallpaper file belongs to: itself, the left half of its pair, or the
    // wide image a cut half was made from. Nil if it isn't in one of the user's folders.
    // Asked many times while drawing, so each answer is kept until folders or cut pieces change.
    private static var idCache: [String: String?] = [:]
    private static let idLock = NSLock()
    static func forgetImageIDs() { idLock.lock(); idCache = [:]; idLock.unlock() }

    static func imageID(forWallpaper first: String) -> String? { Perf.measure("imageID") { imageIDNow(first) } }
    private static func imageIDNow(_ first: String) -> String? {
        idLock.lock()
        if let known = idCache[first] { idLock.unlock(); return known }
        idLock.unlock()
        let id = findImageID(first)
        idLock.lock(); idCache[first] = id; idLock.unlock()
        return id
    }

    private static func findImageID(_ first: String) -> String? {
        var path = first
        // A cut piece, or an image cropped or stretched by hand, leads back to its original.
        let made = Settings.shared.splitSources
        for _ in 0..<3 { if let src = made[path] { path = src } else { break } }
        if made[path] == nil, path != first { return path }
        for f in Layouts.everyFolder() {
            let root = f.url.path + "/"
            guard path.hasPrefix(root) else { continue }
            // A right half leads to its left, which stands for the pair.
            let u = URL(fileURLWithPath: path), parent = u.deletingLastPathComponent()
            if isHalves(parent, "right", "left") {
                return parent.deletingLastPathComponent().appendingPathComponent("left/" + u.lastPathComponent).path
            }
            return path
        }
        return nil
    }

    // MARK: Adding folders

    // A first guess at what a folder is for, from the shape of its first few images.
    static func guessUse(_ url: URL) -> FolderUse {
        if fm.fileExists(atPath: url.appendingPathComponent("left").path),
           fm.fileExists(atPath: url.appendingPathComponent("right").path) { return .span }
        var ratios: [CGFloat] = []
        for u in imagesWithin(url, deep: false).prefix(5) {
            guard let s = pixelSize(u), s.h > 0 else { continue }
            ratios.append(CGFloat(s.w) / CGFloat(s.h))
        }
        guard !ratios.isEmpty else { return .any }
        let r = ratios.sorted()[ratios.count / 2]
        if r >= 3 { return .span }
        if r >= 1.7 { return .landscape }
        if r >= 1.45 { return .builtin }
        if r < 1 { return .portrait }
        return .any
    }

    // On first launch, pick up a ~/Pictures/Wallpapers laid out in the usual sub-folders,
    // so there is something to see. The user can change or remove any of it.
    static func firstRunFolders() -> [Folder] {
        let root = URL(fileURLWithPath: home + "/Pictures/Wallpapers")
        let subs = ((try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true && !$0.lastPathComponent.hasPrefix("_") && !["Online", "Photos"].contains($0.lastPathComponent) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var out: [Folder] = []
        for u in subs {
            let use = guessUse(u)
            if use != .span && imagesWithin(u, deep: false).isEmpty { continue }
            out.append(Folder(name: u.lastPathComponent, path: u.path, use: use))
        }
        if out.isEmpty, !images(in: root).isEmpty {
            out.append(Folder(name: "Wallpapers", path: root.path, use: guessUse(root)))
        }
        let order: [FolderUse] = [.span, .landscape, .builtin, .portrait, .any]
        return out.sorted { order.firstIndex(of: $0.use)! < order.firstIndex(of: $1.use)! }
    }

    // MARK: Spanning

    // The file to put on each spanning screen, keyed by the screen. The image is scaled to
    // cover the screens' combined area as they are arranged, and each screen gets the part
    // that falls on it — side by side, stacked, or anything else.
    static func pieces(_ img: WallImage, for members: [LayoutScreen]) -> [String: URL]? {
        guard members.count >= 2 else { return nil }
        let byX = members.sorted { $0.x < $1.x }
        // Ready-made halves are exactly right for two equal screens side by side.
        if let right = img.pairURL, members.count == 2,
           abs(byX[0].y - byX[1].y) < 1, byX[0].w == byX[1].w, byX[0].h == byX[1].h,
           abs(byX[0].x + byX[0].w - byX[1].x) < 1 {
            guard fm.fileExists(atPath: right.path) else { return nil }
            return [byX[0].key: img.url, byX[1].key: right]
        }
        let geometry = members.sorted { $0.key < $1.key }.map { "\($0.key):\($0.x),\($0.y),\($0.w),\($0.h)" }.joined(separator: ";")
        let base = hash(img.url.path + "|\(stamp(img))|" + geometry)
        let dir = caches.appendingPathComponent("split")
        var out: [String: URL] = [:]
        for m in members { out[m.key] = dir.appendingPathComponent(base + "-" + hash(m.key) + ".jpg") }

        if !out.values.allSatisfy({ fm.fileExists(atPath: $0.path) }) {
            renderLock.lock(); defer { renderLock.unlock() }
            let u = members.bounds
            // As many pixels as the screens have, no more: the image covers the area at the
            // sharpest screen's pixels per point.
            let wanted = members.map { Double($0.pxW) / max($0.w, 1) }.max() ?? 1
            let full = img.w > 0 && img.h > 0 ? min(Double(img.w) / u.width, Double(img.h) / u.height) : wanted
            guard let cg = whole(img, scale: wanted / full) else { return nil }
            let f = min(Double(cg.width) / u.width, Double(cg.height) / u.height)   // image pixels per point
            let ox = (Double(cg.width) - u.width * f) / 2, oy = (Double(cg.height) - u.height * f) / 2
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for m in members {
                let r = CGRect(x: ox + (m.x - u.minX) * f, y: oy + (m.y - u.minY) * f, width: m.w * f, height: m.h * f).integral
                guard let piece = cg.cropping(to: r), let file = out[m.key], write(piece, to: file) else { return nil }
            }
        }
        Settings.shared.noteMade(Array(out.values), from: img.url)
        touch(Array(out.values))
        return out
    }

    // The full image: the file itself, or ready-made halves put back together.
    // Adjustments chosen in the gallery, remembered per image and per shape of destination.
    static func adjustmentKey(_ img: WallImage, ratio: CGFloat) -> String { "\(img.id)|\(Int((ratio * 100).rounded()))" }

    // How an image was chosen to fit a target, if it was. Safe off the main thread.
    static func savedAdjustment(for img: WallImage, target t: FitTarget) -> Adjustment? {
        adjustLock.lock()
        if adjustCache == nil { adjustCache = UserDefaults.standard.dictionary(forKey: "adjustments") as? [String: [Double]] ?? [:] }
        let all = adjustCache ?? [:]
        adjustLock.unlock()
        return all[adjustmentKey(img, ratio: t.ratio)].flatMap(Adjustment.init(stored:))
    }
    private static var adjustCache: [String: [Double]]?
    private static let adjustLock = NSLock()
    // After the gallery saves a change of fit.
    static func adjustmentsChanged() { adjustLock.lock(); adjustCache = nil; adjustLock.unlock() }

    // How an image fits a target nobody has chosen for: filled, as macOS would, while that
    // keeps it sharp; the whole image with blurred edges when filling would mean enlarging it
    // a lot, as a 16:9 picture across two monitors side by side would.
    static func automatic(for img: WallImage, target t: FitTarget) -> Adjustment {
        guard img.w > 0, img.h > 0, t.w > 0, t.h > 0 else { return Adjustment() }
        let r = Double(t.w) / Double(t.h)
        let visible = min(Double(img.w), Double(img.h) * r)          // width of the part that covers it
        return Double(t.w) / visible > 1.5 ? Adjustment(mode: .blur) : Adjustment()
    }

    // Whether an image isn't the shape of a target, so is cropped hard or fitted another way,
    // or has been fitted by hand. Ready-made halves are made for the screens they span.
    static func isMadeToFit(_ img: WallImage, _ t: FitTarget) -> Bool {
        if savedAdjustment(for: img, target: t) != nil { return true }
        if automatic(for: img, target: t).mode != .fill { return true }
        guard img.pairURL == nil, img.w > 0, img.h > 0, t.w > 0, t.h > 0 else { return false }
        let mine = Double(img.w) / Double(img.h), theirs = Double(t.w) / Double(t.h)
        return min(mine / theirs, theirs / mine) < 0.95
    }

    static func effectiveAdjustment(for img: WallImage, target t: FitTarget) -> Adjustment {
        savedAdjustment(for: img, target: t) ?? automatic(for: img, target: t)
    }

    // How much an image is enlarged on a target, made to fit this way.
    static func enlargement(of img: WallImage, on t: FitTarget, _ a: Adjustment) -> Double {
        guard img.w > 0, img.h > 0, t.w > 0, t.h > 0 else { return 1 }
        let W = Double(img.w), H = Double(img.h), r = Double(t.w) / Double(t.h)
        switch a.mode {
        case .fill: return Double(t.w) / (min(W, H * r) / a.zoom)
        case .stretch: return max(Double(t.w) / W, Double(t.h) / H)
        case .blur, .colour: return min(Double(t.w) / W, Double(t.h) / H)
        case .tile: return W / H < r ? Double(t.h) / H : Double(t.w) / W
        }
    }

    // An image prepared for a target of another shape, the way its adjustment says: the part
    // under a frame of the target's shape, the whole image stretched to it, or the whole image
    // in the middle with blurred or coloured edges. The result is the target's shape, so it
    // can be set on a screen or cut across the spanning screens like any other.
    static func adjusted(_ img: WallImage, target t: FitTarget, _ a: Adjustment) -> URL? {
        let dir = caches.appendingPathComponent("adjusted")
        let key = "\(img.url.path)|\(stamp(img))|\(t.w)x\(t.h)|\(a.stored.map { String(Int(($0 * 1000).rounded())) }.joined(separator: ","))"
        let out = dir.appendingPathComponent(hash(key) + ".jpg")
        if !fm.fileExists(atPath: out.path) {
            guard t.w > 0, t.h > 0 else { return nil }
            renderLock.lock(); defer { renderLock.unlock() }
            // Read only as many pixels as the target needs, the way it is fitted.
            var scale = 1.0
            if img.w > 0, img.h > 0 {
                let W = Double(img.w), H = Double(img.h), r = Double(t.w) / Double(t.h)
                switch a.mode {
                case .fill: scale = Double(t.w) / (min(W, H * r) / max(a.zoom, 1))
                case .stretch: scale = max(Double(t.w) / W, Double(t.h) / H)
                case .blur, .colour: scale = Double(t.w) / (W / H < r ? H * r : W)
                case .tile: scale = W / H < r ? Double(t.h) / H : Double(t.w) / W
                }
            }
            guard let cg = whole(img, scale: scale) else { return nil }
            let W = Double(cg.width), H = Double(cg.height), r = Double(t.w) / Double(t.h)
            var result: CGImage?
            switch a.mode {
            case .stretch:
                let oh = max(1, Int((W / r).rounded()))
                if let ctx = canvas(cg.width, oh) {
                    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: oh))
                    result = ctx.makeImage()
                }
            case .fill:
                let fw = min(W, H * r) / a.zoom, fh = fw / r
                let p = min(max(a.position, 0), 1), c = min(max(a.cross, 0), 1)
                let wide = W / H > r        // room to move sideways; the other way only when zoomed
                let x = (W - fw) * (wide ? p : c), y = (H - fh) * (wide ? c : p)
                result = cg.cropping(to: CGRect(x: x, y: y, width: fw, height: fh).integral)
            case .blur, .colour:
                result = framed(cg, ratio: r, blur: a.mode == .blur)
            case .tile:
                result = tiled(cg, ratio: r)
            }
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            guard let result, write(result, to: out) else { return nil }
        }
        Settings.shared.noteMade([out], from: img.url)
        touch([out])
        return out
    }

    // When the image last changed: for ready-made halves, either half.
    private static func stamp(_ img: WallImage) -> String {
        var s = "\(Int(img.modified.timeIntervalSince1970))"
        if let r = img.pairURL, let d = try? fm.attributesOfItem(atPath: r.path)[.modificationDate] as? Date {
            s += "-\(Int(d.timeIntervalSince1970))"
        }
        return s
    }

    // MARK: Tidying the cache

    // Marks rendered files as used, so tidying keeps those in use and clears the rest.
    private static func touch(_ files: [URL]) {
        let now = Date()
        for f in files where f.path.hasPrefix(caches.path) {
            try? fm.setAttributes([.modificationDate: now], ofItemAtPath: f.path)
        }
    }

    // A file in the cache: how big, and when it was last used.
    struct CacheFile { let path: String; let bytes: Int; let used: Date; let maxAge: TimeInterval }

    // Which cache files go: those unused for longer than they're worth keeping, then the
    // least recently used until the rest fit the limit. Never one in `keep`.
    static func toRemove(_ files: [CacheFile], keep: Set<String>, limit: Int, now: Date = Date()) -> [CacheFile] {
        var out: [CacheFile] = [], rest: [CacheFile] = []
        for f in files where !keep.contains(f.path) {
            if now.timeIntervalSince(f.used) > f.maxAge { out.append(f) } else { rest.append(f) }
        }
        var total = files.filter { keep.contains($0.path) }.reduce(0) { $0 + $1.bytes } + rest.reduce(0) { $0 + $1.bytes }
        for f in rest.sorted(by: { $0.used < $1.used }) where total > limit {
            out.append(f); total -= f.bytes
        }
        return out
    }

    // Every file in the cache, with how long it is kept unused, as the Storage tab sets.
    // Each is marked used when read.
    static func cacheFiles() -> [CacheFile] {
        let plan = Settings.shared.storage, day: TimeInterval = 86400
        let ages = [("split", plan.renderDays * day), ("adjusted", plan.renderDays * day), ("thumbs", plan.thumbDays * day)]
        return ages.flatMap { sub, age -> [CacheFile] in
            let dir = caches.appendingPathComponent(sub)
            let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? []
            return files.map { f in
                let v = try? f.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                return CacheFile(path: f.path, bytes: v?.fileSize ?? 0, used: v?.contentModificationDate ?? .distantPast, maxAge: age)
            }
        }
    }
    static func cacheBytes() -> Int { cacheFiles().reduce(0) { $0 + $1.bytes } }
    // Everything in a folder and the folders inside it, as the Finder counts it.
    static func folderBytes(_ dir: URL) -> Int {
        guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        var total = 0
        for case let u as URL in e { total += (try? u.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0 }
        return total
    }

    // Done daily and at launch, off the main thread: the cache brought within its limit,
    // and anything else the app keeps that only grows trimmed. `keep` is what is on screen,
    // queued, or could be put back by Previous or by screens reconnecting. A limit of nothing
    // clears the cache, as Clear Cache does.
    static func tidyCaches(keep: Set<String>, limit: Int? = nil) {
        let gone = toRemove(cacheFiles(), keep: keep, limit: limit ?? Settings.shared.storage.cacheLimit)
        var bytes = 0
        for f in gone where (try? fm.removeItem(atPath: f.path)) != nil { bytes += f.bytes }
        Settings.shared.forgetMade { !fm.fileExists(atPath: $0) }
        if !gone.isEmpty { log("tidied the cache: \(gone.count) files, \(bytes / 1_000_000) MB") }
        guard limit == nil else { return }
        pruneIndexes()
        compactUsesIfLarge()
        Sources.tidySaved(keep: keep)
        // Left by earlier versions: an old cache moved in from before the sandbox, sizes as
        // first measured.
        try? fm.removeItem(at: URL(fileURLWithPath: NSHomeDirectory() + "/Library/Caches/com.giles.wallpapers"))
        try? fm.removeItem(at: support.appendingPathComponent("sizes.json"))
        UserDefaults.standard.set(Date(), forKey: "lastTidy")
    }
    // Once a day, from the hourly check.
    static var tidyDue: Bool {
        (UserDefaults.standard.object(forKey: "lastTidy") as? Date).map { Date().timeIntervalSince($0) > 23 * 3600 } ?? true
    }

    private static func canvas(_ w: Int, _ h: Int) -> CGContext? {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        ctx?.interpolationQuality = .high
        return ctx
    }

    // The whole image, untouched, in the middle of a canvas of the target's shape; the space
    // either side (or above and below) is a blurred, darkened copy of the image, or the
    // average colour of the edges it meets.
    // Copies of the whole image at its own shape, side by side for a wider target or one above
    // another for a taller one: one in the middle, the rest out to the edges, cropped there.
    private static func tiled(_ cg: CGImage, ratio r: Double) -> CGImage? {
        let W = Double(cg.width), H = Double(cg.height)
        let across = W / H < r
        let (cw, ch) = across ? (H * r, H) : (W, W / r)
        guard let ctx = canvas(Int(cw.rounded()), Int(ch.rounded())) else { return nil }
        let step = across ? W : H, first = ((across ? cw : ch) - step) / 2
        let k = Int((first / step).rounded(.up))
        for i in -k...max(k, 0) {
            let o = first + Double(i) * step
            ctx.draw(cg, in: across ? CGRect(x: o, y: 0, width: W, height: H) : CGRect(x: 0, y: o, width: W, height: H))
        }
        return ctx.makeImage()
    }

    // One at a time: each render can briefly take a few hundred MB, and several at once
    // could take gigabytes.
    private static let renderLock = NSRecursiveLock()
    // Shared, not made for every render, and keeping nothing between them.
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    private static func framed(_ cg: CGImage, ratio r: Double, blur: Bool) -> CGImage? {
        let W = Double(cg.width), H = Double(cg.height)
        let (cw, ch) = W / H < r ? (H * r, H) : (W, W / r)
        guard let ctx = canvas(Int(cw.rounded()), Int(ch.rounded())) else { return nil }
        let full = CGRect(x: 0, y: 0, width: cw, height: ch)
        let ci = CIImage(cgImage: cg), context = ciContext
        if blur {
            // Enlarged about its middle, so the backdrop is the centre of the picture. Made
            // small and drawn large: blurred this much, the difference doesn't show, and a
            // full-size blur of a wide picture takes most of a gigabyte.
            let k = min(1, 640 / max(cw, ch)), cover = max(cw / W, ch / H) * k
            let small = CGRect(x: 0, y: 0, width: (cw * k).rounded(.up), height: (ch * k).rounded(.up))
            let soft = ci.clampedToExtent()
                .transformed(by: CGAffineTransform(scaleX: cover, y: cover)
                    .concatenating(CGAffineTransform(translationX: (cw * k - W * cover) / 2, y: (ch * k - H * cover) / 2)))
                .applyingGaussianBlur(sigma: max(cw, ch) * k * 0.025 * max(cw / W, ch / H))
                .applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -1.2])
                .cropped(to: small)
            if let bg = context.createCGImage(soft, from: small) { ctx.draw(bg, in: full) }
        } else {
            // The average of the strips along the two sides the image meets the space at.
            let sideways = W / H < r
            let strip = sideways ? W * 0.04 : H * 0.04
            let parts = sideways ? [CGRect(x: 0, y: 0, width: strip, height: H), CGRect(x: W - strip, y: 0, width: strip, height: H)]
                                 : [CGRect(x: 0, y: 0, width: W, height: strip), CGRect(x: 0, y: H - strip, width: W, height: strip)]
            var sum = [CGFloat](repeating: 0, count: 3)
            for p in parts {
                var px = [UInt8](repeating: 0, count: 4)
                let avg = ci.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: p)])
                context.render(avg, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
                for i in 0..<3 { sum[i] += CGFloat(px[i]) / 255 / CGFloat(parts.count) }
            }
            ctx.setFillColor(CGColor(srgbRed: sum[0], green: sum[1], blue: sum[2], alpha: 1))
            ctx.fill(full)
        }
        ctx.draw(cg, in: CGRect(x: (cw - W) / 2, y: (ch - H) / 2, width: W, height: H))
        return ctx.makeImage()
    }

    // `scale` is the share of its full size wanted, never more than all of it: a 30,000-pixel
    // original for a 5K screen is read at 5K, not decoded whole.
    static func whole(_ img: WallImage, scale: Double = 1) -> CGImage? {
        let s = min(1, max(scale * 1.02, 0.01))     // a little over, so rounding never leaves it short
        // Turned the way it is meant to be seen.
        func load(_ u: URL) -> CGImage? {
            guard let src = CGImageSourceCreateWithURL(u as CFURL, nil), let size = pixelSize(u) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Int((Double(max(size.w, size.h)) * s).rounded(.up)),
            ] as CFDictionary)
        }
        guard let l = load(img.url) else { return nil }
        guard let ru = img.pairURL, let r = load(ru) else { return l }
        let h = max(l.height, r.height)
        guard let ctx = CGContext(data: nil, width: l.width + r.width, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return l }
        ctx.draw(l, in: CGRect(x: 0, y: 0, width: l.width, height: h))
        ctx.draw(r, in: CGRect(x: l.width, y: 0, width: r.width, height: h))
        return ctx.makeImage()
    }

    private static func write(_ cg: CGImage, to url: URL) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }

    // MARK: Usage counts — one line per wallpaper shown, kept on this Mac.

    static var usageURL: URL { support.appendingPathComponent("usage.tsv") }
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()

    private static var usesCache: [String: Int]?    // the file is read once, then kept in step

    // A folder found in a new place: everything saved about its images follows, in every
    // layout: collections and favourites, fit choices, queues, histories and play counts.
    // Returns how many saved details were carried over.
    @MainActor static func moveFolder(from old: String, to new: String) -> Int {
        func moved(_ p: String) -> String? { movedPath(p, from: old, to: new) }
        var n = Layouts.moveFolder(from: old, to: new, moved)
        let st = Settings.shared
        st.collections = st.collections.map { c in
            var c = c
            for i in c.entries.indices { if let m = moved(c.entries[i].path) { c.entries[i].path = m; n += 1 } }
            return c
        }
        st.favourites = st.favourites.map { e in
            var e = e
            if let m = moved(e.path) { e.path = m; n += 1 }
            return e
        }
        st.hidden = st.hidden.map { e in
            var e = e
            if let m = moved(e.path) { e.path = m; n += 1 }
            return e
        }
        st.splitSources = st.splitSources.mapValues { moved($0) ?? $0 }
        // Fit choices are kept by "path|shape".
        let saved = UserDefaults.standard.dictionary(forKey: "adjustments") as? [String: [Double]] ?? [:]
        var adjusted: [String: [Double]] = [:]
        for (k, v) in saved {
            let parts = k.split(separator: "|", maxSplits: 1).map(String.init)
            if parts.count == 2, let m = moved(parts[0]) { adjusted[m + "|" + parts[1]] = v; n += 1 } else { adjusted[k] = v }
        }
        UserDefaults.standard.set(adjusted, forKey: "adjustments")
        adjustmentsChanged()
        n += moveUses(moved)
        forgetImageIDs()
        log("folder moved: \(old) -> \(new), \(n) saved details carried over")
        return n
    }

    // Play counts follow images that have moved.
    private static func moveUses(_ moved: (String) -> String?) -> Int {
        usesLock.lock(); defer { usesLock.unlock() }
        guard let text = try? String(contentsOf: usageURL, encoding: .utf8) else { return 0 }
        var n = 0
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            var parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            if parts.count >= 2, let m = moved(parts[1]) { parts[1] = m; n += 1 }
            return parts.joined(separator: "\t")
        }
        if n > 0 { try? lines.joined(separator: "\n").write(to: usageURL, atomically: true, encoding: .utf8); usesCache = nil }
        return n
    }

    // The usage log is added to from the main thread while the daily tidy may be folding it.
    private static let usesLock = NSLock()

    static func recordUse(_ id: String, label: String) {
        usesLock.withLock { append("\(iso.string(from: Date()))\t\(id)\t\(label)\n", to: usageURL) }
        if usesCache != nil { usesCache?[id, default: 0] += 1 }
    }

    // A showing counted that never went up, as macOS refused it: taken back.
    static func unrecordUse(_ id: String) {
        usesLock.withLock { append("\(iso.string(from: Date()))\t\(id)\t\(failedLabel)\n", to: usageURL) }
        if usesCache != nil, let n = usesCache?[id], n > 0 { usesCache?[id] = n - 1 }
    }
    private static let failedLabel = "not shown"

    static func readUses() -> [String: Int] {
        if let c = usesCache { return c }
        let uses = countUses((try? String(contentsOf: usageURL, encoding: .utf8)) ?? "")
        usesCache = uses
        return uses
    }
    // How many times each image was shown, from the log's lines of date, image and label;
    // one marked not shown takes one back.
    static func countUses(_ text: String) -> [String: Int] {
        var uses: [String: Int] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count >= 2 else { continue }
            let id = String(parts[1])
            if parts.count >= 3, parts[2] == failedLabel { uses[id] = max(0, (uses[id] ?? 0) - 1) }
            else if parts.count >= 3, parts[2].hasPrefix(countLabel), let n = Int(parts[2].dropFirst(countLabel.count)) { uses[id, default: 0] += n }
            else { uses[id, default: 0] += 1 }
        }
        return uses
    }
    private static let countLabel = "count "

    // The log folded into one line per image still to be had, with how many times it was
    // shown, so it doesn't grow for ever.
    static func compactUses(_ text: String, keep: (String) -> Bool) -> String {
        countUses(text).filter { $0.value > 0 && keep($0.key) }.sorted { $0.key < $1.key }
            .map { "-\t\($0.key)\t\(countLabel)\($0.value)\n" }.joined()
    }
    private static func compactUsesIfLarge() {
        guard let size = (try? usageURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 1_000_000,
              let text = try? String(contentsOf: usageURL, encoding: .utf8) else { return }
        let gone = Set(stale(Array(countUses(text).keys)))
        let folded = compactUses(text) { !gone.contains($0) }
        // Anything added while folding is kept, after the folded lines.
        usesLock.withLock {
            let now = (try? String(contentsOf: usageURL, encoding: .utf8)) ?? text
            let since = now.hasPrefix(text) ? String(now.dropFirst(text.count)) : ""
            try? (folded + since).write(to: usageURL, atomically: true, encoding: .utf8)
        }
        DispatchQueue.main.async { usesCache = nil }
        log("folded the usage log, \(size / 1000) KB before")
    }

    // Where a path inside a folder that moved is now; nil if it wasn't inside it.
    static func movedPath(_ p: String, from old: String, to new: String) -> String? {
        p.hasPrefix(old + "/") ? new + p.dropFirst(old.count) : nil
    }

    // An image's size in pixels, read from its header without decoding it.
    // As it is seen: a phone photo stored on its side and marked to be turned is measured turned.
    static func pixelSize(_ url: URL) -> (w: Int, h: Int)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let turned = ((p[kCGImagePropertyOrientation] as? Int) ?? 1) >= 5      // 5 to 8 are a quarter turn
        return turned ? (h, w) : (w, h)
    }

    // MARK: Log

    static let logURL = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Logs/Wallpapers.log")
    private static let stamp: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f
    }()
    static func log(_ s: String) { append("\(stamp.string(from: Date())) \(s)\n", to: logURL) }
    // At launch: over 2 MB, the log starts again, the last one kept beside it.
    static func rotateLog() {
        guard let size = (try? logURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 2_000_000 else { return }
        let old = logURL.deletingPathExtension().appendingPathExtension("1.log")
        try? fm.removeItem(at: old)
        try? fm.moveItem(at: logURL, to: old)
    }

    private static func append(_ text: String, to url: URL) {
        guard let data = text.data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }
}
