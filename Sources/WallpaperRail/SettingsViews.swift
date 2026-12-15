import AppKit
import SwiftUI

// Settings, opened with ⌘, : a window with a tab for each part, as Mac apps have.
@MainActor
enum SettingsWindow {
    static func make(_ m: GalleryModel) -> NSWindow {
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        let pages: [(String, String, AnyView)] = [
            ("General", "gearshape", AnyView(GeneralSettings(m: m))),
            ("Storage", "internaldrive", AnyView(StorageSettings(m: m))),
        ]
        for (title, symbol, page) in pages {
            let host = NSHostingController(rootView: page)
            host.sizingOptions = .preferredContentSize       // the window fits each tab
            host.title = title                                // and is named for it
            let item = NSTabViewItem(viewController: host)
            item.label = title
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            tabs.addTabViewItem(item)
        }
        let win = NSWindow(contentViewController: tabs)
        win.styleMask = [.titled, .closable]
        win.toolbarStyle = .preference
        win.isReleasedWhenClosed = false
        win.tabbingMode = .disallowed      // no window tabs, so none in the View and Window menus
        win.center()
        return win
    }
}

// Starting up, screens coming and going, keyboard shortcuts, and the log.
struct GeneralSettings: View {
    @ObservedObject var m: GalleryModel

    var body: some View {
        Form {
            Section("Startup") {
                Toggle("Open Wallpaper Rail at login", isOn: Binding(get: { m.openAtLogin }, set: { m.setOpenAtLogin($0) }))
            }
            Section {
                Picker("When screens connect or disconnect", selection: Binding(get: { m.whenScreensChange }, set: { m.setWhenScreensChange($0) })) {
                    Text("Keep what’s showing").tag("keep")
                    Text("Show what they had last time").tag("remember")
                    Text("Show the next ones").tag("next")
                    Divider()
                    Text("Leave them to macOS").tag("off")
                }
            } header: {
                Text("Screens")
            } footer: {
                Text("Each set of screens keeps its own layout").foregroundStyle(.secondary)
            }
            Section("Keyboard Shortcuts") {
                Toggle("Use shortcuts in any app", isOn: Binding(get: { Hotkeys.enabled }, set: { Hotkeys.enabled = $0; m.objectWillChange.send() }))
                shortcut("Next wallpapers", "⌃⌥⌘→")
                shortcut("Previous wallpapers", "⌃⌥⌘←")
                shortcut("Play or pause", "⌃⌥⌘P")
            }
            if Updates.available {
                Section {
                    Toggle("Get beta versions", isOn: Binding(get: { Updates.betas }, set: { Updates.setBetas($0); m.objectWillChange.send() }))
                } header: {
                    Text("Updates")
                } footer: {
                    Text("Try new versions before they’re released. They may have problems").foregroundStyle(.secondary)
                }
            }
            Section {
                LabeledContent("Log") {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Library.logURL]) }
                }
                if Support.available {
                    LabeledContent("Wallpaper Rail is free") {
                        Button("Support Wallpaper Rail…") { Support.open() }
                    }
                }
            } header: {
                Text("Help")
            } footer: {
                Text("Attach the log when reporting a problem").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func shortcut(_ what: String, _ keys: String) -> some View {
        LabeledContent(what) {
            Text(keys).font(.body.monospaced()).foregroundStyle(Hotkeys.enabled ? .primary : .tertiary)
        }
    }
}

// What the app keeps on this Mac: one slider from saving space to being faster, what is in
// use now, and how big pictures from sources are kept.
struct StorageSettings: View {
    @ObservedObject var m: GalleryModel
    @State private var level = Double(Settings.shared.storageLevel)
    @State private var cacheBytes: Int?
    @State private var downloadBytes: Int?

    private var plan: StoragePlan { StoragePlan.levels[Int(level)] }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Text("Save Space").foregroundStyle(.secondary)
                        Slider(value: $level, in: 0...Double(StoragePlan.levels.count - 1), step: 1)
                            .labelsHidden()
                            .accessibilityLabel("Space and speed")
                            .accessibilityValue(plan.name)
                        Text("Faster").foregroundStyle(.secondary)
                    }
                    Text(plan.name).font(.headline)
                    Text(plan.summary).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
                .onChange(of: level) { _, v in choose(Int(v)) }
            } header: {
                Text("Space and Speed")
            } footer: {
                Text("Anything cleared is made again when needed").foregroundStyle(.secondary)
            }
            Section("In Use") {
                LabeledContent("Cache") {
                    HStack {
                        Text(cacheBytes.map(size) ?? "Measuring…").foregroundStyle(.secondary).monospacedDigit()
                        Button("Clear Cache") { AppDelegate.shared.tidy(limit: 0) { Thumbnailer.forget(); measure() } }
                    }
                }
                LabeledContent("Pictures from sources") {
                    HStack {
                        Text(downloadBytes.map(size) ?? "Measuring…").foregroundStyle(.secondary).monospacedDigit()
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Sources.root.deletingLastPathComponent()]) }
                    }
                }
            }
            Section {
                Picker("Size", selection: Binding(get: { Settings.shared.fitDownloads }, set: { v in
                    Settings.shared.fitDownloads = v; m.objectWillChange.send()
                })) {
                    Text("Sized to fit your screens").tag(true)
                    Text("Full size").tag(false)
                }
            } header: {
                Text("Pictures from Sources")
            } footer: {
                Text("For pictures fetched from now on").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .task { measure() }
    }

    // The cache brought within the new limit straight away, and memory to match.
    private func choose(_ v: Int) {
        Settings.shared.storageLevel = v
        Thumbnailer.applyLimit()
        AppDelegate.shared.tidy { measure() }
    }

    private func size(_ n: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }
    // Read off the main thread: a big cache takes a moment to add up.
    private func measure() {
        Task.detached(priority: .utility) {
            let cache = Library.cacheBytes()
            let downloads = [Sources.root, PhotosSource.root, Sources.saved].reduce(0) { $0 + Library.folderBytes($1) }
            await MainActor.run { cacheBytes = cache; downloadBytes = downloads }
        }
    }
}
