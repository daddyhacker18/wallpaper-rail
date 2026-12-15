import Foundation
import Testing
@testable import WallpaperRail

// Which update feed the website build looks at.
struct UpdateTests {
    func defaults() -> UserDefaults {
        let name = "WallpaperRailTests-" + UUID().uuidString
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func betasHaveAFeedOfTheirOwn() {
        #expect(UpdateFeed.url(beta: false).hasSuffix("/wallpaper-rail/appcast.xml"))
        #expect(UpdateFeed.url(beta: true).hasSuffix("/wallpaper-rail/appcast-beta.xml"))
    }

    @Test func aCopyGivenTheBetaFeedByHandKeepsGettingBetas() {
        let d = defaults()
        d.set(UpdateFeed.beta, forKey: "SUFeedURL")
        #expect(UpdateFeed.migrate(d) == true)
        #expect(d.string(forKey: "SUFeedURL") == nil)       // Sparkle no longer reads it
        #expect(UpdateFeed.migrate(d) == nil)                // and only once
    }

    @Test func anyOtherFeedSetByHandMeansReleases() {
        let d = defaults()
        d.set("http://localhost:8000/appcast.xml", forKey: "SUFeedURL")
        #expect(UpdateFeed.migrate(d) == false)
        #expect(UpdateFeed.migrate(defaults()) == nil)
    }
}
