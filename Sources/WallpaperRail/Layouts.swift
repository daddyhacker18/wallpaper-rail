import AppKit

// One screen as a layout remembers it. Position and size are in points with y running down
// from the top-left of the arrangement, as macOS lays screens out — or as the user has
// dragged them in the Screens tab to match their desk.
struct LayoutScreen: Codable, Hashable, Identifiable {
    var key: String         // the display's own UUID, the same each time it is plugged in
    var name: String
    var pxW: Int
    var pxH: Int
    var x: Double
    var y: Double
    var w: Double
    var h: Double
    var builtin: Bool
    var folder: UUID?       // a folder this screen always draws from; nil = whichever fits
    var inSpan: Bool        // shares one image with the other spanning screens

    var id: String { key }
    var rect: CGRect { CGRect(x: x, y: y, width: w, height: h) }
    var kind: ScreenKind { builtin ? .builtin : (h > w ? .portrait : .landscape) }
}

// One image in a collection, and how it is shown: stretched across the spanning screens, or
// on a single screen. Its crop or stretch is remembered with the image, as everywhere else.
struct CollectionEntry: Codable, Hashable, Identifiable {
    var id = UUID()
    var path: String        // the image; its left half for ready-made halves
    var span: Bool
}

// A playlist put together by hand: a season, a subject. It can mix spanned and separate images,
// and a layout can shuffle from one instead of from its folders.
struct Collection: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var entries: [CollectionEntry] = []

    // Favourites is always there, at the top, and the same in every layout. It can't be
    // renamed or deleted.
    static let favouritesID = UUID(uuidString: "FA7E0000-0000-0000-0000-000000000000")!
    var isFavourites: Bool { id == Collection.favouritesID }
    // Hidden is always there too, last: images kept out of the gallery and never played.
    // It can't be renamed, deleted or played, and isn't among the collections to add to.
    static let hiddenID = UUID(uuidString: "41DDE000-0000-0000-0000-000000000000")!
    var isHidden: Bool { id == Collection.hiddenID }
    var isSystem: Bool { isFavourites || isHidden }
    static var hidden: Collection { Collection(id: hiddenID, name: "Hidden", entries: Settings.shared.hidden) }

    // Whether it has an image already: one from a source by the copy saved when it was added.
    func holds(_ id: String) -> Bool {
        entries.contains { $0.path == id } || (Sources.isDownloaded(id) && entries.contains { $0.path == Sources.savedCopy(of: id) })
    }
}

// What a layout is shuffling: every folder, one folder or one collection, optionally narrowed
// by the filters that were on when it was chosen. Kept as the recipe, not the list, so images
// added later that match join in.
struct ShuffleSource: Codable, Hashable {
    var kind: String            // "all", "folder" or "collection"
    var id: UUID?               // the folder or collection
    var name: String            // as shown: "Autumn", "All Folders · blue, 16:9"
    var fitOnly = true
    var collection: String?     // "inAny", "inNone", or a collection's id
    var shape: String?
    var size: String?
    var hue: Int?
    var text: String?           // the name search, as typed
}

// One image waiting its turn, and how it will be shown.
struct QueueItem: Codable, Hashable, Identifiable {
    var id = UUID()
    var path: String
    var span: Bool              // across the spanning screens, or on one screen
    var manual = false          // put here by hand, so it is kept when the queue is rebuilt
    var area: [String]? = nil   // aimed at the wallpaper on these screens; nil for whichever wallpaper is next
}

// A set of screens that were connected together, and how wallpapers behave on them. The app
// makes one the first time it sees a combination, and returns to it whenever those screens
// come back: a MacBook alone is one layout, the same MacBook at a two-monitor desk another.
struct Layout: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var signature: String   // which screens, regardless of arrangement
    var screens: [LayoutScreen]
    var folders: [Folder] = []   // the wallpaper folders used with these screens
    var spanFolder: UUID?        // the folder spanning images come from; nil = whichever holds wide images
    var collections: [Collection]? = nil    // from before collections were shared: read once, by Settings.collections
    var shuffleFrom: UUID? = nil     // from before the queue: a collection that was being shuffled
    var source: ShuffleSource? = nil // what is being shuffled; nil = every folder
    var queue: [QueueItem]? = nil    // what is coming up, in order
    var done: [QueueItem]? = nil     // from before Repeat: no longer used
    var showing: Int? = nil          // how many images at the head of the queue are on screen now
    var repeatQueue: Bool? = nil     // an image shown goes to the end of the queue instead of leaving it; on unless set
    var inOrder: Bool? = nil         // go through the source in order instead of at random
    var cursor: String? = nil        // the last image shown from the source, to carry on from in order
    var history: [[String: String]]? = nil   // what the screens showed before each change, for Previous
    var custom = false      // arrangement dragged by the user; otherwise it follows macOS
    var system: [String: CGPoint]? = nil    // where macOS last had each screen side by side, for Match System Settings
    var every = 0           // minutes between automatic changes, 0 = off
    var span = true         // use a spanning image on the spanning screens
    var arranged: Bool? = nil   // false for a new combination of screens until its Screens page is looked at
    var lastShown: [String: String]? = nil  // screen key -> the file it last showed, to put back when these screens return
    var changedAt: Date? = nil  // when the wallpapers last changed, by themselves or by hand, so the next is due from then

    // Favourites, then the rest; all of them shared by every layout.
    var allCollections: [Collection] {
        [Collection(id: Collection.favouritesID, name: "Favourites", entries: Settings.shared.favourites)] + Settings.shared.collections
    }

    var spanMembers: [LayoutScreen] { screens.filter(\.inSpan) }
    // The places a wallpaper goes: the spanning screens together, then each other screen.
    var areas: [[String]] {
        let spanning = isSpanning
        return (spanning ? [spanMembers.map(\.key)] : []) + screens.filter { !(spanning && $0.inSpan) }.map { [$0.key] }
    }
    var isSpanning: Bool { span && spanMembers.count >= 2 }

    // What an image has to fit: the spanning screens together, or one screen.
    var spanTarget: FitTarget? {
        spanPixels.map { FitTarget(w: $0.w, h: $0.h, spanning: true, name: "the \(spanMembers.count) spanning screens") }
    }
    func target(for s: LayoutScreen) -> FitTarget {
        FitTarget(w: s.pxW, h: s.pxH, spanning: false, name: s.name)
    }

    var spanUnion: CGRect? {
        let m = spanMembers
        guard m.count >= 2 else { return nil }
        return m.dropFirst().reduce(m[0].rect) { $0.union($1.rect) }
    }

    // The image size that fills the spanning screens without being enlarged.
    var spanPixels: (w: Int, h: Int)? {
        guard let u = spanUnion else { return nil }
        let scale = spanMembers.map { Double($0.pxW) / max($0.w, 1) }.max() ?? 1
        return (Int((u.width * scale).rounded()), Int((u.height * scale).rounded()))
    }
}

enum Layouts {
    private static var cached: Layout?
    private static var stored: [Layout]?    // decoded once; every write goes through `all`
    private static let d = UserDefaults.standard

    // The one source of truth for layouts. Read it fresh before changing anything.
    static var all: [Layout] {
        get {
            let list = stored ?? (d.data(forKey: "layouts").flatMap { try? JSONDecoder().decode([Layout].self, from: $0) } ?? [])
            stored = list
            return list.map(withSharedQueue)
        }
        set {
            // Folders come or go only now and then; most saves are a queue moving on.
            let folders = { (list: [Layout]) in Set(list.flatMap(\.folders)) }
            if stored.map(folders) != folders(newValue) { folderCache = nil; Library.forgetImageIDs() }
            stored = newValue
            // The queue is shared, so it is kept once, not copied into every layout.
            let saved = newValue.map { l -> Layout in var l = l; l.queue = nil; l.showing = nil; return l }
            d.set(try? JSONEncoder().encode(saved), forKey: "layouts")
        }
    }

    static func invalidate() { cached = nil }

    // A folder found in a new place: every layout's entry for it, and its images in their
    // queues and histories, follow. `moved` gives a path's new place, or nil for one outside
    // the folder. Returns how many images were moved.
    static func moveFolder(from old: String, to new: String, _ moved: (String) -> String?) -> Int {
        var n = 0
        func fix(_ p: inout String) { if let m = moved(p) { p = m; n += 1 } }
        func fix(_ q: inout [QueueItem]?) { for i in (q ?? []).indices { fix(&q![i].path) } }
        _ = all
        var list = stored ?? []
        for i in list.indices {
            if list[i].folders.contains(where: { $0.path == new }) {
                list[i].folders.removeAll { $0.path == old }        // already has it there
            }
            for j in list[i].folders.indices where list[i].folders[j].path == old {
                if list[i].folders[j].name == (old as NSString).lastPathComponent { list[i].folders[j].name = (new as NSString).lastPathComponent }
                list[i].folders[j].path = new
            }
            fix(&list[i].queue); fix(&list[i].done)
            if var c = list[i].cursor { fix(&c); list[i].cursor = c }
            list[i].history = list[i].history?.map { $0.mapValues { moved($0) ?? $0 } }
            list[i].lastShown = list[i].lastShown?.mapValues { moved($0) ?? $0 }
        }
        if sharedCache == nil { sharedCache = loadShared() }
        if var s = sharedCache {
            fix(&s.queue)
            if var c = s.cursor { fix(&c); s.cursor = c }
            sharedCache = s
            d.set(try? JSONEncoder().encode(s), forKey: "sharedQueue")
        }
        all = list
        invalidate()
        return n
    }

    // Said once in the gallery after a change of arrangement split a shared wallpaper.
    static var splitNote: String?

    // MARK: One queue for every layout

    // The queue is the same whichever screens are connected: what plays, in what order, and
    // how far it has got. Each layout keeps its own timing and history. (Layouts saved when
    // each had a queue of its own start from theirs until the first change.)
    private struct SharedQueue: Codable {
        var queue: [QueueItem]?
        var showing: Int?
        var source: ShuffleSource?
        var cursor: String?
        var inOrder: Bool?
        var repeatQueue: Bool?
    }
    private static var sharedCache: SharedQueue?

    // Saved while each layout had a queue of its own, the shared one is left over from before
    // and out of date: let go once, so each carries on from its own until the first change.
    private static func loadShared() -> SharedQueue? {
        if d.object(forKey: "sharesQueue") as? Bool == false {
            d.removeObject(forKey: "sharedQueue")
            d.set(true, forKey: "sharesQueue")
        }
        return d.data(forKey: "sharedQueue").flatMap { try? JSONDecoder().decode(SharedQueue.self, from: $0) }
    }

    private static func store(_ l: Layout) {
        let s = SharedQueue(queue: l.queue, showing: l.showing, source: l.source, cursor: l.cursor, inOrder: l.inOrder, repeatQueue: l.repeatQueue)
        sharedCache = s
        d.set(try? JSONEncoder().encode(s), forKey: "sharedQueue")
    }

    private static func withSharedQueue(_ l: Layout) -> Layout {
        if sharedCache == nil { sharedCache = loadShared() }
        guard let s = sharedCache else { return l }
        var l = l
        l.queue = s.queue; l.showing = s.showing; l.source = s.source
        l.cursor = s.cursor; l.inOrder = s.inOrder; l.repeatQueue = s.repeatQueue
        return l
    }

    // The layout made by the last screen change, and whether it spans: a span is redrawn across
    // its screens straight away; otherwise each screen keeps what it shows.
    static var justMade: (id: UUID, spans: Bool)?

    static func key(for id: CGDirectDisplayID) -> String {
        guard let u = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return "display-\(id)" }
        return CFUUIDCreateString(nil, u) as String
    }

    // The screens connected now, arranged as macOS has them.
    static func detect() -> [LayoutScreen] {
        let screens = NSScreen.screens
        let top = screens.map(\.frame.maxY).max() ?? 0
        let left = screens.map(\.frame.minX).min() ?? 0
        return screens.map { s in
            let id = Screens.displayID(s), f = s.frame
            return LayoutScreen(key: key(for: id), name: s.localizedName,
                                pxW: Int((f.width * s.backingScaleFactor).rounded()), pxH: Int((f.height * s.backingScaleFactor).rounded()),
                                x: f.minX - left, y: top - f.maxY, w: f.width, h: f.height,
                                builtin: CGDisplayIsBuiltin(id) != 0, folder: nil, inSpan: false)
        }
    }

    private static func defaultName(_ screens: [LayoutScreen]) -> String {
        var counts: [(String, Int)] = []
        for s in screens.sorted(by: { $0.x < $1.x }) {
            // "Built-in Retina Display" is a mouthful, and macOS numbers identical monitors
            // ("BenQ MA270S (2)"), which reads better as "BenQ MA270S × 2".
            let name = s.builtin ? "MacBook" : s.name.replacingOccurrences(of: #" \(\d+\)$"#, with: "", options: .regularExpression)
            if let i = counts.firstIndex(where: { $0.0 == name }) { counts[i].1 += 1 } else { counts.append((name, 1)) }
        }
        if counts.count == 1, counts[0].0 == "MacBook" { return "MacBook only" }
        return counts.map { $0.1 > 1 ? "\($0.0) × \($0.1)" : $0.0 }.joined(separator: " + ")
    }

    // Two or more landscape monitors span by default; anything else shows its own image.
    private static func defaultSpan(_ screens: inout [LayoutScreen]) {
        let land = screens.filter { $0.kind == .landscape }.count
        for i in screens.indices { screens[i].inSpan = land >= 2 && screens[i].kind == .landscape }
    }

    // The layout for the screens connected now: the saved one if this combination has been
    // seen before, otherwise a new one.
    static func current() -> Layout {
        if let c = cached { return withSharedQueue(c) }
        var found = detect()
        let sig = found.map(\.key).sorted().joined(separator: "+")
        var list = all
        if let r = reattach(found, in: list) {
            list = r.list
            all = list
            let kept = Set(list.map(\.id))
            chosen = Dictionary(chosen.filter { kept.contains($0.value) }.map { (renamed($0.key, r.ids), $0.value) }) { a, _ in a }
            renameShared(r.ids)
            Library.log("screens known before, given new IDs by macOS: \(found.filter { r.ids.values.contains($0.key) }.map(\.name).joined(separator: ", "))"
                        + (r.dropped.isEmpty ? "" : "; let go of \(r.dropped.joined(separator: ", ")), made for them meanwhile"))
        }
        // Of several layouts for these screens, the one chosen last.
        let mine = list.indices.filter { list[$0].signature == sig }
        if let i = mine.first(where: { list[$0].id == chosen[sig] }) ?? mine.first {
            var l = list[i]
            follow(found, in: &l)
            // Moved apart: screens sharing a wallpaper must still touch. The largest group
            // that does keeps sharing; the rest get wallpapers of their own.
            let members = l.screens.filter(\.inSpan).map(\.key)
            if members.count >= 2, !touching(members, in: l.screens) {
                let parts = pieces(members, in: l.screens).sorted { $0.count > $1.count }
                let keep = Set((parts.first?.count ?? 0) >= 2 ? parts[0] : [])
                for j in l.screens.indices { l.screens[j].inSpan = keep.contains(l.screens[j].key) }
                splitNote = "Screens no longer side by side, now separate wallpapers"
                Library.log("arrangement changed: shared wallpaper split")
            }
            if l != list[i] { list[i] = l; all = list }
            cached = l
            return l
        }
        // A new combination usually grows from one already known, such as a laptop opened
        // beside its two monitors. It carries on from the largest such: a screen added to a
        // span joins it, and the queue and timing carry over. Without a span to join, every
        // screen keeps its own image.
        let keys = Set(found.map(\.key))
        let parent = list.filter { p in !p.screens.isEmpty && p.screens.allSatisfy { keys.contains($0.key) } }
            .max { $0.screens.count < $1.screens.count }
        if let p = parent {
            for i in found.indices {
                let old = p.screens.first { $0.key == found[i].key }
                found[i].inSpan = p.isSpanning && (old?.inSpan ?? true)
                found[i].folder = old?.folder
            }
        } else if list.isEmpty {
            defaultSpan(&found)     // the very first layout
        }
        var l = Layout(name: defaultName(found), signature: sig, screens: found)
        l.folders = startingFolders(for: l, from: list)
        l.every = Settings.shared.lastEvery ?? 0       // keep shuffling at the pace already chosen
        l.arranged = list.isEmpty ? nil : false
        if let p = parent {
            l.span = p.span; l.every = p.every
            l.queue = p.queue; l.showing = p.showing; l.source = p.source
            l.repeatQueue = p.repeatQueue; l.inOrder = p.inOrder; l.cursor = p.cursor
            l.folders = p.folders
            justMade = (l.id, l.isSpanning)
        } else { justMade = (l.id, false) }
        list.append(l); all = list
        cached = l
        Library.log("new layout: \(l.name)")
        return l
    }

    // macOS knows a screen by an ID made from its maker, model and serial number. Monitors that
    // don't report a serial number of their own, as identical pairs often don't, can be given
    // new IDs, after sleep or on another port, and would look like screens never seen before.
    // Each such screen is matched to a known one of the same model and size that isn't
    // connected, but only when that makes a combination of screens seen before, so a monitor
    // that is new stays new. Returns old ID -> new, empty if nothing was recognised.
    static func newIDs(_ found: [LayoutScreen], among list: [Layout]) -> [String: String] {
        let known = Set(list.flatMap { $0.screens.map(\.key) })
        let unknown = found.filter { !known.contains($0.key) }
        guard !unknown.isEmpty else { return [:] }
        let here = Set(found.map(\.key))
        func model(_ s: LayoutScreen) -> String {
            let name = s.name.replacingOccurrences(of: #" \(\d+\)$"#, with: "", options: .regularExpression)
            return "\(name) \(s.builtin) \(min(s.pxW, s.pxH))x\(max(s.pxW, s.pxH))"
        }
        for l in list where l.screens.count == found.count {
            let missing = l.screens.filter { !here.contains($0.key) }
            // The rest of its screens are connected now, and only the unknown ones are left over.
            guard missing.count == unknown.count, l.screens.count - missing.count == found.count - unknown.count else { continue }
            var ids: [String: String] = [:]
            for m in Set(missing.map(model)) {
                var old = missing.filter { model($0) == m }, new = unknown.filter { model($0) == m }
                guard old.count == new.count else { ids = [:]; break }
                // Identical monitors can't be told apart: the one macOS numbers the same
                // ("BenQ MA270S (2)") first, then the rest from left to right.
                for o in old where new.filter({ $0.name == o.name }).count == 1 && old.filter({ $0.name == o.name }).count == 1 {
                    let n = new.first { $0.name == o.name }!
                    ids[o.key] = n.key
                    old.removeAll { $0.key == o.key }; new.removeAll { $0.key == n.key }
                }
                let order = { (a: LayoutScreen, b: LayoutScreen) in (a.x, a.y) < (b.x, b.y) }
                for (o, n) in zip(old.sorted(by: order), new.sorted(by: order)) { ids[o.key] = n.key }
            }
            if ids.count == missing.count { return ids }
        }
        return [:]
    }

    // The screens connected now, if they are ones known before under other IDs: every layout
    // with them under their new IDs. Versions before 0.2.1 made a new layout when macOS gave
    // known screens new IDs, so the screens may already have one: it is let go when an earlier
    // layout covers the same screens, and the earlier one, as set up before, is used again.
    //
    // The newest IDs are tried first: those first seen at the latest layout. Anything made from
    // then on can't have known the screens by their old IDs.
    static func reattach(_ found: [LayoutScreen], in list: [Layout]) -> (list: [Layout], ids: [String: String], dropped: [String])? {
        let first = Dictionary(found.map { k in (k.key, list.firstIndex { $0.screens.contains { $0.key == k.key } } ?? list.count) }) { a, _ in a }
        for t in Set(first.values).sorted(by: >) {
            let ids = newIDs(found, among: Array(list[..<t]))
            guard !ids.isEmpty else { continue }
            // A layout with a screen under both its IDs would have it twice.
            let new = Set(ids.values)
            if list.contains(where: { l in l.screens.contains { ids[$0.key] != nil } && l.screens.contains { new.contains($0.key) } }) { return nil }
            var out = list
            for i in out.indices { renameScreens(ids, in: &out[i]) }
            let before = Set(out[..<t].map(\.signature))
            let extra = out.indices.filter { $0 >= t && list[$0].screens.contains { new.contains($0.key) } && before.contains(out[$0].signature) }
            let dropped = extra.map { out[$0].name }
            for i in extra.reversed() { out.remove(at: i) }
            return (out, ids, dropped)
        }
        return nil
    }

    static func renamed(_ signature: String, _ ids: [String: String]) -> String {
        signature.split(separator: "+").map { ids[String($0)] ?? String($0) }.sorted().joined(separator: "+")
    }

    // A layout's screens, and everything it remembers about each, under their new IDs.
    static func renameScreens(_ ids: [String: String], in l: inout Layout) {
        func id(_ k: String) -> String { ids[k] ?? k }
        func keys<V>(_ d: [String: V]) -> [String: V] { Dictionary(d.map { (id($0.key), $0.value) }) { a, _ in a } }
        for i in l.screens.indices { l.screens[i].key = id(l.screens[i].key) }
        l.signature = renamed(l.signature, ids)
        l.system = l.system.map(keys)
        l.lastShown = l.lastShown.map(keys)
        l.history = l.history?.map(keys)
        l.queue = l.queue?.map { var q = $0; q.area = q.area?.map(id); return q }
    }

    // The queue's images aimed at particular screens, which is kept once for every layout.
    private static func renameShared(_ ids: [String: String]) {
        if sharedCache == nil { sharedCache = loadShared() }
        guard var s = sharedCache, s.queue?.contains(where: { $0.area != nil }) == true else { return }
        s.queue = s.queue?.map { var q = $0; q.area = q.area?.map { ids[$0] ?? $0 }; return q }
        sharedCache = s
        d.set(try? JSONEncoder().encode(s), forKey: "sharedQueue")
    }

    // Whether screens are arranged as someone could set them in System Settings: each touching
    // another along an edge. A window manager can move them to touch only at a corner while it
    // runs, as Defi does so a window slid partly off one screen doesn't show on the next. That
    // isn't the desk.
    static func isDesk(_ screens: [LayoutScreen]) -> Bool { touching(screens.map(\.key), in: screens) }

    // A saved layout brought up to date with the screens as macOS has them now. It follows
    // macOS unless the user has dragged the screens, or macOS has them corner to corner, when
    // the last side-by-side arrangement is kept: opening System Settings › Displays, where
    // such window managers put the screens back, is enough for it to be seen.
    static func follow(_ found: [LayoutScreen], in l: inout Layout) {
        var found = found
        let desk = isDesk(found)
        if desk { l.system = Dictionary(found.map { ($0.key, CGPoint(x: $0.x, y: $0.y)) }) { a, _ in a } }
        let resized = found.contains { f in
            l.screens.first { $0.key == f.key }.map { $0.w != f.w || $0.h != f.h } ?? true
        }
        if resized {
            // A screen was pivoted or changed resolution: positions and sizes from macOS
            // again, but which screens share a wallpaper stays as it was.
            for j in found.indices {
                let old = l.screens.first { $0.key == found[j].key }
                found[j].folder = old?.folder; found[j].inSpan = old?.inSpan ?? false
            }
            l.screens = found; l.custom = false
            return
        }
        let known = l.system.flatMap { s in found.allSatisfy { s[$0.key] != nil } ? s : nil }
        for j in found.indices {
            guard let old = l.screens.first(where: { $0.key == found[j].key }) else { continue }
            found[j].folder = old.folder; found[j].inSpan = old.inSpan
            if l.custom { found[j].x = old.x; found[j].y = old.y }
            else if !desk {
                let p = known?[found[j].key] ?? CGPoint(x: old.x, y: old.y)
                found[j].x = p.x; found[j].y = p.y
            }
        }
        l.screens = found
    }

    // Every folder the user has added to any layout, once each.
    static func everyFolder() -> [Folder] {
        if let f = folderCache { return f }
        var seen = Set<String>()
        let f = all.flatMap(\.folders).filter { seen.insert($0.path).inserted }
        folderCache = f
        return f
    }
    private static var folderCache: [Folder]?

    // A new layout starts with the folders already in use elsewhere, so plugging into a new
    // desk doesn't mean adding everything again; the gallery then shows the images in them
    // that fit these screens. The very first layout looks in ~/Pictures/Wallpapers.
    private static func startingFolders(for l: Layout, from list: [Layout]) -> [Folder] {
        var seen = Set<String>()
        var pool = list.flatMap(\.folders).filter { seen.insert($0.path).inserted }
        if pool.isEmpty { pool = Settings.shared.legacyFolders }
        if pool.isEmpty { pool = Library.firstRunFolders() }
        if !pool.contains(where: { $0.path == Library.systemWallpapers }) { pool.append(Library.systemFolder) }
        return pool.map { Folder(name: $0.name, path: $0.path, use: $0.use, auto: $0.auto, source: $0.source, subfolders: $0.subfolders) }
    }

    static func save(_ l: Layout) {
        store(l)
        var list = all
        if let i = list.firstIndex(where: { $0.id == l.id }) { list[i] = l } else { list.append(l) }
        all = list
        if cached?.id == l.id { cached = l }
    }

    static func updateCurrent(_ change: (inout Layout) -> Void) {
        var l = current()
        change(&l)
        save(l)
    }

    static func delete(_ id: UUID) {
        all = all.filter { $0.id != id }
        if cached?.id == id { cached = nil }
    }

    // MARK: Several layouts for the same screens

    // The same screens can be set up more than one way, spanned or each with its own wallpaper
    // say; the one in use is remembered for when they are connected again.
    private static var chosen: [String: UUID] {
        get { (d.dictionary(forKey: "chosenLayouts") as? [String: String] ?? [:]).compactMapValues(UUID.init) }
        set { d.set(newValue.mapValues(\.uuidString), forKey: "chosenLayouts") }
    }

    // Use this layout for its screens from now on.
    static func use(_ id: UUID) {
        guard let l = all.first(where: { $0.id == id }) else { return }
        chosen[l.signature] = id
        cached = nil
    }

    // A copy of a layout to set up another way, named apart from the others. Its history and
    // timing start afresh.
    static func copy(_ id: UUID) -> UUID? {
        guard var l = all.first(where: { $0.id == id }) else { return nil }
        // "Copy", not a number: names such as "BenQ × 2" already end in one.
        let names = Set(all.map(\.name))
        let base = l.name.replacingOccurrences(of: #" \(copy( \d+)?\)$"#, with: "", options: .regularExpression)
        var name = "\(base) (copy)", n = 2
        while names.contains(name) { name = "\(base) (copy \(n))"; n += 1 }
        l.id = UUID(); l.name = name
        l.history = nil; l.lastShown = nil; l.changedAt = nil
        save(l)
        return l.id
    }

    // Others for the same screens as this one.
    static func siblings(of l: Layout) -> [Layout] { all.filter { $0.signature == l.signature && $0.id != l.id } }

    // Where a dragged screen comes to rest: against the nearest edge of another screen, lined
    // up with it when it is close to being so — the way arranging displays works in macOS.
    static func snapped(_ moving: LayoutScreen, to p: CGPoint, among others: [LayoutScreen]) -> CGPoint {
        guard !others.isEmpty else { return .zero }
        let near = 0.12 * min(moving.w, moving.h)
        func along(_ v: Double, _ size: Double, _ lo: Double, _ hi: Double) -> Double {
            var out = min(max(v, lo - size + 1), hi - 1)        // keep at least touching
            // Barely overlapping is corner to corner, not beside: dropped past an end of the
            // other screen, it lines up with that end.
            if out + size - lo < near { out = lo }
            if hi - out < near { out = hi - size }
            if abs(out - lo) < near { out = lo }
            if abs(out + size - hi) < near { out = hi - size }
            if abs(out + size / 2 - (lo + hi) / 2) < near { out = (lo + hi) / 2 - size / 2 }
            return out
        }
        var candidates: [CGPoint] = []
        for o in others {
            let y = along(p.y, moving.h, o.y, o.y + o.h), x = along(p.x, moving.w, o.x, o.x + o.w)
            candidates.append(CGPoint(x: o.x + o.w, y: y))
            candidates.append(CGPoint(x: o.x - moving.w, y: y))
            candidates.append(CGPoint(x: x, y: o.y + o.h))
            candidates.append(CGPoint(x: x, y: o.y - moving.h))
        }
        func overlaps(_ c: CGPoint) -> Bool {
            let r = CGRect(x: c.x, y: c.y, width: moving.w, height: moving.h).insetBy(dx: 1, dy: 1)
            return others.contains { $0.rect.intersects(r) }
        }
        func distance(_ c: CGPoint) -> Double { hypot(c.x - p.x, c.y - p.y) }
        let free = candidates.filter { !overlaps($0) }
        return (free.isEmpty ? candidates : free).min { distance($0) < distance($1) } ?? p
    }

    // Whether screens make one connected piece, each touching another along an edge, so an
    // image spread over them has no gaps in it.
    static func touching(_ keys: [String], in screens: [LayoutScreen]) -> Bool {
        pieces(keys, in: screens).count <= 1
    }

    // Screens split into the groups that touch: a screen taken from the middle of three
    // leaves two pieces, one on each side.
    static func pieces(_ keys: [String], in screens: [LayoutScreen]) -> [[String]] {
        var left = screens.filter { keys.contains($0.key) }
        func meet(_ a: LayoutScreen, _ b: LayoutScreen) -> Bool {
            let side = (abs(a.x + a.w - b.x) < 2 || abs(b.x + b.w - a.x) < 2) && min(a.y + a.h, b.y + b.h) - max(a.y, b.y) > 1
            let end = (abs(a.y + a.h - b.y) < 2 || abs(b.y + b.h - a.y) < 2) && min(a.x + a.w, b.x + b.w) - max(a.x, b.x) > 1
            return side || end
        }
        var out: [[String]] = []
        while let first = left.first {
            var piece = [first], frontier = [first]
            left.removeFirst()
            while let s = frontier.popLast() {
                let near = left.filter { meet(s, $0) }
                left.removeAll { o in near.contains { $0.key == o.key } }
                piece += near; frontier += near
            }
            out.append(keys.filter { k in piece.contains { $0.key == k } })
        }
        return out
    }

    static func normalise(_ screens: inout [LayoutScreen]) {
        let minX = screens.map(\.x).min() ?? 0, minY = screens.map(\.y).min() ?? 0
        for i in screens.indices { screens[i].x -= minX; screens[i].y -= minY }
    }
}

// The area a set of screens covers, as they are arranged: what the drawings of them are scaled to.
extension Array where Element == LayoutScreen {
    var bounds: CGRect { dropFirst().reduce(first?.rect ?? .zero) { $0.union($1.rect) } }
}
