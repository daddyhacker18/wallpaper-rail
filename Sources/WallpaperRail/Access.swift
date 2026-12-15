import Foundation

// What the app may read outside its own folders. It runs sandboxed, as the App Store needs,
// where macOS lets it read the Pictures folder, macOS's own wallpapers, and only the folders
// and files the user picks or drops in. Those are remembered as bookmarks, so they can be
// read again after a restart.
enum Access {
    static let sandboxed = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil

    // Readable without asking: Pictures (an entitlement), macOS's wallpapers, the app's own.
    private static let free = [Library.home + "/Pictures/", Library.systemWallpapers + "/", NSHomeDirectory() + "/"]

    // Read off the main thread while folders load, so behind a lock.
    private static let lock = NSLock()
    private static var marks = UserDefaults.standard.dictionary(forKey: "access") as? [String: Data] ?? [:]
    private static var opened = Set<String>()       // remembered places readable now
    private static var refused = Set<String>()      // there, but not opened: to be allowed again

    static func allowed(_ path: String) -> Bool {
        guard sandboxed else { return true }
        if covers(free, path) { return true }
        lock.lock(); defer { lock.unlock() }
        guard let place = marks.keys.first(where: { covers([$0], path) }) else { return false }
        if opened.contains(place) { return true }
        if refused.contains(place) { return false }
        // Not there at launch, as on a disk connected since: opened now it is. One still not
        // there counts as allowed, to be shown missing rather than locked.
        guard FileManager.default.fileExists(atPath: place) else { return true }
        if open(place) { return true }
        refused.insert(place)
        return false
    }

    // Whether a path is one of these places or inside one: ~/Pictures covers
    // ~/Pictures/Wallpapers, not ~/Pictures2.
    static func covers(_ places: some Sequence<String>, _ path: String) -> Bool {
        let p = path + "/"
        return places.contains { p.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }
    }

    // On launch: open every remembered place again. One that can't be found is kept, as it
    // may be on a disk not connected yet.
    static func start() {
        guard sandboxed else { return }
        lock.lock(); defer { lock.unlock() }
        for path in Array(marks.keys) { _ = open(path) }
    }

    // A remembered place opened for reading; one that has moved is remembered at its new
    // path. Never asks to connect to a server or disk, which would hold up launch. With the
    // lock held.
    private static func open(_ path: String) -> Bool {
        guard let data = marks[path] else { return false }
        var stale = false
        guard let u = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI, .withoutMounting], bookmarkDataIsStale: &stale) else {
            Library.log("can’t open \(path) again, not found"); return false
        }
        _ = u.startAccessingSecurityScopedResource()
        opened.insert(u.path)
        if stale || u.path != path, let fresh = bookmark(u) {
            marks[path] = nil; marks[u.path] = fresh
            UserDefaults.standard.set(marks, forKey: "access")
        }
        return true
    }

    // Folders and files the user picked or dropped in, so they stay readable.
    static func remember(_ urls: [URL]) {
        guard sandboxed else { return }
        var added = false
        for u in urls where u.isFileURL && !allowed(u.path) {
            guard let data = bookmark(u) else { Library.log("couldn’t keep access to \(u.path)"); continue }
            _ = u.startAccessingSecurityScopedResource()
            lock.lock(); marks[u.path] = data; opened.insert(u.path); refused.remove(u.path); lock.unlock()
            added = true
        }
        if added { save() }
    }

    private static func bookmark(_ u: URL) -> Data? {
        try? u.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    private static func save() {
        lock.lock(); let m = marks; lock.unlock()
        UserDefaults.standard.set(m, forKey: "access")
    }
}
