import SwiftUI

// Screens: the layout drawn to scale, each screen showing its wallpaper, and beneath it the
// wallpapers in a row, left to right like the screens: how many there are and which screens
// share each. Drag a screen in the drawing to match the desk; drag one between wallpapers to
// change which share an image.
struct ScreensView: View {
    @ObservedObject var m: GalleryModel

    static let intervals: [(Int, String)] = [
        (0, "Never"), (15, "15 minutes"), (30, "30 minutes"), (60, "Hour"), (240, "4 hours"), (1440, "Day"),
    ]

    // As in the gallery: the drawing of the screens, and beneath it the settings in labelled
    // groups, in one centred row, or two when the window is narrow.
    var body: some View {
        let _ = Perf.count("ScreensView")
        VStack(spacing: 0) {
            if m.layouts.count > 1 { LayoutPicker(m: m); Divider() }
            Diagram(m: m).frame(maxWidth: .infinity, maxHeight: .infinity)
            if let l = m.layout {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { wallpapers(l); screens(l); apply }
                    VStack(spacing: 8) { wallpapers(l); screens(l); apply }
                }
                .frame(minWidth: 0, maxWidth: .infinity)    // never holds the window wider
                .padding(.horizontal, 18).padding(.vertical, 12)
            }
        }
    }

    @ViewBuilder private func wallpapers(_ l: Layout) -> some View {
        if l.screens.count > 1 {
            ControlGroupBox("Wallpapers") {
                Picker("How many wallpapers", selection: Binding(get: { m.wallpaperAreas.count }, set: { m.setWallpaperCount($0) })) {
                    ForEach(1...l.screens.count, id: \.self) { n in Text("\(n)").tag(n) }
                }
                .pickerStyle(.segmented).labelsHidden()
                .help("How many wallpapers, 1 spans every screen")
            }
        }
    }

    // As in the gallery's preview: rearranging and regrouping change the drawing only, until Apply.
    @ViewBuilder private var apply: some View {
        if m.layoutIsConnected {
            ControlGroupBox("Changes") {
                Button("Revert") { m.revertScreens() }
                    .disabled(!m.screensChanged, help: "Back to how the screens were before these changes")
                Button("Apply") { m.applyScreens() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!m.screensChanged, help: "Put the wallpapers up as drawn")
            }
        }
    }

    @ViewBuilder private func screens(_ l: Layout) -> some View {
        if l.screens.count > 1 {
            ControlGroupBox("Screens") {
                Button("Identify") { m.identifyScreens() }
                    .disabled(!m.layoutIsConnected, help: m.layoutIsConnected ? "Show each screen’s number on it" : "Only possible while these screens are connected")
                if l.custom {
                    Button("Match System Settings") { m.matchSystemArrangement() }
                        .disabled(!m.layoutIsConnected, help: m.layoutIsConnected ? "Go back to the arrangement in System Settings" : "Only possible while these screens are connected")
                }
            }
        }
    }
}

// Every set of screens that has been connected, each remembered with its own arrangement,
// wallpapers and folders. Pick one to see and change what it remembers; the one connected
// now comes first.
private struct LayoutPicker: View {
    @ObservedObject var m: GalleryModel
    @State private var renaming: Layout?
    @State private var forgetting: Layout?

    var body: some View {
        // The layouts for the screens connected now come first, the one in use leading, with
        // a way to add another; those for other screens follow, set apart.
        let sig = m.layouts.first { $0.id == m.connectedLayout }?.signature
        let rank = { (l: Layout) in l.id == m.connectedLayout ? 0 : l.signature == sig ? 1 : 2 }
        let order = m.layouts.sorted { a, b in (rank(a), a.name) < (rank(b), b.name) }
        let mine = order.filter { rank($0) < 2 }, others = order.filter { rank($0) == 2 }
        // Centred while they fit, scrolling once there are more than the width holds.
        GeometryReader { g in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(mine) { l in card(l) }
                    if m.connectedLayout != nil { newCard }
                    if !others.isEmpty {
                        Divider().frame(height: 70).padding(.horizontal, 6)
                        ForEach(others) { l in card(l) }
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 10)
                .frame(minWidth: g.size.width)
            }
        }
        .frame(height: 115)
        .sheet(item: $renaming) { l in
            NameSheet(title: "Name Layout", name: l.name, button: "OK") { m.renameLayout(l.id, to: $0) }
        }
        .confirmationDialog("Forget “\(forgetting?.name ?? "")”?", isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } })) {
            Button("Forget Layout", role: .destructive) { if let l = forgetting { m.deleteLayout(l.id) }; forgetting = nil }
            Button("Cancel", role: .cancel) { forgetting = nil }
        } message: {
            Text(forgetting.map { $0.id == m.connectedLayout } == true
                 ? "Your images stay, another layout takes over"
                 : "Your images stay where they are")
        }
    }

    // Another way to set up the screens connected now.
    private var newCard: some View {
        // Named straight away: it starts as a copy, and only its name tells the two apart.
        Button { if let l = m.newLayout() { renaming = l } } label: { VStack(spacing: 6) {
            Image(systemName: "plus").font(.title2).foregroundStyle(.secondary).frame(width: 120, height: 44)
            VStack(spacing: 1) {
                Text("New Layout").font(.callout)
                Text("for these screens").font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 150)
        }
        .padding(.horizontal, 8).padding(.vertical, 8)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Another way to set up these screens")
    }

    // How the screens take wallpapers, in a word.
    private func kind(_ l: Layout) -> String? {
        guard l.screens.count > 1 else { return nil }
        let areas = l.areas
        if areas.count == 1 { return "Spanned" }
        return areas.count == l.screens.count ? "Separate" : "Mixed"
    }

    private func card(_ l: Layout) -> some View {
        let picked = l.id == m.layoutID, connected = l.id == m.connectedLayout
        let theseScreens = !connected && m.layouts.first { $0.id == m.connectedLayout }?.signature == l.signature
        return Button { m.selectLayout(l.id) } label: { VStack(spacing: 6) {
            Miniature(screens: l.screens, areas: l.areas).frame(width: 120, height: 44)
            VStack(spacing: 1) {
                Text(l.name).font(.callout.weight(picked ? .semibold : .regular)).lineLimit(1).truncationMode(.middle)
                Text([connected ? "In use now" : theseScreens ? "These screens" : (l.screens.count == 1 ? "1 screen" : "\(l.screens.count) screens"), kind(l)]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(connected ? Color.accentColor : .secondary)
            }
            .frame(width: 150)
        }
        .padding(.horizontal, 8).padding(.vertical, 8)
        .background(picked ? Color.accentColor.opacity(0.15) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(picked ? Color.accentColor : Color.secondary.opacity(0.25)))
        .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Layouts for other screens: there to look at and change, but faded.
        .opacity(connected || theseScreens ? 1 : 0.5)
        .contextMenu {
            Button("Rename…") { renaming = l }
            Button("Forget…", role: .destructive) { forgetting = l }.disabled(connected && Layouts.siblings(of: l).isEmpty)
        }
        .help(connected ? "In use on the screens connected now"
              : theseScreens ? "Another layout for these screens"
              : "For screens not connected now")
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}

// A layout's screens drawn small, as they are arranged, with how they take wallpapers:
// screens sharing one are drawn together as one picture, and each wallpaper has its own
// colour and number.
private struct Miniature: View {
    let screens: [LayoutScreen]
    let areas: [[String]]
    static let colours: [Color] = [.blue, .orange, .green, .purple, .pink, .teal]

    var body: some View {
        GeometryReader { g in
            if !screens.isEmpty {
                let u = screens.bounds
                let scale = min(g.size.width / u.width, g.size.height / u.height)
                let ox = (g.size.width - u.width * scale) / 2, oy = (g.size.height - u.height * scale) / 2
                ZStack(alignment: .topLeading) {
                    ForEach(Array(areas.enumerated()), id: \.offset) { i, keys in
                        area(i, screens.filter { keys.contains($0.key) }, u: u, scale: scale, ox: ox, oy: oy)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func area(_ i: Int, _ members: [LayoutScreen], u: CGRect, scale: CGFloat, ox: CGFloat, oy: CGFloat) -> some View {
        let colour = Self.colours[i % Self.colours.count]
        let gap: CGFloat = members.count > 1 ? 0 : 1        // shared screens meet edge to edge
        ForEach(members) { s in
            Rectangle().fill(colour.opacity(0.45))
                .frame(width: max(s.w * scale - gap * 2, 2), height: max(s.h * scale - gap * 2, 2))
                .offset(x: ox + (s.x - u.minX) * scale + gap, y: oy + (s.y - u.minY) * scale + gap)
        }
        let r = members.bounds
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .strokeBorder(colour.opacity(0.9), lineWidth: 1)
            .overlay { if areas.count > 1 { Text("\(i + 1)").font(.system(size: 10, weight: .semibold)).foregroundStyle(colour) } }
            .frame(width: max(r.width * scale - gap * 2, 2), height: max(r.height * scale - gap * 2, 2))
            .offset(x: ox + (r.minX - u.minX) * scale + gap, y: oy + (r.minY - u.minY) * scale + gap)
    }
}

// A labelled set of controls on a faint panel of its own, as under the gallery's strip and
// the Screens page's drawing.
struct ControlGroupBox<Content: View>: View {
    let label: String
    @ViewBuilder let content: () -> Content
    init(_ label: String, @ViewBuilder _ content: @escaping () -> Content) { self.label = label; self.content = content }

    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(.callout.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
        .font(.callout)
        .fixedSize()        // each control at its full width, never cut short
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

private struct Diagram: View {
    @ObservedObject var m: GalleryModel
    @State private var dragKey: String?
    @State private var dragOffset = CGSize.zero

    var body: some View {
        let _ = Perf.count("Diagram")
        GeometryReader { geo in
            if let layout = m.layout, let first = layout.screens.first {
                let u = layout.screens.bounds
                let many = layout.screens.count > 1
                let band: CGFloat = many ? WallpaperBoxes.height : 0       // the wallpaper boxes, under the screens
                let fit = min((geo.size.width - 120) / u.width, (geo.size.height - 150 - band) / u.height)
                let scale = max(0.02, many ? fit : min(fit, 520 / u.width))   // one screen needn't fill the window
                let ox = (geo.size.width - u.width * scale) / 2
                let oy = (geo.size.height - u.height * scale - band) / 2
                ZStack(alignment: .topLeading) {
                    Color.clear

                    if let su = layout.spanUnion, layout.span {
                        // The area one spanning image has to cover.
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                            .frame(width: su.width * scale + 16, height: su.height * scale + 16)
                            .offset(x: ox + su.minX * scale - 8, y: oy + su.minY * scale - 8)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }

                    ForEach(layout.screens) { s in
                        let moving = dragKey == s.key
                        let shows = caption(for: s, in: layout)
                        let many = layout.screens.count > 1
                        ScreenTile(screen: s, panel: many ? m.number(of: s.key) : nil,
                                   area: many && !(layout.isSpanning && s.inSpan) ? m.area(of: s.key) : nil,
                                   file: m.layoutIsConnected ? m.onScreen[s.key] : nil,
                                   selected: m.selectedScreen == s.key, spanning: layout.isSpanning && s.inSpan, shows: shows)
                            .frame(width: s.w * scale, height: s.h * scale)
                            .shadow(color: .black.opacity(moving ? 0.45 : 0.2), radius: moving ? 18 : 6, y: moving ? 10 : 3)
                            .offset(x: ox + s.x * scale + (moving ? dragOffset.width : 0),
                                    y: oy + s.y * scale + (moving ? dragOffset.height : 0))
                            .zIndex(moving ? 1 : 0)
                            .onTapGesture { m.selectedScreen = s.key }
                            .gesture(DragGesture(minimumDistance: 4)
                                .onChanged { v in
                                    guard layout.screens.count > 1 else { return }
                                    dragKey = s.key; dragOffset = v.translation; m.selectedScreen = s.key
                                }
                                .onEnded { v in
                                    guard layout.screens.count > 1 else { return }
                                    m.moveScreen(s.key, to: CGPoint(x: s.x + v.translation.width / scale, y: s.y + v.translation.height / scale))
                                    dragKey = nil; dragOffset = .zero
                                })
                            .contextMenu { if layout.screens.count > 1 { moves(s.key) } }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(s.name), \(s.pxW) by \(s.pxH)")
                            .accessibilityValue(shows)
                            .accessibilityAddTraits(m.selectedScreen == s.key ? [.isButton, .isSelected] : .isButton)
                            .accessibilityAction { m.selectedScreen = s.key }
                            .accessibilityActions { if layout.screens.count > 1 { moves(s.key) } }
                    }
                    if let su = layout.spanUnion, layout.isSpanning, let k = layout.spanMembers.first?.key {
                        // One wallpaper across the spanning screens, so one number for them all.
                        WallpaperBadge(number: m.area(of: k), large: true)
                            .padding(8)
                            .offset(x: ox + su.minX * scale, y: oy + su.minY * scale)
                            .allowsHitTesting(false)
                    }
                }
                .animation(.smooth(duration: 0.25), value: layout.screens)
                .overlay(alignment: .top) {
                    Text(many ? "Drag screens to match your desk" : "One screen, \(first.pxW) × \(first.pxH)")
                        .font(.callout).foregroundStyle(.secondary)
                        .padding(.top, max(12, oy - 40))
                }
                if many {
                    WallpaperBoxes(m: m, layout: layout, scale: scale, ox: ox, top: oy + u.height * scale + 22)
                }
            }
        }
    }

    // Arranging without dragging: for the keyboard, VoiceOver, and anyone who prefers a menu.
    @ViewBuilder private func moves(_ key: String) -> some View {
        Button("Move Left") { m.nudgeScreen(key, dx: -1, dy: 0) }
        Button("Move Right") { m.nudgeScreen(key, dx: 1, dy: 0) }
        Button("Move Up") { m.nudgeScreen(key, dx: 0, dy: -1) }
        Button("Move Down") { m.nudgeScreen(key, dx: 0, dy: 1) }
    }

    private func caption(for s: LayoutScreen, in layout: Layout) -> String {
        if layout.isSpanning && s.inSpan { return "Spanning" }
        if let id = s.folder, let f = layout.folders.first(where: { $0.id == id }) { return f.name }
        return "Automatic"
    }
}

// Beneath the drawing, a box under each wallpaper's screens, at the same scale: a shared
// wallpaper's box runs under all of its screens. Each screen is a chip under its own screen;
// dragging one into a neighbouring box joins that wallpaper, and onto the strip below gives it
// one of its own. The count above follows along.
private struct WallpaperBoxes: View {
    static let height: CGFloat = 120
    static let newWidth: CGFloat = 170

    @ObservedObject var m: GalleryModel
    let layout: Layout
    let scale: CGFloat
    let ox: CGFloat
    let top: CGFloat
    @State private var over: Int?

    var body: some View {
        let _ = Perf.count("WallpaperBoxes")
        let areas = m.wallpaperAreas
        let shared = areas.count < layout.screens.count
        let all = layout.screens.bounds
        // The drop box takes the right-hand end of the last box, narrower when that box is
        // small, so the box keeps room for its screen's chip.
        let dropWidth = Self.dropWidth(areas, layout.screens, right: all.maxX, scale: scale)
        ZStack(alignment: .topLeading) {
            ForEach(Array(areas.enumerated()), id: \.offset) { i, keys in
                let members = layout.screens.filter { keys.contains($0.key) }
                let minX = members.map { $0.x }.min() ?? 0, maxX = members.map { $0.x + $0.w }.max() ?? 0
                // The last box gives up its right-hand end to the drop box, which lines up
                // with the rightmost screen.
                let last = shared && abs(maxX - all.maxX) < 1
                let x = ox + minX * scale + 3, w = max((maxX - minX) * scale - 6 - (last ? dropWidth + 6 : 0), 40)
                box(i, keys: keys, members: members, minX: x, width: w)
                    .frame(width: w, height: 72)
                    .offset(x: x, y: top)
            }
            if shared {
                // At the end of the row, the same height as the boxes.
                drop(index: areas.count) {
                    VStack(spacing: 6) {
                        Image(systemName: "plus.rectangle.on.rectangle").font(.title3)
                        Text("Drop a screen here for a wallpaper of its own").multilineTextAlignment(.center)
                    }
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(8)
                    .frame(width: dropWidth, height: 72)
                }
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
                .offset(x: ox + all.maxX * scale - 3 - dropWidth, y: top)
            }
            Text("Drag screens between boxes to share a wallpaper")
                .font(.callout).foregroundStyle(.secondary)
                .frame(width: max(all.width * scale, 360))
                .offset(x: ox + all.minX * scale + (all.width * scale - max(all.width * scale, 360)) / 2, y: top + 84)
        }
    }

    private static func dropWidth(_ areas: [[String]], _ screens: [LayoutScreen], right: CGFloat, scale: CGFloat) -> CGFloat {
        var widest: CGFloat = 0
        for keys in areas {
            let members = screens.filter { keys.contains($0.key) }
            let maxX: CGFloat = members.map { $0.x + $0.w }.max() ?? 0
            let minX: CGFloat = members.map { $0.x }.min() ?? 0
            if abs(maxX - right) < 1 { widest = (maxX - minX) * scale - 6 }
        }
        return min(newWidth, max(90, widest - 166))
    }

    private func box(_ i: Int, keys: [String], members: [LayoutScreen], minX: CGFloat, width: CGFloat) -> some View {
        drop(index: i) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.5))
                WallpaperBadge(number: i + 1, large: true).padding(8)
                if let px = size(of: keys) {
                    Text(verbatim: "\(px.w) × \(px.h)").font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing).padding(10)
                        .help("The image size that fills \(keys.count > 1 ? "these screens as arranged" : "this screen") without being enlarged")
                }
                // Each screen's chip sits under the screen itself, kept inside its box.
                ForEach(members) { s in
                    chip(s.key)
                        .position(x: min(max(ox + (s.x + s.w / 2) * scale - minX, 75), max(width - 75, 75)), y: 52)
                }
            }
        }
    }

    // What a wallpaper needs: one screen's pixels, or the spanning screens' as arranged.
    private func size(of keys: [String]) -> (w: Int, h: Int)? {
        if keys.count > 1 { return layout.spanPixels }
        return layout.screens.first { $0.key == keys.first }.map { ($0.pxW, $0.pxH) }
    }

    private func chip(_ key: String) -> some View {
        let s = layout.screens.first { $0.key == key }
        return HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal").font(.callout).foregroundStyle(.tertiary)   // a handle: this can be dragged
            PanelBadge(number: m.number(of: key))
            Text(s?.builtin == true ? "MacBook" : (s?.name ?? "")).lineLimit(1).fixedSize()
        }
        .font(.title3)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(.background.opacity(0.6), in: Capsule())
        .contentShape(Capsule())
        .onTapGesture { m.selectedScreen = key }
        .pointerStyle(.grabIdle)
        .onDrag { NSItemProvider(object: key as NSString) }
        .help("Drag to another wallpaper to move this screen there")
    }

    // The whole box takes a drop, not only the text in it.
    private func drop<Content: View>(index: Int, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .background(over == index ? Color.accentColor.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(RoundedRectangle(cornerRadius: 10))
            .onDrop(of: [.plainText], isTargeted: Binding(get: { over == index }, set: { over = $0 ? index : (over == index ? nil : over) })) { providers in
                guard let p = providers.first else { return false }
                _ = p.loadObject(ofClass: NSString.self) { obj, _ in
                    guard let k = obj as? String else { return }
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            if layout.screens.contains(where: { $0.key == k }) { m.move(screen: k, toWallpaper: index) }
                        }
                    }
                }
                return true
            }
    }
}

// Two kinds of number, kept apart by look as well as by place. A wallpaper's number (a filled
// circle, as in the gallery's strip) counts the places an image goes: the spanning screens
// together, or one screen on its own. A screen's number (small, plain, with a display) counts
// the screens themselves, as Identify Screens shows them.
struct WallpaperBadge: View {
    let number: Int
    var large = false
    var body: some View {
        Text("\(number)").font((large ? Font.title2 : .caption2).weight(.bold)).monospacedDigit()
            .foregroundStyle(.white)
            .frame(minWidth: large ? 30 : 17, minHeight: large ? 30 : 17)
            .background(Color.accentColor, in: Circle())
            .accessibilityLabel("Wallpaper \(number)")
    }
}

struct PanelBadge: View {
    let number: Int
    var body: some View {
        Label("\(number)", systemImage: "display").font(.callout.weight(.medium)).monospacedDigit()
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(.regularMaterial, in: Capsule())
            .accessibilityLabel("Screen \(number)")
    }
}

private struct ScreenTile: View {
    let screen: LayoutScreen
    let panel: Int?         // the screen's own number
    let area: Int?          // its wallpaper's number, when it has one to itself
    let file: URL?
    let selected: Bool
    let spanning: Bool
    let shows: String

    var body: some View {
        let _ = Perf.count("ScreenTile")
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        ZStack {
            if let file { ThumbView(url: file) } else { Rectangle().fill(.quaternary) }
        }
        .clipShape(shape)
        .overlay(alignment: .topLeading) {
            if let area { WallpaperBadge(number: area, large: true).padding(8) }
        }
        .overlay(alignment: .topTrailing) {
            if let panel { PanelBadge(number: panel).padding(8) }
        }
        .overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 1) {
                Text(screen.name).font(.title3.weight(.semibold)).lineLimit(1)
                Text(shows).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding(8)
        }
        .overlay {
            shape.strokeBorder(selected ? Color.accentColor : (spanning ? Color.accentColor.opacity(0.5) : Color.primary.opacity(0.2)),
                               lineWidth: selected ? 3 : 1.5)
        }
        .contentShape(shape)
    }
}
