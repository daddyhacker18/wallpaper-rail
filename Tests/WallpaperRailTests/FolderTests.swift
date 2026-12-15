import Foundation
import Testing
@testable import WallpaperRail

// Reading real folders of image files.
struct FolderTests {
    func names(_ urls: [URL], in tmp: TempFolder) -> [String] {
        urls.map { String($0.standardizedFileURL.path.dropFirst(tmp.url.standardizedFileURL.path.count + 1)) }.sorted()
    }

    @Test func imagesInAFolderAndOptionallyThoseInside() throws {
        let tmp = try TempFolder()
        try tmp.image("a.jpg", 16, 9); try tmp.image("b.png", 16, 9); try tmp.image("c.jpg", 16, 9, in: "inside")
        try tmp.file("notes.txt"); try tmp.image(".hidden.jpg", 16, 9)
        #expect(names(Library.imagesWithin(tmp.url, deep: false), in: tmp) == ["a.jpg", "b.png"])
        #expect(names(Library.imagesWithin(tmp.url, deep: true), in: tmp) == ["a.jpg", "b.png", "inside/c.jpg"])
    }

    // Left and right halves made to go across two screens: each left one stands for its pair.
    @Test func readyMadeHalvesCountOnce() throws {
        let tmp = try TempFolder()
        try tmp.image("x.jpg", 16, 9, in: "left"); try tmp.image("x.jpg", 16, 9, in: "right")
        #expect(names(Library.imagesWithin(tmp.url, deep: false), in: tmp) == ["left/x.jpg"])
        #expect(Library.guessUse(tmp.url) == .span)
    }

    @Test func sizeIsReadFromTheFile() throws {
        let tmp = try TempFolder()
        let plain = try tmp.image("plain.jpg", 300, 200)
        #expect(Library.pixelSize(plain).map { [$0.w, $0.h] } == [300, 200])
    }

    // A photo stored on its side and marked to be turned is measured as it is seen.
    @Test func turnedPhotosAreMeasuredTurned() throws {
        let tmp = try TempFolder()
        let turned = try tmp.image("phone.jpg", 300, 200, orientation: 6)
        #expect(Library.pixelSize(turned).map { [$0.w, $0.h] } == [200, 300])
    }

    @Test(arguments: [(320, 90, FolderUse.span), (160, 90, .landscape), (160, 100, .builtin), (90, 160, .portrait), (100, 100, .any)])
    func aFolderIsGuessedByItsImages(w: Int, h: Int, use: FolderUse) throws {
        let tmp = try TempFolder()
        for i in 0..<3 { try tmp.image("\(i).jpg", w, h) }
        #expect(Library.guessUse(tmp.url) == use)
    }

    @Test func anEmptyFolderCouldBeAnything() throws {
        #expect(Library.guessUse(try TempFolder().url) == .any)
    }

    // Only the Photos copies the app made are cleared from an album's folder.
    @Test func photosCopiesKnownByName() {
        #expect(PhotosSource.isCopy(URL(fileURLWithPath: "/x/IMG_0001 a1b2c3.heic")))
        #expect(PhotosSource.isCopy(URL(fileURLWithPath: "/x/Beach at dusk 0f9e8d.jpg")))
        #expect(!PhotosSource.isCopy(URL(fileURLWithPath: "/x/Holiday.jpg")))
        #expect(!PhotosSource.isCopy(URL(fileURLWithPath: "/x/My scan 2024.png")))
    }
}
