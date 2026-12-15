import Testing
@testable import WallpaperRail

// Whether a collection has an image already, so it isn't offered to add it to again.
struct CollectionTests {
    @Test func byItsPath() {
        let c = WallpaperRail.Collection(name: "Skies", entries: [CollectionEntry(path: "/x/a.jpg", span: false)])
        #expect(c.holds("/x/a.jpg"))
        #expect(!c.holds("/x/b.jpg"))
    }

    // One from an online source is saved to a folder of the user's own when it is added,
    // as the source clears old images away; the collection holds the saved copy.
    @Test func aDownloadedImageByItsSavedCopy() {
        let downloaded = Sources.root.appendingPathComponent("ESA Webb/weic2425a.jpg").path
        let c = WallpaperRail.Collection(name: "Space", entries: [CollectionEntry(path: Sources.savedCopy(of: downloaded), span: false)])
        #expect(c.holds(downloaded))
        #expect(!c.holds("/elsewhere/weic2425a.jpg"))       // the same name elsewhere is another image
    }
}
