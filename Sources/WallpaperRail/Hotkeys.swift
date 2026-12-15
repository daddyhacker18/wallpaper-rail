import AppKit
import Carbon.HIToolbox

// Shortcuts that work whichever app is in front: ⌃⌥⌘→ next, ⌃⌥⌘← previous, ⌃⌥⌘P play or
// pause. Registered with the system, so no Accessibility permission is needed.
@MainActor
enum Hotkeys {
    private static var refs: [EventHotKeyRef] = []
    private static var installed = false
    private static var actions: [UInt32: () -> Void] = [:]

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "globalShortcuts") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "globalShortcuts"); apply() }
    }

    static func start(next: @escaping () -> Void, previous: @escaping () -> Void, playPause: @escaping () -> Void) {
        actions = [1: next, 2: previous, 3: playPause]
        apply()
    }

    private static func apply() {
        for r in refs { UnregisterEventHotKey(r) }
        refs = []
        guard enabled, !actions.isEmpty else { return }
        if !installed {
            installed = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var id = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                  MemoryLayout<EventHotKeyID>.size, nil, &id)
                let which = id.id
                DispatchQueue.main.async { MainActor.assumeIsolated { Hotkeys.fire(which) } }
                return noErr
            }, 1, &spec, nil, nil)
        }
        let mods = UInt32(controlKey | optionKey | cmdKey)
        for (id, key) in [(UInt32(1), kVK_RightArrow), (2, kVK_LeftArrow), (3, kVK_ANSI_P)] {
            var ref: EventHotKeyRef?
            let hk = EventHotKeyID(signature: OSType(0x574C5050), id: id)     // 'WLPP'
            if RegisterEventHotKey(UInt32(key), mods, hk, GetApplicationEventTarget(), 0, &ref) == noErr, let ref { refs.append(ref) }
            else { Library.log("shortcut \(id) could not be registered; another app may be using it") }
        }
        Library.log("shortcuts registered: \(refs.count) of 3")
    }

    private static func fire(_ id: UInt32) { Library.log("shortcut \(id) pressed"); actions[id]?() }
}
