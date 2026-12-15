import Testing
@testable import WallpaperRail

// How many times each image has been shown, from the usage log.
struct UsageTests {
    @Test func eachLineIsAShowing() {
        let log = "2026-11-01T10:00:00Z\t/a.jpg\tnext\n2026-11-01T10:30:00Z\t/b.jpg\tnext\n2026-11-01T11:00:00Z\t/a.jpg\tby hand\n"
        #expect(Library.countUses(log) == ["/a.jpg": 2, "/b.jpg": 1])
    }

    // macOS refused it, so it never went up.
    @Test func notShownTakesOneBack() {
        let log = "t\t/a.jpg\tnext\nt\t/a.jpg\tnext\nt\t/a.jpg\tnot shown\n"
        #expect(Library.countUses(log) == ["/a.jpg": 1])
    }

    @Test func neverBelowNought() {
        #expect(Library.countUses("t\t/a.jpg\tnot shown\n") == ["/a.jpg": 0])
    }

    @Test func brokenAndEmptyLinesAreSkipped() {
        #expect(Library.countUses("") == [:])
        #expect(Library.countUses("garbage\n\nt\t/a.jpg\n") == ["/a.jpg": 1])
    }
}
