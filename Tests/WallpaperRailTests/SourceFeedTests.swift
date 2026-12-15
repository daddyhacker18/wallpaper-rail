import Foundation
import Testing
@testable import WallpaperRail

// Reading what each online source sends, from samples shaped like the real thing, so a
// change on their side shows up here rather than as a source that quietly finds nothing.
struct SourceFeedTests {
    @Test func esaFeedGivesItsImagesAtTheirLargestNotItsBanners() throws {
        let feed = """
        <rss><channel>
        <item><title>Webb &amp; the Pillars</title><link>https://esawebb.org/images/weic2425a/</link></item>
        <item><title>Banner</title><link>https://esawebb.org/images/logo-banner/</link></item>
        <item><title>Potw</title><link>https://esawebb.org/images/potm2411b/</link></item>
        </channel></rss>
        """
        let found = Sources.esaCandidates(feed: feed, site: "esawebb.org", label: "ESA/Webb")
        #expect(found.map(\.file) == ["weic2425a.jpg", "potm2411b.jpg"])
        let first = try #require(found.first)
        #expect(first.url.absoluteString == "https://cdn.esawebb.org/archives/images/large/weic2425a.jpg")
        #expect(first.credit == Credit(title: "Webb & the Pillars", credit: "ESA/Webb", licence: "CC BY 4.0", link: "https://esawebb.org/images/weic2425a/"))
    }

    @Test func wikimediaPictureOfTheDayWithItsCredit() throws {
        let feed: [String: Any] = ["image": [
            "image": ["source": "https://upload.wikimedia.org/a/ab/Sky.jpg?download", "width": 6000, "height": 4000],
            "artist": ["text": "Jane Doe"], "description": ["text": "Evening sky"],
            "license": ["type": "CC BY-SA 4.0"], "file_page": "https://commons.wikimedia.org/wiki/File:Sky.jpg",
        ]]
        let c = try #require(Sources.wikimediaCandidate(feed))
        #expect(c.url.absoluteString == "https://upload.wikimedia.org/a/ab/Sky.jpg")
        #expect(c.file == "Sky.jpg" && c.w == 6000 && c.h == 4000)
        #expect(c.credit == Credit(title: "Evening sky", credit: "Jane Doe / Wikimedia Commons", licence: "CC BY-SA 4.0",
                                   link: "https://commons.wikimedia.org/wiki/File:Sky.jpg"))
    }

    @Test func wikimediaDayWithoutAPicture() {
        #expect(Sources.wikimediaCandidate(["tfa": ["title": "An article"]]) == nil)
    }

    @Test func nasaImagesArePublicDomain() throws {
        let item: [String: Any] = ["data": [["nasa_id": "PIA12345", "title": "Saturn's rings", "center": "JPL"]]]
        let c = try #require(Sources.nasaCandidate(item))
        #expect(c.url.absoluteString == "https://images-assets.nasa.gov/image/PIA12345/PIA12345~orig.jpg")
        #expect(c.credit.credit == "NASA (JPL)" && c.credit.licence == "Public domain (NASA)")
    }

    // In NASA's library but someone else's: left alone.
    @Test(arguments: [["description": "Photo © Someone"], ["photographer": "Copyright 2020 Someone"]])
    func copyrightedImagesAreSkipped(extra: [String: String]) {
        var data: [String: Any] = ["nasa_id": "x1", "title": "Launch"]
        for (k, v) in extra { data[k] = v }
        #expect(Sources.nasaCandidate(["data": [data]]) == nil)
    }

    @Test func oddNasaIdsStillMakeAddresses() throws {
        let c = try #require(Sources.nasaCandidate(["data": [["nasa_id": "KSC 2021/04 launch"]]]))
        #expect(c.file == "KSC 2021-04 launch.jpg")
        #expect(c.url.absoluteString.contains("KSC%202021/04%20launch"))
    }
}
