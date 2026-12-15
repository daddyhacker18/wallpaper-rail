import Foundation
import Testing
@testable import WallpaperRail

// What comes off the queue for each change, and where each image goes.
struct QueueTests {
    func item(_ name: String, span: Bool) -> QueueItem { QueueItem(path: "/tmp/test/" + name, span: span) }
    func names(_ items: [QueueItem]) -> [String] { items.map { ($0.path as NSString).lastPathComponent } }

    @Test func aSpannedImageTakesTheSpanningScreensAlone() {
        var q = [item("wide", span: true), item("a", span: false), item("b", span: false)]
        let next = Queue.take(&q, screens: 2, spanning: true)
        #expect(next.span.map { names([$0]) } == ["wide"])
        #expect(next.singles.isEmpty)
        #expect(names(q) == ["a", "b"])
    }

    @Test func separateScreensEachTakeOneSkippingSpannedOnes() {
        var q = [item("a", span: false), item("wide", span: true), item("b", span: false), item("c", span: false)]
        let next = Queue.take(&q, screens: 2, spanning: true)
        #expect(next.span == nil)
        #expect(names(next.singles) == ["a", "b"])
        #expect(names(q) == ["wide", "c"])          // the spanned one waits its turn
    }

    @Test func withoutSpanningASpannedItemGoesOnOneScreen() {
        var q = [item("wide", span: true), item("a", span: false)]
        let next = Queue.take(&q, screens: 2, spanning: false)
        #expect(names(next.singles) == ["wide", "a"])
    }

    @Test func anEmptyQueueGivesNothing() {
        var q: [QueueItem] = []
        let next = Queue.take(&q, screens: 2, spanning: true)
        #expect(next.span == nil && next.singles.isEmpty)
    }

    @Test func inOrderIsByNameAsTheFinderSortsIt() {
        let sorted = Queue.ordered([item("img10.jpg", span: false), item("img2.jpg", span: false), item("Img1.jpg", span: false)], random: false)
        #expect(names(sorted) == ["Img1.jpg", "img2.jpg", "img10.jpg"])
    }

    @Test func randomOrderKeepsEveryItem() {
        let all = (0..<50).map { item("\($0)", span: false) }
        #expect(Set(Queue.ordered(all, random: true).map(\.path)) == Set(all.map(\.path)))
    }

    @Test func eachImageGoesWhereItsShapeSuits() {
        let desk = twoMonitors(spanning: true)
        #expect(Queue.way(image(10240, 2880), in: desk) == true)       // across both
        #expect(Queue.way(image(5120, 2880), in: desk) == false)       // on one
        #expect(Queue.way(image(2880, 5120), in: desk) == nil)         // neither: portrait
    }

    @Test func notSpanningEverythingGoesOnOneScreen() {
        let desk = twoMonitors(spanning: false)
        #expect(Queue.way(image(10240, 2880), in: desk) == nil)
        #expect(Queue.way(image(5120, 2880), in: desk) == false)
    }

    @Test func aQueuedImageGoesAsQueuedWhenTheScreensAllow() {
        let desk = twoMonitors(spanning: true)
        #expect(Queue.place(item("wide", span: true), image(10240, 2880), in: desk) == true)
        // Every screen shares the wallpaper, so a single image is spanned if it crops sensibly.
        #expect(Queue.place(item("cinema", span: false), image(6880, 2880), in: desk) == true)
        #expect(Queue.place(item("tv", span: false), image(5120, 2880), in: desk) == nil)
    }

    @Test func spanningSizeIsInPixels() {
        let desk = twoMonitors(spanning: true)
        #expect(desk.spanTarget?.w == 10240 && desk.spanTarget?.h == 2880)
        #expect(twoMonitors(spanning: false).spanTarget == nil)
    }
}
