import Foundation
import ImageIO
import Testing
@testable import WallpaperRail

// Keeping what the app stores within bounds: the cache, its indexes, the usage log, and
// pictures from sources.
struct StorageTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let day: TimeInterval = 86400
    func file(_ name: String, mb: Int, daysAgo: Double, maxAge: Double = 7) -> Library.CacheFile {
        Library.CacheFile(path: "/cache/" + name, bytes: mb * 1_000_000, used: now.addingTimeInterval(-daysAgo * day), maxAge: maxAge * day)
    }
    func names(_ files: [Library.CacheFile]) -> Set<String> { Set(files.map { ($0.path as NSString).lastPathComponent }) }

    @Test func unusedTooLongGoesWhateverTheSpace() {
        let files = [file("old", mb: 1, daysAgo: 8), file("recent", mb: 1, daysAgo: 2), file("thumb", mb: 1, daysAgo: 20, maxAge: 28)]
        #expect(names(Library.toRemove(files, keep: [], limit: 1_000_000_000, now: now)) == ["old"])
    }

    @Test func overTheLimitTheLeastRecentlyUsedGoFirst() {
        let files = [file("a", mb: 400, daysAgo: 3), file("b", mb: 400, daysAgo: 1), file("c", mb: 400, daysAgo: 2)]
        #expect(names(Library.toRemove(files, keep: [], limit: 1_000_000_000, now: now)) == ["a"])
        #expect(names(Library.toRemove(files, keep: [], limit: 500_000_000, now: now)) == ["a", "c"])
    }

    @Test func whatIsOnScreenIsNeverRemoved() {
        let files = [file("showing", mb: 900, daysAgo: 30), file("other", mb: 200, daysAgo: 1)]
        let gone = Library.toRemove(files, keep: ["/cache/showing"], limit: 1_000_000_000, now: now)
        #expect(names(gone) == ["other"])       // the one kept still counts towards the limit
    }

    @Test func clearingEmptiesAllButWhatIsKept() {
        let files = [file("a", mb: 1, daysAgo: 0), file("b", mb: 1, daysAgo: 0), file("showing", mb: 1, daysAgo: 0)]
        #expect(names(Library.toRemove(files, keep: ["/cache/showing"], limit: 0, now: now)) == ["a", "b"])
    }

    @Test func staleEntriesAreForFilesGoneButNotOnDisksUnplugged() {
        let there: Set<String> = ["/Pictures/Walls", "/Pictures/Walls/kept.jpg", "/Volumes/Photos"]
        let paths = ["/Pictures/Walls/kept.jpg", "/Pictures/Walls/deleted.jpg", "/Pictures/RemovedFolder/x.jpg",
                     "/Volumes/Unplugged/x.jpg", "/Volumes/Photos/deleted.jpg"]
        #expect(Library.stale(paths, exists: there.contains) == ["/Pictures/Walls/deleted.jpg", "/Pictures/RemovedFolder/x.jpg", "/Volumes/Photos/deleted.jpg"])
    }

    @Test func theUsageLogFoldsWithoutLosingCounts() {
        let log = "t\t/a.jpg\tnext\nt\t/a.jpg\tnext\nt\t/b.jpg\tnext\nt\t/gone.jpg\tnext\nt\t/b.jpg\tnot shown\n"
        let folded = Library.compactUses(log) { $0 != "/gone.jpg" }
        #expect(folded.split(separator: "\n").count == 1)        // b came to nothing
        #expect(Library.countUses(folded) == ["/a.jpg": 2])
        #expect(Library.countUses(folded + "t\t/a.jpg\tnext\n") == ["/a.jpg": 3])     // and carries on
    }

    @Test func bigPicturesAreMadeToFitTheScreens() throws {
        let tmp = try TempFolder()
        let big = try tmp.image("big.jpg", 4000, 2000)
        let dest = tmp.url.appendingPathComponent("placed.jpg")
        try Library.place(big, at: dest, longest: 1000)
        #expect(Library.pixelSize(dest).map { [$0.w, $0.h] } == [1000, 500])
        #expect(FileManager.default.fileExists(atPath: big.path))     // the caller removes the original
    }

    @Test func smallerOnesAndFullSizeAreLeftAsTheyAre() throws {
        let tmp = try TempFolder()
        let small = try tmp.image("small.png", 800, 600)
        let dest = tmp.url.appendingPathComponent("small-placed.png")
        try Library.place(small, at: dest, longest: 1000)
        #expect(Library.pixelSize(dest).map { [$0.w, $0.h] } == [800, 600])
        #expect(!FileManager.default.fileExists(atPath: small.path))       // moved, not copied

        let big = try tmp.image("big.jpg", 4000, 2000)
        let kept = tmp.url.appendingPathComponent("full.jpg")
        try Library.place(big, at: kept, longest: nil)
        #expect(Library.pixelSize(kept).map { [$0.w, $0.h] } == [4000, 2000])
    }

    @Test func shrinkingKeepsTheFormat() throws {
        let tmp = try TempFolder()
        let png = try tmp.image("wide.png", 3000, 1000)
        let dest = tmp.url.appendingPathComponent("wide-small.png")
        #expect(Library.shrink(png, to: dest, longest: 600))
        let src = try #require(CGImageSourceCreateWithURL(dest as CFURL, nil))
        #expect(CGImageSourceGetType(src) as String? == "public.png")
    }
}

// The Storage tab's slider: each step towards Faster keeps more, for longer.
struct StoragePlanTests {
    @Test func eachStepKeepsMoreThanTheLast() {
        let l = StoragePlan.levels
        #expect(l.map(\.name) == ["Save Space", "Balanced", "Faster"])
        for (a, b) in zip(l, l.dropFirst()) {
            #expect(a.cacheLimit < b.cacheLimit && a.renderDays < b.renderDays && a.thumbDays < b.thumbDays && a.thumbMemory < b.thumbMemory)
        }
        #expect(l.filter(\.keepsGallery).map(\.name) == ["Faster"])
    }

    @Test func balancedIsWhatTheAppDidBefore() {
        let b = StoragePlan.levels[1]
        #expect(b.cacheLimit == 1_000_000_000 && b.renderDays == 7 && b.thumbDays == 30 && b.thumbMemory == 150_000_000)
    }

    @Test func summariesKeepToTenWords() {
        for p in StoragePlan.levels { #expect(p.summary.split(separator: " ").count <= 10, "\(p.name)") }
    }
}
