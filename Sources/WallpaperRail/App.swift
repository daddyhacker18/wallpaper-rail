import AppKit
import ServiceManagement
import SwiftUI

// A menu item that runs a closure.
final class ActionItem: NSMenuItem, NSMenuItemValidation {
    private let handler: () -> Void
    // For a menu made once, as the main menu is: its tick, name and whether it can be chosen,
    // worked out each time the menu opens.
    private var tick: (() -> Bool)?, name: (() -> String)?, can: (() -> Bool)?
    // Kept here: a menu that enables its own items reports isEnabled as off until it has.
    private let usable: Bool
    init(_ title: String, key: String = "", checked: Bool = false, enabled: Bool = true, _ handler: @escaping () -> Void = {}) {
        self.handler = handler
        usable = enabled
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
        state = checked ? .on : .off
        isEnabled = enabled
    }
    required init(coder: NSCoder) { fatalError("not used") }
    @objc private func fire() { handler() }
    func checked(_ f: @escaping () -> Bool) -> ActionItem { tick = f; return self }
    func titled(_ f: @escaping () -> String) -> ActionItem { name = f; return self }
    func enabled(_ f: @escaping () -> Bool) -> ActionItem { can = f; return self }
    func mods(_ m: NSEvent.ModifierFlags) -> ActionItem { keyEquivalentModifierMask = m; return self }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if let name { title = name() }
        if let tick { state = tick() ? .on : .off }
        return can?() ?? usable
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static private(set) var shared: AppDelegate!
    static let intervals: [(Int, String)] = [
        (0, "Never"), (15, "Every 15 Minutes"), (30, "Every 30 Minutes"),
        (60, "Every Hour"), (240, "Every 4 Hours"), (1440, "Once a Day"),
    ]

    private var item: NSStatusItem!
    private var timer: Timer?
    private var settle: Timer?
    private var before: [String] = []                   // images showing when the screens began to change
    private var screensBefore: Set<String> = []        // the screens connected before then
    private var arrangedBefore: Arrangement?           // and how the layout for them had them arranged
    // The screens as the wallpapers are cut for them: the layout in use, with its screens'
    // places and sizes. Not macOS's own frames, which another app can move about, as Defi
    // does each time System Settings comes forward, without the wallpapers needing to change.
    private struct Arrangement: Equatable { let layout: UUID; let screens: [LayoutScreen] }
    private func arrangement() -> Arrangement { let l = Layouts.current(); return Arrangement(layout: l.id, screens: l.screens) }
    private var sourceTimer: Timer?
    private var lastRun: String?
    private var lastError: String?
    private var shuffling = false
    private var changeAgain: (byHand: Bool, advance: Bool)?
    private var gallery: GalleryWindowController?
    private var settingsWindow: NSWindow?
    private let cfg = Settings.shared

    func applicationDidFinishLaunching(_ note: Notification) {
        AppDelegate.shared = self

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = MenuBarIcon.image()
        item.button?.toolTip = "Wallpaper Rail"
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu

        // Docking, undocking or pivoting a screen: a different set of screens means a different
        // layout, with its own timing. Wait for things to settle, then a fresh set so a
        // spanning image lands on the right screens. A paused layout puts back what it was
        // showing, as macOS may have left a screen with whatever it last had there.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // What was showing before this burst of changes began, to carry over.
                if self.settle?.isValid != true { self.before = Rotator.showingNow(on: self.screensBefore) }
                Layouts.invalidate()
                // No timer until things settle. Working out when the next change is due would
                // look up the layout for a half-listed set of screens, and save one for it.
                self.timer?.invalidate(); self.timer = nil
                // Opening a laptop's lid sends several of these, and the first can come before
                // macOS lists every screen, while it still reports old wallpapers. So the gallery
                // waits too: it is brought up to date once things have settled, not before.
                self.settle?.invalidate()
                self.settle = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        Layouts.invalidate()
                        Library.log("screens changed: \(NSScreen.screens.count) connected, layout \(Layouts.current().name)")
                        self.schedule()
                        if self.gallery?.isOpen == true { self.gallery?.model.reload() }
                        if let note = Layouts.splitNote {
                            Layouts.splitNote = nil
                            self.gallery?.model.say(note)
                        }
                        // New only if made for the screens as they have settled.
                        let made = Layouts.justMade.flatMap { $0.id == Layouts.current().id ? $0 : nil }
                        Layouts.justMade = nil
                        let carried = self.before
                        self.before = []
                        self.screensBefore = Set(Screens.all().map(\.key))
                        // macOS says this for things that leave the screens as they were, such
                        // as waking from sleep or the Dock moving: nothing to change then.
                        let now = self.arrangement(), unchanged = now == self.arrangedBefore
                        self.arrangedBefore = now
                        if unchanged, made == nil { Library.log("screens unchanged"); return }
                        if made != nil { self.showGallery(tab: "screens") }    // a new arrangement: show where to check it
                        guard self.cfg.onScreens else { return }
                        let l = Layouts.current()
                        if l.every > 0, made == nil, self.dueIn <= 0 { self.change(byHand: false); return }   // due anyway
                        switch self.cfg.whenScreensChange {
                        case "next":
                            self.change(byHand: false); return
                        case "keep" where !carried.isEmpty:
                            // What was showing, on the screens as they are now.
                            Rotator.regroup(carrying: carried) { [weak self] files in
                                if self?.gallery?.isOpen == true { self?.gallery?.model.shuffled(problem: nil, byHand: false) }
                                _ = files
                            }
                            return
                        default: break
                        }
                        if let made, made.id == Layouts.current().id {
                            if made.spans { self.change(byHand: false, advance: false) }   // the span, across its new screens
                            return                                                          // otherwise each screen keeps its image
                        }
                        // Screens seen together before: the images they showed last time, cut again
                        // for the screens as they are arranged now, which may have moved.
                        if let files = Rotator.lastShown(for: l) {
                            let assignments = l.areas.compactMap { keys in
                                files[keys[0]].flatMap { Library.imageID(forWallpaper: $0.path) }.map { (keys, $0) }
                            }
                            Rotator.put(assignments) { [weak self] _ in
                                Library.log("put back what these screens last showed")
                                if self?.gallery?.isOpen == true { self?.gallery?.model.shuffled(problem: nil, byHand: false) }
                            }
                            return
                        }
                        self.change(byHand: false, advance: false)
                    }
                }
            }
        }
        // Moving to another Space shows that Space's own wallpaper, which the app may not have
        // set for a long time. Not while the screens are settling: that has its own handling.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.settle?.isValid != true else { return }
                if Rotator.putBackLastShown("space changed"), self.gallery?.isOpen == true {
                    self.gallery?.model.shuffled(problem: nil, byHand: false)
                }
            }
        }
        NSApp.mainMenu = mainMenu()
        // After a restart macOS may start on a Space with an old wallpaper: what the app last
        // showed goes back first, so the queue isn't rearranged around a picture it never chose.
        Rotator.putBackLastShown("started")
        Rotator.syncHeadToScreen()      // the queue starts with whatever is on screen
        Rotator.noteShowing()           // and what is on each screen, to carry over when they change
        screensBefore = Set(Screens.all().map(\.key))
        arrangedBefore = arrangement()
        schedule()
        Layouts.justMade = nil          // a layout made at launch isn't a change of screens
        tidy()
        Hotkeys.start(next: { [weak self] in self?.change() },
                      previous: { [weak self] in self?.previous() },
                      playPause: { [weak self] in self?.togglePlay() })
        Library.log("started: \(Layouts.current().name), \(cfg.folders.count) folders")

        // Apple's wallpapers join every layout once; a layout can remove them after that.
        if !UserDefaults.standard.bool(forKey: "addedSystemFolder") {
            UserDefaults.standard.set(true, forKey: "addedSystemFolder")
            var list = Layouts.all
            for i in list.indices where !list[i].folders.contains(where: { $0.path == Library.systemWallpapers }) {
                list[i].folders.append(Library.systemFolder)
            }
            Layouts.all = list
            Layouts.invalidate()
        }

        // Online sources fetch once a day; check each hour whether one is due.
        Sources.refreshDue()
        sourceTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                Sources.refreshDue()
                if Library.tidyDue { self?.tidy() }      // and the cache, once a day
            }
        }

        // Opening at login is the user's choice, offered on the welcome sheet and in Settings.
        // Moved or renamed since it was set to open at login: that still points at the old
        // copy, so this one isn't registered. Register this one instead.
        if let was = cfg.loginItemPath, was != Bundle.main.bundlePath, SMAppService.mainApp.status != .enabled {
            try? SMAppService.mainApp.unregister()
            do { try SMAppService.mainApp.register(); Library.log("login item now opens \(Bundle.main.bundlePath)") }
            catch { Library.log("couldn't move the login item (\(SMAppService.mainApp.status.rawValue)): \(error.localizedDescription)") }
        }
        if SMAppService.mainApp.status == .enabled { cfg.loginItemPath = Bundle.main.bundlePath }

        // The first launch always opens the window, with a short welcome. After that the app
        // starts quietly in the menu bar unless there is nothing set up to shuffle.
        if !cfg.launchedBefore {
            showGallery()
            gallery?.model.showWelcome = true
        } else if CommandLine.arguments.contains("--gallery") || cfg.folders.isEmpty {
            showGallery()
        }
        Updates.start()
    }

    // New wallpapers on every connected screen. `byHand` is false for the timer and for
    // screens changing, which shouldn't interrupt with a message.
    // Asked again while one is being worked out, as when the screens settle or Show Now is
    // pressed mid-change: done once that one finishes, so it isn't lost.
    // `chosen` is for putting up what the user has just put at the head of the queue, as with
    // Show Now or Hide.
    func change(byHand: Bool = true, advance: Bool = true, chosen: Bool = false) {
        guard !shuffling else { changeAgain = (byHand || changeAgain?.byHand == true, advance || changeAgain?.advance == true); return }
        shuffling = true
        Rotator.change(advance: advance) { [weak self] problem, applied in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.shuffling = false
                if let again = self.changeAgain {
                    self.changeAgain = nil
                    if !applied, self.gallery?.isOpen == true { self.gallery?.model.syncLayouts() }
                    self.change(byHand: again.byHand, advance: again.advance, chosen: true)     // allowed when asked
                    return
                }
                guard applied else {
                    self.schedule()
                    if self.gallery?.isOpen == true { self.gallery?.model.shuffled(problem: nil, byHand: false) }
                    return
                }
                self.schedule()                  // the next change counts from this one
                self.lastError = problem
                let f = DateFormatter(); f.dateFormat = "HH:mm"
                self.lastRun = f.string(from: Date())
                if self.gallery?.isOpen == true { self.gallery?.model.shuffled(problem: problem, byHand: byHand) }
            }
        }
    }

    // The cache brought within its limit, keeping anything on screen or that Previous or
    // reconnecting screens could put back. `limit` 0 clears it, as Settings' Clear Cache does.
    func tidy(limit: Int? = nil, then done: (@MainActor () -> Void)? = nil) {
        var keep = Set(Screens.all().compactMap { Rotator.current(on: $0.screen)?.path })
        for l in Layouts.all {
            keep.formUnion((l.lastShown ?? [:]).values)
            for h in l.history ?? [] { keep.formUnion(h.values) }
            keep.formUnion((l.queue ?? []).map(\.path))
        }
        DispatchQueue.global(qos: .background).async {
            Library.tidyCaches(keep: keep, limit: limit)
            DispatchQueue.main.async { MainActor.assumeIsolated { done?() } }
        }
    }

    // Back to what the screens showed before the last change.
    func previous() {
        if gallery?.isOpen == true { gallery?.model.previous() } else { _ = Rotator.previous() }
    }

    // Whether the screens connected now are playing: what Play or Pause acts on.
    var playing: Bool {
        if gallery?.isOpen == true, let m = gallery?.model, m.layoutIsConnected { return m.shuffleOn }
        return cfg.every > 0
    }

    // Play or pause: whether the wallpapers change by themselves. Playing again goes back to
    // the interval last used.
    func togglePlay() {
        if gallery?.isOpen == true, let m = gallery?.model, m.layoutIsConnected { m.setShuffleOn(!m.shuffleOn); return }
        let d = UserDefaults.standard
        if cfg.every > 0 { d.set(cfg.every, forKey: "resumeEvery"); cfg.every = 0 }
        else { cfg.every = max(d.object(forKey: "resumeEvery") as? Int ?? 30, 15) }
        cfg.lastEvery = cfg.every
        schedule()
        gallery?.model.syncLayouts()
        // Play means play: put up what is next straight away, unless it is already showing.
        if cfg.every > 0, let head = Layouts.current().queue?.first {
            let showing = Screens.all().compactMap { Rotator.current(on: $0.screen)?.path }.compactMap { Library.imageID(forWallpaper: $0) }
            if !showing.contains(head.path) { change(byHand: false) }
        }
    }

    // Restart the timer; a choice made by hand then lasts a full interval.
    // The next change is due a full interval after the last one, so unplugging and plugging
    // back in doesn't start the wait again.
    func schedule() {
        timer?.invalidate(); timer = nil
        guard cfg.every > 0 else { return }
        timer = Timer.scheduledTimer(withTimeInterval: max(5, dueIn), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.change(byHand: false) }
        }
        timer?.tolerance = 30
    }

    // Seconds until the layout connected now is due a change; zero or less when it is overdue.
    private var dueIn: TimeInterval {
        let l = Layouts.current()
        return TimeInterval(l.every * 60) - Date().timeIntervalSince(l.changedAt ?? Date())     // never changed yet: a full wait
    }

    // Opened again from the Finder, Spotlight or the Dock while running: the gallery.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showGallery() }
        return true
    }

    func showGallery(tab: String? = nil) {
        if gallery == nil { gallery = GalleryWindowController() }
        gallery?.show(tab: tab)
    }

    private func showSettings() {
        showGallery()
        guard let model = gallery?.model else { return }
        if settingsWindow == nil {
            let win = SettingsWindow.make(model)
            settingsWindow = win
            settingsClosed = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: win, queue: .main) { [weak self] _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.releaseGalleryIfClosed() } }
            }
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
    private var settingsClosed: NSObjectProtocol?

    // The gallery and Settings both closed: the model and everything it read let go, as the
    // app may sit in the menu bar for days. Made again when next opened.
    func releaseGalleryIfClosed() {
        guard gallery?.isOpen != true, settingsWindow?.isVisible != true else { return }
        if let o = settingsClosed { NotificationCenter.default.removeObserver(o); settingsClosed = nil }
        settingsWindow?.contentViewController = nil
        settingsWindow = nil
        // Set to Faster on the Storage tab: kept loaded, to open again at once.
        if !Settings.shared.storage.keepsGallery { gallery = nil }
    }

    // A wallpaper that couldn't be put up, a moment after the change that asked for it.
    func report(_ problem: String) {
        lastError = problem
        if gallery?.isOpen == true { gallery?.model.say(problem, error: true) }
    }

    func applicationWillTerminate(_ note: Notification) { Rotator.flush() }

    // Quitting stops the shuffling too, which closing the window does not. Say so once.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard gallery?.isOpen == true, cfg.every > 0, !cfg.quitNoticeShown else { return .terminateNow }
        let a = NSAlert()
        a.messageText = "Quit Wallpaper Rail, or just close the window?"
        a.informativeText = "Closing keeps it running in the menu bar"
        a.addButton(withTitle: "Close Window")
        a.addButton(withTitle: "Quit")
        a.addButton(withTitle: "Cancel")
        cfg.quitNoticeShown = true
        switch a.runModal() {
        case .alertFirstButtonReturn: gallery?.close(); return .terminateCancel
        case .alertSecondButtonReturn: return .terminateNow
        default: return .terminateCancel
        }
    }

    // MARK: Main menu, shown while the gallery is open and the app is in the Dock

    private func mainMenu() -> NSMenu {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let sub = NSMenu(title: title)
            sub.autoenablesItems = true
            items.forEach(sub.addItem)
            top.submenu = sub
            main.addItem(top)
            return sub
        }
        func sys(_ title: String, _ action: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            return i
        }
        _ = add("Wallpaper Rail", [
            sys("About Wallpaper Rail", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
        ] + (Updates.available ? [ActionItem("Check for Updates…") { Updates.check() } as NSMenuItem] : [])
          + (Support.available ? [ActionItem("Support Wallpaper Rail…") { Support.open() } as NSMenuItem] : []) + [
            .separator(),
            ActionItem("Settings…", key: ",") { [weak self] in self?.showSettings() },
            .separator(),
            sys("Hide Wallpaper Rail", #selector(NSApplication.hide(_:)), "h"),
            sys("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            sys("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            sys("Quit Wallpaper Rail", #selector(NSApplication.terminate(_:)), "q"),
        ])
        // Sources as in the sidebar's menu; one already added is shown rather than added again.
        let sources = NSMenuItem(title: "Add Source", action: nil, keyEquivalent: "")
        let kinds = NSMenu(title: "Add Source")
        kinds.addItem(ActionItem("Photos Album…") { [weak self] in self?.gallery?.model.choosingAlbum = true })
        kinds.addItem(.separator())
        for k in SourceKind.allCases where ![.custom, .photos].contains(k) {
            kinds.addItem(ActionItem(k.title) { [weak self] in
                guard let m = self?.gallery?.model else { return }
                if let s = m.sources.first(where: { $0.kind == k }) { m.tab = m.tag(for: s) } else { m.addSource(k) }
            })
        }
        kinds.addItem(ActionItem("Custom Address…") { [weak self] in self?.gallery?.model.addSource(.custom) })
        sources.submenu = kinds
        _ = add("File", [
            ActionItem("Add Folder…", key: "o") { [weak self] in self?.gallery?.model.chooseFolders() },
            ActionItem("Add Images…", key: "o") { [weak self] in self?.gallery?.model.addImages() }.mods([.command, .shift]),
            ActionItem("New Collection…", key: "n") { [weak self] in
                guard let m = self?.gallery?.model else { return }
                m.pendingForNewCollection = []; m.namingCollection = true
            },
            sources,
            .separator(),
            sys("Close Window", #selector(NSWindow.performClose(_:)), "w"),
        ])
        _ = add("Edit", [
            // Typing in a field, the typing, and only that; otherwise the last change of wallpaper.
            ActionItem("Undo Wallpaper Change", key: "z") { [weak self] in
                if let t = NSApp.keyWindow?.firstResponder as? NSTextView { if t.undoManager?.canUndo == true { t.undoManager?.undo() } }
                else { self?.gallery?.model.undo() }
            }.titled { NSApp.keyWindow?.firstResponder is NSTextView ? "Undo" : "Undo Wallpaper Change" },
            .separator(),
            sys("Cut", #selector(NSText.cut(_:)), "x"),
            sys("Copy", #selector(NSText.copy(_:)), "c"),
            sys("Paste", #selector(NSText.paste(_:)), "v"),
            sys("Select All", #selector(NSResponder.selectAll(_:)), "a"),
        ])
        // What is selected, in the grid or in Up Next, as the Preview's buttons act on; for
        // keeping it, the picture in the Preview too, as the toolbar does.
        let selected = { [weak self] in self?.gallery?.model.pickedImages ?? [] }
        let anySelected = { !selected().isEmpty }
        let picked = { [weak self] in self?.gallery?.model.chosenImages ?? [] }
        let any = { !picked().isEmpty }
        let addTo = NSMenuItem(title: "Add to Collection", action: nil, keyEquivalent: "")
        let lists = NSMenu(title: "Add to Collection")
        lists.delegate = self
        collectionsMenu = lists
        addTo.submenu = lists
        _ = add("Image", [
            ActionItem("Show Now") { [weak self] in self?.gallery?.model.showChosenNow() }.enabled(anySelected),
            ActionItem("Show Next") { [weak self] in self?.gallery?.model.showChosenNext() }.enabled(anySelected),
            ActionItem("Add to Queue") { [weak self] in self?.gallery?.model.queueChosen() }
                .enabled { [weak self] in anySelected() && self?.gallery?.model.stripQueued == nil },
            .separator(),
            ActionItem("Add to Favourites") { [weak self] in self?.gallery?.model.toggleFavourite(picked()) }
                .titled { [weak self] in
                    let p = picked()
                    return !p.isEmpty && p.allSatisfy { self?.gallery?.model.isFavourite($0) == true } ? "Remove from Favourites" : "Add to Favourites"
                }.enabled(any),
            addTo,
            ActionItem("Hide") { [weak self] in self?.gallery?.model.toggleHidden(picked()) }
                .titled { [weak self] in
                    let p = picked()
                    return !p.isEmpty && p.allSatisfy { self?.gallery?.model.isHidden($0) == true } ? "Unhide" : "Hide"
                }.enabled(any),
            .separator(),
            ActionItem("Open Large View") { [weak self] in
                if let m = self?.gallery?.model, let img = m.selectedImages.first { m.openPreview(img) }
            }.enabled { [weak self] in !(self?.gallery?.model.selectedImages.isEmpty ?? true) },
            ActionItem("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(picked().map(\.url)) }.enabled(any),
            ActionItem("Revert to Automatic Fit") { [weak self] in
                guard let m = self?.gallery?.model else { return }
                picked().filter { m.isAdjustedByHand($0) }.forEach { m.resetAdjustment($0) }
            }.enabled { [weak self] in picked().contains { self?.gallery?.model.isAdjustedByHand($0) == true } },
        ])
        let sortBy = NSMenuItem(title: "Sort By", action: nil, keyEquivalent: "")
        let orders = NSMenu(title: "Sort By")
        for s in SortBy.allCases {
            orders.addItem(ActionItem(s.rawValue) { [weak self] in self?.gallery?.model.sort = s }
                .checked { [weak self] in self?.gallery?.model.sort == s })
        }
        sortBy.submenu = orders
        _ = add("View", [
            ActionItem("Find", key: "f") { [weak self] in self?.gallery?.focusSearch() },
            ActionItem("Filter", key: "f") { [weak self] in self?.gallery?.model.browsing.toggle() }
                .mods([.command, .option]).checked { [weak self] in self?.gallery?.model.browsing == true },
            .separator(),
            ActionItem("Only Images That Fit") { [weak self] in self?.gallery?.model.fitOnly.toggle() }
                .checked { [weak self] in self?.gallery?.model.fitOnly == true },
            ActionItem("Show Hidden Images") { [weak self] in self?.gallery?.model.showHidden.toggle() }
                .checked { [weak self] in self?.gallery?.model.showHidden == true },
            sortBy,
            .separator(),
            ActionItem("Screens Preview") { [weak self] in self?.gallery?.model.showStrip.toggle() }
                .checked { [weak self] in self?.gallery?.model.showStrip == true },
            ActionItem("Up Next", key: "u") { [weak self] in self?.gallery?.model.showQueue.toggle() }
                .checked { [weak self] in self?.gallery?.model.showQueue == true },
            sys("Show Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]),
            .separator(),
            ActionItem("Larger Thumbnails", key: "+") { [weak self] in self?.gallery?.model.zoom(by: 1.2) },
            ActionItem("Smaller Thumbnails", key: "-") { [weak self] in self?.gallery?.model.zoom(by: 1 / 1.2) },
            .separator(),
            ActionItem("Reload Folders", key: "r") { [weak self] in self?.gallery?.model.reload() },
            .separator(),
            sys("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
        let every = NSMenuItem(title: "Change Every", action: nil, keyEquivalent: "")
        let intervals = NSMenu(title: "Change Every")
        for (minutes, name) in ScreensView.intervals {
            intervals.addItem(ActionItem(name) { [weak self] in self?.gallery?.model.setEvery(minutes) }
                .checked { [weak self] in self?.gallery?.model.shuffleEvery == minutes })
        }
        every.submenu = intervals
        _ = add("Controls", [
            ActionItem("Play", key: "p") { [weak self] in self?.togglePlay() }
                .titled { [weak self] in (self?.playing ?? false) ? "Pause" : "Play" },
            ActionItem("Next Wallpapers", key: "]") { [weak self] in self?.change() },
            ActionItem("Previous Wallpapers", key: "[") { [weak self] in self?.previous() },
            .separator(),
            ActionItem("Play This", key: "\r") { [weak self] in self?.gallery?.model.playThis() }
                .enabled { [weak self] in self?.gallery?.model.viewAsSource != nil },
            .separator(),
            ActionItem("Shuffle") { [weak self] in if let m = self?.gallery?.model { m.setRandom(!m.random) } }
                .checked { [weak self] in self?.gallery?.model.random == true },
            ActionItem("Repeat") { [weak self] in if let m = self?.gallery?.model { m.setRepeat(!m.repeatOn) } }
                .checked { [weak self] in self?.gallery?.model.repeatOn == true },
            every,
        ])
        let window = add("Window", [
            sys("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            sys("Zoom", #selector(NSWindow.performZoom(_:))),
        ])
        NSApp.windowsMenu = window
        // The log sits deep in the app's sandbox folder, so this finds it to attach to a report.
        NSApp.helpMenu = add("Help", [
            ActionItem("Show Log in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Library.logURL]) },
        ])
        return main
    }

    // MARK: Menu bar menu, rebuilt each time it opens

    // Kept short: what is playing, the transport, marking, and the way into the window.
    // Everything else lives in the gallery.
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === collectionsMenu { fillCollections(menu); return }
        menu.removeAllItems()
        let layout = Layouts.current()
        let playing = cfg.every > 0
        menu.addItem(ActionItem((playing ? "Playing" : "Paused") + ((layout.queue ?? []).isEmpty ? "" : "  ·  \((layout.queue ?? []).count) queued"), enabled: false))
        if let e = lastError { menu.addItem(ActionItem("⚠︎ " + String(e.prefix(90)), enabled: false)) }
        if let v = Updates.pending {
            menu.addItem(ActionItem("Wallpaper Rail \(v) Is Available…") { Updates.check() })
            menu.addItem(.separator())
        }
        if layout.arranged == false {
            menu.addItem(ActionItem("Arrange New Screens…") { [weak self] in self?.showGallery(tab: "screens") })
            menu.addItem(.separator())
        }
        menu.addItem(ActionItem(playing ? "Pause" : "Play") { [weak self] in self?.togglePlay() })
        menu.addItem(ActionItem(shuffling ? "Changing…" : "Next Wallpapers", enabled: !shuffling) { [weak self] in self?.change() })
        menu.addItem(ActionItem("Previous Wallpapers", enabled: !(layout.history ?? []).isEmpty) { [weak self] in self?.previous() })
        menu.addItem(.separator())
        for i in currentItems() { menu.addItem(i) }
        menu.addItem(.separator())
        menu.addItem(ActionItem("Open Gallery") { [weak self] in self?.showGallery() })
        menu.addItem(ActionItem("Settings…") { [weak self] in self?.showSettings() })
        if Updates.available { menu.addItem(ActionItem("Check for Updates…") { Updates.check() }) }
        if Support.available { menu.addItem(ActionItem("Support Wallpaper Rail…") { Support.open() }) }
        menu.addItem(.separator())
        menu.addItem(ActionItem("Quit Wallpaper Rail") { NSApp.terminate(nil) })
    }

    // Image › Add to Collection: the collections as they are now, and a new one.
    private var collectionsMenu: NSMenu?
    private func fillCollections(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let m = gallery?.model else { return }
        let picked = m.chosenImages
        for c in m.collectionsToAdd(picked) {
            menu.addItem(ActionItem(c.name) { m.add(picked, to: c.id) }.enabled { !picked.isEmpty })
        }
        menu.addItem(.separator())
        menu.addItem(ActionItem("New Collection…") { m.pendingForNewCollection = picked; m.namingCollection = true }.enabled { !picked.isEmpty })
    }

    // What is on screen now: favourite it, hide it, or find it in the Finder to do anything else.
    private func currentItems() -> [NSMenuItem] {
        var order: [String] = []
        var screensFor: [String: [String]] = [:]
        for s in Screens.all() {
            guard let p = Rotator.current(on: s.screen)?.path, let id = Library.imageID(forWallpaper: p) else { continue }
            if screensFor[id] == nil { order.append(id) }
            screensFor[id, default: []].append(s.name)
        }
        let entries = order.map { id -> (title: String, id: String) in
            let names = screensFor[id] ?? []
            let where_ = names.count > 1 ? "\(names.count) screens" : (names.first ?? "")
            return ("\((id as NSString).lastPathComponent) on \(where_)", id)
        }
        let saved = Set(cfg.favourites.map(\.path))
        let favourites = Set(order.filter { saved.contains($0) || saved.contains(Sources.savedCopy(of: $0)) })
        func toggle(_ id: String) {
            var f = cfg.favourites
            if favourites.contains(id) { f.removeAll { $0.path == id || $0.path == Sources.savedCopy(of: id) } }
            else { f.append(CollectionEntry(path: Sources.keep(id), span: (screensFor[id]?.count ?? 1) > 1)) }   // from a source: saved first
            cfg.favourites = f
            if gallery?.isOpen == true { gallery?.model.reload() }
        }
        func reveal(_ id: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: id)]) }
        // The gallery's model, read if the window isn't open, to act as the gallery does,
        // and let go again soon after if it still isn't.
        func model() -> GalleryModel? {
            if gallery == nil { gallery = GalleryWindowController() }
            guard let m = gallery?.model else { return nil }
            if gallery?.isOpen != true {
                m.reload()
                DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in MainActor.assumeIsolated { self?.releaseGalleryIfClosed() } }
            }
            return m
        }
        // Hidden as in the gallery: out of the queue, never played, and the next one up.
        func hide(_ id: String) {
            if let m = model(), let img = m.image(id: id), !m.isHidden(img) { m.toggleHidden([img]) }
        }
        // Collections, as in the gallery, the one open there first and offered on its own.
        // Favourites has its own item.
        let open = gallery?.isOpen == true ? gallery?.model.currentCollection.flatMap { $0.isSystem ? nil : $0 } : nil
        let lists = Layouts.current().allCollections.filter { !$0.isFavourites }
        func add(_ id: String, to c: UUID) {
            if let m = model(), let img = m.image(id: id) { m.add([img], to: c) }
        }
        func collectionItems(_ id: String) -> NSMenu {
            let menu = NSMenu()
            var cs = lists.filter { !$0.holds(id) }
            if let o = open, let i = cs.firstIndex(where: { $0.id == o.id }) { cs.insert(cs.remove(at: i), at: 0) }
            for c in cs { menu.addItem(ActionItem(c.name) { add(id, to: c.id) }) }
            if !cs.isEmpty { menu.addItem(.separator()) }
            menu.addItem(ActionItem("New Collection…") { [weak self] in
                guard let m = model(), let img = m.image(id: id) else { return }
                self?.showGallery()
                m.pendingForNewCollection = [img]; m.namingCollection = true
            })
            return menu
        }
        func submenu(_ title: String, _ menu: NSMenu) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            i.submenu = menu
            return i
        }
        // Keeping it or not, together; then finding it.
        var out: [NSMenuItem] = []
        if entries.count == 1 {
            let e = entries[0]
            out.append(ActionItem(favourites.contains(e.id) ? "Remove Current Wallpaper from Favourites" : "Add Current Wallpaper to Favourites") { toggle(e.id) })
            if let o = open, !o.holds(e.id) { out.append(ActionItem("Add Current Wallpaper to “\(o.name)”") { add(e.id, to: o.id) }) }
            out.append(submenu("Add Current Wallpaper to Collection", collectionItems(e.id)))
            out.append(ActionItem("Hide Current Wallpaper") { hide(e.id) })
            out.append(.separator())
            out.append(ActionItem("Show Current Wallpaper in Finder") { reveal(e.id) })
        } else if entries.count > 1 {
            let fav = NSMenu(), toOpen = NSMenu(), toAny = NSMenu(), hidden = NSMenu(), finder = NSMenu()
            for e in entries {
                fav.addItem(ActionItem(e.title, checked: favourites.contains(e.id)) { toggle(e.id) })
                if let o = open { toOpen.addItem(ActionItem(e.title, checked: o.holds(e.id)) { if !o.holds(e.id) { add(e.id, to: o.id) } }) }
                toAny.addItem(submenu(e.title, collectionItems(e.id)))
                hidden.addItem(ActionItem(e.title) { hide(e.id) })
                finder.addItem(ActionItem(e.title) { reveal(e.id) })
            }
            out.append(submenu("Favourite Current Wallpaper", fav))
            if let o = open { out.append(submenu("Add Current Wallpaper to “\(o.name)”", toOpen)) }
            out += [submenu("Add Current Wallpaper to Collection", toAny), submenu("Hide Current Wallpaper", hidden),
                    .separator(), submenu("Show Current Wallpaper in Finder", finder)]
        }
        return out
    }
}
