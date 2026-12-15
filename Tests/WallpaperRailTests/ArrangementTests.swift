import CoreGraphics
import Foundation
import Testing
@testable import WallpaperRail

// Following macOS's arrangement of the screens, and dragging them in the Screens tab.
struct ArrangementTests {
    func at(_ key: String, _ x: Double, _ y: Double) -> LayoutScreen {
        var s = screen(key, x: x); s.y = y; return s
    }
    func spots(_ l: Layout) -> [String: CGPoint] {
        Dictionary(l.screens.map { ($0.key, CGPoint(x: $0.x, y: $0.y)) }) { a, _ in a }
    }
    // As Defi leaves two side-by-side screens while it runs: corner to corner.
    var staircase: [LayoutScreen] { [at("a", 2560, 0), at("b", 0, 1440)] }

    @Test func cornerToCornerIsNotADesk() {
        #expect(Layouts.isDesk(twoMonitors(spanning: true).screens))
        #expect(!Layouts.isDesk(staircase))
    }

    @Test func aSideBySideArrangementIsFollowed() {
        var l = twoMonitors(spanning: true)
        Layouts.follow([at("a", 2560, 0), at("b", 0, 0)], in: &l)
        #expect(spots(l) == ["a": CGPoint(x: 2560, y: 0), "b": .zero])
        #expect(l.system == spots(l))
    }

    @Test func aStaircaseKeepsTheLastSideBySideArrangement() {
        var l = twoMonitors(spanning: true)
        Layouts.follow([at("a", 0, 0), at("b", 2560, 0)], in: &l)
        Layouts.follow(staircase, in: &l)
        #expect(spots(l) == ["a": .zero, "b": CGPoint(x: 2560, y: 0)])
        #expect(l.screens.allSatisfy { $0.inSpan })     // still sharing one wallpaper
    }

    @Test func aStaircaseKeepsTheSavedPlacesWhenNoneSeenYet() {
        var l = twoMonitors(spanning: true)      // saved before, with no side-by-side arrangement seen since
        Layouts.follow(staircase, in: &l)
        #expect(spots(l) == ["a": .zero, "b": CGPoint(x: 2560, y: 0)])
        #expect(l.system == nil)
    }

    @Test func draggedScreensStayWhereDragged() {
        var l = twoMonitors(spanning: true)
        l.custom = true
        Layouts.follow([at("a", 2560, 0), at("b", 0, 0)], in: &l)
        #expect(spots(l) == ["a": .zero, "b": CGPoint(x: 2560, y: 0)])
        #expect(l.system?["a"] == CGPoint(x: 2560, y: 0))     // remembered for Match System Settings
    }

    @Test func matchingSystemSettingsDuringAStaircaseUsesTheLastSideBySide() {
        var l = twoMonitors(spanning: true)
        Layouts.follow([at("a", 2560, 0), at("b", 0, 0)], in: &l)     // macOS: b on the left
        l.custom = true
        l.screens = [at("a", 0, 0), at("b", 2560, 0)]                  // dragged the other way
        l.custom = false                                               // Match System Settings
        Layouts.follow(staircase, in: &l)
        #expect(spots(l) == ["a": CGPoint(x: 2560, y: 0), "b": .zero])
    }

    @Test func draggedStraightAcrossBesideALowerScreenLinesUp() {
        // b sits a screen lower; a is dragged level to its left. It lands beside b, not on its corner.
        let p = Layouts.snapped(at("a", 2560, 0), to: CGPoint(x: -2560, y: 0), among: [at("b", 0, 1440)])
        #expect(p == CGPoint(x: -2560, y: 1440))
    }

    @Test func droppingCloseByStillSnapsAsBefore() {
        let p = Layouts.snapped(at("a", 0, 0), to: CGPoint(x: 2600, y: 40), among: [at("b", 0, 0)])
        #expect(p == CGPoint(x: 2560, y: 0))
        let offset = Layouts.snapped(at("a", 0, 0), to: CGPoint(x: 2560, y: 700), among: [at("b", 0, 0)])
        #expect(offset == CGPoint(x: 2560, y: 700))     // half a screen down is a choice, kept
    }
}
