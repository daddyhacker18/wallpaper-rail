import Foundation
import Photos

// A Photos album as a source: its photos copied, at full size, into a folder of their own
// under ~/Pictures/Wallpapers/Photos, and kept matched to the album. Photos added to it are
// copied in; those taken out of it go to the Trash. The copies are ordinary image files, so
// they fit, crop, queue and collect like any others. Nothing leaves this Mac.
enum PhotosSource {
    static let root = URL(fileURLWithPath: Library.home + "/Pictures/Wallpapers/Photos")

    struct Album: Identifiable, Hashable {
        let id: String          // the album's identifier in Photos
        let title: String
        let count: Int
        let smart: Bool         // made by Photos, such as Favourites or Panoramas
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    static let notAllowed = "Allow Photos access in Privacy & Security settings"

    // Asks the first time; afterwards says what was chosen.
    static func allowed() async -> Bool {
        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined { status = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
        if status == .authorized || status == .limited { watch(); return true }
        return false
    }

    private static func imagesOnly() -> PHFetchOptions {
        let o = PHFetchOptions()
        o.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        return o
    }

    // The albums there are to choose from, those with photos in them: the user's own and
    // shared ones first, by name, then those Photos makes.
    static func albums() -> [Album] {
        var out: [Album] = []
        for (type, smart) in [(PHAssetCollectionType.album, false), (.smartAlbum, true)] {
            let found = PHAssetCollection.fetchAssetCollections(with: type, subtype: .any, options: nil)
            found.enumerateObjects { c, _, _ in
                let n = PHAsset.fetchAssets(in: c, options: imagesOnly()).count
                if n > 0 { out.append(Album(id: c.localIdentifier, title: c.localizedTitle ?? "Untitled", count: n, smart: smart)) }
            }
        }
        return out.sorted { ($0.smart ? 1 : 0, $0.title.localizedLowercase) < ($1.smart ? 1 : 0, $1.title.localizedLowercase) }
    }

    // The folder matched to the album. Returns how many photos were copied in. `inUse` is
    // what mustn't go even if it has left the album: on screen, queued, or to be put back.
    // With `fit`, each copy is made no bigger than that many pixels on its longer side. Only
    // the newest the source keeps are copied.
    static func sync(_ s: Source, inUse: Set<String>, fit: Int?) async throws -> Int {
        guard await allowed() else { throw Failure(notAllowed) }
        guard let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [s.query], options: nil).firstObject else {
            throw Failure("Can’t find this album in Photos")
        }
        let fm = FileManager.default
        try fm.createDirectory(at: s.url, withIntermediateDirectories: true)
        var assets: [PHAsset] = []
        let found = PHAsset.fetchAssets(in: album, options: imagesOnly())
        found.enumerateObjects { a, _, _ in assets.append(a) }
        remember(found, for: s.id)
        // Nothing there, as when the library hasn't loaded yet: say so before anything is
        // cleared away, rather than take the copies with it.
        if assets.isEmpty { throw Failure("This album has no photos in it") }

        var eligible = assets.filter { a in
            a.pixelWidth > 0 && a.pixelHeight > 0 && max(a.pixelWidth, a.pixelHeight) >= s.minSize && (!s.landscapeOnly || a.pixelWidth > a.pixelHeight)
        }
        if s.keep > 0 {
            eligible = Array(eligible.sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }.prefix(s.keep))
        }
        var wanted = Set<String>(), added = 0, failed = 0
        for a in eligible {
            let resources = PHAssetResource.assetResources(for: a)
            // As edited, if it has been; otherwise the original.
            guard let original = resources.first(where: { $0.type == .photo }),
                  let r = resources.first(where: { $0.type == .fullSizePhoto }) ?? Optional(original) else { continue }
            let base = (original.originalFilename as NSString).deletingPathExtension
            let ext = (r.originalFilename as NSString).pathExtension.lowercased()
            // Only kinds the gallery can show: a RAW or a GIF would sit unseen, and never be tidied.
            guard Library.exts.contains(ext) else { continue }
            // Named for the photo, and for which photo it is, so two called IMG_0001 don't meet.
            let name = Sources.safeName("\(base) \(Library.hash(a.localIdentifier).prefix(6)).\(ext)")
            wanted.insert(name)
            let dest = s.url.appendingPathComponent(name)
            if let made = (try? dest.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
               made >= (a.modificationDate ?? .distantPast) { continue }       // copied since it last changed
            // Written aside, hidden, then moved in whole: the gallery never sees half a file.
            let part = s.url.appendingPathComponent("." + name + ".part")
            try? fm.removeItem(at: part)
            let o = PHAssetResourceRequestOptions(); o.isNetworkAccessAllowed = true      // from iCloud if need be
            do {
                try await PHAssetResourceManager.default().writeData(for: r, toFile: part, options: o)
                if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
                try Library.place(part, at: dest, longest: fit)
                try? fm.removeItem(at: part)
                added += 1
            } catch {
                try? fm.removeItem(at: part)
                if failed == 0 { Library.log("photos: couldn't copy \(name): \(error.localizedDescription)") }
                failed += 1
            }
        }
        if failed > 1 { Library.log("photos: \(failed) photos from “\(s.name)” couldn't be copied") }
        // Gone from the album, or beyond what is kept: deleted from the folder, as they are
        // only copies, unless in use or a favourite. Only with access to the whole library:
        // with some photos only, the rest merely can't be seen.
        if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized {
            let favourites = Set(Settings.shared.favourites.map(\.path))
            for f in Library.images(in: s.url) where !wanted.contains(f.lastPathComponent) && !inUse.contains(f.path) && !favourites.contains(f.path) && isCopy(f) {
                try? fm.removeItem(at: f)
            }
        }
        return added
    }

    // Named as the copies are, for a photo and which one it is: anything else put in the
    // folder by hand is left alone.
    static func isCopy(_ f: URL) -> Bool {
        f.deletingPathExtension().lastPathComponent.wholeMatch(of: #/.* [0-9a-f]{6}/#) != nil
    }

    // MARK: Keeping up with Photos

    // Each album's photos as last read, to tell which a change in the library touches.
    private static var fetched: [UUID: PHFetchResult<PHAsset>] = [:]
    private static func remember(_ r: PHFetchResult<PHAsset>, for id: UUID) { lock.lock(); fetched[id] = r; lock.unlock() }
    static func forget(_ id: UUID) { lock.lock(); fetched[id] = nil; lock.unlock() }

    // Changes in the library bring the albums they touch up to date a few seconds later.
    private final class Watcher: NSObject, PHPhotoLibraryChangeObserver {
        private var pending: DispatchWorkItem?
        private var due = Set<UUID>()
        func photoLibraryDidChange(_ changeInstance: PHChange) {
            lock.lock()
            var touched = Set<UUID>()
            for (id, r) in fetched {
                if let d = changeInstance.changeDetails(for: r) { touched.insert(id); fetched[id] = d.fetchResultAfterChanges }
            }
            lock.unlock()
            DispatchQueue.main.async { [self] in
                // Albums not read yet are looked at too.
                let read = { lock.lock(); defer { lock.unlock() }; return Set(fetched.keys) }()
                for s in Sources.all where s.on && s.kind == .photos && (touched.contains(s.id) || !read.contains(s.id)) { due.insert(s.id) }
                guard !due.isEmpty else { return }
                pending?.cancel()
                let work = DispatchWorkItem { [self] in
                    for id in due { Sources.refresh(id) }
                    due = []
                }
                pending = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
            }
        }
    }
    private static let watcher = Watcher()
    private static var watching = false
    private static let lock = NSLock()

    // At launch: albums already added keep up from the start, without asking again.
    static func watchIfAllowed() {
        guard Sources.all.contains(where: { $0.on && $0.kind == .photos }),
              [.authorized, .limited].contains(PHPhotoLibrary.authorizationStatus(for: .readWrite)) else { return }
        watch()
    }

    static func watch() {
        lock.lock(); defer { lock.unlock() }
        guard !watching else { return }
        watching = true
        PHPhotoLibrary.shared().register(watcher)
    }
}
