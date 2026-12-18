import AppKit

struct ScreenInfo: Identifiable, Hashable {
    let screen: NSScreen
    let id: CGDirectDisplayID
    let key: String         // matches LayoutScreen.key
    let name: String        // with (left)/(right) when two screens share a name
    let kind: ScreenKind
    var pixels: (w: Int, h: Int) {
        (Int(screen.frame.width * screen.backingScaleFactor), Int(screen.frame.height * screen.backingScaleFactor))
    }
}

enum Screens {
    static func displayID(_ s: NSScreen) -> CGDirectDisplayID {
        (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
    static func kind(_ s: NSScreen) -> ScreenKind {
        if CGDisplayIsBuiltin(displayID(s)) != 0 { return .builtin }
        return s.frame.height > s.frame.width ? .portrait : .landscape
    }
    // Every screen, left to right. Left and right always come from the frame, never the name.
    static func all() -> [ScreenInfo] {
        var groups: [String: [NSScreen]] = [:]
        for s in NSScreen.screens { groups[s.localizedName, default: []].append(s) }
        var out: [ScreenInfo] = []
        for (n, g) in groups {
            let sorted = g.sorted { $0.frame.minX < $1.frame.minX }
            for (i, s) in sorted.enumerated() {
                var label = n
                if sorted.count == 2 { label += i == 0 ? " (left)" : " (right)" }
                else if sorted.count > 2 { label += " (\(i + 1))" }
                let id = displayID(s)
                out.append(ScreenInfo(screen: s, id: id, key: Layouts.key(for: id), name: label, kind: kind(s)))
            }
        }
        return out.sorted { $0.screen.frame.minX < $1.screen.frame.minX }
    }

    // The screen under a point in a drawing of a layout: one drawn at `scale`, with the
    // layout's whole area `union` at its top-left.
    static func under(_ p: CGPoint, in l: Layout, union u: CGRect, scale: CGFloat) -> LayoutScreen? {
        let x = p.x / scale + u.minX, y = p.y / scale + u.minY
        return l.screens.first { $0.rect.contains(CGPoint(x: x, y: y)) }
            ?? l.screens.min { hypot($0.rect.midX - x, $0.rect.midY - y) < hypot($1.rect.midX - x, $1.rect.midY - y) }
    }

    // The folder the gallery opens on.
    static func fittingFolder(_ folders: [Folder], in layout: Layout) -> Folder? {
        if layout.isSpanning, let id = layout.spanFolder, let f = folders.first(where: { $0.id == id }) { return f }
        return folders.first
    }
}

// What a shuffle is going to do, worked out away from the main thread because it reads
// folders and may cut a wide image into pieces.
struct ShufflePlan {
    var files: [String: URL] = [:]                          // screen key -> the file to show
    var shown: [(id: String, label: String, log: String)] = []
    var problem: String?
    var used: [QueueItem] = []          // queue items shown by this change
    var skipped: Set<UUID> = []         // queue items whose files have gone
    var filled: [QueueItem]?            // a first queue, for a layout that has never had one
    var queue: [QueueItem] = []         // the queue afterwards: what is now showing at the head, then the rest
    var showing = 0                     // how many at the head are now showing
    var seen: Set<UUID> = []            // the items that were in the queue when this was worked out
    var advanced = true                 // false when putting back what was already showing
    var layoutID: UUID?                 // the layout it was worked out for
    var startQueue: [UUID] = []         // its queue then, and how many were showing, to tell
    var startShowing = 0                // whether it has been changed by hand since
}

enum Rotator {
    // macOS goes on reporting a screen's old wallpaper for a little while after a new one is
    // set, so what was set in the last few seconds is believed over what it says.
    private static var recent: [String: (url: URL, at: Date)] = [:]
    private static var showing: [String: (id: String, x: CGFloat)] = [:]     // screen key -> the image the app put there

    // What each screen shows now, as when the app starts.
    static func noteShowing() {
        for s in Screens.all() {
            if let p = current(on: s.screen)?.path, let id = Library.imageID(forWallpaper: p) { showing[s.key] = (id, s.screen.frame.minX) }
        }
    }

    // The images the app has on these screens, left to right, once each.
    static func showingNow(on keys: Set<String>) -> [String] {
        var seen = Set<String>()
        return showing.filter { keys.contains($0.key) }.sorted { $0.value.x < $1.value.x }
            .map(\.value.id).filter { seen.insert($0).inserted }
    }

    static func current(on s: NSScreen) -> URL? {
        let key = Layouts.key(for: Screens.displayID(s))
        if let r = recent[key], Date().timeIntervalSince(r.at) < 15 { return r.url }
        return NSWorkspace.shared.desktopImageURL(for: s)
    }

    private static let options: [NSWorkspace.DesktopImageOptionKey: Any] = [
        .imageScaling: NSNumber(value: NSImageScaling.scaleProportionallyUpOrDown.rawValue),
        .allowClipping: NSNumber(value: true),
    ]

    // Recorded at once, so the queue and the gallery move on straight away. Put on the screens
    // at once too, unless Next or Previous is being pressed over and over: then only once the
    // pressing stops, half a second after the last, so the pictures in between never flash up.
    // Never within a second of the last picture either, which macOS would quietly drop and
    // leave a spanned image with halves of two.
    static func setImage(_ url: URL, on s: NSScreen) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: url.path]) }
        let key = Layouts.key(for: Screens.displayID(s))
        recent[key] = (url, Date())
        if let id = Library.imageID(forWallpaper: url.path) { showing[key] = (id, s.frame.minX) }
        // Remembered with the layout, to put back when these screens come back together:
        // saved once for all the screens set together, not once per screen.
        if unsavedShown.isEmpty {
            DispatchQueue.main.async {
                let shown = unsavedShown
                unsavedShown = [:]
                Layouts.updateCurrent { l in
                    let mine = shown.filter { k, _ in l.screens.contains { $0.key == k } }
                    if !mine.isEmpty { l.lastShown = (l.lastShown ?? [:]).merging(mine) { $1 } }
                }
            }
        }
        unsavedShown[key] = url.path
        unsent[key] = (url, s)
        if goingSoon { return }                 // the other screens of this change, or one going up now
        let quiet = Date().timeIntervalSince(lastAsked) > 1
        lastAsked = Date()
        sendToken += 1
        let token = sendToken, gap = lastSent.addingTimeInterval(1).timeIntervalSinceNow
        goingSoon = quiet
        DispatchQueue.main.asyncAfter(deadline: .now() + (quiet ? max(0, gap) : max(0.5, gap))) {
            if token == sendToken { send() }
        }
    }
    private static var unsavedShown: [String: String] = [:]
    private static var unsent: [String: (url: URL, screen: NSScreen)] = [:]
    private static var lastSent = Date.distantPast
    private static var sendToken = 0
    private static var lastAsked = Date.distantPast
    private static var goingSoon = false

    private static func send() {
        let batch = unsent
        unsent = [:]
        goingSoon = false
        lastSent = Date()
        var failed: [String] = [], uncounted = Set<String>()
        for (key, p) in batch {
            do { try NSWorkspace.shared.setDesktopImageURL(p.url, for: p.screen, options: options) }
            catch {
                Library.log("FAILED \(p.screen.localizedName): \(p.url.path) — \(error.localizedDescription)")
                failed.append("Couldn’t set the wallpaper on \(p.screen.localizedName)")
                if let id = notShown(key, p.url, p.screen) { uncounted.insert(id) }
            }
        }
        uncounted.forEach(Library.unrecordUse)       // once each: a spanned picture counted once
        // Said where it is seen: put up a moment after the change that asked for it.
        if let first = failed.first { MainActor.assumeIsolated { AppDelegate.shared.report(first) } }
    }

    // It never went up: what was noted when it was asked for is taken back, so Undo, Previous
    // and putting back what these screens last showed go by what is really there, and the
    // showing isn't counted.
    private static func notShown(_ key: String, _ url: URL, _ screen: NSScreen) -> String? {
        if recent[key]?.url == url { recent[key] = nil }
        let id = Library.imageID(forWallpaper: url.path)
        if let id, showing[key]?.id == id { showing[key] = nil }
        let there = NSWorkspace.shared.desktopImageURL(for: screen)?.path
        Layouts.updateCurrent { l in
            guard l.lastShown?[key] == url.path else { return }
            l.lastShown?[key] = there
        }
        return id
    }

    // Whatever is waiting goes up now, as when quitting.
    static func flush() { if !unsent.isEmpty { send() } }

    // macOS keeps a wallpaper for each Space on each screen, and the app can only set the one
    // in front. So another Space, or the one macOS starts on after a restart, can show a
    // picture from weeks ago. Put back what this layout last showed on any screen showing
    // something else. Asks macOS directly, not `current`, which believes what was just set.
    @discardableResult
    static func putBackLastShown(_ why: String) -> Bool {
        guard let shown = Layouts.current().lastShown else { return false }
        var fixed: [String] = []
        for s in Screens.all() {
            guard let p = shown[s.key], FileManager.default.fileExists(atPath: p) else { continue }
            let url = URL(fileURLWithPath: p)
            if NSWorkspace.shared.desktopImageURL(for: s.screen)?.standardizedFileURL.path == url.standardizedFileURL.path { continue }
            guard (try? setImage(url, on: s.screen)) != nil else { continue }
            fixed.append(s.name)
        }
        if !fixed.isEmpty { Library.log("\(why): put back what \(fixed.joined(separator: ", ")) last showed") }
        return !fixed.isEmpty
    }

    // What these screens showed when they were last together, if every file is still there.
    static func lastShown(for l: Layout) -> [String: URL]? {
        guard let shown = l.lastShown, l.screens.allSatisfy({ shown[$0.key] != nil }) else { return nil }
        let files = shown.mapValues { URL(fileURLWithPath: $0) }
        return files.values.allSatisfy { FileManager.default.fileExists(atPath: $0.path) } ? files : nil
    }

    // What every screen is showing now, so a change can be undone.
    static func snapshot() -> [String: URL] {
        var out: [String: URL] = [:]
        for s in Screens.all() { out[s.key] = current(on: s.screen) }
        return out
    }

    static func restore(_ state: [String: URL]) {
        for s in Screens.all() { if let u = state[s.key] { try? setImage(u, on: s.screen) } }
    }

    // Work out the next change for a layout: the next round from its queue. A spanned image
    // goes across the spanning screens; otherwise each screen gets the next separate image.
    // Without `advance`, the images at the head are put back on screen instead of moving on.
    // `known` is every folder, read on the main thread, which owns the layouts.
    static func plan(for layout: Layout, connected: [(key: String, name: String)], known all: [Folder], advance: Bool = true) -> ShufflePlan {
        var plan = ShufflePlan()
        plan.advanced = advance
        plan.layoutID = layout.id
        plan.startQueue = (layout.queue ?? []).map(\.id)
        plan.startShowing = layout.showing ?? 0
        let known = layout.folders
        let random = !(layout.inOrder ?? false)
        var q = layout.queue ?? []
        if q.isEmpty, layout.source == nil {
            // Never set up: start with everything that suits these screens.
            q = Queue.ordered(Queue.candidates(layout, from: Queue.everything, known: all), random: random)
            if q.isEmpty {
                // Nothing fits these screens: the closest in shape, rather than leaving them as they are.
                var seen = Set<String>()
                let hidden = Settings.shared.hiddenIDs
                let images = known.flatMap { Library.items($0) }.filter { !hidden.contains($0.id) && seen.insert($0.id).inserted }
                q = Queue.ordered(Queue.closest(images, in: layout), random: random)
            }
            plan.filled = q
        }
        plan.seen = Set((layout.queue ?? []).map(\.id))
        // The images at the head are what is on screen now. Moving on, they go to the back of
        // the queue, or leave it if Repeat is off; the next ones come to the head and stay there.
        let outgoing = advance ? Array(q.prefix(min(layout.showing ?? 0, q.count))) : []
        q.removeFirst(outgoing.count)
        if layout.repeatQueue ?? true { q += outgoing }
        guard !q.isEmpty else {
            plan.problem = known.isEmpty && Settings.shared.collections.isEmpty
                ? "Add a folder to this layout first"
                : (outgoing.isEmpty ? "The queue is empty, press Play This on something"
                                    : "End of the queue, turn on Repeat to continue")
            plan.queue = outgoing; plan.showing = outgoing.count
            return plan
        }
        let canSpan = Queue.canSpan(layout) && layout.spanMembers.allSatisfy { m in connected.contains { $0.key == m.key } }

        func spanFiles(_ img: WallImage, _ target: FitTarget) -> [String: URL]? { Rotator.spanFiles(img, target, layout) }
        func singleFile(_ img: WallImage, _ target: FitTarget) -> URL? { Rotator.singleFile(img, target) }
        func show(_ img: WallImage, on s: (key: String, name: String), _ ls: LayoutScreen, note: String = "") -> Bool {
            guard let file = singleFile(img, layout.target(for: ls)) else { return false }
            plan.files[s.key] = file
            plan.shown.append((img.id, s.name, "\(s.name): \(img.name)\(note)"))
            return true
        }

        // Images that don't suit these screens keep their place in the queue and are passed
        // over; the rest are shown spanned or on one screen, whichever suits them here.
        var held: [(at: Int, item: QueueItem)] = []
        var suited: [QueueItem] = []
        var asQueued: [UUID: QueueItem] = [:]
        let connectedKeys = Set(connected.map(\.key))
        for (i, item) in q.enumerated() {
            asQueued[item.id] = item
            // Aimed at a wallpaper: kept for it while its screens are away.
            if let first = item.area?.first {
                if layout.areas.contains(where: { $0.contains(first) }) && connectedKeys.contains(first) { suited.append(item) } else { held.append((i, item)) }
                continue
            }
            guard let img = Library.image(atPath: item.path, known: all) else { suited.append(item); continue }
            // Moved to the other way for this round only; the queue keeps how it was added.
            if let span = Queue.place(item, img, in: layout) { suited.append(QueueItem(id: item.id, path: item.path, span: span, manual: item.manual)) }
            else { held.append((i, item)) }
        }
        if suited.isEmpty, held.contains(where: { $0.item.area == nil }) {
            // Nothing is the shape of these screens, such as photos for one screen when every
            // screen shares one wallpaper. Rather than leave the screens as they were, the queue
            // goes on as it is, each image made to fit: cropped, or given blurred edges.
            let alone = layout.screens.contains { !(canSpan && layout.isSpanning && $0.inSpan) }
            for h in held where h.item.area == nil {
                suited.append(QueueItem(id: h.item.id, path: h.item.path, span: !alone, manual: h.item.manual))
            }
            held.removeAll { $0.item.area == nil }
            Library.log("nothing in the queue is the shape of these screens: fitted to them anyway")
        }
        q = suited
        if q.isEmpty {
            plan.problem = "Nothing in the queue fits these screens"
            plan.queue = outgoing + held.map(\.item).filter { h in !outgoing.contains { $0.id == h.id } }; plan.showing = outgoing.count
            return plan
        }

        // One image for each wallpaper, taken from the queue in order: the shared wallpaper
        // takes the next spanned image, and each screen with a wallpaper of its own the next
        // single image, on the screen it suits best. What is passed over keeps its place for
        // the next change; a file that has gone leaves the queue.
        let spanning = canSpan && layout.isSpanning
        var spanFilled = !spanning
        var waiting = connected.filter { c in !(spanning && layout.spanMembers.contains { $0.key == c.key }) }

        // Down the queue in order, each image to the wallpaper it is for: one aimed at a
        // wallpaper only there, and only when its turn comes; the rest wherever they suit.
        var i = 0
        while i < q.count && (!spanFilled || !waiting.isEmpty) {
            let item = q[i]
            if let first = item.area?.first {
                guard let area = layout.areas.first(where: { $0.contains(first) }) else { i += 1; continue }
                let isSpan = spanning && area.count > 1
                if isSpan ? spanFilled : !waiting.contains(where: { $0.key == area[0] }) { i += 1; continue }   // that wallpaper has one already
                guard let img = Library.image(atPath: item.path, known: all) else {
                    plan.skipped.insert(item.id); q.remove(at: i); continue
                }
                if isSpan, let target = layout.spanTarget, let pieces = spanFiles(img, target) {
                    plan.files.merge(pieces) { $1 }
                    plan.shown.append((img.id, "span", "span (\(layout.spanMembers.count) screens), aimed: \(img.name)"))
                    spanFilled = true
                } else if !isSpan, let s = waiting.first(where: { $0.key == area[0] }), let ls = layout.screens.first(where: { $0.key == s.key }),
                          show(img, on: s, ls, note: ", aimed") {
                    waiting.removeAll { $0.key == s.key }
                } else { plan.skipped.insert(item.id); q.remove(at: i); continue }
                plan.used.append(item); q.remove(at: i)
                continue
            }
            // The next wallpaper still waiting takes it: the shared one if it was queued spanned
            // (or nothing else is waiting), otherwise a screen of its own, fitted to its shape.
            let toSpan = !spanFilled && layout.spanTarget != nil && (item.span || waiting.isEmpty)
            if toSpan, let target = layout.spanTarget {
                guard let img = Library.image(atPath: item.path, known: known), let pieces = spanFiles(img, target) else {
                    plan.skipped.insert(item.id); q.remove(at: i); continue
                }
                plan.files.merge(pieces) { $1 }
                plan.shown.append((img.id, "span", "span (\(layout.spanMembers.count) screens): \(img.name)"))
                plan.used.append(item); q.remove(at: i)
                spanFilled = true
            } else {
                guard !waiting.isEmpty else { i += 1; continue }
                guard let img = Library.image(atPath: item.path, known: known) else { plan.skipped.insert(item.id); q.remove(at: i); continue }
                let screens = waiting.compactMap { w in layout.screens.first { $0.key == w.key }.map { (w, $0) } }
                guard let (s, ls) = screens.first(where: { Queue.suits(img, layout.target(for: $0.1)) }) ?? screens.first,
                      show(img, on: s, ls) else { plan.skipped.insert(item.id); q.remove(at: i); continue }
                waiting.removeAll { $0.key == s.key }
                plan.used.append(item); q.remove(at: i)
            }
        }
        // A screen of its own still waiting takes the next image in the queue meant for any
        // wallpaper, even one queued as spanned, fitted to its shape.
        var j = 0
        while j < q.count, !waiting.isEmpty {
            let item = q[j]
            guard item.area == nil, let s = waiting.first, let ls = layout.screens.first(where: { $0.key == s.key }),
                  let img = Library.image(atPath: item.path, known: known) else { j += 1; continue }
            if show(img, on: s, ls) {
                waiting.removeFirst()
                plan.used.append(QueueItem(id: item.id, path: item.path, span: false, manual: item.manual))
                q.remove(at: j)
            } else { j += 1 }
        }
        // Only when the queue has nothing at all for it: something that fits.
        // Folders read only then, not on every change.
        if !plan.used.isEmpty, !waiting.isEmpty {
            let hidden = Settings.shared.hiddenIDs
            let images = known.flatMap { Library.items($0) }.filter { !hidden.contains($0.id) }
            for s in waiting {
                guard let ls = layout.screens.first(where: { $0.key == s.key }) else { continue }
                let fitting = images.filter { $0.fits(layout.target(for: ls)) }
                let img = fitting.randomElement() ?? Queue.closest(images, in: layout).randomElement().flatMap { item in images.first { $0.id == item.path } }
                if let img { _ = show(img, on: s, ls, note: " (nothing in the queue for it)") }
            }
        }
        Library.saveSizes()
        if plan.used.isEmpty {
            // Nothing new could be shown: leave what is on screen at the head.
            plan.problem = plan.problem ?? "The queue’s images can’t be found"
            let back = Set(outgoing.map(\.id))
            plan.queue = outgoing + q.filter { !back.contains($0.id) }; plan.showing = outgoing.count
        } else {
            plan.queue = plan.used + q; plan.showing = plan.used.count
        }
        plan.queue = plan.queue.map { asQueued[$0.id] ?? $0 }        // as they were added, not as shown this time
        for h in held where !plan.queue.contains(where: { $0.id == h.item.id }) {
            plan.queue.insert(h.item, at: min(max(h.at, plan.showing), plan.queue.count))
        }
        return plan
    }

    // The files for one image across the spanning screens, fitted the way chosen for it.
    static func spanFiles(_ img: WallImage, _ target: FitTarget, _ layout: Layout) -> [String: URL]? {
        var source = img
        let adj = Library.effectiveAdjustment(for: img, target: target)
        if adj != Adjustment() {
            guard let file = Library.adjusted(img, target: target, adj) else { return nil }
            source = WallImage(folder: img.folder, name: img.name, modified: img.modified, url: file, pairURL: nil)
        }
        return Library.pieces(source, for: layout.spanMembers)
    }

    // The file for one image on one screen. Ready-made halves are put back together first.
    static func singleFile(_ img: WallImage, _ target: FitTarget) -> URL? {
        let adj = Library.effectiveAdjustment(for: img, target: target)
        if adj != Adjustment() { return Library.adjusted(img, target: target, adj) }
        return img.pairURL == nil ? img.url : Library.adjusted(img, target: target, Adjustment())
    }

    // When the screens are grouped differently: what is showing now, put back on the new
    // wallpapers. One image across two screens split apart goes on each of them; two joined
    // together, the first spans them both. Calls back on the main thread with the files set.
    // `carrying` gives the images instead, as when what was showing moves to other screens.
    static func regroup(carrying: [String]? = nil, completion: @escaping ([String: URL]) -> Void) {
        let layout = Layouts.current(), known = Layouts.everyFolder()
        let screens = Screens.all().sorted { ($0.screen.frame.minX, -$0.screen.frame.maxY) < ($1.screen.frame.minX, -$1.screen.frame.maxY) }
        var seen = Set<String>(), paths: [String] = carrying ?? []
        if carrying == nil {
            for s in screens {
                guard let p = current(on: s.screen)?.path, let id = Library.imageID(forWallpaper: p), seen.insert(id).inserted else { continue }
                paths.append(id)
            }
        }
        // Nothing on screen that is in the folders: nothing to cut again, but still say so.
        guard !paths.isEmpty else { DispatchQueue.main.async { completion([:]) }; return }
        DispatchQueue.global(qos: .userInitiated).async {
            let images = paths.compactMap { Library.image(atPath: $0, known: known) }
            var files: [String: URL] = [:]
            var next = 0
            func take() -> WallImage? {
                guard !images.isEmpty else { return nil }
                defer { next += 1 }
                return images[next % images.count]
            }
            let spanning = layout.isSpanning
            if spanning, let t = layout.spanTarget, let img = take(), let pieces = spanFiles(img, t, layout) { files.merge(pieces) { $1 } }
            for s in layout.screens.sorted(by: { ($0.x, $0.y) < ($1.x, $1.y) }) where !(spanning && s.inSpan) {
                if let img = take(), let f = singleFile(img, layout.target(for: s)) { files[s.key] = f }
            }
            Library.saveSizes()
            DispatchQueue.main.async {
                for s in Screens.all() { if let u = files[s.key] { try? setImage(u, on: s.screen) } }
                syncHeadToScreen(justSet: files)
                Library.log("regrouped: \(images.map(\.name).joined(separator: ", "))")
                completion(files)
            }
        }
    }

    // Particular images on particular wallpapers: each given as the screens it covers and
    // the image, fitted the way chosen for it there. Calls back on the main thread.
    static func put(_ assignments: [([String], String)], completion: @escaping ([String: URL]) -> Void) {
        let layout = Layouts.current(), known = Layouts.everyFolder()
        DispatchQueue.global(qos: .userInitiated).async {
            var files: [String: URL] = [:]
            for (keys, id) in assignments {
                guard let img = Library.image(atPath: id, known: known) else { continue }
                if keys.count > 1, layout.isSpanning, let t = layout.spanTarget {
                    if let pieces = spanFiles(img, t, layout) { files.merge(pieces) { $1 } }
                } else if let s = layout.screens.first(where: { $0.key == keys[0] }), let f = singleFile(img, layout.target(for: s)) {
                    files[s.key] = f
                }
            }
            Library.saveSizes()
            DispatchQueue.main.async {
                for s in Screens.all() { if let u = files[s.key] { try? setImage(u, on: s.screen) } }
                syncHeadToScreen(adding: true, justSet: files)
                Library.log("rearranged: \(assignments.map { ($0.1 as NSString).lastPathComponent }.joined(separator: ", "))")
                completion(files)
            }
        }
    }

    // Put a plan on the screens. Main thread only. Nil when it no longer applies: the screens
    // changed while it was worked out, or the queue was changed by hand (cleared, reordered,
    // something shown), which wins.
    static func apply(_ plan: ShufflePlan) -> (problem: String?, applied: Bool) {
        let now = Layouts.current()
        let q = (now.queue ?? []).map(\.id)
        guard now.id == plan.layoutID, Array(q.prefix(plan.startQueue.count)) == plan.startQueue,
              (now.showing ?? 0) == plan.startShowing else {
            Library.log("change dropped: the screens or the queue changed while it was worked out")
            return (nil, false)
        }
        var problem = plan.problem
        // Remember what was showing, for Previous, and move the queue on. Anything added to
        // the end of the queue while this was being worked out is kept.
        let was = snapshot().mapValues(\.path)
        Layouts.updateCurrent { l in
            if !plan.files.isEmpty, plan.advanced {
                l.history = Array(((l.history ?? []) + [was]).suffix(25))
            }
            // Tried, even if nothing could be shown: the next try is a full interval away,
            // not straight after.
            if plan.advanced { l.changedAt = Date() }
            // The queue as worked out, then anything added to it in the meantime.
            l.queue = plan.queue + (l.queue ?? []).filter { !plan.seen.contains($0.id) }
            l.showing = plan.showing
            if plan.filled != nil, l.source == nil { l.source = Queue.everything }
            l.done = nil
        }
        for s in Screens.all() {
            guard let u = plan.files[s.key] else { continue }
            do { try setImage(u, on: s.screen) }
            catch {
                Library.log("FAILED \(s.name): \(u.path) — \(error.localizedDescription)")
                problem = "Couldn’t set the wallpaper on \(s.name)"
            }
        }
        for r in plan.shown { Library.log(r.log); Library.recordUse(r.id, label: r.label) }
        return (problem, true)
    }

    // Go back to what the screens showed before the last change. False if there is no history.
    static func previous() -> Bool {
        var state: [String: String]?
        Layouts.updateCurrent { l in
            guard var h = l.history, let last = h.popLast() else { return }
            state = last
            l.history = h
        }
        guard let state else { return false }
        let files = state.mapValues { URL(fileURLWithPath: $0) }
        restore(files)
        syncHeadToScreen(justSet: files)
        return true
    }

    // Put whatever is on screen at the head of the queue, if it is in the queue, so the
    // list always starts with what is showing.
    // With `adding`, an image on screen that isn't in the queue is put in, as when one has
    // just been set by hand; what was at the head steps to the back, or out with Repeat off.
    // `justSet` is what was put on each screen a moment ago: macOS goes on reporting the old
    // wallpaper for a little while after a new one is set, so it can't be asked.
    static func syncHeadToScreen(adding: Bool = false, justSet: [String: URL] = [:]) {
        var counts: [String: Int] = [:], order: [String] = []
        for s in Screens.all() {
            guard let p = (justSet[s.key] ?? current(on: s.screen))?.path, let id = Library.imageID(forWallpaper: p) else { continue }
            if counts[id] == nil { order.append(id) }
            counts[id, default: 0] += 1
        }
        Layouts.updateCurrent { l in
            var q = l.queue ?? []
            let was = Array(q.prefix(min(l.showing ?? 0, q.count)))
            var front: [QueueItem] = []
            for id in order {
                if let item = q.first(where: { $0.path == id }) { front.append(item) }
                else if adding { front.append(QueueItem(path: id, span: (counts[id] ?? 1) > 1, manual: true)) }
            }
            let now = Set(front.map(\.path))
            q.removeAll { now.contains($0.path) }
            // What was showing and no longer is goes to the back, or leaves.
            let stale = was.filter { !now.contains($0.path) }
            if !stale.isEmpty {
                let ids = Set(stale.map(\.id))
                q.removeAll { ids.contains($0.id) }
                if l.repeatQueue ?? true { q += stale }
            }
            l.queue = front + q
            l.showing = front.count
        }
    }

    // A fresh set on every connected screen, or with `advance` false the current set again.
    // Calls back on the main thread with an error message, or nil when all went well.
    // `applied` is false when it was dropped because things changed while it was worked out.
    static func change(advance: Bool = true, completion: @escaping (_ problem: String?, _ applied: Bool) -> Void) {
        let layout = Layouts.current(), known = Layouts.everyFolder()
        let connected = Screens.all().map { (key: $0.key, name: $0.name) }
        DispatchQueue.global(qos: .userInitiated).async {
            let plan = Rotator.plan(for: layout, connected: connected, known: known, advance: advance)
            DispatchQueue.main.async { let r = apply(plan); completion(r.problem, r.applied) }
        }
    }
}
