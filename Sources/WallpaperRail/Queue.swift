import AppKit

// The queue: what a layout will show, in order, like Up Next in a music player. It is the
// whole truth about what plays. Playing a folder or collection replaces it; anything can be
// added to it from anywhere; when it runs out it goes round again.
enum Queue {
    static let everything = ShuffleSource(kind: "all", id: nil, name: "All Folders")
    static let nothing = ShuffleSource(kind: "none", id: nil, name: "Nothing")

    // In words, what the queue was made from.
    static func label(of l: Layout) -> String { l.source?.name ?? everything.name }

    static func canSpan(_ l: Layout) -> Bool { l.spanMembers.count >= 2 }

    // The images a folder, All Folders or a collection offers, narrowed by the filters that
    // were on when it was played, so what was shown is what plays, in name order, each
    // marked spanned or separate. From a collection that is as each was
    // added. From folders it follows how the screens are set: spanning screens take images
    // that fit the span, otherwise ones that fit a screen.
    // Reads folders, so keep it off the main thread; `known` is every folder, read beforehand
    // on the main thread, which owns the layouts.
    static func candidates(_ l: Layout, from src: ShuffleSource, known: [Folder]) -> [QueueItem] {
        let fm = FileManager.default, hidden = Settings.shared.hiddenIDs     // never played
        let lists = l.allCollections
        let members = src.collection.map { rule in
            rule == "inAny" || rule == "inNone" ? Set(lists.flatMap { $0.entries.map(\.path) })
                                                : Set(lists.first { $0.id.uuidString == rule }?.entries.map(\.path) ?? [])
        }
        func matches(_ img: WallImage) -> Bool {
            if let rule = src.collection, let members, members.contains(img.id) == (rule == "inNone") { return false }
            if let shape = src.shape, Library.shapeName(w: img.w, h: img.h) != shape { return false }
            if let size = src.size, let tier = SizeTier(rawValue: size), !tier.matches(img) { return false }
            if let hue = src.hue, (Library.hues(of: img) ?? 0) & (1 << hue) == 0 { return false }
            if let t = src.text, !img.name.localizedCaseInsensitiveContains(t) { return false }
            return true
        }
        if src.kind == "collection", let c = lists.first(where: { $0.id == src.id }) {
            return fitting(l, c.entries.filter { fm.fileExists(atPath: $0.path) && !hidden.contains($0.path) }, known: known, keep: matches)
        }
        guard src.kind == "all" || src.kind == "folder" else { return [] }
        let folders = src.kind == "folder" ? l.folders.filter { $0.id == src.id } : l.folders
        var seen = Set<String>()
        var images = folders.flatMap { Library.items($0) }.filter { !hidden.contains($0.id) && seen.insert($0.id).inserted && matches($0) }

        let span = canSpan(l) && l.isSpanning
        if src.fitOnly {
            if span, let t = l.spanTarget {
                images = images.filter { $0.fits(t) || Library.savedAdjustment(for: $0, target: t) != nil }
            } else {
                let targets = l.screens.map { l.target(for: $0) }
                images = images.filter { img in targets.contains { img.fits($0) || Library.savedAdjustment(for: img, target: $0) != nil } }
            }
        }
        return ordered(images.map { QueueItem(path: $0.id, span: span) }, random: false)
    }

    // Collections are shared by every layout, so each image is shown the way it suits these
    // screens: spanned if it was added spanned and fits the spanning screens, otherwise on one
    // screen if it fits one, otherwise spanned if that fits. One that suits neither waits for
    // a layout it does suit, unless none suit this one; then the closest in shape are used.
    static func fitting(_ l: Layout, _ entries: [CollectionEntry], known: [Folder], keep: (WallImage) -> Bool = { _ in true }) -> [QueueItem] {
        var out: [QueueItem] = [], images: [WallImage] = []
        for e in entries {
            guard let img = Library.image(atPath: e.path, known: known), keep(img) else { continue }
            images.append(img)
            if let span = way(img, in: l, preferSpan: e.span) { out.append(QueueItem(path: img.id, span: span)) }
        }
        return out.isEmpty ? closest(images, in: l) : out
    }

    // Where a queued image goes on these screens: true across the shared screens, false on
    // one of its own, nil nowhere, so it is passed over. It goes as it was queued whenever the
    // screens allow, whatever its shape, since that was chosen. Only when they don't, such as
    // a spanned image with no screens sharing, or a single one with every screen sharing, is
    // it moved to the other way, and then only if its shape crops sensibly there.
    static func place(_ item: QueueItem, _ img: WallImage, in l: Layout) -> Bool? {
        let spanning = canSpan(l) && l.isSpanning
        let alone = l.screens.filter { !(spanning && $0.inSpan) }     // screens with an image to themselves
        if item.span && spanning { return true }
        if !item.span && !alone.isEmpty { return false }
        func crops(_ t: FitTarget) -> Bool {
            guard img.w > 0, img.h > 0, t.w > 0, t.h > 0 else { return true }
            if Library.savedAdjustment(for: img, target: t) != nil { return true }
            let mine = Double(img.w) / Double(img.h), theirs = Double(t.w) / Double(t.h)
            return min(mine / theirs, theirs / mine) >= 0.6
        }
        if item.span { return alone.contains { crops(l.target(for: $0)) } ? false : nil }
        return spanning && l.spanTarget.map(crops) == true ? true : nil
    }

    // How an image suits a layout: true spanned, false on one screen, nil not at all.
    static func way(_ img: WallImage, in l: Layout, preferSpan: Bool = true) -> Bool? {
        let spanFits = canSpan(l) && l.isSpanning && l.spanTarget.map { suits(img, $0) } == true
        let singleFits = l.screens.contains { suits(img, l.target(for: $0)) }
        if spanFits && (preferSpan || !singleFits) { return true }
        if singleFits { return false }
        return nil
    }

    static func suits(_ img: WallImage, _ t: FitTarget) -> Bool {
        img.fits(t) || Library.savedAdjustment(for: img, target: t) != nil
    }

    // When nothing fits: the images nearest in shape to the spanning screens, or to the
    // largest screen, so the screens still get something sensible rather than whatever
    // macOS last had on them.
    static func closest(_ images: [WallImage], in l: Layout, count: Int = 20) -> [QueueItem] {
        let span = canSpan(l) && l.isSpanning ? l.spanTarget : nil
        guard let t = span ?? l.screens.map({ l.target(for: $0) }).max(by: { $0.w * $0.h < $1.w * $1.h }) else { return [] }
        func off(_ img: WallImage) -> Double {
            guard img.w > 0, img.h > 0 else { return .infinity }
            return abs(log((Double(img.w) / Double(img.h)) / Double(t.ratio)))
        }
        return images.filter { $0.w > 0 && $0.h > 0 }.sorted { off($0) < off($1) }.prefix(count)
            .map { QueueItem(path: $0.id, span: span != nil) }
    }

    // Random order, or by file name.
    static func ordered(_ items: [QueueItem], random: Bool) -> [QueueItem] {
        random ? items.shuffled() : items.sorted {
            ($0.path as NSString).lastPathComponent.localizedStandardCompare(($1.path as NSString).lastPathComponent) == .orderedAscending
        }
    }

    // One change's worth off the front: a spanned image for the spanning screens, or one
    // separate image for each screen there is to fill.
    static func take(_ q: inout [QueueItem], screens n: Int, spanning: Bool) -> (span: QueueItem?, singles: [QueueItem]) {
        guard let first = q.first else { return (nil, []) }
        if first.span && spanning { q.removeFirst(); return (first, []) }
        var singles: [QueueItem] = []
        var i = 0
        while singles.count < max(n, 1), i < q.count {
            if q[i].span && spanning { i += 1 } else { singles.append(q.remove(at: i)) }
        }
        return (nil, singles)
    }
}
