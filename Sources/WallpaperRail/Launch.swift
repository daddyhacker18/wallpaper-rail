import AppKit
import ServiceManagement

// Starting the app. Called by the small executable in Sources/Wallpapers; everything else
// lives here, in a library, so the tests can reach it.
public enum WallpaperRailApp {
    @MainActor static let delegate = AppDelegate()

    @MainActor public static func run() {
        // Before anything reads a setting or a file.
        Library.rotateLog()
        if Library.carryOverOldSettings() { try? SMAppService.mainApp.register() }
        Access.start()
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.accessory)   // menu bar only, no Dock icon
        app.run()
    }
}
