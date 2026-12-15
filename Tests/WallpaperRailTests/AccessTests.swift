import Testing
@testable import WallpaperRail

// Which paths a place the user allowed covers, under the sandbox.
struct AccessTests {
    @Test func aPlaceCoversItselfAndWhatIsInIt() {
        #expect(Access.covers(["/Users/a/Pictures"], "/Users/a/Pictures"))
        #expect(Access.covers(["/Users/a/Pictures"], "/Users/a/Pictures/Wallpapers/x.jpg"))
        #expect(Access.covers(["/Users/a/Pictures/"], "/Users/a/Pictures/x.jpg"))
    }

    @Test func notPlacesThatOnlyStartTheSame() {
        #expect(!Access.covers(["/Users/a/Pictures"], "/Users/a/Pictures2/x.jpg"))
        #expect(!Access.covers(["/Users/a/Pictures"], "/Users/a"))
    }

    @Test func anyOfSeveral() {
        let places = ["/Volumes/Photos/Walls", "/Users/a/Desktop/Art"]
        #expect(Access.covers(places, "/Users/a/Desktop/Art/sky.png"))
        #expect(!Access.covers(places, "/Users/a/Desktop/other.png"))
        #expect(!Access.covers([String](), "/anything"))
    }
}
