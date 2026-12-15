import AppKit
import SwiftUI

// A small picture of the screens above the grid. Select an image and it is drawn on the
// screens the way it would be applied: stretched across the spanning screens, or on one
// screen. Switch between the two with the control beside it, then press Set.
struct ScreenStrip: View {
    @ObservedObject var m: GalleryModel

    var body: some View {
        let _ = Perf.count("ScreenStrip")
        if let layout = m.layout, !layout.screens.isEmpty {
            let u = layout.screens.bounds
            // Screens stacked one above another need more height to stay legible.
            let stacked = u.height > (layout.screens.map(\.h).max() ?? u.height) * 1.2
            // Never wider than the space there is: a fixed width here would hold the window
            // open wider than a small display. Room is kept for the swap buttons beside it.
            let room = width > 0 ? max(width - 36 - 100, 120) : .infinity
            let scale = min(min(stacked ? height * 1.6 : height, 420) / u.height, height * 4 / u.width, room / u.width)
            // The draft is drawn on every wallpaper; the picked one is outlined.
            let target = m.stripSpan ? nil : m.stripTargetKey
            // The screens in the middle, and beneath them where things will go and the buttons.
            VStack(alignment: .center, spacing: 10) {
                // Not what is on screen: somewhere to try things, put up with Apply.
                Text("Preview").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .help("Try images here, nothing changes until Apply")
                ZStack(alignment: .topLeading) {
                    ForEach(layout.screens) { s in
                        let joined = layout.isSpanning && s.inSpan
                        tile(s, in: layout, union: u, scale: scale, image: nil, target: target)
                            // Spanning screens sit edge to edge as one picture; separate ones
                            // stand apart, so it is plain that each takes its own image.
                            .padding(joined ? 0 : 3)
                            .frame(width: s.w * scale, height: s.h * scale)
                            // Laid out in place rather than offset: dragging a picture out
                            // starts from where a view was laid out, not where it was moved to.
                            .padding(.leading, (s.x - u.minX) * scale).padding(.top, (s.y - u.minY) * scale)
                    }
                    if layout.isSpanning, let su = layout.spanUnion {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(m.stripSpan ? Color.accentColor : Color.primary.opacity(0.3), lineWidth: m.stripSpan ? 2.5 : 1)   // blue when it is the one picked
                            .frame(width: su.width * scale, height: su.height * scale)
                            .overlay(alignment: .topLeading) {
                                // The spanning screens are one place for a wallpaper, so one number.
                                if layout.screens.count > layout.spanMembers.count, let k = layout.spanMembers.first?.key {
                                    WallpaperBadge(number: m.area(of: k)).padding(4)
                                }
                            }
                            .offset(x: (su.minX - u.minX) * scale, y: (su.minY - u.minY) * scale)
                            .allowsHitTesting(false)
                    }
                    // In the corner of each wallpaper whose image is cropped to fit it: the whole
                    // image, small, to drag along and move the part that shows.
                    ForEach(Array(m.wallpaperAreas.enumerated()), id: \.offset) { i, keys in
                        qualityLabel(i, keys, in: layout, union: u, scale: scale)
                        cropCorner(i, keys, in: layout, union: u, scale: scale)
                    }
                }
                .frame(width: u.width * scale, height: u.height * scale, alignment: .topLeading)
                .frame(minWidth: 0, maxWidth: .infinity)        // its width never sets the window's
                // Images dragged from below: tried on the screen under the pointer.
                .dropDestination(for: URL.self) { urls, at in
                    guard let s = Screens.under(at, in: layout, union: u, scale: scale) else { return false }
                    return m.preview(urls, onScreen: s.key)
                }
                // Rearranging what the wallpapers show: previewed here, put up with Apply.
                .overlay(alignment: .trailing) {
                    if m.wallpaperAreas.count > 1, m.layoutIsConnected {
                        VStack(spacing: 8) {
                            Button { m.previewSwap() } label: { Image(systemName: "arrow.left.arrow.right") }
                                .help("Swap images between wallpapers")
                            Button { m.previewOnAll() } label: { Image(systemName: "square.on.square") }
                                .disabled(m.pickedDraftImage == nil, help: m.pickedDraftImage == nil ? "Pick a wallpaper first, to show it on all"
                                                                                   : "Show this image on every wallpaper")
                        }
                        .buttonStyle(.borderless).font(.title3)
                        .offset(x: 40)
                    }
                }

                // In one row, or one group to a row when the window is narrow.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { controls }
                    VStack(spacing: 6) { controls }
                }
                .frame(minWidth: 0)
            }
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 4)
            .overlay(alignment: .bottom) { resizeHandle }
            .padding(.bottom, 8)
        }
    }
    @State private var width: CGFloat = 0

    @ViewBuilder private var controls: some View {
        // How the picked wallpaper's image is made to fit. Offered even when it fits
        // already, starting as it is, for cropping closer or another style.
        if let f = m.pickedDraftImage {
            group("Adjust") { FitControls(m: m, img: f, apply: m.draftChanged ? { m.applyPending() } : nil) }
        }
        // What the Preview shows, picked in the gallery or in Up Next: shown now, or into the
        // queue, for the picked wallpaper. One already queued moves rather than going in twice.
        let chosen = m.stripTargets, queued = m.stripQueued
        group("Queue") {
            Button("Show Now") { m.showChosenNow() }
                .disabled(chosen.isEmpty, help: "Show now (Return)")
            Button("Show Next") { m.showChosenNext() }
                .disabled(chosen.isEmpty, help: "Next in the queue for the wallpaper picked above")
            Button("Add to Queue") { m.queueChosen() }
                .disabled(chosen.isEmpty || queued != nil, help: queued != nil ? "Already in the queue" : "Add to the end of the queue")
        }
        // Everything shown below, filtered as it is: the folder, album or collection played,
        // or added to the end of the queue.
        let playable = m.shown.count - (m.showHidden ? m.shown.filter { m.isHidden($0) }.count : 0)     // hidden never play
        if m.viewAsSource != nil, playable > 0 {
            group("All \(playable)") {
                Button("Play All") { m.playThis() }
                    .help("The queue becomes every image shown below, \(m.random ? "in random order" : "in order"), starting now")
                Button("Add All to Queue") { m.addViewToQueue() }
                    .help("Every image shown below, at the end of the queue")
            }
        }
    }

    @ViewBuilder
    private func cropCorner(_ i: Int, _ keys: [String], in layout: Layout, union u: CGRect, scale: CGFloat) -> some View {
        let members = layout.screens.filter { keys.contains($0.key) }
        let t = keys.count > 1 ? layout.spanTarget : members.first.map { layout.target(for: $0) }
        if let t, !members.isEmpty, let id = m.draft[i], let img = m.image(id: id), img.w > 0, img.h > 0,
           abs((CGFloat(img.w) / CGFloat(img.h)) / t.ratio - 1) > 0.02 {
            let a = m.adjustment(for: img, on: t)
            if a.mode == .fill {
                let r = members.bounds
                CropInset(img: img, goes: t.ratio, adjustment: a, height: 20, grown: 44) { m.setAdjustment(img, position: $0, on: t) }
                    .frame(width: r.width * scale, height: r.height * scale, alignment: .bottomTrailing)
                    .offset(x: (r.minX - u.minX) * scale, y: (r.minY - u.minY) * scale)
            }
        }
    }

    // In the other corner, as on a thumbnail: its shape and size, how well it suits this
    // wallpaper, and how many times it has been shown.
    @ViewBuilder
    private func qualityLabel(_ i: Int, _ keys: [String], in layout: Layout, union u: CGRect, scale: CGFloat) -> some View {
        let members = layout.screens.filter { keys.contains($0.key) }
        let t = keys.count > 1 ? layout.spanTarget : members.first.map { layout.target(for: $0) }
        if let t, !members.isEmpty, let id = m.draft[i], let img = m.image(id: id) {
            let q = m.quality(of: img, on: t)
            if !q.shape.isEmpty {
                let r = members.bounds
                QualityPill(img: img, quality: q, stretch: m.adjustment(for: img, on: t).stretch, shown: m.uses[img.id] ?? 0)
                    .frame(width: r.width * scale, height: r.height * scale, alignment: .bottomLeading)
                    .offset(x: (r.minX - u.minX) * scale, y: (r.minY - u.minY) * scale)
            }
        }
    }

    // The image a screen's wallpaper shows in the draft.
    private func draftImage(on s: LayoutScreen) -> WallImage? {
        guard let i = m.wallpaperAreas.firstIndex(where: { $0.contains(s.key) }), let id = m.draft[i] else { return nil }
        return m.image(id: id)
    }

    // The image a screen's wallpaper would show in the rearrangement being looked at.
    private func pendingImage(for s: LayoutScreen) -> (img: WallImage?, ()) {
        guard let i = m.wallpaperAreas.firstIndex(where: { $0.contains(s.key) }), !m.draftIsShowing(i), let id = m.draft[i] else { return (nil, ()) }
        return (m.image(id: id), ())
    }

    // Along the bottom edge, over the line beneath: drag to make the screens bigger or smaller,
    // as macOS's own dividers are dragged, found by the pointer rather than a handle. Remembered.
    @AppStorage("stripHeight") private var height: Double = 110
    @State private var heightAtStart: Double?

    private var resizeHandle: some View {
        Color.clear
            .frame(maxWidth: .infinity).frame(height: 10)
            .contentShape(Rectangle())
            .offset(y: 13)
            .pointerStyle(.rowResize)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { v in
                    let start = heightAtStart ?? height
                    heightAtStart = start
                    height = min(max(start + v.translation.height, 70), 420)
                }
                .onEnded { _ in heightAtStart = nil })
            .help("Drag to make the screens bigger or smaller")
            .accessibilityLabel("Resize the screens preview")
            .accessibilityAdjustableAction { d in height = min(max(height + (d == .increment ? 20 : -20), 70), 420) }
    }

    private func group<Content: View>(_ label: String, @ViewBuilder _ content: @escaping () -> Content) -> some View {
        ControlGroupBox(label, content)
    }

    @ViewBuilder
    private func tile(_ s: LayoutScreen, in layout: Layout, union u: CGRect, scale: CGFloat, image: WallImage?, target: String?) -> some View {
        let joined = layout.isSpanning && s.inSpan
        let chosen = target == s.key        // the screen picked to take the next image
        let shape = RoundedRectangle(cornerRadius: joined ? 0 : 5, style: .continuous)
        let waiting = pendingImage(for: s)
        Group {
            if let p = waiting.img {
                // A swap or copy being looked at: drawn as it would be put up.
                if joined, let su = layout.spanUnion, let t = layout.spanTarget {
                    Color.clear.overlay(alignment: .topLeading) {
                        FittedImage(img: p, size: CGSize(width: su.width * scale, height: su.height * scale), adjustment: Library.effectiveAdjustment(for: p, target: t))
                            .offset(x: -(s.x - su.minX) * scale, y: -(s.y - su.minY) * scale)
                    }
                    .clipped()
                } else {
                    GeometryReader { g in FittedImage(img: p, size: g.size, adjustment: Library.effectiveAdjustment(for: p, target: layout.target(for: s))) }
                }
            } else if let image, joined, m.stripSpan, let su = layout.spanUnion {
                // The part of the image that falls on this screen, as the app will cut it.
                Color.clear.overlay(alignment: .topLeading) {
                    FittedImage(img: image, size: CGSize(width: su.width * scale, height: su.height * scale), adjustment: m.adjustment(for: image))
                        .offset(x: -(s.x - su.minX) * scale, y: -(s.y - su.minY) * scale)
                }
                .clipped()
            } else if let image, chosen {
                GeometryReader { g in FittedImage(img: image, size: g.size, adjustment: m.adjustment(for: image)) }
            } else if let file = m.onScreen[s.key] {
                ThumbView(url: file).opacity(image == nil || joined ? 1 : 0.5)   // what is there now
            } else {
                Rectangle().fill(.quaternary)
            }
        }
        .clipShape(shape)
        .overlay(alignment: .topLeading) {
            if layout.screens.count > 1, !joined { WallpaperBadge(number: m.area(of: s.key)).padding(4) }
        }
        .overlay {
            if !joined { shape.strokeBorder(chosen ? Color.accentColor : Color.primary.opacity(0.3), lineWidth: chosen ? 2.5 : 1) }
        }
        .contentShape(shape)
        // Picks this wallpaper and selects what it shows, changing nothing; a double-click
        // opens that image large, as in the gallery. Counted by AppKit: the first click redraws
        // the strip, and SwiftUI's double-tap would lose count of it.
        .onTapGesture {
            if (NSApp.currentEvent?.clickCount ?? 1) >= 2, let img = draftImage(on: s) { m.openPreview(img) }
            else { m.pick(s.key) }
        }
        // Carries the image it shows, to drop on a collection, the queue or another screen.
        .draggable(file: draftImage(on: s)?.url)
        .contextMenu {
            if let img = draftImage(on: s) { KeepMenu(m: m, img: img, on: layout.isSpanning && s.inSpan ? layout.spanTarget : layout.target(for: s)) }
        }
        .help("Click to pick, double-click to enlarge")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Screen \(m.area(of: s.key)), \(s.name)")
        .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { m.pick(s.key) }
    }

}

// Shows each screen's number on the screen itself for a few seconds, like Identify in
// System Settings, so the diagram can be matched to the monitors on the desk.
@MainActor
enum Identify {
    private static var windows: [NSWindow] = []

    static func show(numbers: [String: Int]) {
        windows.forEach { $0.close() }
        windows = []
        for s in Screens.all() {
            let size = NSSize(width: 380, height: 300)
            let f = s.screen.frame
            let win = NSWindow(contentRect: NSRect(x: f.midX - size.width / 2, y: f.midY - size.height / 2, width: size.width, height: size.height),
                               styleMask: .borderless, backing: .buffered, defer: false)
            win.isOpaque = false
            win.backgroundColor = .clear
            win.level = .screenSaver
            win.ignoresMouseEvents = true
            win.isReleasedWhenClosed = false
            win.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            win.contentView = NSHostingView(rootView: Badge(number: numbers[s.key] ?? 0, name: s.name))
            win.orderFrontRegardless()
            windows.append(win)
        }
        let shown = windows
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            shown.forEach { $0.close() }
            windows.removeAll { w in shown.contains { $0 === w } }
        }
    }

    private struct Badge: View {
        let number: Int
        let name: String
        var body: some View {
            VStack(spacing: 4) {
                Text("\(number)").font(.system(size: 150, weight: .bold, design: .rounded))
                Text(name).font(.title2.weight(.medium)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .glassEffect(.regular, in: .rect(cornerRadius: 44))
            .padding(12)
        }
    }
}
