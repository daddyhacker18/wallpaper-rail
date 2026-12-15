import AppKit

// Wallpaper Rail is free. Anyone who'd like to give something for it can, from a page on the
// website that says how. The app only knows that page's address, which stays the same
// whichever way tips are taken. Not in the App Store build: Apple doesn't allow paying for
// an app outside the App Store.
enum Support {
    static let url = URL(string: "https://www.mullins1.com/wallpaper-rail/support")!
    #if APPSTORE
    static let available = false
    #else
    static let available = true
    #endif
    static func open() { NSWorkspace.shared.open(url) }
}
