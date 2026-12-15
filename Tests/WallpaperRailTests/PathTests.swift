import Testing
@testable import WallpaperRail

struct PathTests {
    @Test func homeIsShownAsTilde() {
        #expect(Library.tilde(Library.home) == "~")
        #expect(Library.tilde(Library.home + "/Pictures/Wallpapers") == "~/Pictures/Wallpapers")
        #expect(Library.tilde(Library.home + "2/Pictures") == Library.home + "2/Pictures")
        #expect(Library.tilde("/Volumes/Art") == "/Volumes/Art")
    }

    // The real home, not the sandbox's own folder, which is where Pictures is.
    @Test func homeIsTheUsersOwn() {
        #expect(!Library.home.contains("/Library/Containers/"))
    }

    @Test func pathsInsideAMovedFolderFollowIt() {
        #expect(Library.movedPath("/old/Walls/a.jpg", from: "/old/Walls", to: "/new/Walls") == "/new/Walls/a.jpg")
        #expect(Library.movedPath("/old/Walls/left/a.jpg", from: "/old/Walls", to: "/new/W") == "/new/W/left/a.jpg")
        #expect(Library.movedPath("/old/Walls2/a.jpg", from: "/old/Walls", to: "/new/Walls") == nil)
        #expect(Library.movedPath("/other/a.jpg", from: "/old/Walls", to: "/new/Walls") == nil)
    }
}
