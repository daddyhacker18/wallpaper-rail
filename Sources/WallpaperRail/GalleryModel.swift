import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

enum SortBy: String, CaseIterable, Identifiable {
    case newest = "Newest First", oldest = "Oldest First", name = "Name"
    case mostUsed = "Most Shown", leastUsed = "Least Shown", random = "Random"
    var id: String { rawValue }
}

// How an image is made to fit a shape it doesn't match.
// How an image is made to fit a wallpaper of another shape.
enum FitMode: Int, CaseIterable, Identifiable {
    case fill = 0       // cover it, cropping what doesn't fit
    case stretch = 1    // pull the whole image into the shape
    case blur = 2       // the whole image in the middle, the rest a blurred copy of it
    case colour = 3     // the whole image in the middle, the rest a colour from its edges
    case tile = 4       // copies of the whole image side by side, or one above another, cropped at the ends
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .fill: return "Fill"
        case .stretch: return "Stretch"
        case .blur: return "Blurred Edges"
        case .colour: return "Colour Edges"
        case .tile: return "Repeat"
        }
    }
    var symbol: String {
        switch self {
        case .fill: return "crop"
        case .stretch: return "arrow.left.and.right"
        case .blur: return "aqi.medium"
        case .colour: return "square.lefthalf.filled"
        case .tile: return "rectangle.split.3x1"
        }
    }
    var showsWhole: Bool { self == .blur || self == .colour }
}

struct Adjustment: Equatable {
    var mode = FitMode.fill
    var position = 0.5      // Fill: where the visible part sits along the image's longer way, 0 left or top, 1 right or bottom
    var zoom = 1.0          // Fill: 1 just covers the wallpaper; more crops in closer
    var cross = 0.5         // Fill, zoomed in: where it sits the other way
    var stretch: Bool { mode == .stretch }

    init(mode: FitMode = .fill, position: Double = 0.5, zoom: Double = 1, cross: Double = 0.5) {
        self.mode = mode; self.position = position; self.zoom = zoom; self.cross = cross
    }
    // As kept in settings: [position, mode, zoom, cross]. Older ones are [position, stretch].
    init?(stored v: [Double]) {
        guard v.count >= 2 else { return nil }
        self.init(mode: FitMode(rawValue: Int(v[1])) ?? .fill, position: v[0],
                  zoom: v.count > 2 ? max(v[2], 1) : 1, cross: v.count > 3 ? v[3] : 0.5)
    }
    var stored: [Double] { [position, Double(mode.rawValue), zoom, cross] }
}

// The summary shown on a thumbnail.
struct Quality {
    enum State { case good, soft, crop }
    var shape: String       // "16:9"
    var size: String        // "5K"
    var state: State
    var note: String        // the tooltip, in words
}

// Narrowing what a folder or collection shows, beyond the name filter.
enum CollectionFilter: Hashable { case any, inAny, inNone, inOne(UUID) }
struct Filters: Equatable {
    var collection = CollectionFilter.any
    var shape: String?
    var size: SizeTier?
    var hue: Hue?
    var isActive: Bool { self != Filters() }
}

// One filter as a pill in the search field. Typing a colour, shape, size or collection there
// offers it as a pill; the pills and the Filter view are the same filters.
enum FilterToken: Identifiable, Hashable {
    case fits, collection(CollectionFilter), shape(String), size(SizeTier), hue(Hue)
    var id: Self { self }
    var symbol: String {
        switch self {
        case .fits: return "rectangle.inset.filled"
        case .collection: return "square.stack"
        case .shape: return "aspectratio"
        case .size: return "arrow.up.left.and.arrow.down.right"
        case .hue: return "paintpalette"
        }
    }
}

// A message at the top of the window. Errors stay until dismissed; the rest fade.
struct Toast: Equatable {
    let id = UUID()
    var text: String
    var isError = false
    var canUndo = false
    static func == (a: Toast, b: Toast) -> Bool { a.id == b.id }
}

@MainActor
final class GalleryModel: ObservableObject {
    // What the window is showing: "screens", "all", a folder's id, or "c:" and a collection's.
    @Published var tab = "" {
        didSet {
            guard tab != oldValue else { return }
            Perf.begin("showing \(tab)")
            noteArranged()
            previewImage = nil; selection = []; anchor = nil
            selectMode = false
            recompute()
        }
    }
    @Published var sort: SortBy { didSet { Settings.shared.sort = sort.rawValue; shuffleOrder = [:]; recompute() } }
    @Published var filter = "" {
        didSet {
            // The field's clear button empties the pills as well as the text; only what fits
            // stays on, since taking that off is a choice of its own.
            if filter.isEmpty, !oldValue.isEmpty, let t = fitsDroppedAt, Date().timeIntervalSince(t) < 0.5 { restoreFits() }
            if filter.isEmpty, !oldValue.isEmpty { textClearedAt = Date() }
            // Typing only narrows what is already worked out and sorted.
            if !holdRecompute { Perf.measure("named") { showNamed() } }
        }
    }
    private var textClearedAt: Date?
    private var fitsDroppedAt: Date?
    private var holdRecompute = false
    @Published var filters = Filters() { didSet { if filters != oldValue { recompute() } } }
    @Published var browsing = false     // the Filter view: tiles of what is here, grouped by kind
    @Published private(set) var shapesPresent: [String] = []        // the shapes in what is showing, commonest first
    @Published private(set) var colourProgress: String?             // while dominant colours are being read

    @Published private(set) var layouts: [Layout] = []
    @Published private(set) var connectedLayout: UUID?
    @Published private(set) var layoutID: UUID?         // the layout on show
    @Published private(set) var folders: [Folder] = []  // its folders
    @Published private(set) var missing: Set<UUID> = [] // folders that can't be found on disk
    @Published private(set) var shown: [WallImage] = []
    @Published private(set) var counts: [String: Int] = [:]      // every image in each, found on disk
    @Published private(set) var badges: [String: Int] = [:]      // those each would show, fitted and filtered
    @Published private(set) var favourites: Set<String> = []   // the image ids in Favourites
    @Published private(set) var hidden: Set<String> = []       // the image ids in Hidden
    @Published private(set) var sources: [Source] = []
    @Published var editingSource: UUID?                         // the source whose settings are open
    @Published var choosingAlbum = false                        // picking a Photos album to add as a source
    @Published private(set) var uses: [String: Int] = [:]
    @Published private(set) var current: [String: [String]] = [:]   // image id -> screens showing it
    @Published private(set) var onScreen: [String: URL] = [:]       // screen key -> the file it is showing
    @Published private(set) var screens: [ScreenInfo] = []
    @Published private(set) var loading = false

    // In a collection each image goes where it suits best, so a new choice of image starts
    // from there rather than from the wallpaper picked for the last one.
    @Published var selection: Set<String> = [] {
        didSet {
            if inCollection, selection != oldValue { targetScreen = nil }
            if !selection.isEmpty, queueSelection != nil { queueSelection = nil }    // one thing selected at a time
            if selection != oldValue { Perf.begin("selecting"); draftSelection() }
            // Nothing chosen any more, and no adjustment waiting: the Preview shows the screens again.
            if selection.isEmpty, !oldValue.isEmpty, !draftChanged, pending != nil { pending = nil }
        }
    }
    // Select mode: a plain click ticks or unticks an image, so several can be gathered
    // without holding a key.
    @Published var selectMode = false { didSet { if !selectMode && oldValue { selection = []; anchor = nil } } }
    @Published private(set) var previewImage: WallImage?
    @Published var scrollTarget: String?
    @Published var selectedScreen: String?
    // The screens as they were before changes made on the Screens page that aren't on the
    // desktop yet: how they are arranged and which share a wallpaper.
    @Published private(set) var screensBefore: Layout?
    @Published var toast: Toast?
    @Published var showWelcome = false
    @Published var searchFocused = false
    // Requests the window answers with a sheet or alert.
    @Published var namingCollection = false
    @Published var renamingCollection: UUID?
    @Published var deletingCollection: UUID?
    var pendingForNewCollection: [WallImage] = []
    @Published var showStrip: Bool { didSet { UserDefaults.standard.set(showStrip, forKey: "showStrip") } }
    @Published var queueWidth: CGFloat = 329      // Up Next's width, so its player sits centred above it
    @Published var showQueue: Bool { didSet { UserDefaults.standard.set(showQueue, forKey: "showQueue") } }   // the Up Next panel
    @Published var targetScreen: String? { didSet { if targetScreen != oldValue { recompute() } } }   // the wallpaper picked in the strip: a screen, or one of those sharing
    @Published var fitOnly: Bool { didSet { UserDefaults.standard.set(fitOnly, forKey: "fitOnly"); recompute() } }
    // Hidden images among the rest, marked as such. Off each time the app opens.
    @Published var showHidden = false { didSet { if showHidden != oldValue { recompute() } } }
    @Published private(set) var fitCount = 0
    // How big the thumbnails are, and so how many fit across. Changed with the slider, by
    // pinching, with ⌘ and the scroll wheel, or ⌘+ and ⌘−.
    @Published var thumbWidth: CGFloat { didSet { UserDefaults.standard.set(Double(thumbWidth), forKey: "thumbWidth") } }
    static let thumbRange: ClosedRange<CGFloat> = 110...620
    // How each image is made to fit a shape it doesn't match, remembered per image and shape.
    @Published private(set) var adjustments: [String: [Double]] = [:]

    var gridWidth: CGFloat = 1000
    private var all: [String: [WallImage]] = [:]
    private var baseList: [WallImage] = []      // what the tab holds once "only what fits" is applied, before filters
    private var collectionImages: [String: [WallImage]] = [:]   // by tab, "c:<id>"
    private var shuffleOrder: [String: Int] = [:]
    private var anchor: String?
    private var undoState: [String: URL] = [:]
    private var stream: FSEventStreamRef?
    private var watchDebounce: DispatchWorkItem?
    private var loadToken = 0

    init() {
        sort = SortBy(rawValue: Settings.shared.sort ?? "") ?? .newest
        showStrip = UserDefaults.standard.object(forKey: "showStrip") as? Bool ?? true
        showQueue = UserDefaults.standard.object(forKey: "showQueue") as? Bool ?? true
        fitOnly = UserDefaults.standard.object(forKey: "fitOnly") as? Bool ?? true
        thumbWidth = CGFloat(UserDefaults.standard.object(forKey: "thumbWidth") as? Double ?? 240)
        adjustments = UserDefaults.standard.dictionary(forKey: "adjustments") as? [String: [Double]] ?? [:]
        sourcesObserver = NotificationCenter.default.addObserver(forName: Sources.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sourcesChanged() }
        }
    }
    private var sourcesObserver: NSObjectProtocol?
    deinit { if let o = sourcesObserver { NotificationCenter.default.removeObserver(o) } }

    var layout: Layout? { Perf.measure("layout") { layouts.first { $0.id == layoutID } } }
    var layoutIsConnected: Bool { layoutID != nil && layoutID == connectedLayout }
    var currentFolder: Folder? { folders.first { $0.id.uuidString == tab } }
    var fittingTab: String {
        guard let l = layout else { return "screens" }
        return Screens.fittingFolder(l.folders, in: l)?.id.uuidString ?? "screens"
    }
    var title: String {
        if tab == "screens" { return "Layouts" }
        if tab == "all" { return "All Folders" }
        if let s = offSource { return s.name }
        if let c = currentCollection { return c.name }
        return currentFolder?.name ?? "Wallpaper Rail"
    }
    var subtitle: String {
        if tab == "screens" { return layout?.name ?? "" }
        let total = counts[tab] ?? 0
        let what = total == 1 ? "image" : "images"
        if fitOnly, fitCount < total { return "\(shown.count) of \(total) \(what), those that fit \(inCollection ? "these screens" : targetName)" }
        return shown.count == total ? "\(total) \(what)" : "\(shown.count) of \(total) \(what)"
    }

    // The line at the foot of the window: the selected image's details, or how many are showing.
    func timesShown(_ img: WallImage) -> String {
        let n = uses[img.id] ?? 0
        return n == 0 ? "Never shown" : (n == 1 ? "Shown once" : "Shown \(n) times")
    }
    var statusText: String {
        if selection.count > 1 { return "\(selection.count) of \(shown.count) selected" }
        if let img = stripImage ?? selectedQueueImage {
            let q = quality(of: img)
            var parts = [img.name]
            if img.w > 0 { parts.append("\(img.w) × \(img.h)"); parts.append(q.shape) }
            if !q.note.isEmpty { parts.append(q.note) }
            parts.append(timesShown(img))
            if let on = current[img.id] { parts.append("On " + on.joined(separator: ", ")) }
            if let c = Sources.credit(for: img) { parts.append("\(c.credit) · \(c.licence)") }
            return parts.joined(separator: "   ·   ")
        }
        let total = counts[tab] ?? 0
        var text = shown.count == total ? (total == 1 ? "1 image" : "\(total) images") : "\(shown.count) of \(total) images"
        if fitOnly, fitCount < total {
            text += "   ·   \(total - fitCount) left out because they don’t fit \(inCollection ? "these screens" : targetName)"
        }
        return text
    }

    // MARK: Loading

    // Bring everything in line with what is stored and what is connected.
    func reload() {
        let stay = tab == "screens"        // the Layouts page stays open whichever layout is shown
        Layouts.invalidate()
        let now = Layouts.current()
        layouts = Layouts.all
        if pending != nil, connectedLayout != now.id { pending = nil; refitted = [] }      // a draft for screens no longer here
        if let b = screensBefore, b.id != now.id { screensBefore = nil }                  // likewise unapplied Layouts page changes
        if let was = connectedLayout, was != now.id {
            // The Screens page stays open for the new screens; anything else starts afresh.
            layoutID = now.id; selectedScreen = nil; tab = stay ? "screens" : ""
            if !switching { say("Now showing “\(now.name)”, the layout for the screens just connected") }
        }
        switching = false
        connectedLayout = now.id
        if layoutID == nil || !layouts.contains(where: { $0.id == layoutID }) { layoutID = now.id; tab = stay ? "screens" : "" }
        folders = layout?.folders ?? []
        uses = Library.readUses()
        favourites = Set(Settings.shared.favourites.map(\.path))
        hidden = Settings.shared.hiddenIDs
        sources = Sources.all
        refreshCurrent()
        if selectedScreen == nil || !(layout?.screens.contains { $0.key == selectedScreen } ?? false) {
            selectedScreen = layout?.screens.first?.key
        }
        validateTab()
        noteArranged()
        loadItems()
        resolveQueue()
    }

    // A new set of screens counts as arranged once its Layouts page has been looked at.
    private func noteArranged() {
        if tab == "screens", layout?.arranged == false { updateLayout { $0.arranged = true } }
    }

    // After something outside the window changed a layout (the menu bar, a timer).
    func syncLayouts() {
        layouts = Layouts.all
        folders = layout?.folders ?? []
    }

    private func validateTab() {
        let ok = tab == "screens" || currentFolder != nil || offSource != nil || currentCollection != nil
            || (tab == "all" && folders.count > 1)
        if !ok { tab = fittingTab }
    }

    // Read the folders away from the main thread; a big library takes a moment.
    private func loadItems() {
        looked = [:]
        let fs = folders, known = Layouts.everyFolder()
        let lists = listedCollections
        loadToken += 1
        let token = loadToken
        if all.isEmpty { loading = true }
        Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var dict: [String: [WallImage]] = [:]
            var gone = Set<UUID>()
            for f in fs {
                if !f.exists || !Access.allowed(f.path) { gone.insert(f.id) }
                dict[f.id.uuidString] = Library.items(f)
            }
            var inCollections: [String: [WallImage]] = [:]
            for c in lists {
                inCollections["c:" + c.id.uuidString] = c.entries.compactMap { Library.image(atPath: $0.path, known: known) }
            }
            Library.saveSizes()
            let found = inCollections
            let result = (dict, gone)
            await MainActor.run {
                guard token == self.loadToken else { return }
                (self.all, self.missing) = (result.0, result.1)
                self.collectionImages = found
                self.loading = false
                self.validateTab()
                self.recompute()
                self.watch()
                self.readColours()
            }
        }
    }

    // Work out the dominant colours of images not yet looked at, quietly in the background.
    private var readingColours = false
    private var hueRecomputed = Date.distantPast
    private func readColours() {
        guard !readingColours else { return }
        var seen = Set<String>()
        let images = (all.values.flatMap { $0 } + collectionImages.values.flatMap { $0 }).filter { seen.insert($0.id).inserted }
        guard !images.isEmpty else { return }
        readingColours = true
        Task.detached(priority: .utility) {
            Library.indexHues(images) { done, total in
                Task { @MainActor in
                    self.colourProgress = done < total ? "Reading colours, \(done) of \(total)" : nil
                    // Every image is gone through again each time, so at most once a second.
                    if self.filters.hue != nil, Date().timeIntervalSince(self.hueRecomputed) > 1 {
                        self.hueRecomputed = Date()
                        self.recompute()
                    }
                }
            }
            await MainActor.run {
                self.readingColours = false
                self.colourProgress = nil
                if self.filters.hue != nil { self.recompute() }
            }
        }
    }

    // MARK: Filters

    enum Facet { case collection, shape, size, hue }

    // One tile in the Filter view: a kind of image found here, with a few examples.
    struct FacetTile: Identifiable {
        let id: String
        let title: String
        let hue: Hue?
        let count: Int
        let samples: [WallImage]
        let active: Bool
        let choose: () -> Void
    }

    private var collectionMembers: [UUID: Set<String>] {
        Dictionary(uniqueKeysWithValues: collections.map { ($0.id, Set($0.entries.map(\.path))) })
    }

    // Whether an image gets through the filters, optionally ignoring one kind.
    private func passes(_ img: WallImage, except: Facet?, members: [UUID: Set<String>]) -> Bool {
        if except != .collection {
            switch filters.collection {
            case .any: break
            case .inAny: if !members.values.contains(where: { $0.contains(img.id) }) { return false }
            case .inNone: if members.values.contains(where: { $0.contains(img.id) }) { return false }
            case .inOne(let id): if !(members[id]?.contains(img.id) ?? false) { return false }
            }
        }
        if except != .shape, let shape = filters.shape, Library.shapeName(w: img.w, h: img.h) != shape { return false }
        if except != .size, let size = filters.size, !size.matches(img) { return false }
        if except != .hue, let hue = filters.hue, (Library.hues(of: img) ?? 0) & (1 << hue.rawValue) == 0 { return false }
        return true
    }

    // The tiles for the Filter view. Each group is counted with the other groups' choices
    // applied, so picking "Blue" then looking at Shape shows the shapes of the blue images.
    func facets() -> [(title: String, note: String?, tiles: [FacetTile])] {
        let members = collectionMembers
        func tile(_ id: String, _ title: String, hue: Hue? = nil, in pool: [WallImage], active: Bool,
                  where test: (WallImage) -> Bool, choose: @escaping () -> Void) -> FacetTile? {
            let found = pool.filter(test)
            guard !found.isEmpty || active else { return nil }
            return FacetTile(id: id, title: title, hue: hue, count: found.count, samples: Array(found.prefix(4)), active: active, choose: choose)
        }
        var out: [(String, String?, [FacetTile])] = []

        let forHue = baseList.filter { passes($0, except: .hue, members: members) }
        let hues = Hue.allCases.compactMap { h in
            tile("hue-\(h.rawValue)", h.name, hue: h, in: forHue, active: filters.hue == h,
                 where: { (Library.hues(of: $0) ?? 0) & (1 << h.rawValue) != 0 }) { [weak self] in self?.pick { $0.hue = $0.hue == h ? nil : h } }
        }
        out.append(("Colour", colourProgress, hues))

        let forShape = baseList.filter { passes($0, except: .shape, members: members) }
        var shapeCounts: [String: Int] = [:]
        for img in forShape where img.w > 0 { shapeCounts[Library.shapeName(w: img.w, h: img.h), default: 0] += 1 }
        var names = shapeCounts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
        if let s = filters.shape, !names.contains(s) { names.append(s) }
        out.append(("Shape", nil, names.compactMap { n in
            tile("shape-" + n, n, in: forShape, active: filters.shape == n,
                 where: { Library.shapeName(w: $0.w, h: $0.h) == n }) { [weak self] in self?.pick { $0.shape = $0.shape == n ? nil : n } }
        }))

        let forSize = baseList.filter { passes($0, except: .size, members: members) }
        out.append(("Size", nil, SizeTier.allCases.compactMap { t in
            tile("size-" + t.rawValue, t.rawValue, in: forSize, active: filters.size == t,
                 where: { t.matches($0) }) { [weak self] in self?.pick { $0.size = $0.size == t ? nil : t } }
        }))

        let forCollection = baseList.filter { passes($0, except: .collection, members: members) }
        var lists: [FacetTile] = []
        func add(_ id: String, _ title: String, _ value: CollectionFilter, _ test: @escaping (WallImage) -> Bool) {
            if let t = tile(id, title, in: forCollection, active: filters.collection == value, where: test,
                            choose: { [weak self] in self?.pick { $0.collection = $0.collection == value ? .any : value } }) { lists.append(t) }
        }
        if !collections.isEmpty {
            add("col-none", "Not in a Collection", .inNone) { img in !members.values.contains { $0.contains(img.id) } }
            add("col-any", "In a Collection", .inAny) { img in members.values.contains { $0.contains(img.id) } }
            for c in collections where c.id != currentCollection?.id {
                add("col-" + c.id.uuidString, "In “\(c.name)”", .inOne(c.id)) { members[c.id]?.contains($0.id) ?? false }
            }
        }
        if !lists.isEmpty { out.append(("Collections", nil, lists)) }
        return out.map { (title: $0.0, note: $0.1, tiles: $0.2) }
    }

    // Choosing a tile sets or clears that filter. The view stays open, so one can be picked
    // from each group; the other groups recount to show what is left.
    private func pick(_ change: (inout Filters) -> Void) {
        var f = filters
        change(&f)
        filters = f
    }

    // The filters as pills in the search field, and back.
    var filterTokens: [FilterToken] {
        get {
            // Only what fits is on unless taken off, and shown as a pill so it can be.
            var t: [FilterToken] = fitOnly ? [.fits] : []
            if filters.collection != .any { t.append(.collection(filters.collection)) }
            if let s = filters.shape { t.append(.shape(s)) }
            if let s = filters.size { t.append(.size(s)) }
            if let h = filters.hue { t.append(.hue(h)) }
            return t
        }
        set {
            var f = Filters()
            var fits = newValue.contains(.fits)
            if !fits, fitOnly {
                // Every pill gone at once with the text just cleared is the clear button, not
                // the Fits pill taken off.
                if newValue.isEmpty, filterTokens.count > 1 || textClearedAt.map({ Date().timeIntervalSince($0) < 0.5 }) == true { fits = true }
                else { fitsDroppedAt = Date() }
            }
            for t in newValue {
                switch t {
                case .fits: break
                case .collection(let c): f.collection = c
                case .shape(let s): f.shape = s
                case .size(let s): f.size = s
                case .hue(let h): f.hue = h
                }
            }
            batch {
                if fits != fitOnly { fitOnly = fits }
                filters = f
            }
        }
    }

    func tokenName(_ t: FilterToken) -> String {
        switch t {
        case .fits: return "Fits Screens"
        case .collection(.any): return ""
        case .collection(.inAny): return "In a Collection"
        case .collection(.inNone): return "Not in a Collection"
        case .collection(.inOne(let id)): return collections.first { $0.id == id }?.name ?? "?"
        case .shape(let s): return s
        case .size(let s): return s.rawValue
        case .hue(let h): return h.name
        }
    }

    // The filters whose names start with what has been typed, or with any of its words.
    func suggestedTokens(for text: String) -> [FilterToken] {
        let typed = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !typed.isEmpty else { return [] }
        var all: [FilterToken] = [.fits]
        all += Hue.allCases.map { .hue($0) }
        all += shapesPresent.map { .shape($0) }
        all += SizeTier.allCases.map { .size($0) }
        all += collections.map { .collection(.inOne($0.id)) }
        all += [.collection(.inAny), .collection(.inNone)]
        let on = Set(filterTokens)
        return all.filter { t in
            guard !on.contains(t) else { return false }
            let name = tokenName(t).lowercased()
            let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            if name.hasPrefix(typed) || words.contains(where: { $0.hasPrefix(typed) }) { return true }
            if case .hue(.grey) = t, "gray".hasPrefix(typed) { return true }
            return false
        }
    }

    // Return in the search field: when what is typed names a filter, it becomes a pill.
    func submitSearch() {
        let typed = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let found = suggestedTokens(for: typed)
        guard let t = found.first(where: { tokenName($0).lowercased() == typed }) ?? (found.count == 1 ? found.first : nil) else { return }
        addFilterToken(t)
    }

    func addFilterToken(_ t: FilterToken) {
        filterTokens.append(t)
        filter = ""
    }

    // Anything changing what is shown: the Filter view's choices, fitting the screens, or
    // hidden images let in.
    var anyFilter: Bool { filters.isActive || fitOnly || showHidden }
    var filterBarText: String {
        let s = filterSummary
        if s.isEmpty { return "Hidden images included" }
        return "Showing only \(s)" + (showHidden ? ", hidden included" : "")
    }
    func clearFilters() {
        batch { filters = Filters(); fitOnly = false; showHidden = false }
    }

    // In words, what is narrowing the view.
    var filterSummary: String {
        // Fitting the screens counts as a filter too, and is on unless turned off, so named first.
        var parts: [String] = fitOnly ? ["fits screens"] : []
        switch filters.collection {
        case .any: break
        case .inAny: parts.append("in a collection")
        case .inNone: parts.append("not in a collection")
        case .inOne(let id): parts.append("in “\(collections.first { $0.id == id }?.name ?? "?")”")
        }
        if let s = filters.shape { parts.append(s) }
        if let s = filters.size { parts.append(s.rawValue.lowercased()) }
        if let h = filters.hue { parts.append(h.name.lowercased()) }
        return parts.joined(separator: ", ")
    }

    // Notice images arriving in or leaving the folders while the window is open.
    // Only while the gallery is open: a read finishing after it closed doesn't start watching again.
    var watching = false

    private func watch() {
        stopWatching()
        guard watching else { return }
        // The folders and every folder inside them.
        let paths = folders.filter(\.exists).map(\.path)
        guard !paths.isEmpty else { return }
        // The stream holds on to the model until it is stopped.
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                       retain: { p in p.map { _ = Unmanaged<GalleryModel>.fromOpaque($0).retain() }; return p },
                                       release: { p in p.map { Unmanaged<GalleryModel>.fromOpaque($0).release() } },
                                       copyDescription: nil)
        let changed: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let me = Unmanaged<GalleryModel>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { me.foldersChanged() }
        }
        // WatchRoot: a folder itself moved, renamed or deleted is noticed too.
        guard let s = FSEventStreamCreate(nil, changed, &ctx, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5,
                                          FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot)) else { return }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        stream = s
    }

    private func foldersChanged() {
        watchDebounce?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.loadItems() } }
        watchDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    func stopWatching() {
        guard let s = stream else { return }
        FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s)
        stream = nil
    }

    // `justSet` is what was put on each screen a moment ago, which macOS may not report yet.
    func refreshCurrent(justSet: [String: URL] = [:]) { Perf.measure("refreshCurrent") { refreshCurrentNow(justSet) } }
    private func refreshCurrentNow(_ justSet: [String: URL]) {
        defer {
            let areas = wallpaperAreas
            var table: [String: Int] = [:]
            for (key, url) in onScreen {
                if let id = Library.imageID(forWallpaper: url.path), let i = areas.firstIndex(where: { $0.contains(key) }) { table[id] = i + 1 }
            }
            showingAreas = table
        }
        screens = Screens.all()
        var map: [String: [String]] = [:]
        var files: [String: URL] = [:]
        for s in screens {
            guard let u = justSet[s.key] ?? Rotator.current(on: s.screen) else { continue }
            files[s.key] = u
            if let id = Library.imageID(forWallpaper: u.path) { map[id, default: []].append(s.name) }
        }
        current = map
        onScreen = files
    }

    private func recompute() { if !holdRecompute { Perf.measure("recompute") { recomputeNow() } } }
    // Several changes, worked out once.
    private func batch(_ change: () -> Void) {
        holdRecompute = true
        change()
        holdRecompute = false
        recompute()
    }
    private func restoreFits() { fitsDroppedAt = nil; fitOnly = true }
    private func recomputeNow() {
        var c: [String: Int] = [:]
        for f in folders { c[f.id.uuidString] = all[f.id.uuidString]?.count ?? 0 }
        var seenPaths = Set<String>()
        let everything = folders.flatMap { all[$0.id.uuidString] ?? [] }.filter { seenPaths.insert($0.id).inserted }
        c["all"] = everything.count
        // What can be found: an entry whose file has gone is counted apart, in the collection itself.
        for col in listedCollections { c["c:" + col.id.uuidString] = collectionImages["c:" + col.id.uuidString]?.count ?? col.entries.count }
        counts = c
        // The sidebar's numbers: what each would show, fitted and filtered as the view is.
        // Hidden images count only in Hidden, or while they are being shown.
        let members = collectionMembers, t = target, l = layout, hide = showHidden ? [] : hidden
        func shown(_ list: [WallImage], collection: Bool, hiding: Set<String>) -> Int {
            list.filter { img in
                if hiding.contains(img.id) { return false }
                if fitOnly, collection ? (l.map { Queue.way(img, in: $0) == nil } ?? false) : (t.map { !img.fits($0) } ?? false) { return false }
                return !filters.isActive || passes(img, except: nil, members: members)
            }.count
        }
        var b: [String: Int] = [:]
        for f in folders { b[f.id.uuidString] = shown(all[f.id.uuidString] ?? [], collection: false, hiding: hide) }
        b["all"] = shown(everything, collection: false, hiding: hide)
        for col in listedCollections {
            let k = "c:" + col.id.uuidString
            b[k] = collectionImages[k].map { shown($0, collection: true, hiding: col.isHidden ? [] : hide) } ?? col.entries.count
        }
        badges = b

        var list = (inCollection ? (collectionImages[tab] ?? []) : (tab == "all" ? everything : (all[tab] ?? [])))
        if !hide.isEmpty, currentCollection?.isHidden != true { list.removeAll { hide.contains($0.id) } }
        // Keep only the images that would work where they are going, unless asked for them all.
        // A collection is shared by every layout, so it shows what suits these screens.
        if inCollection, let l = layout {
            let fitting = list.filter { Queue.way($0, in: l) != nil }
            fitCount = fitting.count
            if fitOnly { list = fitting }
        } else if let t = target {
            let fitting = list.filter { $0.fits(t) }
            fitCount = fitting.count
            if fitOnly { list = fitting }
        } else { fitCount = list.count }
        // The shapes on offer in the Filter menu are those of what is here, before filtering.
        var shapeCounts: [String: Int] = [:]
        for img in list where img.w > 0 { shapeCounts[Library.shapeName(w: img.w, h: img.h), default: 0] += 1 }
        shapesPresent = shapeCounts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
        baseList = list
        if filters.isActive {
            let members = collectionMembers
            list = list.filter { passes($0, except: nil, members: members) }
        }
        switch sort {
        case .newest: list.sort { $0.modified > $1.modified }
        case .oldest: list.sort { $0.modified < $1.modified }
        case .name: list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .mostUsed: list.sort { (uses[$0.id] ?? 0, $0.name) > (uses[$1.id] ?? 0, $1.name) }
        case .leastUsed: list.sort { (uses[$0.id] ?? 0, $0.name) < (uses[$1.id] ?? 0, $1.name) }
        case .random:
            for i in list where shuffleOrder[i.id] == nil { shuffleOrder[i.id] = Int.random(in: 0..<1_000_000) }
            list.sort { shuffleOrder[$0.id]! < shuffleOrder[$1.id]! }
        }
        unnamed = list
        showNamed()
    }

    // Everything but the name filter, sorted: what typing in the search field narrows.
    private var unnamed: [WallImage] = []
    private func showNamed() {
        let f = filter.trimmingCharacters(in: .whitespaces)
        let list = f.isEmpty ? unnamed : unnamed.filter { $0.name.localizedCaseInsensitiveContains(f) }
        shown = list
        selection = selection.intersection(Set(list.map(\.id)))
    }

    // MARK: Messages

    func say(_ text: String, error: Bool = false, undo: Bool = false) {
        let t = Toast(text: text, isError: error, canUndo: undo)
        toast = t
        AccessibilityNotification.Announcement(text).post()
        guard !error else { return }        // errors wait to be read
        DispatchQueue.main.asyncAfter(deadline: .now() + (undo ? 7 : 3.5)) { [weak self] in
            if self?.toast == t { self?.toast = nil }
        }
    }

    // Put back what was on the screens before the last set or shuffle.
    func undo() {
        guard !undoState.isEmpty else { return }
        let back = undoState
        Rotator.restore(back)
        Rotator.syncHeadToScreen(justSet: back)     // the queue's head is what is on screen again
        undoState = [:]
        syncLayouts(); resolveQueue()
        refreshCurrent(justSet: back)
        say("Put back the previous wallpapers")
    }

    // MARK: Selection and the keyboard

    var columns: Int { max(1, Int((gridWidth - 36 + 14) / (cellMinWidth + 14))) }

    func click(_ img: WallImage, flags: NSEvent.ModifierFlags) {
        NSApp.keyWindow?.makeFirstResponder(nil)    // the grid takes the keyboard from the sidebar or filter
        if flags.contains(.command) || (selectMode && !flags.contains(.shift)) {
            if selection.contains(img.id) { selection.remove(img.id) } else { selection.insert(img.id) }
            anchor = img.id
        } else if flags.contains(.shift), let a = anchor,
                  let i = shown.firstIndex(where: { $0.id == a }), let j = shown.firstIndex(where: { $0.id == img.id }) {
            selection = Set(shown[min(i, j)...max(i, j)].map(\.id))
        } else {
            selection = [img.id]; anchor = img.id
        }
    }

    func selectAll() { selection = Set(shown.map(\.id)) }
    var selectedImages: [WallImage] { shown.filter { selection.contains($0.id) } }
    // The images selected in the grid, or else the one selected in Up Next, Now included.
    var pickedImages: [WallImage] { selection.isEmpty ? (selectedQueueImage.map { [$0] } ?? []) : selectedImages }
    // What Favourite, Add to Collection and Hide act on: those, or else the picture in the
    // Preview, on the wallpaper picked there.
    var chosenImages: [WallImage] {
        let p = pickedImages
        guard p.isEmpty, tab != "screens", showStrip, layoutIsConnected, !browsing, let img = pickedDraftImage else { return p }
        return [img]
    }

    // The collections images can be added to: not those that have them all already. The one
    // on show first, as the likeliest.
    func collectionsToAdd(_ images: [WallImage]) -> [Collection] {
        var list = collections.filter { c in !images.allSatisfy { c.holds($0.id) } }
        if let cur = currentCollection, let i = list.firstIndex(where: { $0.id == cur.id }) { list.insert(list.remove(at: i), at: 0) }
        return list
    }
    // The collection on show, when the images can go into it.
    func openCollection(for images: [WallImage]) -> Collection? {
        guard !images.isEmpty, let c = currentCollection, !c.isHidden, !images.allSatisfy({ c.holds($0.id) }) else { return nil }
        return c
    }

    private func moveSelection(by delta: Int) {
        guard !shown.isEmpty else { return }
        let from = anchor.flatMap { a in shown.firstIndex { $0.id == a } }
        let to = from.map { min(max($0 + delta, 0), shown.count - 1) } ?? 0
        let id = shown[to].id
        selection = [id]; anchor = id; scrollTarget = id
    }

    // The images an action applies to: the selection if the image is part of it.
    func targets(for img: WallImage) -> [WallImage] {
        selection.contains(img.id) && selection.count > 1 ? shown.filter { selection.contains($0.id) } : [img]
    }

    var previewIndex: Int? { previewImage.flatMap { p in shown.firstIndex { $0.id == p.id } } }

    func openPreview(_ img: WallImage) {
        previewImage = img
        selection = [img.id]; anchor = img.id
        NSApp.keyWindow?.makeFirstResponder(nil)    // so typing can't land in the filter field
    }

    func closePreview() {
        if let p = previewImage { scrollTarget = p.id }
        previewImage = nil
    }

    func step(_ by: Int) {
        guard previewImage != nil, !shown.isEmpty else { return }
        let i = previewIndex ?? 0
        let img = shown[(i + by + shown.count) % shown.count]
        previewImage = img
        selection = [img.id]; anchor = img.id
    }

    // Returns true when the key was used. `typing` is true while a text field has the focus.
    func handleKey(_ e: NSEvent, typing: Bool) -> Bool {
        let cmd = e.modifierFlags.contains(.command)
        let key = e.charactersIgnoringModifiers?.lowercased()
        if let img = previewImage {
            switch e.keyCode {
            case 123: step(-1); return true
            case 124: step(1); return true
            case 36, 76: apply(img); return true
            case 53, 49: closePreview(); return true
            default:
                if key == "f", !cmd { toggleFavourite([img]); return true }
                if key == "h", !cmd { toggleHidden([img]); return true }
                return !cmd     // swallow stray typing while the preview is up
            }
        }
        // The Filter view's own keys, such as Return for Show N Images, are its own.
        guard !typing, tab != "screens", !browsing else { return false }
        switch e.keyCode {
        case 123: moveSelection(by: -1); return true
        case 124: moveSelection(by: 1); return true
        case 126: moveSelection(by: -columns); return true
        case 125: moveSelection(by: columns); return true
        case 36, 76, 49:
            // Return presses the Preview's Apply when an adjustment is waiting, and otherwise
            // shows what is selected now, as Show Now does. Space opens the image large.
            if e.keyCode != 49, layoutIsConnected {
                if draftChanged, showStrip { applyPending(); return true }
                if let q = stripQueued { showNow(queued: q); return true }
                let chosen = selectedImages
                if !chosen.isEmpty { showNow(chosen, stripAim(for: chosen.first)); return true }
                return false
            }
            if let id = anchor ?? selection.first, let img = shown.first(where: { $0.id == id }) { openPreview(img); return true }
            return false
        case 53:
            if !selection.isEmpty { selection = []; return true }
            return false
        default:
            if key == "a", cmd { selectAll(); return true }
            if key == "f", !cmd, !chosenImages.isEmpty { toggleFavourite(chosenImages); return true }
            if key == "h", !cmd, !chosenImages.isEmpty { toggleHidden(chosenImages); return true }
            return false
        }
    }

    // MARK: Layouts

    // Show another layout: its screens, and the folders that go with them. Picked on the
    // Layouts page, it stays open there.
    func selectLayout(_ id: UUID) {
        guard id != layoutID else { return }
        layoutID = id
        selectedScreen = nil
        all = [:]
        if tab != "screens" { tab = "" }
        reload()
    }

    // Every change to a layout starts from what is stored, never from a copy held here.
    func updateLayout(_ change: (inout Layout) -> Void) {
        guard let id = layoutID, var l = Layouts.all.first(where: { $0.id == id }) else { return }
        change(&l)
        Layouts.save(l)
        layouts = Layouts.all
        folders = l.folders
        if id == connectedLayout { AppDelegate.shared.schedule() }
        recompute()     // what fits depends on the arrangement and on span or separate
    }

    func updateScreen(_ key: String, _ change: (inout LayoutScreen) -> Void) {
        updateLayout { l in
            if let i = l.screens.firstIndex(where: { $0.key == key }) { change(&l.screens[i]) }
        }
    }

    func setEvery(_ minutes: Int) {
        updateLayout { $0.every = minutes }
        Settings.shared.lastEvery = minutes
        if minutes > 0 { UserDefaults.standard.set(minutes, forKey: "resumeEvery") }
    }

    // Automatic shuffling for the layout on show, as a simple on and off. Turning it on goes
    // back to the interval last used.
    var shuffleOn: Bool { (layout?.every ?? 0) > 0 }      // playing: the screens change by themselves
    var shuffleEvery: Int { layout?.every ?? 0 }
    var intervalName: String { ScreensView.intervals.first { $0.0 == shuffleEvery }?.1.lowercased() ?? "\(shuffleEvery) minutes" }
    func setShuffleOn(_ on: Bool, startNow: Bool = true) {
        let resume = UserDefaults.standard.object(forKey: "resumeEvery") as? Int ?? 30
        setEvery(on ? max(resume, 15) : 0)
        // Play means play: put up what is next straight away, unless it is already showing.
        if on, startNow, layoutIsConnected, let head = queue.first, current[head.path] == nil { next() }
        say(on ? "Playing, changing every \(intervalName)" : "Paused")
    }

    // A screen dropped somewhere new in the diagram.
    func moveScreen(_ key: String, to p: CGPoint) {
        noteScreensBefore()
        updateLayout { l in
            guard let i = l.screens.firstIndex(where: { $0.key == key }) else { return }
            let others = l.screens.filter { $0.key != key }
            let spot = Layouts.snapped(l.screens[i], to: p, among: others)
            l.screens[i].x = spot.x; l.screens[i].y = spot.y
            Layouts.normalise(&l.screens)
            l.custom = true
        }
        forgetScreensBeforeIfSame()
    }

    // Move a screen one place over without dragging, for the keyboard and VoiceOver.
    func nudgeScreen(_ key: String, dx: Double, dy: Double) {
        guard let s = layout?.screens.first(where: { $0.key == key }) else { return }
        moveScreen(key, to: CGPoint(x: s.x + dx * s.w, y: s.y + dy * s.h))
    }

    // Back to the arrangement macOS has. Only possible while the screens are connected.
    func matchSystemArrangement() {
        guard layoutIsConnected else { return }
        noteScreensBefore()
        updateLayout { $0.custom = false }
        Layouts.invalidate()
        let l = Layouts.current()
        syncLayouts()
        forgetScreensBeforeIfSame()
        // Corner to corner is another app's doing, and no side-by-side arrangement seen yet.
        say(Layouts.isDesk(l.screens) ? "The arrangement matches System Settings again"
            : "Another app has moved the screens corner to corner. Open System Settings › Displays to read their arrangement")
    }

    func renameLayout(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var l = Layouts.all.first(where: { $0.id == id }), !name.isEmpty else { return }
        l.name = name
        Layouts.save(l)
        syncLayouts()
    }

    func deleteLayout(_ id: UUID) {
        let inUse = id == connectedLayout
        Layouts.delete(id)
        if layoutID == id { layoutID = nil }
        // Another for these screens takes over, and its wallpapers go up.
        if inUse { switching = true; reload(); AppDelegate.shared.change(byHand: true, advance: false) } else { reload() }
    }

    // MARK: Several layouts for the same screens

    private var switching = false

    // A layout shown here that is for the screens connected now, though another is in use.
    var layoutIsForTheseScreens: Bool {
        guard let l = layout, l.id != connectedLayout, let c = layouts.first(where: { $0.id == connectedLayout }) else { return false }
        return l.signature == c.signature
    }

    // These screens to use the layout on show, its wallpapers put up the way it arranges them.
    func useLayout() {
        guard let l = layout, layoutIsForTheseScreens else { return }
        Layouts.use(l.id)
        switching = true
        reload()
        AppDelegate.shared.change(byHand: true, advance: false)
        say("Now using “\(l.name)”")
    }

    // Another way to set up the screens connected now: a copy of the layout in use, shown to
    // be changed, then used when wanted.
    // Returns the new layout, to be named.
    @discardableResult func newLayout() -> Layout? {
        guard let c = connectedLayout, let id = Layouts.copy(c) else { return nil }
        layouts = Layouts.all
        selectLayout(id)
        return layout
    }

    // MARK: Collections — playlists put together by hand

    var collections: [Collection] { layout?.allCollections ?? [] }
    // As in the sidebar: Hidden too, last.
    var listedCollections: [Collection] { layout == nil ? [] : collections + [Collection.hidden] }
    var inCollection: Bool { tab.hasPrefix("c:") }
    var currentCollection: Collection? { listedCollections.first { "c:" + $0.id.uuidString == tab } }
    func entry(for img: WallImage) -> CollectionEntry? { currentCollection?.entries.first { $0.path == img.id } }

    private func changeCollection(_ id: UUID, _ change: (inout Collection) -> Void) {
        if id == Collection.favouritesID {
            var c = Collection(id: id, name: "Favourites", entries: Settings.shared.favourites)
            change(&c)
            Settings.shared.favourites = c.entries
            favourites = Set(c.entries.map(\.path))
            return
        }
        if id == Collection.hiddenID {
            var c = Collection.hidden
            change(&c)
            Settings.shared.hidden = c.entries
            hidden = Set(c.entries.map(\.path))
            return
        }
        var list = Settings.shared.collections
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        change(&list[i])
        Settings.shared.collections = list
        objectWillChange.send()
    }

    func newCollection(named name: String) {
        let c = Collection(name: name.isEmpty ? "Untitled Collection" : name)
        let waiting = pendingForNewCollection
        pendingForNewCollection = []
        Settings.shared.collections += [c]
        objectWillChange.send()
        if waiting.isEmpty { tab = "c:" + c.id.uuidString; loadItems() } else { add(waiting, to: c.id) }
    }

    // Add images as they are being looked at now: spanned if the screens are spanning.
    func add(_ images: [WallImage], to id: UUID) {
        if id == Collection.hiddenID {      // dropped on Hidden: hidden, as with Hide
            let more = images.filter { !isHidden($0) }
            if more.isEmpty { say("Already hidden") } else { toggleHidden(more) }
            return
        }
        guard !images.isEmpty, let name = collections.first(where: { $0.id == id })?.name else { return }
        let span = layout?.isSpanning ?? false
        var added = 0
        changeCollection(id) { c in
            for img in images {
                let path = Sources.keep(img.id)     // from a source: saved to a folder of the user's own first
                guard !c.entries.contains(where: { $0.path == path }) else { continue }
                c.entries.append(CollectionEntry(path: path, span: span))
                added += 1
            }
        }
        let already = images.count - added
        var msg = added == 1 ? "Added 1 image to “\(name)”" : "Added \(added) images to “\(name)”"
        if already > 0 { msg += added == 0 ? "" : ". "; msg = added == 0 ? "Already in “\(name)”" : msg + "\(already) were already there" }
        say(msg)
        loadItems()
    }

    // Files or folders dropped on a collection, from the grid or from the Finder. Dragging one
    // of several selected thumbnails brings the whole selection.
    func addFiles(_ urls: [URL], to id: UUID) {
        if urls.count == 1, selection.count > 1, selection.contains(urls[0].path) {
            add(shown.filter { selection.contains($0.id) }, to: id); return
        }
        withImages(in: urls) { [weak self] images in
            if images.isEmpty { self?.say("Nothing to add, drop images or folders", error: true) } else { self?.add(images, to: id) }
        }
    }

    // Image files, and every image within folders, wherever they are on disk. Read away from
    // the main thread, as a folder dropped can hold thousands; then carry on.
    private func withImages(in urls: [URL], then use: @escaping ([WallImage]) -> Void) {
        Access.remember(urls)
        let known = Layouts.everyFolder()
        Task.detached(priority: .userInitiated) {
            let found = GalleryModel.images(in: urls, known: known)
            await MainActor.run { use(found) }
        }
    }
    nonisolated private static func images(in urls: [URL], known: [Folder]) -> [WallImage] {
        var paths: [String] = []
        for u in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue { paths += Library.imagesWithin(u, deep: true).map(\.path).sorted() }
            else if Library.exts.contains(u.pathExtension.lowercased()) { paths.append(u.path) }
        }
        let images = paths.compactMap { Library.image(atPath: $0, known: known) }
        Library.saveSizes()
        return images
    }

    // File › Add Images…: images, or folders of them, from anywhere, and the collection they go
    // into, chosen in the one panel. The files stay where they are; the collection points to them.
    func addImages() {
        let p = NSOpenPanel()
        p.canChooseFiles = true; p.canChooseDirectories = true; p.allowsMultipleSelection = true
        p.allowedContentTypes = [.image, .folder]
        p.message = "Choose images or folders to add to a collection"
        p.prompt = "Add"
        let lists = collections.filter { !$0.isHidden }
        let pick = NSPopUpButton(frame: .zero, pullsDown: false)
        pick.autoenablesItems = false       // its items have no action of their own, so would be greyed out
        for c in lists { pick.menu?.addItem(withTitle: c.name, action: nil, keyEquivalent: "") }
        pick.menu?.addItem(.separator())
        pick.menu?.addItem(withTitle: "New Collection…", action: nil, keyEquivalent: "")
        if let c = currentCollection, let i = lists.firstIndex(where: { $0.id == c.id }) { pick.selectItem(at: i) }
        let row = NSStackView(views: [NSTextField(labelWithString: "Add to"), pick])
        row.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        p.accessoryView = row
        p.isAccessoryViewDisclosed = true
        guard p.runModal() == .OK else { return }
        let i = pick.indexOfSelectedItem
        withImages(in: p.urls) { [weak self] found in
            guard let self else { return }
            guard !found.isEmpty else { self.say("Nothing to add, choose images or folders", error: true); return }
            if i < lists.count {
                self.add(found, to: lists[i].id)
                self.tab = "c:" + lists[i].id.uuidString         // there, to see them
            } else {
                self.pendingForNewCollection = found; self.namingCollection = true
            }
        }
    }

    // Pick image files, or whole folders, to add to a collection.
    func chooseImages(for id: UUID) {
        let p = NSOpenPanel()
        p.canChooseFiles = true; p.canChooseDirectories = true; p.allowsMultipleSelection = true
        p.allowedContentTypes = [.image, .folder]
        p.directoryURL = folders.first?.url
        p.message = "Choose images or folders to add"
        p.prompt = "Add"
        if p.runModal() == .OK { addFiles(p.urls, to: id) }
    }

    // Everything in one of the layout's folders, or only what fits these screens as they are set.
    func addFolder(_ f: Folder, to id: UUID, fittingOnly: Bool) {
        var images = all[f.id.uuidString] ?? []
        if fittingOnly, let t = target { images = images.filter { $0.fits(t) } }
        if images.isEmpty { say(fittingOnly ? "Nothing in “\(f.name)” fits \(targetName)" : "“\(f.name)” has no images", error: true); return }
        add(images, to: id)
    }

    func fitting(in f: Folder) -> Int {
        guard let t = target else { return 0 }
        return (all[f.id.uuidString] ?? []).filter { $0.fits(t) }.count
    }

    func removeFromCollection(_ images: [WallImage]) {
        guard let c = currentCollection else { return }
        let gone = Set(images.map(\.id))
        changeCollection(c.id) { $0.entries.removeAll { gone.contains($0.path) } }
        say(images.count == 1 ? "Removed from “\(c.name)”" : "Removed \(images.count) from “\(c.name)”")
        loadItems()
    }

    // Entries in the collection on show whose file can't be found: moved, renamed, deleted,
    // or on a disk that isn't connected.
    // Checked on disk too: one just added is in the collection before the gallery has read it.
    private var missingInCollection: [String] {
        guard let c = currentCollection, let found = collectionImages[tab], !loading else { return [] }
        let here = Set(found.map(\.id))
        return c.entries.map(\.path).filter { !here.contains($0) && !FileManager.default.fileExists(atPath: $0) }
    }
    var collectionMissing: Int { missingInCollection.count }
    // Of those, the ones macOS won't let the app read until the user chooses them.
    private var lockedInCollection: [String] { missingInCollection.filter { !Access.allowed($0) } }
    var collectionLocked: Int { lockedInCollection.count }
    func allowCollectionAccess() {
        let paths = lockedInCollection
        guard let first = paths.first else { return }
        // The folder they're all in, to choose in one go.
        var common = (first as NSString).deletingLastPathComponent
        for p in paths.dropFirst() {
            while !p.hasPrefix(common + "/") && common != "/" { common = (common as NSString).deletingLastPathComponent }
        }
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false
        p.directoryURL = URL(fileURLWithPath: common)
        p.message = "Click Allow to let Wallpaper Rail read these images"
        p.prompt = "Allow"
        guard p.runModal() == .OK else { return }
        Access.remember(p.urls)
        loadItems()
    }
    func removeMissingFromCollection() {
        guard let c = currentCollection else { return }
        let gone = Set(missingInCollection).subtracting(lockedInCollection), n = gone.count
        guard n > 0 else { return }
        changeCollection(c.id) { $0.entries.removeAll { gone.contains($0.path) } }
        say(n == 1 ? "Took out 1 image that can’t be found" : "Took out \(n) images that can’t be found")
    }

    func renameCollection(_ id: UUID, to name: String) {
        guard !name.isEmpty, id != Collection.favouritesID, id != Collection.hiddenID else { return }
        changeCollection(id) { $0.name = name }
    }

    func deleteCollection(_ id: UUID) {
        guard id != Collection.favouritesID, id != Collection.hiddenID else { return }
        Settings.shared.collections.removeAll { $0.id == id }
        updateLayout { l in
            if l.shuffleFrom == id { l.shuffleFrom = nil }
            if l.source?.id == id { l.source?.id = nil }
        }
        if tab == "c:" + id.uuidString { tab = fittingTab }
        if filters.collection == .inOne(id) { filters.collection = .any }      // a filter for it would hide everything
        loadItems()
    }

    func selectTabForCollection(_ id: UUID) { tab = "c:" + id.uuidString }

    // MARK: Online sources

    // The folders the user added; those filled by a source are listed under Sources.
    var ownFolders: [Folder] { folders.filter { $0.source == nil } }
    func folder(for s: Source) -> Folder? { folders.first { $0.source == s.id } }
    // The source whose images are on show, or the one turned off whose page is.
    var currentSource: Source? { currentFolder?.source.flatMap { id in sources.first { $0.id == id } } ?? offSource }
    var offSource: Source? { tab.hasPrefix("s:") ? sources.first { "s:" + $0.id.uuidString == tab } : nil }
    func tag(for s: Source) -> String { folder(for: s)?.id.uuidString ?? "s:" + s.id.uuidString }
    func credit(for img: WallImage) -> Credit? { Sources.credit(for: img) }

    func setSource(_ id: UUID, on: Bool) {
        Sources.update(id) { $0.on = on }
        reload()
        if on, let s = sources.first(where: { $0.id == id }) {
            Sources.refresh(id)
            tab = tag(for: s)
            say("Fetching from \(s.name)")
        } else if tab.hasPrefix("s:") == false, currentFolder == nil {
            tab = "s:" + id.uuidString
        }
    }
    func changeSource(_ id: UUID, _ change: (inout Source) -> Void) {
        Sources.update(id, change)
        sources = Sources.all
    }
    func refreshSource(_ id: UUID) { Sources.refresh(id) }
    func addSource(_ kind: SourceKind) {
        let s = Sources.add(kind)
        sources = Sources.all
        tab = "s:" + s.id.uuidString
        editingSource = s.id
    }
    // A Photos album as a source: on at once, its photos copied in.
    func addAlbum(_ a: PhotosSource.Album) {
        let s = Sources.add(album: a)
        reload()
        Sources.refresh(s.id)
        tab = tag(for: s)
        say("Copying photos from “\(a.title)”")
    }

    @Published var removingSource: Source?      // asking whether to keep its images

    // Its images kept, or moved to the Bin. Those in collections and Favourites stay either
    // way: they were copied to Saved when added. Hidden ones go from Hidden with them.
    func removeSource(_ id: UUID, trashImages: Bool) {
        guard let s = sources.first(where: { $0.id == id }) else { return }
        Sources.remove(id)
        reload()
        guard trashImages else { say("Source removed, its images stay in \(Library.tilde(s.url.path))"); return }
        // Only ever a source's own folder.
        let roots = [Sources.root.path, PhotosSource.root.path]
        guard Access.covers(roots, s.url.path), !roots.contains(s.url.path) else { return }
        do {
            if FileManager.default.fileExists(atPath: s.url.path) { try FileManager.default.trashItem(at: s.url, resultingItemURL: nil) }
            // Hidden keeps the files themselves, not copies, so those are gone from it too.
            changeCollection(Collection.hiddenID) { $0.entries.removeAll { Access.covers([s.url.path], $0.path) } }
            say("Source removed, its images moved to the Bin")
        } catch {
            Library.log("couldn’t move \(s.url.path) to the Bin: \(error.localizedDescription)")
            say("Source removed, its images couldn’t be moved to the Bin", error: true)
        }
    }
    func isFetching(_ s: Source) -> Bool { Sources.isRunning(s.id) }

    private func sourcesChanged() {
        sources = Sources.all
        objectWillChange.send()
        if currentSource != nil { loadItems() }
    }

    // In Favourites itself, or saved there from a source.
    func isFavourite(_ img: WallImage) -> Bool {
        favourites.contains(img.id) || (Sources.isDownloaded(img.id) && favourites.contains(Sources.savedCopy(of: img.id)))
    }

    // Into Favourites, or out of it when they are all there already.
    func toggleFavourite(_ images: [WallImage]) {
        guard !images.isEmpty else { return }
        let adding = !images.allSatisfy { isFavourite($0) }
        let span = layout?.isSpanning ?? false
        changeCollection(Collection.favouritesID) { c in
            if adding {
                for img in images {
                    let path = Sources.keep(img.id)
                    if !c.entries.contains(where: { $0.path == path }) { c.entries.append(CollectionEntry(path: path, span: span)) }
                }
            } else {
                let gone = Set(images.flatMap { [$0.id, Sources.savedCopy(of: $0.id)] })
                c.entries.removeAll { gone.contains($0.path) }
            }
        }
        let what = images.count == 1 ? images[0].name : "\(images.count) images"
        say(adding ? "Added \(what) to Favourites" : "Removed \(what) from Favourites")
        loadItems()
    }

    func isHidden(_ img: WallImage) -> Bool { hidden.contains(img.id) }

    // Into Hidden, or out of it when they are all there already. Hidden images leave the
    // gallery and the queue, and are never played; one on screen makes way for the next.
    func toggleHidden(_ images: [WallImage]) {
        guard !images.isEmpty else { return }
        let hiding = !images.allSatisfy { isHidden($0) }
        let ids = Set(images.map(\.id))
        // Looking at it large: on to the next, as it is about to leave the list.
        if hiding, !showHidden, let p = previewImage, ids.contains(p.id) {
            if shown.count > images.count { step(1) } else { closePreview() }
        }
        changeCollection(Collection.hiddenID) { c in
            if hiding {
                for id in ids where !c.entries.contains(where: { $0.path == id }) { c.entries.append(CollectionEntry(path: id, span: false)) }
            } else {
                c.entries.removeAll { ids.contains($0.path) }
            }
        }
        if hiding { dropFromQueue(ids) }
        let what = images.count == 1 ? images[0].name : "\(images.count) images"
        say(hiding ? "Hid \(what)" : "Unhid \(what)")
        loadItems()
    }

    // Out of the queue wherever they are in it. One on screen now: straight on to the next.
    private func dropFromQueue(_ paths: Set<String>) {
        var wasShowing = false
        updateLayout { l in
            let q = l.queue ?? [], head = min(l.showing ?? 0, q.count)
            guard q.contains(where: { paths.contains($0.path) }) else { return }
            wasShowing = q.prefix(head).contains { paths.contains($0.path) }
            l.queue = q.filter { !paths.contains($0.path) }
            if wasShowing { l.showing = 0 }
        }
        resolveQueue()
        if wasShowing, layoutIsConnected, !queue.isEmpty { moveOn() }
    }

    // MARK: The queue — what these screens are playing, and what comes next

    // How a collection travels when its sidebar row is dragged: a made-up address carrying its id.
    static let collectionScheme = "wallpapers-collection"
    static func dragURL(for c: Collection) -> URL { URL(string: "\(collectionScheme):\(c.id.uuidString)")! }

    @Published private(set) var queueImages: [String: WallImage] = [:]     // by path, for drawing the queue
    @Published private(set) var queueAdjusted: Set<String> = []            // paths in the queue that are made to fit their wallpaper
    @Published private(set) var queueMissing: Set<String> = []             // paths in the queue whose file can't be found
    @Published private(set) var queueUnsuited: Set<String> = []            // paths in the queue that won't suit these screens
    var queue: [QueueItem] { layout?.queue ?? [] }
    var showingCount: Int { min(layout?.showing ?? 0, queue.count) }     // how many at the head are on screen now
    var queueLabel: String { layout.map { Queue.label(of: $0) } ?? "" }
    var random: Bool { !(layout?.inOrder ?? false) }

    // What is on show, as something that can be queued: this folder, All Folders or this
    // collection, narrowed by whatever filters are on.
    var viewAsSource: ShuffleSource? {
        guard tab != "screens", currentCollection?.isHidden != true else { return nil }     // Hidden is never played
        var s = ShuffleSource(kind: inCollection ? "collection" : (tab == "all" ? "all" : "folder"),
                              id: currentCollection?.id ?? currentFolder?.id, name: title)
        // What is shown is what plays: every filter, and the name search. (A collection
        // fits each image its own way, so fitting is left to that.)
        if !inCollection { s.fitOnly = fitOnly }
        switch filters.collection {
        case .any: break
        case .inAny: s.collection = "inAny"
        case .inNone: s.collection = "inNone"
        case .inOne(let id): s.collection = id.uuidString
        }
        s.shape = filters.shape; s.size = filters.size?.rawValue; s.hue = filters.hue?.rawValue
        if filters.isActive { s.name += " · " + filterSummary }
        let typed = filter.trimmingCharacters(in: .whitespaces)
        if !typed.isEmpty { s.text = typed; s.name += " · “\(typed)”" }
        return s
    }

    // Read what a source offers, away from the main thread, then carry on.
    private func gather(_ s: ShuffleSource, then use: @escaping ([QueueItem]) -> Void) {
        guard let l = layout else { return }
        let known = Layouts.everyFolder()
        Task.detached(priority: .userInitiated) {
            let items = Queue.candidates(l, from: s, known: known)
            // Only for the layout it was worked out for: the screens may have changed meanwhile.
            await MainActor.run { if self.layoutID == l.id { use(items) } }
        }
    }

    // Play what is on show: it replaces the queue, and the first of it goes up now.
    // MARK: Aiming at a wallpaper

    // Where something added to the queue is for: a particular wallpaper, any, or not said,
    // which is any.
    enum Aim: Equatable { case unchosen, any, wallpaper(Int) }

    // The screens of the wallpaper aimed at, nil for any.
    func aimKeys(_ aim: Aim) -> [String]? {
        let areas = wallpaperAreas
        switch aim {
        case .any: return nil
        case .wallpaper(let i): return areas.indices.contains(i) ? areas[i] : nil
        case .unchosen: return nil
        }
    }
    private func aimed(_ items: [QueueItem], _ keys: [String]?) -> [QueueItem] {
        guard let keys, let l = layout else { return items }
        let span = keys.count > 1 && l.isSpanning
        return items.map { var i = $0; i.area = keys; i.span = span; return i }
    }
    // The wallpaper an item is aimed at, as numbered now; nil when it is for any, or its
    // screens aren't connected.
    func wallpaperNumber(of item: QueueItem) -> Int? {
        guard let first = item.area?.first else { return nil }
        return wallpaperAreas.firstIndex { $0.contains(first) }.map { $0 + 1 }
    }
    // "Wallpaper 2 (BenQ MA270S × 2)", for menus.
    func wallpaperLabel(_ i: Int) -> String {
        guard let l = layout, wallpaperAreas.indices.contains(i) else { return "Wallpaper \(i + 1)" }
        let names = wallpaperAreas[i].compactMap { k in l.screens.first { $0.key == k } }.map { $0.builtin ? "MacBook" : $0.name }
        return "Wallpaper \(i + 1) (\(names.joined(separator: " + ")))"
    }
    // The wallpaper an image showing now is on, from a table made when the screens are read.
    func showingNumber(of item: QueueItem) -> Int? { showingAreas[item.path] }
    private var showingAreas: [String: Int] = [:]       // image id -> the wallpaper it is on

    // The wallpaper a queued image is on or will go on, as a target to draw it for: where it
    // is aimed or showing, else spanned or the first screen of its own, as it was queued.
    func queueTarget(for item: QueueItem, showing: Bool) -> FitTarget? { Perf.measure("queueTarget") { queueTargetNow(item, showing) } }
    private func queueTargetNow(_ item: QueueItem, _ showing: Bool) -> FitTarget? {
        guard let l = layout else { return nil }
        let areas = wallpaperAreas
        let n = wallpaperNumber(of: item) ?? (showing ? showingNumber(of: item) : nil)
        if let n, areas.indices.contains(n - 1) {
            let keys = areas[n - 1]
            if keys.count > 1, let t = l.spanTarget { return t }
            return l.screens.first { $0.key == keys[0] }.map { l.target(for: $0) }
        }
        if item.span, l.isSpanning, let t = l.spanTarget { return t }
        return l.screens.first { !(l.isSpanning && $0.inSpan) }.map { l.target(for: $0) } ?? l.spanTarget
    }

    // The queue item clicked, whose details the status bar shows.
    @Published var queueSelection: UUID? {
        didSet {
            if queueSelection != nil, !selection.isEmpty { selection = [] }
            guard queueSelection != oldValue else { return }
            // Shown in the Preview where it would go, as an image picked in the grid is; let go,
            // the Preview shows the screens again unless an adjustment is waiting.
            if queueSelection == nil { if !draftChanged, pending != nil { pending = nil } } else { draftQueueSelection() }
        }
    }
    var selectedQueueImage: WallImage? {
        queueSelection.flatMap { id in queue.first { $0.id == id } }.flatMap { queueImages[$0.path] }
    }

    func setAim(_ id: UUID, _ aim: Aim) {
        let keys = aimKeys(aim == .unchosen ? .any : aim)
        updateLayout { l in
            guard var q = l.queue, let i = q.firstIndex(where: { $0.id == id }) else { return }
            q[i].area = keys
            if let keys { q[i].span = keys.count > 1 && l.isSpanning }
            l.queue = q
        }
        resolveQueue()
    }

    // Put one image on a wallpaper now, as the strip would.
    private func show(_ img: WallImage, on keys: [String]) {
        targetScreen = keys.first
        aiming = (img.id, keys)
        apply(img)
    }
    private var aiming: (path: String, keys: [String])?     // put on a chosen wallpaper: its queue entry is aimed there

    func playThis(_ aim: Aim = .unchosen) {
        guard let s = viewAsSource else { return }
        let keys = aimKeys(aim)
        gather(s) { [weak self] items in
            guard let self else { return }
            guard !items.isEmpty else { self.say("Nothing in “\(s.name)” suits these screens as they are set", error: true); return }
            let random = self.random
            if let keys {
                // For one wallpaper: what was aimed at it makes way, and the first goes up there now.
                let mine = self.aimed(Queue.ordered(items, random: random), keys)
                self.updateLayout { l in
                    var q = l.queue ?? []
                    let head = Array(q.prefix(min(l.showing ?? 0, q.count)))
                    q.removeFirst(head.count)
                    q.removeAll { $0.area == keys }
                    l.queue = head + mine + q
                    self.noteMixed(&l, adding: s.name)
                }
                self.resolveQueue()
                if !self.shuffleOn { self.setShuffleOn(true, startNow: false) }
                self.say("Now playing “\(s.name)” on wallpaper \((self.wallpaperAreas.firstIndex(of: keys) ?? 0) + 1)")
                if self.layoutIsConnected, let first = mine.first, let img = Library.image(atPath: first.path, known: Layouts.everyFolder()) {
                    self.show(img, on: keys)
                }
                return
            }
            self.updateLayout { l in
                l.queue = Queue.ordered(items, random: random); l.done = nil; l.showing = 0
                l.source = s; l.shuffleFrom = nil
            }
            self.resolveQueue()
            if !self.shuffleOn { self.setShuffleOn(true, startNow: false) }
            self.say("Now playing “\(s.name)”, \(items.count) \(items.count == 1 ? "image" : "images")")
            if self.layoutIsConnected { self.moveOn() }
        }
    }

    // Add everything on show to the end of the queue, without disturbing what is there.
    func addViewToQueue(_ aim: Aim = .unchosen) { if let s = viewAsSource { addToQueue(from: s, aim: aimKeys(aim)) } }
    // Or straight after what is showing now, to come up next.
    func playViewNext(_ aim: Aim = .unchosen) { if let s = viewAsSource { addToQueue(from: s, at: showingCount, aim: aimKeys(aim)) } }


    private func addToQueue(from s: ShuffleSource, at index: Int? = nil, aim: [String]? = nil) {
        gather(s) { [weak self] found in
            guard let self else { return }
            let items = self.aimed(found, aim)
            // Dropped at a place, everything goes there. Added to the end, what is already
            // queued is left where it is.
            let have = Set(self.queue.filter { $0.area == aim }.map(\.path))
            let wanted = index == nil ? items.filter { !have.contains($0.path) } : items
            guard !wanted.isEmpty else { self.say(items.isEmpty ? "Nothing in “\(s.name)” suits these screens" : "All of “\(s.name)” is already in the queue"); return }
            self.place(Queue.ordered(wanted, random: self.random), at: index, from: s.name)
        }
    }

    // The queue's description once it holds more than the one thing that was played.
    private func noteMixed(_ l: inout Layout, adding name: String?) {
        var s = l.source ?? Queue.everything
        if s.kind == "none" { s = ShuffleSource(kind: "mix", id: nil, name: name ?? "Your queue") }
        else if s.kind != "mix" { s = ShuffleSource(kind: "mix", id: nil, name: s.name + " and more") }
        l.source = s
    }

    // Find the images in the queue, to draw them.
    private var resolveToken = 0
    func resolveQueue() {
        resolveToken += 1
        let token = resolveToken
        let items = queue, paths = items.map(\.path), known = Layouts.everyFolder(), l = layout
        Task.detached(priority: .userInitiated) {
            var found: [String: WallImage] = [:]
            for p in paths where found[p] == nil { found[p] = Library.image(atPath: p, known: known) }
            Library.saveSizes()
            // Passed over: aimed at screens that aren't here, or not fitting these at all.
            let unsuited = l.map { l in Set(items.filter { i in
                if let first = i.area?.first { return !l.areas.contains { $0.contains(first) } }
                return found[i.path].map { Queue.place(i, $0, in: l) == nil } ?? false
            }.map(\.path)) } ?? []
            // Made to fit: not the shape of the wallpaper it goes on, so cropped hard, given
            // blurred or coloured edges, stretched, or fitted by hand.
            let adjusted = l.map { l in Set(items.filter { i in
                guard !unsuited.contains(i.path), let img = found[i.path] else { return false }
                let t: FitTarget?
                if let first = i.area?.first, let s = l.screens.first(where: { $0.key == first }) {
                    t = l.isSpanning && s.inSpan ? l.spanTarget : l.target(for: s)
                } else if Queue.place(i, img, in: l) == true {
                    t = l.spanTarget
                } else {
                    t = l.screens.first { !(l.isSpanning && $0.inSpan) }.map { l.target(for: $0) }
                }
                return t.map { Library.isMadeToFit(img, $0) } ?? false
            }.map(\.path)) } ?? []
            let result = found
            await MainActor.run {
                guard token == self.resolveToken else { return }       // a later look is on its way
                self.queueImages = result; self.queueUnsuited = unsuited; self.queueAdjusted = adjusted
                self.queueMissing = Set(paths.filter { result[$0] == nil })
            }
        }
    }

    // Particular images: at the front to show next, or at the end.
    // Hidden images are never played, whichever way they are asked for: left out, with a word.
    private func playable(_ images: [WallImage]) -> [WallImage] {
        let out = images.filter { !isHidden($0) }
        if out.count < images.count { say("Hidden images aren’t played, unhide them first", error: out.isEmpty) }
        return out
    }

    private func enqueue(_ images: [WallImage], atFront: Bool, aim: Aim = .unchosen) {
        let images = playable(images)
        guard !images.isEmpty else { return }
        let items = aimed(images.map { QueueItem(path: $0.id, span: isSpan($0), manual: true) }, aimKeys(aim))
        let paths = Set(items.map(\.path))
        let wasEmpty = queue.isEmpty
        var added = items.count
        updateLayout { l in
            var q = l.queue ?? []
            if atFront {
                // Next up means straight after what is showing now.
                let head = Array(q.prefix(min(l.showing ?? 0, q.count))).filter { !paths.contains($0.path) }
                var rest = Array(q.dropFirst(min(l.showing ?? 0, q.count)))
                rest.removeAll { paths.contains($0.path) }
                q = head + items + rest
                l.showing = head.count
            }
            else {
                let have = Set(q.map(\.path))
                let fresh = items.filter { !have.contains($0.path) }
                added = fresh.count
                q += fresh
            }
            l.queue = q
            self.noteMixed(&l, adding: nil)
        }
        resolveQueue()
        let what = images.count == 1 ? images[0].name : "\(added) images"
        say(atFront ? "\(what) is next" : (added == 0 ? "Already in the queue" : "Added \(what) to the queue"))
        if !showQueue { showQueue = true }
        if wasEmpty { showHeadIfNew(was: nil) }      // the first thing into an empty queue goes straight up
    }
    // Show Now: to the top of the queue and onto the screens. What was showing steps to the
    // back of the queue, or out of it with Repeat off.
    // One image replaces only the wallpaper it goes on; the others stay as they are.
    func showNow(_ images: [WallImage], _ aim: Aim = .unchosen) {
        let images = playable(images)
        guard !images.isEmpty else { return }
        images.forEach { refitted.remove($0.id) }
        let keys = aimKeys(aim)
        if images.count == 1, layoutIsConnected {
            if let keys { show(images[0], on: keys) } else { apply(images[0]) }
            return
        }
        showNow(aimed(images.map { QueueItem(path: $0.id, span: isSpan($0), manual: true) }, keys))
    }
    func showNow(queued id: UUID) {
        guard let item = queue.first(where: { $0.id == id }) else { return }
        // Aimed at a wallpaper: there.
        if layoutIsConnected, let img = queueImages[item.path], let n = wallpaperNumber(of: item) {
            show(img, on: wallpaperAreas[n - 1]); return
        }
        if layoutIsConnected, let img = queueImages[item.path], let l = layout {
            // As it was queued where these screens allow it, otherwise the other way.
            let span = Queue.place(item, img, in: l) ?? item.span
            if span, l.isSpanning { setSpan(img) }
            else if let s = screens.first(where: { sc in l.screens.contains { $0.key == sc.key && !(l.isSpanning && $0.inSpan) } && Queue.suits(img, l.target(for: l.screens.first { $0.key == sc.key }!)) })
                        ?? screens.first(where: { sc in l.screens.contains { $0.key == sc.key && !(l.isSpanning && $0.inSpan) } }) {
                set(img, on: s)
            } else { showNow([item]) }
            return
        }
        showNow([item])
    }
    private func showNow(_ items: [QueueItem]) {
        guard !items.isEmpty else { return }
        guard layoutIsConnected else { say("These screens aren’t connected", error: true); return }
        let paths = Set(items.map(\.path))
        updateLayout { l in
            var q = l.queue ?? []
            let was = Array(q.prefix(min(l.showing ?? 0, q.count))).filter { !paths.contains($0.path) }
            q.removeFirst(min(l.showing ?? 0, q.count))
            q.removeAll { paths.contains($0.path) }
            if l.repeatQueue ?? true { q += was }
            l.queue = items + q
            l.showing = 0
            if l.source == nil || l.source?.kind == "none" { l.source = ShuffleSource(kind: "mix", id: nil, name: "Your queue") }
        }
        resolveQueue()
        undoState = Rotator.snapshot()
        moveOn()
    }

    // Jump to an image in the queue and carry on from there. Everything that was ahead of it
    // goes to the back, in the same order, or leaves with Repeat off.
    func playFrom(queued id: UUID) {
        guard layoutIsConnected else { say("These screens aren’t connected", error: true); return }
        var jumped = false
        updateLayout { l in
            guard let q = l.queue, let i = q.firstIndex(where: { $0.id == id }), i >= (l.showing ?? 0) else { return }
            let skipped = Array(q.prefix(i))
            l.queue = Array(q.dropFirst(i)) + ((l.repeatQueue ?? true) ? skipped : [])
            l.showing = 0
            jumped = true
        }
        guard jumped else { return }
        moveOn()
    }

    func showNext(_ images: [WallImage], _ aim: Aim = .unchosen) { enqueue(images, atFront: true, aim: aim) }
    func showNext(queued id: UUID) {
        updateLayout { l in
            guard var q = l.queue, let i = q.firstIndex(where: { $0.id == id }), i >= (l.showing ?? 0) else { return }
            let item = q.remove(at: i)
            q.insert(item, at: min(l.showing ?? 0, q.count))
            l.queue = q
        }
    }
    func addToQueue(_ images: [WallImage], _ aim: Aim = .unchosen) { enqueue(images, atFront: false, aim: aim) }

    // Images, files or folders dragged onto the queue. Dragging one of several selected
    // thumbnails brings the whole selection.
    // `index` is where in the list they were dropped; nil means onto the panel in general,
    // which adds to the end.
    func dropOnQueue(_ urls: [URL], at index: Int? = nil) {
        if urls.count == 1, selection.count > 1, selection.contains(urls[0].path) {
            place(selectedImages.map { QueueItem(path: $0.id, span: isSpan($0), manual: true) }, at: index, from: nil); return
        }
        // A collection or one of this layout's folders, dragged from the sidebar: all of it.
        var urls = urls
        for u in urls {
            if u.scheme == GalleryModel.collectionScheme, let c = collections.first(where: { $0.id.uuidString == u.host || $0.id.uuidString == u.absoluteString.components(separatedBy: ":").last }) {
                addToQueue(from: ShuffleSource(kind: "collection", id: c.id, name: c.name), at: index); urls.removeAll { $0 == u }
            } else if u.isFileURL, let f = folders.first(where: { $0.path == u.path }) {
                addToQueue(from: ShuffleSource(kind: "folder", id: f.id, name: f.name, fitOnly: false), at: index); urls.removeAll { $0 == u }
            }
        }
        guard !urls.isEmpty else { return }
        withImages(in: urls) { [weak self] images in
            guard let self else { return }
            if images.isEmpty { self.say("Nothing to queue, drop images or folders", error: true) }
            else { self.place(images.map { QueueItem(path: $0.id, span: self.isSpan($0), manual: true) }, at: index, from: nil) }
        }
    }

    // Put items into the queue where they were dropped, the index counting from the top of the
    // whole queue, what is showing included. Anything already queued moves there instead of
    // appearing twice; anything showing now leaves the showing part, which shrinks to match.
    // Above what is showing means show it now.
    private func place(_ items: [QueueItem], at index: Int?, from name: String?) {
        let kept = items.filter { !hidden.contains($0.path) }
        if kept.count < items.count { say("Hidden images aren’t played, unhide them first", error: kept.isEmpty) }
        let items = kept
        guard !items.isEmpty else { return }
        if let index, index < showingCount { showNow(items); return }
        let wasEmpty = queue.isEmpty
        let paths = Set(items.map(\.path))
        updateLayout { l in
            var q = l.queue ?? []
            let head = min(l.showing ?? 0, q.count)
            let headLeaving = q.prefix(head).filter { paths.contains($0.path) }.count
            var at = min(index ?? q.count, q.count)
            at -= q.prefix(at).filter { paths.contains($0.path) }.count     // those above the drop point are about to go
            q.removeAll { paths.contains($0.path) }
            l.showing = head - headLeaving
            q.insert(contentsOf: items, at: max(min(at, q.count), head - headLeaving))
            l.queue = q
            self.noteMixed(&l, adding: name)
        }
        resolveQueue()
        let what = items.count == 1 ? (items[0].path as NSString).lastPathComponent : "\(items.count) images"
        say(name.map { "Added \(items.count) from “\($0)” to the queue" } ?? "Added \(what) to the queue")
        if !showQueue { showQueue = true }
        if wasEmpty { showHeadIfNew(was: nil) }
    }

    func removeFromQueue(_ id: UUID) {
        var wasShowing = false
        updateLayout { l in
            guard let i = l.queue?.firstIndex(where: { $0.id == id }) else { return }
            l.queue?.remove(at: i)
            if i < (l.showing ?? 0) { wasShowing = true; l.showing = 0 }
        }
        // Taking out the image on screen moves straight on to what is next in the queue.
        if wasShowing, layoutIsConnected, !queue.isEmpty { moveOn() }
    }

    // Take out this image and everything after it.
    func clearQueue(from id: UUID) {
        updateLayout { l in
            guard let i = l.queue?.firstIndex(where: { $0.id == id }) else { return }
            l.queue?.removeSubrange(i...)
            l.showing = min(l.showing ?? 0, i)
        }
    }

    // Take out what won't suit these screens. What is showing stays.
    func clearUnsuited() {
        let gone = queueUnsuited
        var n = 0
        updateLayout { l in
            let q = l.queue ?? [], head = min(l.showing ?? 0, q.count)
            let rest = q.dropFirst(head).filter { !gone.contains($0.path) }
            n = q.count - head - rest.count
            l.queue = Array(q.prefix(head)) + rest
        }
        resolveQueue()
        say(n == 0 ? "Everything in the queue fits these screens" : (n == 1 ? "Took out 1 image that doesn’t fit" : "Took out \(n) images that don’t fit"))
    }

    // Take out what has to be made to fit: cropped hard, given edges, stretched or fitted by
    // hand. What is showing stays.
    func clearAdjusted() {
        let gone = queueAdjusted
        var n = 0
        updateLayout { l in
            let q = l.queue ?? [], head = min(l.showing ?? 0, q.count)
            let rest = q.dropFirst(head).filter { !gone.contains($0.path) }
            n = q.count - head - rest.count
            l.queue = Array(q.prefix(head)) + rest
        }
        resolveQueue()
        say(n == 0 ? "Nothing in the queue needs fitting" : (n == 1 ? "Took out 1 image made to fit" : "Took out \(n) images made to fit"))
    }

    // Images whose file has gone: moved, renamed, deleted, or on a disk that isn't connected.
    func clearMissing() {
        let gone = queueMissing
        var n = 0
        updateLayout { l in
            let q = l.queue ?? [], head = min(l.showing ?? 0, q.count)
            let rest = q.dropFirst(head).filter { !gone.contains($0.path) }
            n = q.count - head - rest.count
            l.queue = Array(q.prefix(head)) + rest
        }
        resolveQueue()
        say(n == 0 ? "Everything in the queue can be found" : (n == 1 ? "Took out 1 image that can’t be found" : "Took out \(n) images that can’t be found"))
    }

    // What happens to the wallpapers as screens come and go: "off" leaves them to macOS.
    var whenScreensChange: String { Settings.shared.onScreens ? Settings.shared.whenScreensChange : "off" }
    func setWhenScreensChange(_ v: String) {
        objectWillChange.send()
        Settings.shared.onScreens = v != "off"
        if v != "off" { Settings.shared.whenScreensChange = v }
    }

    // Empty it. Nothing plays until something is played or added.
    func clearQueue() {
        let n = queue.count
        updateLayout { l in l.queue = []; l.done = nil; l.showing = 0; l.source = Queue.nothing }
        queueImages = [:]
        say(n == 0 ? "The queue is already empty" : "Cleared the queue")
    }

    func moveQueue(from: IndexSet, to: Int) {
        let head = queue.first?.path
        updateLayout { l in
            var q = l.queue ?? []
            let wasShowing = Set(q.prefix(min(l.showing ?? 0, q.count)).map(\.id))
            q.move(fromOffsets: from, toOffset: to)
            if let first = q.first, !wasShowing.contains(first.id), !wasShowing.isEmpty {
                // Something else has been dragged to the top: it is about to be shown, so what
                // was showing steps aside to the back, or out if Repeat is off.
                let old = q.filter { wasShowing.contains($0.id) }
                q.removeAll { wasShowing.contains($0.id) }
                if l.repeatQueue ?? true { q += old }
                l.showing = 0
            }
            l.queue = q
        }
        showHeadIfNew(was: head)
    }

    // Random order, or in order by name. Applies to what is waiting now and to each time round.
    func setRandom(_ on: Bool) {
        updateLayout { l in
            // Reorder what is waiting; what is showing stays at the head.
            let q = l.queue ?? [], n = min(l.showing ?? 0, q.count)
            l.inOrder = !on
            l.queue = Array(q.prefix(n)) + Queue.ordered(Array(q.dropFirst(n)), random: on)
        }
        say(on ? "Shuffle on" : "Shuffle off, playing in name order")
    }

    // Repeat: an image shown goes to the end of the queue. Off, it leaves, and the queue
    // comes to an end.
    var repeatOn: Bool { layout?.repeatQueue ?? true }
    func setRepeat(_ on: Bool) {
        updateLayout { $0.repeatQueue = on }
        say(on ? "Repeat on" : "Repeat off")
    }

    // Putting something at the head of the queue by hand is asking to see it: show it now,
    // unless it is what is already on screen.
    private func showHeadIfNew(was oldHead: String?) {
        guard layoutIsConnected, let head = queue.first, head.path != oldHead, current[head.path] == nil else { return }
        moveOn()
    }

    func next() { shuffleNow() }
    // What was just put at the head of the queue by hand, onto the screens.
    private func moveOn() {
        undoState = Rotator.snapshot()
        AppDelegate.shared.change(chosen: true)
    }
    func previous() {
        if Rotator.previous() { pending = nil; refitted = []; syncLayouts(); refreshCurrent(); say("Back to the previous wallpapers") }
        else { say("Nothing earlier to go back to") }
    }

    // MARK: Folders    // MARK: Folders    // MARK: Folders

    // Folders added to other layouts but not this one, each with the layouts that use it.
    var foldersElsewhere: [(folder: Folder, usedBy: String)] {
        let here = Set(folders.map(\.path))
        return Layouts.everyFolder().filter { !here.contains($0.path) }.map { f in
            let names = layouts.filter { l in l.folders.contains { $0.path == f.path } }.map(\.name)
            return (f, names.joined(separator: ", "))
        }
    }

    func addExisting(_ f: Folder) {
        guard !folders.contains(where: { $0.path == f.path }) else { return }
        let copy = Folder(name: f.name, path: f.path, use: f.use, auto: true)
        updateLayout { $0.folders.append(copy) }
        reload()
        tab = copy.id.uuidString
    }

    func chooseFolders() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = true
        p.message = "Choose folders of wallpapers"
        p.prompt = "Add"
        if p.runModal() == .OK { addFolders(p.urls) }
    }

    // From the open panel, or folders dragged in from the Finder.
    // Dropped on the images: in a collection, into it; otherwise folders join this layout.
    // Thumbnails dragged across the grid itself are let be.
    func dropOnGallery(_ urls: [URL]) -> Bool {
        guard !draggedFromGrid(urls) else { return false }
        if let c = currentCollection { addFiles(urls, to: c.id); return true }
        return dropFolders(urls)
    }
    // Folders join this layout. Images can't: the app never copies files into folders, so
    // they are pointed to the collections.
    @discardableResult func dropFolders(_ urls: [URL]) -> Bool {
        let folders = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
        if !folders.isEmpty { addFolders(folders) }
        if folders.count < urls.count { say("Images go in collections, drop on one in the sidebar", error: folders.isEmpty) }
        return !urls.isEmpty
    }
    // What is being dragged is thumbnails from the grid, on their way somewhere else.
    func draggedFromGrid(_ urls: [URL]? = nil) -> Bool {
        let list = urls ?? (NSPasteboard(name: .drag).readObjects(forClasses: [NSURL.self]) as? [URL] ?? [])
        let here = Set(shown.map(\.id))
        return !list.isEmpty && list.allSatisfy { here.contains($0.path) }
    }

    func addFolders(_ urls: [URL]) {
        Access.remember(urls)
        var list = folders
        var first: Folder?
        for u in urls where !list.contains(where: { $0.path == u.path }) {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let f = Folder(name: u.lastPathComponent, path: u.path, use: Library.guessUse(u))
            list.append(f)
            if first == nil { first = f }
        }
        guard let first else { return }
        updateLayout { $0.folders = list }
        reload()
        tab = first.id.uuidString
    }

    func update(_ id: UUID, _ change: (inout Folder) -> Void) {
        var list = folders
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        let before = list[i]
        change(&list[i])
        updateLayout { $0.folders = list }
        if before.use != list[i].use || before.path != list[i].path || before.subfolders != list[i].subfolders { reload() }
    }

    // Offsets are within the user's own folders, as the sidebar lists them.
    func moveFolders(from: IndexSet, to: Int) {
        var list = ownFolders
        list.move(fromOffsets: from, toOffset: to)
        updateLayout { l in l.folders = list + l.folders.filter { $0.source != nil } }
    }

    func remove(_ id: UUID) {
        updateLayout { l in
            l.folders.removeAll { $0.id == id }
            for i in l.screens.indices where l.screens[i].folder == id { l.screens[i].folder = nil }
            if l.spanFolder == id { l.spanFolder = nil }
        }
        reload()
    }

    // Folders macOS won't let the app read until the user chooses them, once: added before
    // the app was sandboxed, or their permission lost.
    func needsAccess(_ f: Folder) -> Bool { !Access.allowed(f.path) }

    // Point a folder that has moved at its new place, in every layout that uses it. Or, for
    // one that needs permission, choose it to allow access.
    func locate(_ f: Folder) {
        let locked = needsAccess(f)
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false
        if locked {
            p.directoryURL = f.url
            p.message = "Click Allow to let Wallpaper Rail read “\(f.name)”"
            p.prompt = "Allow"
        } else {
            p.message = "Where is “\(f.name)” now?"
            p.prompt = "Use This Folder"
        }
        guard p.runModal() == .OK, let u = p.url else { return }
        Access.remember([u])
        // The folder itself, or one it's in: readable now, nothing has moved.
        if u.path == f.path || f.path.hasPrefix(u.path + "/") {
            if locked { reload(); say("Wallpaper Rail can read “\(f.name)” now") }
            return
        }
        // Still where it was, so not moved: the wrong folder was chosen.
        if locked, FileManager.default.fileExists(atPath: f.path) {
            say("Choose “\(f.name)” itself to allow access", error: true)
            return
        }
        // In every layout, with everything saved about its images.
        let n = Library.moveFolder(from: f.path, to: u.path)
        adjustments = UserDefaults.standard.dictionary(forKey: "adjustments") as? [String: [Double]] ?? [:]
        reload()
        say(n > 0 ? "Found “\(f.name)”, with its collections and settings" : "Found “\(f.name)”")
    }

    // MARK: Setting wallpapers

    func canSpan() -> Bool { Layouts.current().spanMembers.count >= 2 }

    // Whether setting an image means stretching it across the spanning screens.
    func spans(_ img: WallImage) -> Bool { layoutIsConnected && isSpan(img) }

    // The screen a separate image goes on: the one picked in the preview above the grid.
    func primaryScreen(for img: WallImage) -> ScreenInfo? {
        screens.first { $0.key == areaKey(for: img) } ?? screens.first
    }

    func set(_ img: WallImage, on target: ScreenInfo?) {
        let targets = target.map { [$0] } ?? screens
        if targets.isEmpty { say("That screen is no longer connected", error: true); return }
        undoState = Rotator.snapshot()
        var done: [String: URL] = [:]
        for s in targets {
            do {
                try Rotator.setImage(img.url, on: s.screen)
                done[s.key] = img.url
                Library.log("gallery: \(s.name): \(img.name)")
                Library.recordUse(img.id, label: "gallery \(s.name)")
            } catch {
                Library.log("FAILED \(s.name): \(img.url.path) — \(error.localizedDescription)")
                say("Couldn’t set the wallpaper on \(s.name)", error: true); return
            }
        }
        finishSet(target.map { "Set on \($0.name)" } ?? "Set on all \(targets.count) screens", files: done)
    }

    func setSpan(_ img: WallImage) {
        let members = Layouts.current().spanMembers
        guard members.count >= 2 else {
            say("No screens share a spanning image yet", error: true); return
        }
        undoState = Rotator.snapshot()
        Task.detached(priority: .userInitiated) {       // cutting a large image takes a moment
            let pieces = Library.pieces(img, for: members)
            await MainActor.run {
                guard let pieces else { self.say("Couldn't fit \(img.name) across the screens", error: true); return }
                for s in Screens.all() { if let u = pieces[s.key] { try? Rotator.setImage(u, on: s.screen) } }
                Library.log("gallery: span: \(img.name)")
                Library.recordUse(img.id, label: "gallery span")
                self.finishSet("Set across \(members.count) screens", files: pieces)
            }
        }
    }

    private func finishSet(_ message: String, files: [String: URL]) {
        Layouts.updateCurrent { $0.changedAt = Date() }
        AppDelegate.shared.schedule()   // the choice lasts a full interval before the next change
        Rotator.syncHeadToScreen(adding: true, justSet: files)      // what was just put up is now the head of the queue
        if let a = aiming {
            aiming = nil
            updateLayout { l in
                guard var q = l.queue, let i = q.prefix(l.showing ?? 0).firstIndex(where: { $0.path == a.path }) else { return }
                q[i].area = a.keys
                l.queue = q
            }
        }
        syncLayouts()
        resolveQueue()
        uses = Library.readUses()
        refreshCurrent(justSet: files)
        say(message, undo: true)
    }

    func setPrimary(_ img: WallImage) {
        if spans(img) { setSpan(img) } else if let s = primaryScreen(for: img) { set(img, on: s) }
    }

    // Whether an image is a different shape from where it is going, so needs cropping or stretching.
    func needsAdjusting(_ img: WallImage) -> Bool {
        guard let t = target(for: img), img.w > 0, img.h > 0 else { return false }
        return abs((CGFloat(img.w) / CGFloat(img.h)) / t.ratio - 1) > 0.02
    }


    // MARK: Adjusting an image to a shape it doesn't match

    private func adjustmentKey(_ img: WallImage) -> String { Library.adjustmentKey(img, ratio: target(for: img)?.ratio ?? 0) }

    // How an image is made to fit where it is going: as chosen, or else the automatic way.
    func adjustment(for img: WallImage) -> Adjustment {
        if let saved = adjustments[adjustmentKey(img)].flatMap(Adjustment.init(stored:)) { return saved }
        return automaticAdjustment(for: img)
    }
    func automaticAdjustment(for img: WallImage) -> Adjustment {
        target(for: img).map { Library.automatic(for: img, target: $0) } ?? Adjustment()
    }
    // On a particular wallpaper when given one, as in the Preview; otherwise where the gallery sends it.
    func isAdjustedByHand(_ img: WallImage, on t: FitTarget? = nil) -> Bool { adjustments[key(img, on: t)] != nil }
    private func key(_ img: WallImage, on t: FitTarget?) -> String { t.map { Library.adjustmentKey(img, ratio: $0.ratio) } ?? adjustmentKey(img) }

    // How it fits a particular wallpaper, such as one in the Preview that isn't the one picked.
    func adjustment(for img: WallImage, on t: FitTarget) -> Adjustment {
        adjustments[Library.adjustmentKey(img, ratio: t.ratio)].flatMap(Adjustment.init(stored:)) ?? Library.automatic(for: img, target: t)
    }

    // `t` is the wallpaper's shape, when it isn't where the gallery would send the image.
    func setAdjustment(_ img: WallImage, mode: FitMode? = nil, position: Double? = nil, zoom: Double? = nil, cross: Double? = nil, on t: FitTarget? = nil) {
        var a = t.map { adjustment(for: img, on: $0) } ?? adjustment(for: img)
        if let mode { a.mode = mode }
        if let position { a.position = min(max(position, 0), 1) }
        if let zoom { a.zoom = min(max(zoom, 1), 4) }
        if let cross { a.cross = min(max(cross, 0), 1) }
        let key = t.map { Library.adjustmentKey(img, ratio: $0.ratio) } ?? adjustmentKey(img)
        let automatic = t.map { Library.automatic(for: img, target: $0) } ?? automaticAdjustment(for: img)
        // Back to how it would be anyway: nothing to remember.
        adjustments[key] = a == automatic ? nil : a.stored
        UserDefaults.standard.set(adjustments, forKey: "adjustments")
        Library.adjustmentsChanged()
        noteRefit(img)
    }

    // Images on screen whose fit has been changed since they went up: the change is only
    // previewed until Apply puts them up that way.
    @Published private(set) var refitted: Set<String> = []
    private func noteRefit(_ img: WallImage) { if current[img.id] != nil || draft.values.contains(img.id) { refitted.insert(img.id) } }
    func applyRefit(_ img: WallImage) {
        refitted.remove(img.id)
        apply(img)
    }
    func resetAdjustment(_ img: WallImage, on t: FitTarget? = nil) {
        adjustments[key(img, on: t)] = nil
        UserDefaults.standard.set(adjustments, forKey: "adjustments")
        Library.adjustmentsChanged()
        noteRefit(img)
    }

    // Each spanning screen within the spanned area, as fractions of it, for drawing the seams.
    var spanSeams: [CGRect] { spanSeams(always: false) }
    func spanSeams(always: Bool) -> [CGRect] {
        guard let l = layout, always || l.isSpanning, let u = l.spanUnion else { return [] }
        return l.spanMembers.map { s in
            CGRect(x: (s.x - u.minX) / u.width, y: (s.y - u.minY) / u.height, width: s.w / u.width, height: s.h / u.height)
        }
    }

    // What the pill on a thumbnail says: the image's shape and size, and how it suits the target.
    func quality(of img: WallImage) -> Quality {
        quality(of: img, on: target(for: img), named: targetName(for: img), adjustment: adjustment(for: img))
    }
    // As it would be on one wallpaper in particular, as the Preview shows each.
    func quality(of img: WallImage, on t: FitTarget) -> Quality {
        quality(of: img, on: t, named: "this wallpaper", adjustment: adjustment(for: img, on: t))
    }
    private func quality(of img: WallImage, on target: FitTarget?, named targetName: String, adjustment a: Adjustment) -> Quality {
        guard img.w > 0, img.h > 0 else { return Quality(shape: "", size: "", state: .good, note: "") }
        let r = Double(img.w) / Double(img.h)
        let shape = Library.shapeName(w: img.w, h: img.h)
        let size = img.w >= 3000 ? "\(Int((Double(img.w) / 1000).rounded()))K" : "\(img.h)p"
        guard let t = target else { return Quality(shape: shape, size: size, state: .good, note: "") }
        let theirs = Double(t.w) / Double(t.h)
        let lost = 1 - min(r / theirs, theirs / r)
        let enlarged = Library.enlargement(of: img, on: t, a)
        if a.mode == .tile {
            let how = r < theirs ? "side by side" : "one above another"
            if enlarged > 1.5 { return Quality(shape: shape, size: size, state: .soft, note: "Repeated \(how), enlarged \(String(format: "%.1f", enlarged))×") }
            return Quality(shape: shape, size: size, state: .crop, note: "Repeated \(how) on \(targetName)")
        }
        if a.mode.showsWhole {
            let how = a.mode == .blur ? "with blurred edges" : "with coloured edges"
            if enlarged > 1.5 { return Quality(shape: shape, size: size, state: .soft, note: "Whole image \(how), enlarged \(String(format: "%.1f", enlarged))×") }
            return Quality(shape: shape, size: size, state: .crop, note: "Whole image \(how) on \(targetName)")
        }
        if img.pairURL != nil && !t.spanning || lost > 0.15 || a.zoom > 1 {
            if enlarged > 1.5 { return Quality(shape: shape, size: size, state: .soft, note: "Enlarged \(String(format: "%.1f", enlarged))× on \(targetName), will look soft") }
            return Quality(shape: shape, size: size, state: .crop,
                           note: a.stretch ? "Stretched to fit \(targetName)" : "\(Int((lost * 100).rounded()))% is cropped away on \(targetName)")
        }
        if enlarged > 1.5 { return Quality(shape: shape, size: size, state: .soft, note: "Low resolution, enlarged \(String(format: "%.1f", enlarged))× on \(targetName)") }
        return Quality(shape: shape, size: size, state: .good, note: "Fits \(targetName)")
    }

    // Set an image the way its thumbnail shows it: cropped where its frame was put, or
    // stretched. An untouched image of the right shape takes the ordinary path.
    func apply(_ img: WallImage) {
        guard playable([img]).count == 1 else { return }
        guard layoutIsConnected, let t = target(for: img) else { setPrimary(img); return }
        let adj = adjustment(for: img)
        let halvesOnOneScreen = img.pairURL != nil && !t.spanning     // needs putting back together first
        guard halvesOnOneScreen || adj != Adjustment() else { setPrimary(img); return }
        let members = t.spanning ? Layouts.current().spanMembers : []
        let screen = stripTarget(for: img)
        undoState = Rotator.snapshot()
        Task.detached(priority: .userInitiated) {
            let file = Library.adjusted(img, target: t, adj)
            var pieces: [String: URL]?
            if let file, t.spanning {
                let made = WallImage(folder: img.folder, name: img.name, modified: img.modified, url: file, pairURL: nil)
                pieces = Library.pieces(made, for: members)
            }
            let cut = pieces
            await MainActor.run {
                guard let file else { self.say("Couldn’t prepare \(img.name)", error: true); return }
                var done: [String: URL] = [:]
                if t.spanning {
                    guard let cut else { self.say("Couldn’t fit \(img.name) across the screens", error: true); return }
                    for s in Screens.all() { if let u = cut[s.key] { try? Rotator.setImage(u, on: s.screen) } }
                    done = cut
                } else if let screen {
                    do { try Rotator.setImage(file, on: screen.screen); done[screen.key] = file }
                    catch {
                        Library.log("FAILED \(screen.name): \(file.path) — \(error.localizedDescription)")
                        self.say("Couldn’t set the wallpaper on \(screen.name)", error: true); return
                    }
                }
                Library.log("gallery: \(adj.mode.title.lowercased()): \(img.name)")
                Library.recordUse(img.id, label: "gallery adjusted")
                self.finishSet(t.spanning ? "Set across \(members.count) screens" : "Set on \(screen?.name ?? "the screen")", files: done)
            }
        }
    }

    // New wallpapers on every connected screen, from this window.
    func shuffleNow() {
        undoState = Rotator.snapshot()
        AppDelegate.shared.change()
    }

    // Called when any shuffle finishes, wherever it was started.
    func shuffled(problem: String?, byHand: Bool) {
        uses = Library.readUses()
        // Forward by hand moves the preview on too; on the timer, only what wasn't changed in it.
        if byHand { pending = nil; refitted = [] }
        else { refitted = refitted.filter { draft.values.contains($0) } }   // a new fit for something no longer up
        // A change puts the screens up as they are grouped now, so Revert has nothing to go back to.
        screensBefore = nil
        refreshCurrent()
        syncLayouts()
        resolveQueue()
        if let problem { say(problem, error: true) }
        else if byHand { say("Next wallpapers", undo: !undoState.isEmpty) }
    }

    // MARK: What fits

    // Where an image chosen now would go: the wallpaper picked in the strip, which is the
    // shared one unless another was clicked. The gallery is filtered to suit it.
    var target: FitTarget? {
        guard let l = layout else { return nil }
        if chosenIsSpan, let t = l.spanTarget { return t }
        return l.screens.first { $0.key == stripTargetKey }.map { l.target(for: $0) }
    }
    var targetName: String {
        guard let l = layout, let t = target else { return "these screens" }
        if t.spanning { return t.name }
        return l.screens.count > 1 ? "Screen \(stripTargetKey.map { area(of: $0) } ?? 1)" : "this screen"
    }
    private var chosenIsSpan: Bool {
        guard let l = layout, l.isSpanning, let k = stripTargetKey else { return false }
        return l.spanMembers.contains { $0.key == k }
    }

    // The wallpaper one image goes on. In a folder, the one picked, since the folder is
    // narrowed to what suits it. In a collection, the one picked if it was, otherwise the one
    // the image suits best: the shared wallpaper, then a screen of its own.
    func areaKey(for img: WallImage) -> String? {
        guard let l = layout else { return nil }
        if !inCollection || targetScreen != nil { return stripTargetKey }
        let alone = l.screens.filter { !(l.isSpanning && $0.inSpan) }.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        if l.isSpanning, let t = l.spanTarget, Queue.suits(img, t) { return l.spanMembers.first?.key }
        if let s = alone.first(where: { Queue.suits(img, l.target(for: $0)) }) { return s.key }
        return l.isSpanning ? l.spanMembers.first?.key : alone.first?.key
    }
    func isSpan(_ img: WallImage) -> Bool {
        guard let l = layout, l.isSpanning, let k = areaKey(for: img) else { return false }
        return l.spanMembers.contains { $0.key == k }
    }
    func target(for img: WallImage) -> FitTarget? {
        guard let l = layout else { return nil }
        if isSpan(img), let t = l.spanTarget { return t }
        return l.screens.first { $0.key == areaKey(for: img) }.map { l.target(for: $0) }
    }
    func targetName(for img: WallImage) -> String {
        guard let l = layout, let t = target(for: img) else { return "these screens" }
        if t.spanning { return t.name }
        return l.screens.count > 1 ? "Screen \(areaKey(for: img).map { area(of: $0) } ?? 1)" : "this screen"
    }
    private var screenRatio: CGFloat {
        guard let l = layout, let s = l.screens.first(where: { $0.key == stripTargetKey }) else { return 16.0 / 9.0 }
        return l.target(for: s).ratio
    }
    // Thumbnails are cropped to the shape of where they are going, so the grid shows each
    // image as it would appear. A collection's cells are screen-shaped, with spanned images
    // drawn whole inside them.
    var cellRatio: CGFloat { (inCollection ? screenRatio : (target?.ratio ?? 16.0 / 9.0)) }
    // Wide shapes get wider cells and tall ones narrower, so rows stay a similar height.
    var cellMinWidth: CGFloat { thumbWidth * (cellRatio >= 2.6 ? 1.8 : (cellRatio < 1 ? 0.7 : 1)) }

    func zoom(by factor: CGFloat) {
        thumbWidth = min(max(thumbWidth * factor, Self.thumbRange.lowerBound), Self.thumbRange.upperBound)
    }
    var fitSummary: String {
        let total = counts[tab] ?? 0
        if total == 0 { return "No images" }
        return fitCount == total ? "All \(total) fit \(targetName)" : "\(fitCount) of \(total) fit \(targetName)"
    }

    // MARK: The screens preview above the grid

    // The one selected image, which the preview draws onto the screens.
    var stripImage: WallImage? { selection.count == 1 ? shown.first { selection.contains($0.id) } : (selection.isEmpty ? selectedQueueImage : nil) }

    // Whether the strip draws the shared wallpaper: for the selected image, where it goes;
    // with none selected, the wallpaper picked.
    var stripSpan: Bool { layoutIsConnected && (stripImage.map(isSpan) ?? chosenIsSpan) }

    // The wallpaper picked in the strip: the one clicked, else the shared one, else screen 1.
    var stripTargetKey: String? {
        let all = layout?.screens ?? []
        if let t = targetScreen, all.contains(where: { $0.key == t }) { return t }
        if let l = layout, l.isSpanning, let k = l.spanMembers.first?.key { return k }
        return all.min { ($0.x, $0.y) < ($1.x, $1.y) }?.key
    }

    func stripTarget(for img: WallImage) -> ScreenInfo? {
        screens.first { $0.key == areaKey(for: img) } ?? primaryScreen(for: img)
    }

    func applyStrip() { applyPending() }

    // The wallpaper picked in the strip, for the strip's buttons: where the selected images go.
    func stripAim(for img: WallImage?) -> Aim {
        let areas = wallpaperAreas
        guard areas.count > 1, let k = img.flatMap({ areaKey(for: $0) }) ?? stripTargetKey,
              let i = areas.firstIndex(where: { $0.contains(k) }) else { return .unchosen }
        return .wallpaper(i)
    }
    // What the wallpaper picked in the strip is showing now, so its fit can be changed too.
    var pickedShowing: WallImage? {
        guard layoutIsConnected, let k = stripTargetKey, let file = onScreen[k],
              let id = Library.imageID(forWallpaper: file.path) else { return nil }
        return shown.first { $0.id == id } ?? queueImages[id] ?? Library.image(atPath: id, known: Layouts.everyFolder())
    }

    // MARK: Rearranging what the wallpapers show, previewed until applied

    // The strip is a draft: what each wallpaper would show, by its number less one. It starts
    // as what is on screen; choosing an image, dragging one onto a screen, swapping, copying
    // and changing a fit all change the draft, and nothing reaches the screens until Apply.
    // Only the wallpapers changed are held, so the rest follow the screens when they change.
    // nil while the draft is just what is on screen.
    @Published var pending: [Int: String]? { didSet { pendingAreas = pending == nil ? nil : wallpaperAreas; if pending == nil { rearranged = false } } }
    // A swap or a copy across the wallpapers is being looked at: an adjustment, which waits
    // for Apply. An image only chosen is drawn on its wallpaper, to be put up with Show Now.
    @Published private(set) var rearranged = false
    private var draftBase: [Int: String] {
        Dictionary(uniqueKeysWithValues: showingByWallpaper.enumerated().compactMap { i, id in id.map { (i, $0) } })
    }
    var draft: [Int: String] { Perf.measure("draft") { draftBase.merging(livePending ?? [:]) { $1 } } }
    func setDraft(_ i: Int, _ id: String) { var d = livePending ?? [:]; d[i] = id; pending = d }
    // The draft is by wallpaper number, so it holds only while the wallpapers are numbered
    // as they were when it was made: splitting or joining screens starts it afresh.
    private var pendingAreas: [[String]]?
    private var livePending: [Int: String]? { pendingAreas == wallpaperAreas ? pending : nil }
    var pickedIndex: Int? { stripTargetKey.flatMap { k in wallpaperAreas.firstIndex { $0.contains(k) } } }
    // The image the wallpaper picked in the strip would show.
    var pickedDraftImage: WallImage? { pickedIndex.flatMap { draft[$0] }.flatMap(image(id:)) }
    // Whether an adjustment is waiting for Apply: the wallpapers swapped or copied, or a new
    // fit. Choosing an image isn't one; it is shown with Show Now.
    var draftChanged: Bool { (rearranged && livePending != nil && draft != draftBase) || !refitted.isEmpty }
    // A wallpaper whose draft is just what it shows now, as it shows it.
    func draftIsShowing(_ i: Int) -> Bool {
        guard let id = draft[i] else { return true }
        return draftBase[i] == id && !refitted.contains(id)
    }
    private var placing = false     // putting an image on a particular wallpaper by hand

    // Clicking a wallpaper in the strip picks it, and selects the image it shows in the draft,
    // without changing anything.
    func pick(_ key: String) {
        guard let i = wallpaperAreas.firstIndex(where: { $0.contains(key) }) else { targetScreen = key; return }
        let id = draft[i]
        placing = true
        selection = id.flatMap { id in shown.contains { $0.id == id } ? [id] : nil } ?? []
        if let id { anchor = id; scrollTarget = shown.contains { $0.id == id } ? id : scrollTarget }
        placing = false
        targetScreen = key
    }

    // An image chosen in the gallery goes on the picked wallpaper in the draft.
    private func draftQueueSelection() {
        guard !placing, layoutIsConnected, let id = queueSelection, let item = queue.first(where: { $0.id == id }),
              let img = queueImages[item.path] ?? image(id: item.path),
              let k = item.area?.first ?? areaKey(for: img), let i = wallpaperAreas.firstIndex(where: { $0.contains(k) }) else { return }
        setDraft(i, img.id)
    }

    private func draftSelection() {
        guard !placing, selection.count == 1, layoutIsConnected, let img = shown.first(where: { selection.contains($0.id) }),
              let k = areaKey(for: img), let i = wallpaperAreas.firstIndex(where: { $0.contains(k) }) else { return }
        setDraft(i, img.id)
        if inCollection { targetScreen = k }
    }

    // What each wallpaper shows now, in number order.
    private var showingByWallpaper: [String?] {
        wallpaperAreas.map { keys in onScreen[keys[0]].flatMap { Library.imageID(forWallpaper: $0.path) } }
    }
    // Looked up once and remembered until the folders are read again: the strip asks on
    // every redraw, and the last resort reads the disk.
    func image(id: String) -> WallImage? {
        if let hit = looked[id] { return hit }
        let img = queueImages[id] ?? shown.first { $0.id == id } ?? Library.image(atPath: id, known: Layouts.everyFolder())
        looked[id] = img
        return img
    }
    private var looked: [String: WallImage] = [:]
    // Each wallpaper's image moves along one: with two, they trade places. It starts from what
    // the strip shows: a swap already being looked at, or what is on screen with any image
    // chosen in the gallery on its wallpaper.
    func previewSwap() {
        let d = draft
        let now = wallpaperAreas.indices.map { d[$0] }
        guard now.count > 1 else { return }
        // A wallpaper showing something from outside your folders has nothing to hand on.
        guard !now.contains(nil) else { say("Can’t swap an image from outside your folders", error: true); return }
        let moved = [now[now.count - 1]] + now.dropLast()
        var p: [Int: String] = [:]
        for (i, id) in moved.enumerated() { if let id { p[i] = id } }
        pending = p
        rearranged = true
    }
    // One image on every wallpaper: the one chosen, or the one on the wallpaper picked.
    func previewOnAll() {
        guard let id = pickedDraftImage?.id else { return }
        pending = Dictionary(uniqueKeysWithValues: wallpaperAreas.indices.map { ($0, id) })
        rearranged = true
    }
    // Back to what is on screen.
    func cancelPending() { pending = nil; refitted = []; selection = [] }
    // The screens made to match the draft: only the wallpapers that differ are put up.
    func applyPending() {
        guard layoutIsConnected, draftChanged else { return }
        let d = draft, areas = wallpaperAreas
        let changed = areas.indices.filter { !draftIsShowing($0) }
        pending = nil; refitted = []
        guard !changed.isEmpty else { return }
        undoState = Rotator.snapshot()
        Rotator.put(changed.compactMap { i in d[i].map { (areas[i], $0) } }) { [weak self] files in
            guard let self else { return }
            Layouts.updateCurrent { $0.changedAt = Date() }
            AppDelegate.shared.schedule()
            self.syncLayouts(); self.resolveQueue()
            self.refreshCurrent(justSet: files)
            self.say("Done", undo: true)
        }
    }

    // The images the strip's buttons act on: the one or several selected.
    // What the Preview's buttons act on: what it shows, the images picked in the grid or else
    // the one picked in Up Next.
    var stripTargets: [WallImage] { pickedImages }
    // Picked in Up Next: moved within the queue rather than added to it again.
    var stripQueued: UUID? { selection.isEmpty && selectedQueueImage != nil ? queueSelection : nil }
    // What the Preview shows, now, next or at the end, for the wallpaper picked.
    func showChosenNow() { if let q = stripQueued { showNow(queued: q) } else { showNow(stripTargets, stripAim(for: stripTargets.first)) } }
    func showChosenNext() { if let q = stripQueued { showNext(queued: q) } else { showNext(stripTargets, stripAim(for: stripTargets.first)) } }
    func queueChosen() { addToQueue(stripTargets, stripAim(for: stripTargets.first)) }

    // An image dropped on a screen in the strip: chosen for that wallpaper and drawn there,
    // but nothing is shown or queued until a button says so. A file from outside the gallery
    // can't be chosen, so it goes up straight away.
    func preview(_ urls: [URL], onScreen key: String) -> Bool {
        guard let u = urls.first else { return false }
        let ids = urls.count == 1 && selection.count > 1 && selection.contains(u.path) ? selection : Set(urls.map(\.path))
        guard ids.allSatisfy({ id in shown.contains { $0.id == id } }) else { return drop(urls, onScreen: key) }
        placing = true
        selection = ids; anchor = u.path
        placing = false
        targetScreen = key
        if let i = wallpaperAreas.firstIndex(where: { $0.contains(key) }) { setDraft(i, u.path) }
        return true
    }

    // Images dropped on a screen in Up Next: the first goes up on that
    // screen's wallpaper now, and any others come next for it.
    func drop(_ urls: [URL], onScreen key: String) -> Bool {
        Access.remember(urls)
        var images: [WallImage]
        if urls.count == 1, selection.count > 1, selection.contains(urls[0].path) { images = selectedImages }
        else {
            let known = Layouts.everyFolder()
            images = urls.compactMap { u in shown.first { $0.id == u.path } ?? Library.image(atPath: u.path, known: known) }
        }
        images = playable(images)
        guard let first = images.first, layoutIsConnected else { return false }
        let areas = wallpaperAreas
        let aim: Aim = areas.count > 1 ? (areas.firstIndex { $0.contains(key) }.map { .wallpaper($0) } ?? .unchosen) : .unchosen
        if case .wallpaper(let i) = aim { show(first, on: areas[i]) } else { targetScreen = key; apply(first) }
        if images.count > 1 { showNext(Array(images.dropFirst()), aim) }
        // Left selected on that wallpaper, so its fit can be changed straight after.
        if shown.contains(where: { $0.id == first.id }) {
            selection = [first.id]; anchor = first.id
            targetScreen = key
        }
        return true
    }

    // Screens are numbered left to right, then top to bottom, as they are arranged.
    func number(of key: String) -> Int {
        let order = (layout?.screens ?? []).sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        return (order.firstIndex { $0.key == key } ?? 0) + 1
    }

    // What the gallery numbers: the places a wallpaper goes. The spanning screens are one of
    // them, numbered where the span begins; each other screen is one. The Screens page and
    // Identify Screens number the screens themselves instead.
    func area(of key: String) -> Int {
        guard let l = layout else { return 1 }
        var places: [(key: String, x: Double, y: Double)] = []
        let span = l.isSpanning ? l.spanUnion : nil
        if let u = span { places.append(("span", u.minX, u.minY)) }
        for s in l.screens where span == nil || !s.inSpan { places.append((s.key, s.x, s.y)) }
        let order = places.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        let mine = span != nil && l.screens.contains { $0.key == key && $0.inSpan } ? "span" : key
        return (order.firstIndex { $0.key == mine } ?? 0) + 1
    }

    // The wallpapers, in number order, each the screens that share it, in screen order.
    // Asked for constantly while drawing, so worked out once for each arrangement.
    var wallpaperAreas: [[String]] {
        Perf.measure("wallpaperAreas") {
            guard let l = layout else { return [] }
            if let c = areaCache, c.screens == l.screens, c.spanning == l.isSpanning { return c.areas }
            let a = areasNow
            areaCache = (l.screens, l.isSpanning, a)
            return a
        }
    }
    private var areaCache: (screens: [LayoutScreen], spanning: Bool, areas: [[String]])?
    private var areasNow: [[String]] {
        guard let l = layout else { return [] }
        let byArea = Dictionary(grouping: l.screens.map(\.key)) { area(of: $0) }
        return byArea.keys.sorted().map { n in byArea[n]!.sorted { number(of: $0) < number(of: $1) } }
    }

    // Set which screens share a wallpaper. Returns why not, when it can't be done.
    @discardableResult
    func setWallpaperAreas(_ areas: [[String]]) -> String? {
        guard let l = layout else { return nil }
        let shared = areas.filter { $0.count > 1 }
        if shared.count > 1 { return "Only one wallpaper can span several screens" }
        if let g = shared.first, !Layouts.touching(g, in: l.screens) { return "Screens sharing a wallpaper must be side by side" }
        noteScreensBefore()
        updateLayout { l in
            for i in l.screens.indices { l.screens[i].inSpan = shared.first?.contains(l.screens[i].key) ?? false }
            if !shared.isEmpty { l.span = true }
        }
        recompute()
        forgetScreensBeforeIfSame()
        resolveQueue()          // what fits depends on which screens share
        return nil
    }

    // Changes on the Screens page wait for Apply, as the gallery's preview does. Only while the
    // screens are connected: otherwise there is nothing on screen to change.
    var screensChanged: Bool { screensBefore != nil && screensBefore?.id == layoutID && layoutIsConnected }

    private func noteScreensBefore() {
        guard layoutIsConnected, let l = layout, screensBefore?.id != l.id else { return }
        screensBefore = l
    }

    private func forgetScreensBeforeIfSame() {
        guard let b = screensBefore, let l = layout, b.id == l.id else { return }
        if b.screens == l.screens && b.span == l.span && b.custom == l.custom { screensBefore = nil }
    }

    // Put what is showing on the new wallpapers, arranged and grouped as now.
    func applyScreens() {
        screensBefore = nil
        guard layoutIsConnected else { return }
        Rotator.regroup { [weak self] files in
            guard let self else { return }
            self.syncLayouts(); self.resolveQueue()
            self.refreshCurrent(justSet: files)
        }
    }

    func revertScreens() {
        guard let b = screensBefore, b.id == layoutID else { screensBefore = nil; return }
        screensBefore = nil
        updateLayout { l in l.screens = b.screens; l.span = b.span; l.custom = b.custom }
        recompute()
        resolveQueue()
    }

    // A screen dragged onto a wallpaper, or onto New Wallpaper (index past the end).
    // How many wallpapers: one more splits a screen off the shared one, one fewer joins a
    // screen to it. The screen chosen is the one at the end that keeps the rest touching.
    func setWallpaperCount(_ n: Int) {
        guard let l = layout else { return }
        var areas = wallpaperAreas
        let order = l.screens.sorted { ($0.x, $0.y) < ($1.x, $1.y) }.map(\.key)
        while areas.count < n, let i = areas.firstIndex(where: { $0.count > 1 }) {
            let g = areas[i]
            guard let leave = g.reversed().first(where: { k in Layouts.touching(g.filter { $0 != k }, in: l.screens) }) else { break }
            areas[i].removeAll { $0 == leave }
            areas.append([leave])
        }
        while areas.count > n {
            // Join a lone screen to the shared wallpaper, or, with none shared yet, the two lone
            // screens most alike that touch: a matching pair of monitors before a laptop.
            var done = false
            if let s = areas.firstIndex(where: { $0.count > 1 }) {
                for k in order {
                    guard let j = areas.firstIndex(of: [k]), Layouts.touching(areas[s] + [k], in: l.screens) else { continue }
                    areas[s].append(k); areas.remove(at: j); done = true; break
                }
            } else {
                let size = Dictionary(uniqueKeysWithValues: l.screens.map { ($0.key, $0.pxW * 100_000 + $0.pxH) })
                var pairs: [(String, String)] = []
                for (i, a) in order.enumerated() { for b in order.dropFirst(i + 1) where Layouts.touching([a, b], in: l.screens) { pairs.append((a, b)) } }
                if let (a, b) = pairs.first(where: { size[$0.0] == size[$0.1] }) ?? pairs.first,
                   let ja = areas.firstIndex(of: [a]), let jb = areas.firstIndex(of: [b]) {
                    areas[ja] = [a, b]; areas.remove(at: jb); done = true
                }
            }
            if !done { break }
        }
        if let problem = setWallpaperAreas(areas) { say(problem, error: true) }
    }

    // Screens left on either side of one taken from the middle each get a wallpaper of their own.
    func move(screen key: String, toWallpaper index: Int) {
        guard let l = layout else { return }
        let before = wallpaperAreas
        var areas = before.enumerated().map { i, keys in (i, keys.filter { $0 != key }) }
        if index < areas.count { areas[index].1.append(key) } else { areas.append((index, [key])) }
        // The box dropped on keeps its place; any other that was split falls into pieces.
        let target = index < before.count ? index : nil
        var result: [[String]] = []
        for (i, keys) in areas where !keys.isEmpty {
            if i == target { result.append(keys) } else { result += Layouts.pieces(keys, in: l.screens) }
        }
        if let problem = setWallpaperAreas(result) { say(problem, error: true) }
    }

    func identifyScreens() {
        var numbers: [String: Int] = [:]
        for s in layout?.screens ?? [] { numbers[s.key] = number(of: s.key) }
        Identify.show(numbers: numbers)
    }

    // MARK: Settings that are the same everywhere

    var openAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    func setOpenAtLogin(_ on: Bool) {
        objectWillChange.send()
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { Library.log("login item: \(error.localizedDescription)"); say("Couldn’t change that", error: true) }
        Settings.shared.loginItemPath = openAtLogin ? Bundle.main.bundlePath : nil
    }
}
