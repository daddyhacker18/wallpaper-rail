import Foundation
#if WEBSITE
import Sparkle
#endif

// The website build keeps itself up to date with Sparkle: it looks for a new version once a
// day, and Check for Updates… looks straight away. App Store copies are updated by the App
// Store, and testers' builds by hand.
//
// Two feeds: releases, and betas, which offers releases as well so someone trying betas is
// never left behind on an older one. Betas are for whoever turns them on in Settings.
enum UpdateFeed {
    static let release = "https://www.mullins1.com/wallpaper-rail/appcast.xml"
    static let beta = "https://www.mullins1.com/wallpaper-rail/appcast-beta.xml"
    static func url(beta on: Bool) -> String { on ? beta : release }

    // Copies before 0.2.0 had no setting, so the beta feed was given to one by setting
    // Sparkle's own SUFeedURL default. Read as the setting, once, and that default cleared.
    static func migrate(_ d: UserDefaults) -> Bool? {
        guard let old = d.string(forKey: "SUFeedURL") else { return nil }
        d.removeObject(forKey: "SUFeedURL")
        return old == beta
    }
}

@MainActor enum Updates {
    static var betas: Bool {
        get { UserDefaults.standard.bool(forKey: "betaUpdates") }
        set { UserDefaults.standard.set(newValue, forKey: "betaUpdates") }
    }
    // A newer version found by the daily check and not yet looked at: its version, shown in
    // the menu bar menu until it is.
    static private(set) var pending: String?

    #if WEBSITE
    static let available = true
    private static let delegate = Delegate()
    private static let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: delegate, userDriverDelegate: delegate)
    static func start() {
        if let on = UpdateFeed.migrate(.standard) { betas = on }
        controller.startUpdater()
    }
    static func check() { controller.checkForUpdates(nil) }
    // Turned on or off: look straight away, on the feed now chosen.
    static func setBetas(_ on: Bool) {
        betas = on
        controller.updater.checkForUpdatesInBackground()
    }

    private final class Delegate: NSObject, SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {   // Sparkle calls it on the main thread
        func feedURLString(for updater: SPUUpdater) -> String? { UpdateFeed.url(beta: Updates.betas) }

        // A menu bar app is never the one in front, so a new version found by the daily
        // check doesn't take focus from whatever the user is doing: it waits in the menu bar
        // menu, and choosing it shows what's new and Install Update.
        var supportsGentleScheduledUpdateReminders: Bool { true }
        func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
            immediateFocus
        }
        func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
            Updates.pending = handleShowingUpdate ? nil : update.displayVersionString
        }
        func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) { Updates.pending = nil }
        func standardUserDriverWillFinishUpdateSession() { Updates.pending = nil }
    }
    #else
    static let available = false
    static func start() {}
    static func check() {}
    static func setBetas(_ on: Bool) {}
    #endif
}
