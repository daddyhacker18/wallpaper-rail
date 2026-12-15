import CoreGraphics
import Foundation
import Testing
@testable import WallpaperRail

// Monitors that macOS gives new IDs, as identical ones without serial numbers can be after sleep.
struct ScreenIDTests {
    func benq(_ key: String, _ n: Int, x: Double = 0) -> LayoutScreen {
        var s = screen(key, x: x); s.name = "BenQ MA270S (\(n))"; return s
    }
    var desk: Layout {
        var l = Layout(name: "Desk", signature: "a+b", screens: [benq("b", 2, x: 0), benq("a", 1, x: 2560)])
        for i in l.screens.indices { l.screens[i].inSpan = true }
        l.lastShown = ["a": "/right.jpg", "b": "/left.jpg"]
        l.system = ["a": CGPoint(x: 2560, y: 0), "b": .zero]
        l.history = [["a": "/1.jpg", "b": "/2.jpg"]]
        return l
    }

    @Test func identicalMonitorsWithNewIDsAreRecognisedByTheNumberMacOSGivesThem() {
        let ids = Layouts.newIDs([benq("new1", 1), benq("new2", 2, x: 2560)], among: [desk])
        #expect(ids == ["a": "new1", "b": "new2"])
    }

    @Test func withoutNumbersTheyArePairedFromLeftToRight() {
        var l = desk
        for i in l.screens.indices { l.screens[i].name = "BenQ MA270S" }
        var left = benq("n1", 1), right = benq("n2", 2, x: 2560)
        left.name = "BenQ MA270S"; right.name = "BenQ MA270S"
        #expect(Layouts.newIDs([right, left], among: [l]) == ["b": "n1", "a": "n2"])
    }

    @Test func everythingRememberedFollowsTheNewIDs() {
        var l = desk
        l.queue = [QueueItem(path: "/q.jpg", span: false, area: ["a"])]
        Layouts.renameScreens(["a": "new1", "b": "new2"], in: &l)
        #expect(Set(l.screens.map(\.key)) == ["new1", "new2"])
        #expect(l.signature == "new1+new2")
        #expect(l.lastShown == ["new1": "/right.jpg", "new2": "/left.jpg"])
        #expect(l.system == ["new1": CGPoint(x: 2560, y: 0), "new2": .zero])
        #expect(l.history == [["new1": "/1.jpg", "new2": "/2.jpg"]])
        #expect(l.queue?.first?.area == ["new1"])
        #expect(l.screens.allSatisfy { $0.inSpan })
    }

    @Test func aScreenAlreadyKnownKeepsItsID() {
        var mac = screen("mac", w: 1728, h: 1117); mac.builtin = true; mac.name = "Built-in Retina Display"
        let l = Layout(name: "Mac + BenQ", signature: "a+mac", screens: [mac, benq("a", 1, x: 1728)])
        #expect(Layouts.newIDs([mac, benq("new", 1, x: 1728)], among: [l]) == ["a": "new"])
    }

    @Test func aDifferentMonitorIsANewScreen() {
        var other = screen("new", x: 2560, w: 1920, h: 1080); other.name = "Dell U2720Q"
        #expect(Layouts.newIDs([benq("b", 2), other], among: [desk]).isEmpty)
    }

    @Test func aMonitorStillConnectedIsntTakenForAnother() {
        // One BenQ known and connected, a second of the same model new: no two-BenQ layout seen
        // with this one missing, so nothing is renamed.
        let one = Layout(name: "BenQ", signature: "a", screens: [benq("a", 1)])
        #expect(Layouts.newIDs([benq("a", 1), benq("new", 2, x: 2560)], among: [one]).isEmpty)
    }

    @Test func knownScreensAreLeftAlone() {
        #expect(Layouts.newIDs(desk.screens, among: [desk]).isEmpty)
        #expect(Layouts.reattach(desk.screens, in: [desk]) == nil)
    }

    @Test func screensWithNewIDsCarryOnWithTheirLayout() {
        let r = Layouts.reattach([benq("new1", 1), benq("new2", 2, x: 2560)], in: [desk])
        #expect(r?.ids == ["a": "new1", "b": "new2"])
        #expect(r?.list.map(\.signature) == ["new1+new2"])
        #expect(r?.dropped == [])
    }

    // As an earlier version left things: a layout made for the screens under their new IDs.
    @Test func aLayoutMadeForTheNewIDsIsLetGoAndTheEarlierOneUsed() {
        var mac = screen("mac", w: 1728, h: 1117); mac.builtin = true; mac.name = "Built-in Retina Display"
        let withMac = Layout(name: "MacBook + BenQs", signature: "a+b+mac", screens: [mac, benq("b", 2, x: 1728), benq("a", 1, x: 4288)])
        let alone = Layout(name: "MacBook only", signature: "mac", screens: [mac])
        let made = Layout(name: "BenQ MA270S × 2", signature: "new1+new2", screens: [benq("new1", 1, x: 2560), benq("new2", 2)])
        let r = Layouts.reattach(made.screens, in: [desk, withMac, alone, made])
        #expect(r?.ids == ["a": "new1", "b": "new2"])
        #expect(r?.list.map(\.name) == ["Desk", "MacBook + BenQs", "MacBook only"])
        #expect(r?.list.map(\.signature) == ["new1+new2", "mac+new1+new2", "mac"])
        #expect(r?.list.first?.lastShown == ["new1": "/right.jpg", "new2": "/left.jpg"])
        #expect(r?.dropped == ["BenQ MA270S × 2"])
        // and the same when the MacBook is opened beside them first
        let r2 = Layouts.reattach([mac, benq("new1", 1), benq("new2", 2)], in: [desk, withMac, alone, made])
        #expect(r2?.list.map(\.name) == ["Desk", "MacBook + BenQs", "MacBook only"])
    }

    @Test func layoutsMadeForTheNewIDsForScreensNotSeenBeforeAreKept() {
        // The new IDs with the MacBook: no such layout before, so it stays, under the same IDs.
        var mac = screen("mac", w: 1728, h: 1117); mac.builtin = true; mac.name = "Built-in Retina Display"
        let made = Layout(name: "BenQ MA270S × 2", signature: "new1+new2", screens: [benq("new1", 1), benq("new2", 2, x: 2560)])
        let both = Layout(name: "MacBook + BenQs", signature: "mac+new1+new2", screens: [mac, benq("new1", 1, x: 1728), benq("new2", 2, x: 4288)])
        let r = Layouts.reattach(made.screens, in: [desk, made, both])
        #expect(r?.list.map(\.name) == ["Desk", "MacBook + BenQs"])
        #expect(r?.list.last?.signature == "mac+new1+new2")
    }
}
