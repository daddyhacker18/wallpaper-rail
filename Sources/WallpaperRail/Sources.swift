import AppKit

// Online sources: places the app fetches new wallpapers from by itself. Each one downloads
// into its own folder under ~/Pictures/Wallpapers/Online, which joins every layout while the
// source is on, so its images shuffle, filter and queue like any others. Who made each image
// and its licence are kept beside it, in credits.json, and shown with it.

enum SourceKind: String, Codable, CaseIterable {
    case webb, hubble, nasa, wikimedia, custom, photos

    var title: String {
        switch self {
        case .webb: return "ESA/Webb"
        case .hubble: return "ESA/Hubble"
        case .nasa: return "NASA Image Library"
        case .wikimedia: return "Wikimedia Picture of the Day"
        case .custom: return "Custom Address"
        case .photos: return "Photos Album"
        }
    }
    var symbol: String {
        switch self {
        case .webb, .hubble: return "sparkles"
        case .nasa: return "globe.americas"
        case .wikimedia: return "photo.on.rectangle"
        case .custom: return "link"
        case .photos: return "photo.stack"
        }
    }
    // What the licence allows, in words, shown in the source's settings.
    var terms: String {
        switch self {
        case .webb, .hubble:
            return "Free under CC BY 4.0, credited with each image"
        case .nasa:
            return "Public domain, copyrighted images are skipped"
        case .wikimedia:
            return "Free licences, credited with each image"
        case .custom:
            return "Only use images you have the right to use"
        case .photos:
            return "Your own photos, kept on this Mac"
        }
    }
}

struct Source: Codable, Identifiable, Hashable {
    var id = UUID()
    var kind: SourceKind
    var name: String
    var dir: String                 // the folder name under Online, fixed when the source is made
    var on = false
    var query = ""                  // NASA: what to search for, words separated by commas. Custom: the address. Photos: the album.
    var keep = 100                  // how many downloaded images to keep, 0 = all
    var minSize = 2560              // the long side in pixels; anything smaller is skipped
    var landscapeOnly = true
    var lastFetched: Date?
    var problem: String?

    var url: URL { (kind == .photos ? PhotosSource.root : Sources.root).appendingPathComponent(dir) }
}

// Who made an image and how it may be used.
struct Credit: Codable, Hashable {
    var title: String
    var credit: String
    var licence: String
    var link: String
}

enum Sources {
    static let root = URL(fileURLWithPath: Library.home + "/Pictures/Wallpapers/Online")
    static let changed = Notification.Name("sourcesChanged")
    private static let d = UserDefaults.standard
    private static let agent = "WallpaperRail/1.0 (macOS wallpaper app; personal use)"

    // The sources, with the four free ones there from the start, turned off until wanted.
    static var all: [Source] {
        get {
            let data = d.data(forKey: "sources")
            // An online source no longer keeps everything: 500 at most, so none fills the disk.
            if let data, let list = try? JSONDecoder().decode([Source].self, from: data) {
                return list.map { s in var s = s; if s.kind != .photos, s.keep == 0 { s.keep = 500 }; return s }
            }
            // Saved straight away, so their ids stay the same from one read to the next.
            // What couldn't be read is kept aside rather than written over.
            if let data { Library.keepUnreadable(data, key: "sources") }
            let list = [SourceKind.webb, .hubble, .nasa, .wikimedia].map { k in
                var s = Source(kind: k, name: k.title, dir: k.title.replacingOccurrences(of: "/", with: " "))
                if k == .nasa { s.query = "nebula, galaxy, earth from space, aurora" }
                return s
            }
            d.set(try? JSONEncoder().encode(list), forKey: "sources")
            return list
        }
        set { d.set(try? JSONEncoder().encode(newValue), forKey: "sources") }
    }

    static func update(_ id: UUID, _ change: (inout Source) -> Void) {
        var list = all
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        let was = list[i]
        change(&list[i])
        all = list
        if was.on != list[i].on { place(list[i]) }
    }

    static func add(_ kind: SourceKind) -> Source {
        var list = all
        var name = kind.title, n = 2
        while list.contains(where: { $0.name == name || $0.dir == name }) { name = "\(kind.title) \(n)"; n += 1 }
        let s = Source(kind: kind, name: name, dir: name.replacingOccurrences(of: "/", with: " "),
                       query: kind == .nasa ? "nebula, galaxy, earth from space, aurora" : "")
        list.append(s)
        all = list
        return s
    }

    // A Photos album, on straight away: its photos are the user's own, chosen just now.
    static func add(album a: PhotosSource.Album) -> Source {
        var list = all
        var dir = Sources.safeName(a.title), n = 2
        while list.contains(where: { $0.kind == .photos && $0.dir == dir }) { dir = Sources.safeName("\(a.title) \(n)"); n += 1 }
        let s = Source(kind: .photos, name: a.title, dir: dir, on: true, query: a.id, keep: 500, minSize: 0, landscapeOnly: false)
        list.append(s)
        all = list
        place(s)
        return s
    }

    // Taking a source away leaves what it downloaded where it is, for the Finder.
    static func remove(_ id: UUID) {
        guard let s = all.first(where: { $0.id == id }) else { return }
        PhotosSource.forget(id)
        var off = s; off.on = false
        place(off)
        all = all.filter { $0.id != id }
    }

    // A source that is on has its folder in every layout; one that is off, in none.
    static func place(_ s: Source) {
        var layouts = Layouts.all
        for i in layouts.indices {
            let has = layouts[i].folders.contains { $0.source == s.id }
            if s.on, !has {
                layouts[i].folders.append(Folder(name: s.name, path: s.url.path, use: .any, source: s.id))
            } else if !s.on, has {
                layouts[i].folders.removeAll { $0.source == s.id }
            }
        }
        Layouts.all = layouts
        Layouts.invalidate()
        if s.on { try? FileManager.default.createDirectory(at: s.url, withIntermediateDirectories: true) }
    }

    // MARK: Credits

    private static var creditCache: [String: (Date, [String: Credit])] = [:]
    private static let lock = NSLock()

    static func credits(in dir: URL) -> [String: Credit] {
        let file = dir.appendingPathComponent("credits.json")
        let m = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        lock.lock(); defer { lock.unlock() }
        if let c = creditCache[dir.path], c.0 == m { return c.1 }
        let list = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: Credit].self, from: $0) } ?? [:]
        creditCache[dir.path] = (m, list)
        return list
    }

    static func credit(for img: WallImage) -> Credit? {
        let dir = img.url.deletingLastPathComponent()
        guard img.folder.source != nil || dir.path == saved.path else { return nil }
        return credits(in: dir)[img.name]
    }

    private static func saveCredits(_ list: [String: Credit], in dir: URL) {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(list).write(to: dir.appendingPathComponent("credits.json"))
    }

    // MARK: Saving

    // Images kept from a source, in a folder of the user's own, so a source clearing out its
    // older downloads never takes them away.
    static let saved = URL(fileURLWithPath: Library.home + "/Pictures/Wallpapers/Saved")

    static func isDownloaded(_ path: String) -> Bool { path.hasPrefix(root.path + "/") || path.hasPrefix(PhotosSource.root.path + "/") }
    static func savedCopy(of path: String) -> String { saved.appendingPathComponent((path as NSString).lastPathComponent).path }

    // Copies the app made in Saved that no collection, Favourites or Hidden points to any
    // more, as when an image is taken out of them all or a collection is deleted, moved to
    // the Bin, unless on screen, queued or to be put back (`keep`). Only its own, noted when made: files put there by hand are left alone. Part of
    // the daily tidy, off the main thread.
    static func tidySaved(keep: Set<String>) {
        let fm = FileManager.default
        let files = Library.images(in: saved)
        guard !files.isEmpty else { return }
        let st = Settings.shared
        var used = Set(st.favourites.map(\.path)).union(st.hiddenIDs).union(keep)
        for c in st.collections { used.formUnion(c.entries.map(\.path)) }
        savedLock.lock(); defer { savedLock.unlock() }
        var credits = credits(in: saved), n = 0
        for f in files where credits[f.lastPathComponent] != nil && !used.contains(f.path) {
            guard (try? fm.trashItem(at: f, resultingItemURL: nil)) != nil else { continue }
            credits[f.lastPathComponent] = nil; n += 1
        }
        if n > 0 { saveCredits(credits, in: saved); Library.log("moved \(n) saved copies no longer used to the Bin") }
    }

    // Saved's credits are written from the main thread and by the daily tidy.
    private static let savedLock = NSLock()

    // The path to put in a collection: a source's image is copied to Saved first, with its credit.
    static func keep(_ path: String) -> String {
        guard isDownloaded(path) else { return path }
        let fm = FileManager.default
        let dest = savedCopy(of: path)
        if !fm.fileExists(atPath: dest) {
            try? fm.createDirectory(at: saved, withIntermediateDirectories: true)
            do { try fm.copyItem(atPath: path, toPath: dest) }
            catch { Library.log("couldn't save \(path): \(error.localizedDescription)"); return path }
            // Its credit kept with it, and a note of it in any case, so the daily tidy knows
            // the copy is the app's own: anything else in Saved is never touched.
            let src = URL(fileURLWithPath: path)
            savedLock.lock(); defer { savedLock.unlock() }
            var list = credits(in: saved)
            list[src.lastPathComponent] = credits(in: src.deletingLastPathComponent())[src.lastPathComponent]
                ?? Credit(title: src.deletingPathExtension().lastPathComponent, credit: "", licence: "", link: "")
            saveCredits(list, in: saved)
            Library.log("saved from source: \(dest)")
        }
        return dest
    }

    // MARK: Fetching

    private static var running = Set<UUID>()
    private static var again = Set<UUID>()      // asked for again while running: once more after
    static func isRunning(_ id: UUID) -> Bool { lock.lock(); defer { lock.unlock() }; return running.contains(id) }

    // Every source that is on and hasn't been fetched for a day.
    static func refreshDue() {
        PhotosSource.watchIfAllowed()
        for s in all where s.on && (s.lastFetched.map { Date().timeIntervalSince($0) > 20 * 3600 } ?? true) { refresh(s.id) }
    }

    static func refresh(_ id: UUID) {
        guard let s = all.first(where: { $0.id == id }) else { return }
        lock.lock()
        guard running.insert(id).inserted else { again.insert(id); lock.unlock(); return }
        lock.unlock()
        NotificationCenter.default.post(name: changed, object: nil)
        // What can't be cleared away: on screen, next up, or to be put back later. Not the
        // whole queue: one made of everything would stop a source clearing anything.
        var inUse = Set(Screens.all().compactMap { Rotator.current(on: $0.screen)?.path })
        for l in Layouts.all {
            inUse.formUnion((l.queue ?? []).prefix(10).map(\.path))
            inUse.formUnion((l.lastShown ?? [:]).values)
            for h in l.history ?? [] { inUse.formUnion(h.values) }
        }
        let keep = inUse, fit = Settings.shared.fitDownloads ? Library.largestScreenSide() : nil
        Task.detached(priority: .utility) {
            let problem: String?, added: Int
            do { added = try await fetch(s, inUse: keep, fit: fit); problem = nil }
            catch { added = 0; problem = error.localizedDescription }
            await MainActor.run {
                lock.lock(); running.remove(id); let more = again.remove(id) != nil; lock.unlock()
                update(id) { $0.lastFetched = Date(); $0.problem = problem }
                Library.log("source \(s.name): " + (problem.map { "failed: \($0)" } ?? "\(added) new"))
                NotificationCenter.default.post(name: changed, object: nil)
                if more { refresh(id) }
            }
        }
    }

    struct Candidate {
        var url: URL
        var file: String
        var credit: Credit
        var w = 0, h = 0        // when the source says, so too-small ones aren't downloaded
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    // New images for one source, downloaded, then the oldest beyond its limit cleared away.
    // With `fit`, each is made no bigger than that many pixels on its longer side.
    private static func fetch(_ s: Source, inUse: Set<String>, fit: Int?) async throws -> Int {
        if s.kind == .photos { return try await PhotosSource.sync(s, inUse: inUse, fit: fit) }
        let fm = FileManager.default
        try fm.createDirectory(at: s.url, withIntermediateDirectories: true)
        let found: [Candidate]
        switch s.kind {
        case .webb: found = try await esa(site: "esawebb.org", label: "ESA/Webb")
        case .hubble: found = try await esa(site: "esahubble.org", label: "ESA/Hubble")
        case .nasa: found = try await nasa(s)
        case .wikimedia: found = try await wikimedia()
        case .custom: found = try await custom(s)
        case .photos: found = []
        }
        var credits = credits(in: s.url)
        var added = 0, small = 0
        for var c in found where added < 20 {
            // A name of the source's choosing, made safe: never a path out of the folder.
            c.file = safeName(c.file)
            let dest = s.url.appendingPathComponent(c.file)
            if fm.fileExists(atPath: dest.path) { continue }
            if c.w > 0, c.h > 0, !suits(s, c.w, c.h) { small += 1; continue }
            if s.kind == .webb || s.kind == .hubble {
                // The credit is on the image's own page.
                if let page = URL(string: c.credit.link), let html = try? await text(page), let line = esaCredit(html) { c.credit.credit = line }
            }
            // To a file rather than memory: an original can be 150 MB.
            guard let file = try? await download(c.url) else { continue }
            defer { try? fm.removeItem(at: file) }
            guard let size = Library.pixelSize(file) else { continue }
            guard suits(s, size.w, size.h) else { small += 1; continue }
            try Library.place(file, at: dest, longest: fit)
            credits[c.file] = c.credit
            saveCredits(credits, in: s.url)     // as it goes, so a fetch cut short still has its credits
            added += 1
        }
        // Keep what the source is set to keep, newest first, deleting the rest: they can be
        // fetched again, and the Bin would only fill up. Favourites, and anything on screen
        // or next up, are never cleared.
        if s.keep > 0 {
            let favourites = Set(Settings.shared.favourites.map(\.path))
            let files = Library.images(in: s.url).sorted {
                let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                return a > b
            }
            for f in files.dropFirst(s.keep) where !favourites.contains(f.path) && !inUse.contains(f.path) && credits[f.lastPathComponent] != nil {
                try? fm.removeItem(at: f)
                credits[f.lastPathComponent] = nil
            }
        }
        saveCredits(credits, in: s.url)
        if found.isEmpty { throw Failure("Nothing found there") }
        if added == 0, small > 0, Library.images(in: s.url).isEmpty {
            throw Failure(s.landscapeOnly ? "Nothing big enough or landscape, try a smaller size"
                                          : "Nothing big enough, try a smaller size")
        }
        return added
    }

    private static func suits(_ s: Source, _ w: Int, _ h: Int) -> Bool {
        max(w, h) >= s.minSize && (!s.landscapeOnly || w > h)
    }

    // ESA's Webb and Hubble sites: the latest images from their feed, at their largest JPEG
    // size (about 4000 pixels across).
    private static func esa(site: String, label: String) async throws -> [Candidate] {
        esaCandidates(feed: try await text(URL(string: "https://\(site)/images/feed/")!), site: site, label: label)
    }
    static func esaCandidates(feed xml: String, site: String, label: String) -> [Candidate] {
        var out: [Candidate] = []
        for item in matches(#"<item>([\s\S]*?)</item>"#, in: xml) {
            guard let link = matches(#"<link>([^<]+)</link>"#, in: item).first,
                  let id = URL(string: link)?.lastPathComponent,
                  id.range(of: #"^[a-z]+[0-9]+[a-z]?$"#, options: .regularExpression) != nil else { continue }   // not banners and logos
            let title = decode(matches(#"<title>([^<]*)</title>"#, in: item).first ?? id)
            out.append(Candidate(url: URL(string: "https://cdn.\(site)/archives/images/large/\(id).jpg")!, file: id + ".jpg",
                                 credit: Credit(title: title, credit: label, licence: "CC BY 4.0", link: link)))
        }
        return out
    }

    private static func esaCredit(_ html: String) -> String? {
        guard let raw = matches(#"<div class="credit">([\s\S]*?)</div>"#, in: html).first else { return nil }
        let line = decode(raw.replacingOccurrences(of: "<br />", with: " ").replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return line.isEmpty ? nil : line
    }

    // NASA's Image and Video Library: a search, one of the source's terms each time, from a
    // random page of results so each fetch brings something different.
    private static func nasa(_ s: Source) async throws -> [Candidate] {
        let terms = s.query.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let term = terms.randomElement() else { throw Failure("Add something to search for") }
        func search(page: Int) async throws -> [String: Any] {
            var c = URLComponents(string: "https://images-api.nasa.gov/search")!
            c.queryItems = [.init(name: "q", value: term), .init(name: "media_type", value: "image"),
                            .init(name: "page_size", value: "50"), .init(name: "page", value: String(page))]
            return (try JSONSerialization.jsonObject(with: try await get(c.url!)) as? [String: Any])?["collection"] as? [String: Any] ?? [:]
        }
        var col = try await search(page: 1)
        let hits = (col["metadata"] as? [String: Any])?["total_hits"] as? Int ?? 0
        let pages = min(max(1, hits / 50), 20)
        if pages > 1 { col = try await search(page: Int.random(in: 1...pages)) }
        var out: [Candidate] = []
        for item in ((col["items"] as? [[String: Any]]) ?? []).shuffled().prefix(25) {
            guard var c = nasaCandidate(item), let id = (item["data"] as? [[String: Any]])?.first?["nasa_id"] as? String else { continue }
            let safe = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
            if let meta = try? JSONSerialization.jsonObject(with: try await get(URL(string: "https://images-assets.nasa.gov/image/\(safe)/metadata.json")!)) as? [String: Any] {
                c.w = meta["File:ImageWidth"] as? Int ?? 0
                c.h = meta["File:ImageHeight"] as? Int ?? 0
            }
            out.append(c)
        }
        return out
    }

    // One search result, unless it is someone else's copyright: NASA's own are public domain.
    static func nasaCandidate(_ item: [String: Any]) -> Candidate? {
        guard let data = (item["data"] as? [[String: Any]])?.first, let id = data["nasa_id"] as? String else { return nil }
        let who = (data["secondary_creator"] as? String) ?? (data["photographer"] as? String) ?? ""
        let about = ((data["description"] as? String) ?? "") + " " + who
        if about.contains("©") || about.lowercased().contains("copyright") { return nil }
        let safe = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        return Candidate(url: URL(string: "https://images-assets.nasa.gov/image/\(safe)/\(safe)~orig.jpg")!,
                         file: id.replacingOccurrences(of: "/", with: "-") + ".jpg",
                         credit: Credit(title: (data["title"] as? String) ?? id,
                                        credit: who.isEmpty ? "NASA" + ((data["center"] as? String).map { " (\($0))" } ?? "") : who,
                                        licence: "Public domain (NASA)", link: "https://images.nasa.gov/details/\(safe)"))
    }

    // Wikimedia Commons' Picture of the Day, for each of the last two weeks.
    private static func wikimedia() async throws -> [Candidate] {
        let day = DateFormatter(); day.dateFormat = "yyyy/MM/dd"; day.timeZone = TimeZone(identifier: "UTC")
        var out: [Candidate] = []
        for back in 0..<14 {
            let date = day.string(from: Date().addingTimeInterval(Double(-back) * 86400))
            guard let data = try? await get(URL(string: "https://api.wikimedia.org/feed/v1/wikipedia/en/featured/\(date)")!),
                  let feed = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let c = wikimediaCandidate(feed) else { continue }
            out.append(c)
        }
        return out
    }
    // The picture in one day's featured feed, with its credit and licence.
    static func wikimediaCandidate(_ feed: [String: Any]) -> Candidate? {
        guard let img = feed["image"] as? [String: Any], let full = img["image"] as? [String: Any],
              let src = (full["source"] as? String).flatMap({ URL(string: $0.components(separatedBy: "?")[0]) }) else { return nil }
        let licence = img["license"] as? [String: Any]
        let artist = ((img["artist"] as? [String: Any])?["text"] as? String) ?? "Unknown"
        let title = ((img["description"] as? [String: Any])?["text"] as? String)
            ?? ((img["title"] as? String) ?? src.lastPathComponent).replacingOccurrences(of: "File:", with: "")
        return Candidate(url: src, file: src.lastPathComponent,     // already decoded once; not again
                         credit: Credit(title: title, credit: artist + " / Wikimedia Commons",
                                        licence: (licence?["type"] as? String) ?? "See the file page",
                                        link: (img["file_page"] as? String) ?? (img["description_url"] as? String) ?? src.absoluteString),
                         w: full["width"] as? Int ?? 0, h: full["height"] as? Int ?? 0)
    }

    // An address the user gave: an image itself, a feed (RSS or Atom), or JSON that mentions
    // image files. Whatever images it points to are taken.
    private static func custom(_ s: Source) async throws -> [Candidate] {
        guard let base = URL(string: s.query.trimmingCharacters(in: .whitespaces)), base.scheme?.hasPrefix("http") == true else {
            throw Failure("Add the address to fetch from")
        }
        var req = URLRequest(url: base); req.setValue(agent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: req)
        let host = base.host ?? "the web"
        let credit = Credit(title: "", credit: host, licence: "Added by you", link: base.absoluteString)
        if (response.mimeType ?? "").hasPrefix("image/") {
            // An address that gives a different image each day: named by what it holds.
            let ext = response.mimeType == "image/png" ? "png" : "jpg"
            return [Candidate(url: base, file: "\(host)-\(Library.hash(data.base64EncodedString())).\(ext)", credit: credit)]
        }
        // Bing's daily-image data names each picture by a base the sizes are made from, and
        // gives its credit; the largest is asked for. Only ever used when someone has typed
        // in such an address themselves.
        if base.host?.hasSuffix("bing.com") == true,
           let feed = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let images = feed["images"] as? [[String: Any]], images.contains(where: { $0["urlbase"] != nil }) {
            return images.compactMap { im -> Candidate? in
                guard let stem = im["urlbase"] as? String, let u = URL(string: stem + "_UHD.jpg", relativeTo: base)?.absoluteURL else { return nil }
                let id = stem.components(separatedBy: "id=").last ?? stem
                let words = (im["copyright"] as? String) ?? host
                return Candidate(url: u, file: id.replacingOccurrences(of: "/", with: "-") + ".jpg",
                                 credit: Credit(title: (im["title"] as? String) ?? id, credit: words, licence: "Added by you",
                                                link: (im["copyrightlink"] as? String) ?? base.absoluteString))
            }
        }
        let body = String(decoding: data, as: UTF8.self)
        var links: [String] = []
        if let json = try? JSONSerialization.jsonObject(with: data) {
            func walk(_ v: Any) {
                if let s = v as? String, s.range(of: #"\.(jpe?g|png|webp|heic)(\?|&|$)"#, options: [.regularExpression, .caseInsensitive]) != nil { links.append(s) }
                else if let a = v as? [Any] { a.forEach(walk) }
                else if let o = v as? [String: Any] { o.values.forEach(walk) }
            }
            walk(json)
        } else {
            links = matches(#"(?:enclosure[^>]+url|media:content[^>]+url|<img[^>]+src)="([^"]+)""#, in: body)
        }
        var seen = Set<String>()
        return links.compactMap { URL(string: decode($0), relativeTo: base)?.absoluteURL }.filter { seen.insert($0.absoluteString).inserted }
            .prefix(30).map { u in
                let ext = ["png", "webp", "heic"].contains(u.pathExtension.lowercased()) ? u.pathExtension.lowercased() : "jpg"
                var c = credit; c.title = u.lastPathComponent
                return Candidate(url: u, file: "\(host)-\(Library.hash(u.absoluteString)).\(ext)", credit: c)
            }
    }

    // MARK: Helpers

    static func safeName(_ name: String) -> String {
        var n = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        while n.hasPrefix(".") { n.removeFirst() }
        return n.isEmpty ? Library.hash(name) + ".jpg" : n
    }

    // A minute without a byte, or five in all, and it gives up, so a slow server can't hold a
    // source up until the app is restarted.
    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 60
        c.timeoutIntervalForResource = 300
        return URLSession(configuration: c)
    }()
    private static let largest = 150_000_000        // bytes; no wallpaper needs more

    // Downloaded to a temporary file of the app's own, which the caller removes.
    private static func download(_ u: URL) async throws -> URL {
        var req = URLRequest(url: u, timeoutInterval: 60)
        req.setValue(agent, forHTTPHeaderField: "User-Agent")
        let (tmp, response) = try await session.download(for: req)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: tmp) }
        if let h = response as? HTTPURLResponse, !(200..<300).contains(h.statusCode) {
            throw Failure("\(u.host ?? "The server") answered \(h.statusCode)")
        }
        let size = (try? tmp.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        if size > largest { throw Failure("\(u.lastPathComponent) is too large (\(size / 1_000_000) MB)") }
        let mine = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-" + safeName(u.lastPathComponent))
        try fm.moveItem(at: tmp, to: mine)
        return mine
    }

    private static func get(_ u: URL) async throws -> Data {
        var req = URLRequest(url: u, timeoutInterval: 60)
        req.setValue(agent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: req)
        if let h = response as? HTTPURLResponse, !(200..<300).contains(h.statusCode) {
            throw Failure("\(u.host ?? "The server") answered \(h.statusCode)")
        }
        if data.count > largest { throw Failure("\(u.lastPathComponent) is too large (\(data.count / 1_000_000) MB)") }
        return data
    }

    private static func text(_ u: URL) async throws -> String { String(decoding: try await get(u), as: UTF8.self) }

    private static func pixels(_ data: Data) -> (w: Int, h: Int)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }

    private static func matches(_ pattern: String, in s: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { m in
            Range(m.range(at: 1), in: s).map { String(s[$0]) }
        }
    }

    private static func decode(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&#x27;", with: "'")
    }
}
