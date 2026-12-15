import Testing
@testable import WallpaperRail

// Whether an image suits a screen: little lost to cropping, and not enlarged much.
struct FitTests {
    let fiveK = FitTarget(w: 5120, h: 2880, spanning: false, name: "5K")
    let span = FitTarget(w: 10240, h: 2880, spanning: true, name: "two 5K")

    @Test func sameShapeBigEnoughFits() {
        #expect(image(5120, 2880).fits(fiveK))
        #expect(image(7680, 4320).fits(fiveK))
    }

    @Test func tooSmallDoesNot() {
        #expect(!image(1920, 1080).fits(fiveK))         // enlarged more than one and a half times
        #expect(image(3840, 2160).fits(fiveK))          // 4K on 5K: a third bigger, allowed
    }

    @Test func tooDifferentAShapeDoesNot() {
        #expect(!image(5120, 2880).fits(span))          // half of it would be cropped away
        #expect(image(5120, 3200).fits(fiveK))          // 16:10 on 16:9 loses a tenth
    }

    @Test func sizeNotKnownIsLetThrough() {
        #expect(image(0, 0).fits(fiveK))
    }

    @Test func readyMadeHalvesOnlyGoAcrossScreens() {
        #expect(!image(10240, 2880, pair: true).fits(fiveK))
        #expect(image(10240, 2880, pair: true).fits(span))
    }

    @Test func macOSWallpapersAreMadeToBeCropped() {
        let square = image(6016, 6016, at: Library.systemWallpapers + "/Sequoia.heic", folder: Library.systemWallpapers)
        #expect(square.fits(fiveK))
        #expect(!image(6016, 6016).fits(fiveK))
    }

    @Test(arguments: [
        (7680, 2160, "32:9"), (3840, 2160, "16:9"), (2560, 1600, "16:10"), (3440, 1440, "21:9"),
        (1000, 1000, "1:1"), (1080, 1920, "9:16"), (1000, 300, "3.33:1"), (0, 0, ""),
    ])
    func shapeNames(w: Int, h: Int, name: String) {
        #expect(Library.shapeName(w: w, h: h) == name)
    }

    @Test func sizeTiersGoByTheLongerSide() {
        #expect(SizeTier.k8.matches(image(7680, 4320)))
        #expect(SizeTier.k5.matches(image(2880, 5120)))         // portrait counts by its height
        #expect(!SizeTier.k8.matches(image(5120, 2880)))
        #expect(SizeTier.small.matches(image(1920, 1080)))
        #expect(!SizeTier.small.matches(image(0, 0)))           // unknown isn't small
    }

    @Test func folderShapesSuitTheirScreens() {
        #expect(FolderUse.landscape.fits(.landscape) && !FolderUse.landscape.fits(.portrait))
        let kinds: [ScreenKind] = [.builtin, .portrait, .landscape]
        #expect(kinds.allSatisfy(FolderUse.any.fits))
        #expect(!kinds.contains(where: FolderUse.span.fits))
    }
}
