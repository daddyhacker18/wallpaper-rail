import Foundation
import Testing
@testable import WallpaperRail

// Settings from before the app had its own ID and ran sandboxed, copied in on its first run.
// Into a dictionary here, not real settings, which macOS writes in the background.
struct MigrationTests {
    final class Store { var values: [String: Any] = [:] }
    func carryOver(_ file: URL, into store: Store) -> [String: Any]? {
        Library.carryOver(from: file, has: { store.values[$0] != nil }, set: { store.values[$0] = $1 })
    }

    @Test func copiesTheOldSettingsIn() throws {
        let tmp = try TempFolder()
        let file = tmp.url.appendingPathComponent("com.giles.wallpapers.plist")
        let layouts = Data("[{\"name\":\"Desk\"}]".utf8)
        let old: [String: Any] = ["layouts": layouts, "sort": "name", "loginItemPath": "/Applications/Wallpaper Rail.app",
                                  "NSNavPanelExpandedSizeForOpenMode": "{800, 600}"]
        try PropertyListSerialization.data(fromPropertyList: old, format: .binary, options: 0).write(to: file)

        let store = Store()
        store.values["sort"] = "date"       // chosen in the new app already: kept
        let read = try #require(carryOver(file, into: store))
        #expect(read.count == old.count)
        #expect(store.values["layouts"] as? Data == layouts)
        #expect(store.values["loginItemPath"] as? String == "/Applications/Wallpaper Rail.app")
        #expect(store.values["sort"] as? String == "date")
        #expect(store.values["NSNavPanelExpandedSizeForOpenMode"] == nil)     // macOS's own
    }

    @Test func nothingToCarryOverForANewUser() throws {
        let tmp = try TempFolder()
        #expect(carryOver(tmp.url.appendingPathComponent("missing.plist"), into: Store()) == nil)
    }
}
