// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Wallpapers",
    platforms: [.macOS(.v26)],
    traits: [
        // The build downloaded from the website, kept up to date by Sparkle.
        // `swift build --traits WEBSITE`, as `./build.sh website` does.
        .trait(name: "WEBSITE"),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.0"),
    ],
    targets: [
        // Everything the app does, apart from starting it, so the tests can reach it.
        .target(name: "WallpaperRail", dependencies: [
            .product(name: "Sparkle", package: "Sparkle", condition: .when(traits: ["WEBSITE"])),
        ], path: "Sources/WallpaperRail"),
        .executableTarget(name: "Wallpapers", dependencies: ["WallpaperRail"], path: "Sources/Wallpapers"),
        .testTarget(name: "WallpaperRailTests", dependencies: ["WallpaperRail"], path: "Tests/WallpaperRailTests"),
    ],
    swiftLanguageModes: [.v5]
)
