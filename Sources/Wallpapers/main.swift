import WallpaperRail

// Everything the app does is in the WallpaperRail library, where the tests can reach it.
MainActor.assumeIsolated { WallpaperRailApp.run() }
