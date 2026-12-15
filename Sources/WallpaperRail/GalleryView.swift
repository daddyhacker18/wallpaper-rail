import AppKit
import SwiftUI
import UniformTypeIdentifiers

// The gallery window: a standard sidebar (Screens, the layout's folders, Marked) and toolbar,
// with the images in a grid. Click an image to select it, double-click or press Space for a
// large preview.
struct GalleryView: View {
    @ObservedObject var m: GalleryModel
    @State private var confirmMove = false
    @State private var renaming: Folder?
    @State private var removing: Folder?
    @FocusState private var searchFocus: Bool
    @State private var pinchStart: CGFloat?
    @State private var collectionName = ""
    @State private var dropping = false     // something from outside held over the images

    var body: some View {
        let _ = Perf.count("GalleryView")
        NavigationSplitView {
            Sidebar(m: m, rename: { renaming = $0 }, remove: { removing = $0 })
                .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 340)
        } detail: {
            browser
                .toolbar { toolbar }    // on the images' side, so it stops where Up Next starts
        }
        // The queue beside it all as the window's inspector: macOS's own panel on the right,
        // the window's full height, with its divider to drag and its slide in and out. (On
        // the images alone it sat below the toolbar, out of line with the sidebar.)
        // The filter field, at the top of the sidebar as in Music and Notes. Typing a colour,
        // shape, size or collection offers it as a pill: a filter, the same as one chosen in
        // the Filter view.
        .searchable(text: $m.filter, tokens: $m.filterTokens, placement: .sidebar, prompt: "Filter by name, colour, shape…") { t in
            Text(m.tokenName(t))
        }
        .searchSuggestions {
            ForEach(m.suggestedTokens(for: m.filter)) { t in
                Label(m.tokenName(t), systemImage: t.symbol).searchCompletion(t)
            }
        }
        .onSubmit(of: .search) { m.submitSearch() }
        .inspector(isPresented: $m.showQueue) {
            GeometryReader { g in QueuePanel(m: m, width: g.size.width) }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { m.queueWidth = $0 }
                .inspectorColumnWidth(min: PlayerToolbar.narrowest, ideal: PlayerToolbar.narrowest, max: 560)
                .toolbar {
                    // The player above it, centred by an empty item before it. (Only while it
                    // is open: closed, its toolbar stays, and the player is at the end of the
                    // main one, in the same corner.)
                    if m.showQueue {
                        ToolbarItem(placement: .primaryAction) {
                            Color.clear.frame(width: PlayerToolbar.lead(over: m.queueWidth), height: 1)
                        }
                        .sharedBackgroundVisibility(.hidden)
                        PlayerToolbar(m: m)
                    }
                }
        }
        .navigationTitle(m.title)
        .navigationSubtitle(m.tab == "screens" ? m.subtitle : "")
        .searchFocused($searchFocus)
        .onChange(of: m.searchFocused) { _, want in if want { searchFocus = true; m.searchFocused = false } }
        .overlay {
            if let img = m.previewImage { PreviewView(m: m, img: img).transition(.opacity) }
        }
        .overlay(alignment: .top) { toast }
        .overlay(alignment: .bottom) { selectionBar }
        .animation(.smooth(duration: 0.2), value: m.selectMode || m.selection.count > 1)
        .animation(.smooth(duration: 0.2), value: m.previewImage != nil)
        .animation(.smooth(duration: 0.2), value: m.toast)
        .sheet(isPresented: $m.showWelcome) { WelcomeSheet(m: m) }
        .sheet(isPresented: $m.choosingAlbum) { AlbumPicker(m: m) }
        .sheet(isPresented: Binding(get: { m.editingSource != nil }, set: { if !$0 { m.editingSource = nil } })) {
            if let id = m.editingSource { SourceSheet(m: m, id: id) }
        }
        .sheet(item: $renaming) { f in
            NameSheet(title: "Rename Folder", note: "Renames it here only, not on disk", name: f.name) { name in
                m.update(f.id) { $0.name = name }
            }
        }
        .alert("New Collection", isPresented: $m.namingCollection) {
            TextField("Name, such as Autumn", text: $collectionName)
            Button("Create") { m.newCollection(named: collectionName.trimmingCharacters(in: .whitespaces)); collectionName = "" }
            Button("Cancel", role: .cancel) { m.pendingForNewCollection = []; collectionName = "" }
        } message: {
            Text(m.pendingForNewCollection.isEmpty
                 ? "A playlist of images you choose"
                 : "Starts with the \(m.pendingForNewCollection.count == 1 ? "image" : "\(m.pendingForNewCollection.count) images")")
        }
        // Starts with the collection's name as it is now, wherever Rename was chosen.
        .sheet(item: Binding(get: { m.renamingCollection.flatMap { id in m.collections.first { $0.id == id } } },
                             set: { if $0 == nil { m.renamingCollection = nil } })) { c in
            NameSheet(title: "Rename Collection", name: c.name) { m.renameCollection(c.id, to: $0) }
        }
        .confirmationDialog("Delete the collection “\(m.collections.first { $0.id == m.deletingCollection }?.name ?? "")”?",
                            isPresented: Binding(get: { m.deletingCollection != nil }, set: { if !$0 { m.deletingCollection = nil } })) {
            Button("Delete Collection", role: .destructive) { if let id = m.deletingCollection { m.deleteCollection(id) }; m.deletingCollection = nil }
            Button("Cancel", role: .cancel) { m.deletingCollection = nil }
        } message: {
            Text("Your images stay where they are")
        }
        .confirmationDialog("Remove “\(m.removingSource?.name ?? "")”?",
                            isPresented: Binding(get: { m.removingSource != nil }, set: { if !$0 { m.removingSource = nil } })) {
            Button("Move Its Images to the Bin", role: .destructive) { if let s = m.removingSource { m.removeSource(s.id, trashImages: true) }; m.removingSource = nil }
            Button("Keep Its Images") { if let s = m.removingSource { m.removeSource(s.id, trashImages: false) }; m.removingSource = nil }
            Button("Cancel", role: .cancel) { m.removingSource = nil }
        } message: {
            Text("Images in collections and Favourites are kept either way")
        }
        .confirmationDialog("Remove “\(removing?.name ?? "")” from this layout?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) { if let f = removing { m.remove(f.id) }; removing = nil }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: {
            Text("The folder stays on disk and in other layouts")
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        // On the right, in the order you'd use them: act on the screens, then order and narrow
        // what is listed. The search field sits at the far right, beside the filter.
        // The screens are played like music. While Up Next is open the player is there, at the
        // top of the queue it controls; with it closed, the controls come back to the toolbar.
        // What the window shows: Up Next beside it, and the Preview of the screens above.
        ToolbarItemGroup(placement: .primaryAction) {
            Toggle(isOn: $m.showQueue) { Label("Up Next", systemImage: "list.bullet") }
                .help(m.showQueue ? "Hide Up Next" : "Show Up Next")
            if m.tab != "screens" {
                Toggle(isOn: $m.showStrip) { Label("Screens Preview", systemImage: "rectangle.topthird.inset.filled") }
                    .help(m.showStrip ? "Hide the Preview" : "Show the Preview")
            }
        }
        if m.tab != "screens", m.offSource == nil {
            // The folder or collection itself: play it, or the rest in its menu.
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItemGroup(placement: .primaryAction) {
                Button { m.playThis() } label: { Label("Play This", systemImage: "play.rectangle") }
                    .help(playHelp)
                    .disabled(m.viewAsSource == nil)
                moreMenu
            }
            // Choosing images and putting them in a collection: one follows the other.
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItemGroup(placement: .primaryAction) {
                if let c = m.currentCollection, !c.isHidden { addImagesMenu(c) }
                favouriteButton
                hideButton
                Toggle(isOn: $m.selectMode) { Label("Select", systemImage: "checkmark.circle") }
                    .help(m.selectMode ? "Finish selecting" : "Select several images")
                addToCollection
            }
            // How the list is ordered and narrowed, beside the search field.
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItemGroup(placement: .primaryAction) {
                Menu {
                    Picker("Sort", selection: $m.sort) {
                        ForEach(SortBy.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }
                .help("Sorted by \(m.sort.rawValue.lowercased())")
                // Lit while the Filter view is open, and while any filter is on.
                Toggle(isOn: Binding(get: { m.browsing || m.filters.isActive }, set: { _ in m.browsing.toggle() })) {
                    Label("Filter", systemImage: "line.3.horizontal.decrease.circle")
                }
                .help(m.browsing ? "Back to the images" : (m.filters.isActive ? "Showing only \(m.filterSummary)" : "Filter by colour, shape, size or collection"))
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) { sizeSlider }
        }
        // The player, at the right-hand end: over Up Next while it is open, here while it isn't.
        if !m.showQueue {
            ToolbarSpacer(.fixed, placement: .primaryAction)
            PlayerToolbar(m: m)
        }
    }

    // Favourite what is selected, or take it out of Favourites when it is all there already.
    private var favouriteButton: some View {
        let chosen = m.chosenImages
        let all = !chosen.isEmpty && chosen.allSatisfy { m.isFavourite($0) }
        return Button { m.toggleFavourite(chosen) } label: {
            Label(all ? "Remove from Favourites" : "Add to Favourites", systemImage: all ? "heart.fill" : "heart")
        }
        .disabled(chosen.isEmpty)
        .help(chosen.isEmpty ? "Select an image to favourite" : (all ? "Remove from Favourites (F)" : "Add to Favourites (F)"))
    }

    // Hide what is selected, or unhide it when it is all hidden already.
    private var hideButton: some View {
        let chosen = m.chosenImages
        let all = !chosen.isEmpty && chosen.allSatisfy { m.isHidden($0) }
        return Button { m.toggleHidden(chosen) } label: {
            Label(all ? "Unhide" : "Hide", systemImage: all ? "eye" : "eye.slash")
        }
        .disabled(chosen.isEmpty)
        .help(chosen.isEmpty ? "Select an image to hide" : (all ? "Unhide (H)" : "Hide (H)"))
    }

    // Add what is selected, or the picture in the Preview, to a collection. With a collection
    // on show, a click adds to it, and holding the button down offers the others.
    @ViewBuilder private var addToCollection: some View {
        let images = m.chosenImages
        let what = images.count > 1 ? "the \(images.count) selected images" : m.pickedImages.isEmpty ? "the image in the Preview"
                 : (m.selection.isEmpty ? "the image picked in the queue" : "the selected image")
        let items = Section("Add \(what) to") {
            ForEach(m.collectionsToAdd(images)) { c in
                Button(c.name) { m.add(images, to: c.id) }
            }
            Button("New Collection…") { m.pendingForNewCollection = images; m.namingCollection = true }
        }
        let label = Label("Add to Collection", systemImage: "rectangle.stack.badge.plus")
        Group {
            if let open = m.openCollection(for: images) {
                Menu { items } label: { label } primaryAction: { m.add(images, to: open.id) }
                    .help("Add to “\(open.name)”, hold for other collections")
            } else {
                Menu { items } label: { label }
                    .help(images.isEmpty ? "Select an image to add to a collection" : "Add to a collection")
            }
        }
        .menuIndicator(.hidden)
        .disabled(images.isEmpty)
    }

    // Everything else to do with the folder or collection on show.
    @ViewBuilder private var moreMenu: some View {
        Menu {
            if let s = m.currentSource {
                QueueActions(m: m)
                Divider()
                Button("Fetch New Images Now") { m.refreshSource(s.id) }
                Button("Settings…") { m.editingSource = s.id }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([s.url]) }
                Divider()
                Button("Turn Off") { m.setSource(s.id, on: false) }
            } else if let f = m.currentFolder {
                QueueActions(m: m)
                Section(Library.tilde(f.path)) {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([f.url]) }
                    Button("Rename Folder…") { renaming = f }
                    SubfoldersToggle(m: m, f: f)
                }
                Divider()
                Button("Remove from This Layout…", role: .destructive) { removing = f }
            } else if let c = m.currentCollection {
                if !c.isHidden { QueueActions(m: m) }
                if !c.isSystem {
                    Divider()
                    Button("Rename Collection…") { m.renamingCollection = c.id }
                    Divider()
                    Button("Delete Collection…", role: .destructive) { m.deletingCollection = c.id }
                }
            } else {
                QueueActions(m: m)
            }
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
        .menuIndicator(.hidden)
        .help(m.currentFolder != nil ? "More for this folder"
              : (m.currentCollection != nil ? "More for this collection" : "More for All Folders"))
    }

    private var playHelp: String {
        let what = m.inCollection ? "this collection" : (m.tab == "all" ? "all the folders" : "this folder")
        return "Replace the queue with \(what)"
    }

    private var everyName: String {
        ScreensView.intervals.first { $0.0 == m.shuffleEvery }?.1.lowercased() ?? "\(m.shuffleEvery) minutes"
    }

    // MARK: Detail

    private var browser: some View {
        Group {
            if m.tab == "screens" { ScreensView(m: m) }
            else {
                Group {
                    if let s = m.offSource { SourceOffPage(m: m, s: s) }
                    else if let f = m.currentFolder, m.missing.contains(f.id) { missingFolder(f) }
                    else if m.browsing { FilterBrowser(m: m) }
                    else { grid }
                }
                // Images or folders from the Finder: into the collection on show, or folders
                // into this layout. Outlined while held over it.
                .dropDestination(for: URL.self) { urls, _ in m.dropOnGallery(urls) } isTargeted: { dropping = $0 && !m.draggedFromGrid() }
                .overlay {
                    if dropping {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 3)
                            .padding(6)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if !m.layoutIsConnected { notConnected }
                else if m.layout?.arranged == false, m.tab != "screens" { newScreens }
                if let s = m.currentSource, s.on { SourceBar(m: m, s: s); Divider() }
                if m.tab != "screens", m.anyFilter { filterChip; Divider() }
                if m.collectionMissing > 0 { missingInCollection; Divider() }
                if m.tab != "screens", m.showStrip, m.layoutIsConnected, !m.browsing, !(m.currentFolder.map { m.missing.contains($0.id) } ?? false) {
                    ScreenStrip(m: m); Divider()
                }
            }
            .background(.bar)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if m.tab != "screens" {
                VStack(spacing: 0) { Divider(); statusBar }.background(.bar)
            }
        }
    }

    // Along the foot of the window, as in the Finder: what is selected or how many are
    // showing on the left, thumbnail size on the right.
    private var statusBar: some View {
        HStack(spacing: 14) {
            Text(m.statusText).lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled)
            Spacer(minLength: 8)
            if let p = m.colourProgress { Text(p).monospacedDigit() }
            // What is playing: how often it changes, and a mark when it is in random order.
            Button { m.showQueue.toggle() } label: {
                HStack(spacing: 6) {
                    Label(m.queue.isEmpty ? "Empty" : (m.shuffleOn ? "Playing every \(m.intervalName)" : "Paused"),
                          systemImage: m.shuffleOn && !m.queue.isEmpty ? "play.fill" : "pause.fill").lineLimit(1)
                    if m.random, !m.queue.isEmpty { Image(systemName: "shuffle").accessibilityLabel("in random order") }
                }
            }
            .buttonStyle(.plain)
            .help("Show or hide Up Next")
        }
        .font(.callout).foregroundStyle(.secondary)
        .padding(.horizontal, 16).padding(.vertical, 5)
        .accessibilityElement(children: .contain)
    }

    // Shown whenever the layout on show is not the one for the screens connected now.
    private var newScreens: some View {
        HStack(spacing: 10) {
            Image(systemName: "display.2").foregroundStyle(.tint)
            Text("New screens connected, check their arrangement")
                .lineLimit(1...4)
            Spacer(minLength: 8)
            Button("Arrange Screens") { m.tab = "screens" }.buttonStyle(.borderedProminent)
        }
        .font(.callout)
        .padding(.horizontal, 18).padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.12))
        .accessibilityElement(children: .combine)
    }

    private var notConnected: some View {
        HStack(spacing: 10) {
            Image(systemName: "display.trianglebadge.exclamationmark").foregroundStyle(.orange)
            // Short, and wrapping to a few lines at most: text left to grow to any height
            // makes the window's smallest size taller than the screen.
            if m.layoutIsForTheseScreens {
                Text("“\(m.layout?.name ?? "")” isn’t in use, “\(m.layouts.first { $0.id == m.connectedLayout }?.name ?? "")” is")
                    .lineLimit(1...4)
                Spacer(minLength: 8)
                Button("Show Layout in Use") { if let id = m.connectedLayout { m.selectLayout(id) } }
                Button("Use This Layout") { m.useLayout() }.buttonStyle(.borderedProminent)
            } else {
                Text("“\(m.layout?.name ?? "")” isn’t connected")
                    .lineLimit(1...4)
                Spacer(minLength: 8)
                Button("Show Connected Layout") { if let id = m.connectedLayout { m.selectLayout(id) } }
            }
        }
        .font(.callout)
        .padding(.horizontal, 18).padding(.vertical, 8)
        .background(Color.orange.opacity(0.14))
        .accessibilityElement(children: .combine)
    }

    // Entries whose file has gone, which can't be shown, with a way to take them out.
    // Those macOS won't let the app read come first, with a way to allow it.
    private var missingInCollection: some View {
        let locked = m.collectionLocked, n = m.collectionMissing - locked
        return HStack(spacing: 8) {
            Image(systemName: locked > 0 ? "lock.fill" : "questionmark.folder").foregroundStyle(.orange)
            Group {
                if locked > 0 { Text(locked == 1 ? "1 image needs your permission" : "\(locked) images need your permission") }
                else { Text(n == 1 ? "1 image can’t be found" : "\(n) images can’t be found") }
            }
            .lineLimit(1...3)
            Spacer(minLength: 8)
            if locked > 0 { Button("Allow Access…") { m.allowCollectionAccess() }.controlSize(.small) }
            else { Button("Remove Them") { m.removeMissingFromCollection() }.controlSize(.small) }
        }
        .font(.callout)
        .padding(.horizontal, 18).padding(.vertical, 6)
        .background(Color.orange.opacity(0.1))
    }

    // What is narrowing the view, in words, with a way out. Filters stay on as you move
    // between folders, so this is always visible while any are set.
    private var filterChip: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease.circle.fill").foregroundStyle(.tint)
            Text(m.filterBarText).lineLimit(1)
            if let p = m.colourProgress, m.filters.hue != nil {
                Text(p).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer(minLength: 8)
            Button("Clear Filters") { m.clearFilters() }.controlSize(.small)
        }
        .font(.callout)
        .padding(.horizontal, 18).padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.1))
    }

    // What can be done with the images selected, shown while there are several or while selecting.
    @ViewBuilder private var selectionBar: some View {
        if m.tab != "screens", !m.browsing, m.previewImage == nil, m.selectMode || m.selection.count > 1 {
            let chosen = m.selectedImages
            HStack(spacing: 10) {
                Text(chosen.isEmpty ? "Click images to select them" : (chosen.count == 1 ? "1 selected" : "\(chosen.count) selected"))
                    .font(.callout.weight(.medium)).monospacedDigit()
                if chosen.count < m.shown.count { Button("Select All \(m.shown.count)") { m.selectAll() } }
                Divider().frame(height: 18)
                CollectionsMenu(m: m, images: chosen, title: "Add to Collection")
                    .menuStyle(.button).buttonStyle(.glassProminent).fixedSize()
                Button("Add to Queue") { m.addToQueue(chosen) }.disabled(chosen.isEmpty)
                if m.inCollection, m.currentCollection?.isHidden != true {
                    Button("Remove from Collection") { m.removeFromCollection(chosen) }.disabled(chosen.isEmpty)
                }
                Button(!chosen.isEmpty && chosen.allSatisfy { m.isFavourite($0) } ? "Remove from Favourites" : "Add to Favourites") {
                    m.toggleFavourite(chosen)
                }
                .disabled(chosen.isEmpty)
                Button(!chosen.isEmpty && chosen.allSatisfy { m.isHidden($0) } ? "Unhide" : "Hide") { m.toggleHidden(chosen) }
                    .disabled(chosen.isEmpty)
                Button("Done") { m.selectMode = false; m.selection = [] }.keyboardShortcut(.cancelAction)
            }
            .buttonStyle(.glass)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
            .padding(.bottom, 46)       // clear of the status bar
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    // Thumbnail size, as in the Finder: small on the left, large on the right.
    private var sizeSlider: some View {
        HStack(spacing: 5) {
            Image(systemName: "square.grid.3x3").font(.caption).foregroundStyle(.secondary)
            Slider(value: $m.thumbWidth, in: GalleryModel.thumbRange)
                .controlSize(.small).frame(width: 90)
                .accessibilityLabel("Thumbnail size")
            Image(systemName: "square.grid.2x2").font(.callout).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 6)
        .help("Thumbnail size")
    }

    // Bring images into a collection from its own page: picked from disk, or a whole folder of
    // this layout's, all of it or just what fits.
    private func addImagesMenu(_ c: Collection) -> some View {
        Menu {
            Button("Choose Images or Folders…") { m.chooseImages(for: c.id) }
            if !m.folders.isEmpty {
                Section("From a folder in this layout") {
                    ForEach(m.folders) { f in
                        let total = m.counts[f.id.uuidString] ?? 0, fit = m.fitting(in: f)
                        Menu(f.name) {
                            Button("All \(total) Images") { m.addFolder(f, to: c.id, fittingOnly: false) }.disabled(total == 0)
                            Button("Only the \(fit) That Fit \(m.targetName.prefix(1).uppercased() + m.targetName.dropFirst())") { m.addFolder(f, to: c.id, fittingOnly: true) }
                                .disabled(fit == 0)
                        }
                    }
                }
            }
        } label: {
            Label("Add Images", systemImage: "plus")
        }
        .help("Add images to this collection")
    }

    private func missingFolder(_ f: Folder) -> some View {
        let locked = m.needsAccess(f)
        return ContentUnavailableView {
            Label(locked ? "Allow Access to This Folder" : "Can’t Find This Folder", systemImage: locked ? "lock.fill" : "questionmark.folder")
        } description: {
            Text(locked ? "Choose \(Library.tilde(f.path)) once so Wallpaper Rail can read it" : "\(Library.tilde(f.path)) can’t be found")
        } actions: {
            Button(locked ? "Allow Access…" : "Locate…") { m.locate(f) }
            Button("Remove from This Layout", role: .destructive) { removing = f }
        }
    }

    // MARK: Grid

    private var grid: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: m.cellMinWidth), spacing: 14)], spacing: 14) {
                    ForEach(m.shown) { img in
                        Cell(img: img, ratio: m.cellRatio, goes: m.inCollection ? (m.target(for: img)?.ratio ?? m.cellRatio) : m.cellRatio,
                             whole: false,
                             adjustment: m.adjustment(for: img), quality: m.quality(of: img),
                             odd: m.needsAdjusting(img) || (img.pairURL != nil && !(m.target(for: img)?.spanning ?? true)),
                             selected: m.selection.contains(img.id), selecting: m.selectMode,
                             onScreens: m.current[img.id], favourite: m.isFavourite(img),
                             hidden: m.isHidden(img) && m.currentCollection?.isHidden != true,
                             shown: m.uses[img.id] ?? 0,
                             onAdjust: { m.setAdjustment(img, position: $0) })
                            .id(img.id)
                            .gesture(TapGesture(count: 2).onEnded { if !m.selectMode { m.openPreview(img) } }
                                .simultaneously(with: TapGesture().onEnded { m.click(img, flags: NSEvent.modifierFlags) }))
                            .contextMenu { ImageMenu(m: m, img: img) }
                            .draggable(img.url)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(describe(img))
                            .accessibilityAddTraits(m.selection.contains(img.id) ? [.isButton, .isSelected] : .isButton)
                            .accessibilityAction { m.openPreview(img) }
                            .accessibilityAction(named: m.isFavourite(img) ? "Remove from Favourites" : "Add to Favourites") { m.toggleFavourite([img]) }
                            .accessibilityAction(named: m.isHidden(img) ? "Unhide" : "Hide") { m.toggleHidden([img]) }
                    }
                }
                .padding(18)
                .background(Color.clear.contentShape(Rectangle()).onTapGesture { m.selection = [] })
            }
            // Cleared once done, so asking for the same image again scrolls again.
            .onChange(of: m.scrollTarget) { _, id in if let id { withAnimation { proxy.scrollTo(id, anchor: .center) }; m.scrollTarget = nil } }
            .simultaneousGesture(MagnifyGesture()
                .onChanged { v in
                    let from = pinchStart ?? m.thumbWidth
                    pinchStart = from
                    m.thumbWidth = min(max(from * v.magnification, GalleryModel.thumbRange.lowerBound), GalleryModel.thumbRange.upperBound)
                }
                .onEnded { _ in pinchStart = nil })
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { m.gridWidth = $0 }
            .overlay { emptyState }
        }
    }

    private func describe(_ img: WallImage) -> String {
        var parts = [img.name]
        if let s = m.current[img.id] { parts.append("on " + s.joined(separator: " and ")) }
        if m.isFavourite(img) { parts.append("favourite") }
        if m.isHidden(img) { parts.append("hidden") }
        if (m.uses[img.id] ?? 0) > 0 { parts.append(m.timesShown(img).lowercased()) }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder private var emptyState: some View {
        if m.loading {
            ProgressView("Reading folders…")
        } else if m.shown.isEmpty {
            if !m.filter.isEmpty, let t = m.suggestedTokens(for: m.filter).first {
                // No name has it, but a filter does: offer that instead.
                ContentUnavailableView {
                    Label("No Names Match “\(m.filter)”", systemImage: "magnifyingglass")
                } actions: {
                    Button("Show Only \(m.tokenName(t))") { m.addFilterToken(t) }.buttonStyle(.borderedProminent)
                }
            } else if !m.filter.isEmpty {
                ContentUnavailableView.search(text: m.filter)
            } else if m.filters.isActive {
                ContentUnavailableView {
                    Label("Nothing Matches These Filters", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text(m.colourProgress != nil && m.filters.hue != nil
                         ? "Still reading colours, more may appear"
                         : "Nothing here is \(m.filterSummary)")
                } actions: {
                    Button("Clear Filters") { m.clearFilters() }
                }
            } else if m.currentCollection?.isHidden == true {
                ContentUnavailableView {
                    Label("Nothing Hidden", systemImage: "eye.slash")
                } description: {
                    Text("Hide images with the eye button or H")
                }
            } else if m.inCollection {
                ContentUnavailableView {
                    Label("Nothing in This Collection Yet", systemImage: "square.stack")
                } description: {
                    Text("Drag images here, or use Add Images above")
                } actions: {
                    if let c = m.currentCollection { Button("Choose Images or Folders…") { m.chooseImages(for: c.id) } }
                }
            } else if m.fitOnly, (m.counts[m.tab] ?? 0) > 0 {
                ContentUnavailableView {
                    Label("Nothing Here Fits", systemImage: "aspectratio")
                } description: {
                    Text("None of these \(m.counts[m.tab] ?? 0) images fit \(m.targetName)")
                } actions: {
                    Button("Show All Images") { m.fitOnly = false }
                }
            } else {
                ContentUnavailableView("No Images Here", systemImage: "photo.on.rectangle.angled",
                                       description: Text("No images in this folder"))
            }
        }
    }

    // MARK: Messages

    @ViewBuilder private var toast: some View {
        if let t = m.toast {
            HStack(spacing: 10) {
                Image(systemName: t.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(t.isError ? Color.yellow : Color.green)
                Text(t.text).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                if t.canUndo { Button("Undo") { m.undo() }.buttonStyle(.glass) }
                if t.isError {
                    Button { m.toast = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("Dismiss")
                }
            }
            .font(.callout.weight(.medium))
            .padding(.horizontal, 16).padding(.vertical, 9)
            .glassEffect(.regular, in: .capsule)
            .frame(maxWidth: 560)
            .padding(.top, 10)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

// MARK: Sidebar

// Whether a folder's images include those in the folders inside it.
private struct SubfoldersToggle: View {
    @ObservedObject var m: GalleryModel
    let f: Folder
    var body: some View {
        Toggle("Include Subfolders", isOn: Binding(get: { f.subfolders == true }, set: { on in m.update(f.id) { $0.subfolders = on } }))
    }
}

private struct Sidebar: View {
    @ObservedObject var m: GalleryModel
    let rename: (Folder) -> Void
    let remove: (Folder) -> Void

    var body: some View {
        let _ = Perf.count("Sidebar")
        List(selection: Binding<String?>(get: { m.tab }, set: { if let v = $0 { m.tab = v } })) {
            Label("Layouts", systemImage: (m.layout?.screens.count ?? 1) > 1 ? "display.2" : "display")
                .tag("screens")
            Section {
                if m.folders.count > 1 {
                    Label("All Folders", systemImage: "square.grid.2x2").badge(m.badges["all"] ?? 0).tag("all")
                        .contextMenu { QueueActions(m: m) { m.tab = "all" } }
                }
                ForEach(m.ownFolders) { f in
                    row(f).tag(f.id.uuidString)
                        // Drag a folder onto Up Next to queue all of it.
                        .itemProvider { NSItemProvider(object: f.url as NSURL) }
                        .contextMenu {
                            QueueActions(m: m) { m.tab = f.id.uuidString }
                            Divider()
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([f.url]) }
                            Button("Rename Folder…") { rename(f) }
                            SubfoldersToggle(m: m, f: f)
                            Divider()
                            Button("Remove from This Layout…", role: .destructive) { remove(f) }
                        }
                }
                .onMove { m.moveFolders(from: $0, to: $1) }
                if m.ownFolders.isEmpty {
                    Text("No folders in this layout yet").foregroundStyle(.secondary).selectionDisabled()
                }
            } header: {
                heading("Folders") {
                    // New folders from disk, or ones already added to another layout.
                    Menu {
                        Button("Choose a Folder…") { m.chooseFolders() }
                        let known = m.foldersElsewhere
                        if !known.isEmpty {
                            Section("Already in Wallpaper Rail") {
                                ForEach(known, id: \.folder.id) { item in
                                    Button { m.addExisting(item.folder) } label: {
                                        Text(item.folder.name)
                                        Text("Used with \(item.usedBy)")
                                    }
                                }
                            }
                        }
                    } label: { plus("Add Folder") }
                    .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize()
                    .help("Add a folder, or drag one here")
                }
            }
            Section {
                ForEach(m.listedCollections) { c in
                    Label {
                        HStack(spacing: 5) {
                            Text(c.name).lineLimit(1).truncationMode(.middle)

                        }
                    } icon: { Image(systemName: c.isFavourites ? "heart" : (c.isHidden ? "eye.slash" : "square.stack")) }
                    .badge(m.badges["c:" + c.id.uuidString] ?? c.entries.count)
                    .tag("c:" + c.id.uuidString)
                    // Drag a collection onto Up Next to queue all of it.
                    .itemProvider { NSItemProvider(object: GalleryModel.dragURL(for: c) as NSURL) }
                    // Images dragged from the grid, or files and folders from the Finder.
                    .dropDestination(for: URL.self) { urls, _ in m.addFiles(urls, to: c.id); return true }
                    .contextMenu {
                        if !c.isHidden { QueueActions(m: m) { m.selectTabForCollection(c.id) } }
                        if !c.isSystem {
                            Button("Rename Collection…") { m.renamingCollection = c.id }
                            Divider()
                            Button("Delete Collection…", role: .destructive) { m.deletingCollection = c.id }
                        }
                    }
                }
                if m.collections.isEmpty {
                    Text("None yet").foregroundStyle(.secondary).selectionDisabled()
                }
            } header: {
                heading("Collections") {
                    Button { m.pendingForNewCollection = []; m.namingCollection = true } label: { plus("New Collection") }
                        .buttonStyle(.borderless)
                        .help("New collection")
                }
            }
            Section {
                ForEach(m.sources) { s in
                    sourceRow(s).tag(m.tag(for: s))
                        .contextMenu {
                            if s.on {
                                QueueActions(m: m) { m.tab = m.tag(for: s) }
                                Divider()
                                Button("Fetch New Images Now") { m.refreshSource(s.id) }
                            }
                            Button(s.on ? "Turn Off" : "Turn On") { m.setSource(s.id, on: !s.on) }
                            Button("Settings…") { m.editingSource = s.id }
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([s.url]) }.disabled(!FileManager.default.fileExists(atPath: s.url.path))
                            Divider()
                            Button("Remove Source…", role: .destructive) { m.removingSource = s }
                        }
                }
            } header: {
                heading("Sources") {
                    Menu {
                        let have = Set(m.sources.map(\.kind))
                        Button("Photos Album…") { m.choosingAlbum = true }
                        Divider()
                        ForEach(SourceKind.allCases.filter { ![.custom, .photos].contains($0) && !have.contains($0) }, id: \.self) { k in
                            Button(k.title) { m.addSource(k) }
                        }
                        Button("Custom Address…") { m.addSource(.custom) }
                    } label: { plus("Add Source") }
                    .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize()
                    .help("Add a Photos album or an online source")
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in m.dropFolders(urls) }
    }

    // A section heading with its add button at the end of the line, the same for both.
    private func heading<Add: View>(_ title: String, @ViewBuilder add: () -> Add) -> some View {
        HStack(spacing: 4) {
            Text(title)
            Spacer(minLength: 4)
            add()
        }
    }

    private func plus(_ label: String) -> some View {
        Image(systemName: "plus").font(.body.weight(.medium))
            .frame(width: 22, height: 20).contentShape(Rectangle())
            .accessibilityLabel(label)
    }

    private func sourceRow(_ s: Source) -> some View {
        let n = m.folder(for: s).map { m.badges[$0.id.uuidString] ?? 0 } ?? 0
        return Label {
            HStack(spacing: 5) {
                Text(s.name).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(s.on ? .primary : .secondary)
                if m.isFetching(s) { ProgressView().controlSize(.mini) }
                else if s.on, s.problem != nil { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow).font(.caption) }
            }
        } icon: {
            Image(systemName: s.kind.symbol).foregroundStyle(s.on ? Color.accentColor : Color.secondary)
        }
        .badge(s.on ? n : 0)
        .help(s.on ? (s.problem != nil ? "Couldn’t fetch new images" : "Fetches new images every day") : "Off")
    }

    private func row(_ f: Folder) -> some View {
        let gone = m.missing.contains(f.id), locked = gone && m.needsAccess(f)
        return Label {
            HStack(spacing: 5) {
                Text(f.name).lineLimit(1).truncationMode(.middle)

            }
        } icon: {
            Image(systemName: locked ? "lock.fill" : gone ? "exclamationmark.triangle.fill" : (f.path == Library.systemWallpapers ? "apple.logo" : "photo.on.rectangle"))
                .foregroundStyle(gone ? Color.yellow : Color.accentColor)
        }
        .badge(gone ? 0 : (m.badges[f.id.uuidString] ?? 0))
        .help(locked ? "Needs your permission" : gone ? "Can’t find this folder" : Library.tilde(f.path))
    }

}

// MARK: Image cells and menus

struct ThumbView: View {
    let url: URL
    var fill = true
    var exact = false       // take exactly the frame given, whatever its shape
    @State private var image: NSImage?

    var body: some View {
        let _ = Perf.count("ThumbView")
        Color.clear
            .overlay {
                if let image {
                    if exact { Image(nsImage: image).resizable() }
                    else if fill { Image(nsImage: image).resizable().scaledToFill() }
                    else { Image(nsImage: image).resizable().scaledToFit() }
                } else {
                    Rectangle().fill(.quaternary)
                }
            }
            .clipped()
            .task(id: url) {
                // What is in memory straight away, then checked against the file.
                image = Thumbnailer.cached(url)
                if let fresh = await Thumbnailer.thumb(for: url), fresh !== image { image = fresh }
            }
            // Let go when scrolled away, so only the thumbnail cache, which has a limit,
            // holds pictures: the grid keeps cells it has passed.
            .onDisappear { image = nil }
    }
}

// An image drawn into a given size the way it will be put on screen: covering it, with the
// visible part where its adjustment says; stretched to the shape; or whole in the middle with
// blurred or coloured edges.
struct FittedImage: View {
    let img: WallImage
    let size: CGSize
    let adjustment: Adjustment

    var body: some View {
        let _ = Perf.count("FittedImage")
        let natural = img.w > 0 && img.h > 0 ? CGFloat(img.w) / CGFloat(img.h) : size.width / max(size.height, 1)
        AdjustedPicture(natural: natural, size: size, adjustment: adjustment) {
            HStack(spacing: 0) {
                ThumbView(url: img.url, exact: true)
                if let r = img.pairURL { ThumbView(url: r, exact: true) }
            }
        }
    }
}

// The layout behind FittedImage, for any picture of the image.
struct AdjustedPicture<Content: View>: View {
    let natural: CGFloat        // the image's own shape
    let size: CGSize            // the shape it is going into
    let adjustment: Adjustment
    @ViewBuilder let content: () -> Content

    var body: some View {
        let _ = Perf.count("AdjustedPicture")
        let shape = size.width / max(size.height, 1)
        let wide = natural > shape
        let coverW = wide ? size.height * natural : size.width, coverH = wide ? size.height : size.width / natural
        ZStack(alignment: .topLeading) {
            switch adjustment.mode {
            case .stretch:
                content().frame(width: size.width, height: size.height)
            case .fill:
                let iw = coverW * adjustment.zoom, ih = coverH * adjustment.zoom
                let px = wide ? adjustment.position : adjustment.cross, py = wide ? adjustment.cross : adjustment.position
                content().frame(width: iw, height: ih)
                    .offset(x: -(iw - size.width) * px, y: -(ih - size.height) * py)
            case .blur, .colour:
                // A soft copy behind, then the whole image in the middle.
                content().frame(width: coverW, height: coverH)
                    .offset(x: -(coverW - size.width) / 2, y: -(coverH - size.height) / 2)
                    .blur(radius: adjustment.mode == .blur ? max(size.width, size.height) * 0.025 : max(size.width, size.height) * 0.4)
                    .brightness(adjustment.mode == .blur ? -0.3 : 0)
                let fw = wide ? size.width : size.height * natural, fh = wide ? size.width / natural : size.height
                content().frame(width: fw, height: fh)
                    .offset(x: (size.width - fw) / 2, y: (size.height - fh) / 2)
            case .tile:
                // One copy in the middle, the rest out to the edges.
                let fw = wide ? size.width : size.height * natural, fh = wide ? size.width / natural : size.height
                let step = wide ? fh : fw, first = ((wide ? size.height : size.width) - step) / 2
                let k = Int((first / max(step, 1)).rounded(.up))
                ForEach(Array(-k...max(k, 0)), id: \.self) { i in
                    content().frame(width: fw, height: fh)
                        .offset(x: wide ? 0 : first + CGFloat(i) * step, y: wide ? first + CGFloat(i) * step : 0)
                }
            }
        }
        // The copies behind and beside reach well past the edges. Clipping hides them but
        // doesn't stop them taking clicks, so they take none: the picture is clickable only
        // where it shows, and the buttons around it stay usable.
        .allowsHitTesting(false)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
        .contentShape(Rectangle())
    }
}

// The whole image at its own shape, small, with the part that will be visible outlined.
struct WholeImage: View {
    let img: WallImage
    let height: CGFloat
    let targetRatio: CGFloat
    let adjustment: Adjustment

    var body: some View {
        let natural = img.w > 0 && img.h > 0 ? CGFloat(img.w) / CGFloat(img.h) : 16.0 / 9.0
        let w = height * natural
        HStack(spacing: 0) {
            ThumbView(url: img.url, exact: true)
            if let r = img.pairURL { ThumbView(url: r, exact: true) }
        }
        .frame(width: w, height: height)
        .overlay(alignment: .topLeading) {
            if adjustment.mode == .fill {
                let fw = min(w, height * targetRatio) / adjustment.zoom, fh = fw / targetRatio
                let wide = natural > targetRatio
                Rectangle().strokeBorder(Color.white, lineWidth: 1.5)
                    .frame(width: fw, height: fh)
                    .offset(x: (w - fw) * (wide ? adjustment.position : adjustment.cross),
                            y: (height - fh) * (wide ? adjustment.cross : adjustment.position))
            }
        }
    }
}

// The corner view of the whole image, with a frame round the part that is shown. Drag across
// it to move that part; it grows under the pointer to make that easier.
struct CropInset: View {
    let img: WallImage
    let goes: CGFloat               // the shape of where the image is going
    let adjustment: Adjustment
    let height: CGFloat
    let grown: CGFloat
    let onAdjust: (Double) -> Void
    @State private var overInset = false
    @State private var dragFrom: Double?

    var body: some View {
        let height: CGFloat = overInset || dragFrom != nil ? grown : self.height
        let natural = img.w > 0 && img.h > 0 ? CGFloat(img.w) / CGFloat(img.h) : 16.0 / 9.0
        let w = height * natural
        let fw = min(w, height * goes), fh = fw / goes
        let freeX = w - fw, freeY = height - fh
        return WholeImage(img: img, height: height, targetRatio: goes, adjustment: adjustment)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.white.opacity(0.7), lineWidth: 1) }
            .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
            .contentShape(Rectangle())
            .onHover { overInset = $0 }
            .highPriorityGesture(DragGesture(minimumDistance: 1)
                .onChanged { v in
                    guard adjustment.mode == .fill else { return }
                    let from = dragFrom ?? adjustment.position
                    dragFrom = from
                    let moved = freeX > freeY ? v.translation.width / max(freeX, 1) : v.translation.height / max(freeY, 1)
                    onAdjust(min(max(from + moved, 0), 1))
                }
                .onEnded { _ in dragFrom = nil })
            .animation(.smooth(duration: 0.15), value: height)
            .padding(7)
            .help(adjustment.stretch ? "The whole image, which is stretched to fit" : "Drag to move the part shown")
            .accessibilityElement()
            .accessibilityLabel("Visible part of \(img.name)")
            .accessibilityValue("\(Int(adjustment.position * 100)) percent")
            // As with the mouse: only a filled image has a part to move.
            .accessibilityAdjustableAction { d in
                guard adjustment.mode == .fill else { return }
                onAdjust(min(max(adjustment.position + (d == .increment ? 0.1 : -0.1), 0), 1))
            }
    }
}

private struct Cell: View {
    let img: WallImage
    let ratio: CGFloat      // the shape of the cell
    let goes: CGFloat       // the shape of where this image is going; the cell's, except in a collection
    let whole: Bool         // show the image uncropped, where there is no single destination
    let adjustment: Adjustment
    let quality: Quality
    let odd: Bool           // a different shape from where it is going
    let selected: Bool
    let selecting: Bool     // select mode: show a tick circle on every image
    let onScreens: [String]?
    let favourite: Bool
    let hidden: Bool        // shown only because hidden images are asked for
    let shown: Int          // how many times it has been a wallpaper
    let onAdjust: (Double) -> Void

    var body: some View {
        let _ = Perf.count("Cell")
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Color.clear
            .aspectRatio(ratio, contentMode: .fit)
            .overlay {
                if whole {
                    HStack(spacing: 0) {
                        ThumbView(url: img.url, fill: false)
                        if let r = img.pairURL { ThumbView(url: r, fill: false) }
                    }
                } else {
                    // Exactly what would be on screen. In a collection a spanned image is wider
                    // than the screen-shaped cell, so it is drawn whole inside it.
                    GeometryReader { g in
                        let w = min(g.size.width, g.size.height * goes), h = w / goes
                        FittedImage(img: img, size: CGSize(width: w, height: h), adjustment: adjustment)
                            .clipShape(RoundedRectangle(cornerRadius: w < g.size.width - 1 || h < g.size.height - 1 ? 4 : 0, style: .continuous))
                            .frame(width: g.size.width, height: g.size.height)
                    }
                }
            }
            .background(.quaternary.opacity(0.4))
            .opacity(hidden ? 0.45 : 1)
            .clipShape(shape)
            .overlay(alignment: .topLeading) {
                if selecting {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(selected ? Color.white : Color.white.opacity(0.9), selected ? Color.accentColor : Color.clear)
                        .shadow(color: .black.opacity(0.5), radius: 2)
                        .padding(8)
                } else if let s = onScreens { badge("On " + s.joined(separator: ", "), "display", .primary) }
            }
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 0) {
                    if hidden { badge("Hidden", "eye.slash", .secondary) }
                    if favourite { badge("Favourite", "heart.fill", .pink) }
                }
            }
            .overlay(alignment: .bottomLeading) { if !quality.shape.isEmpty { pill } }
            .overlay(alignment: .bottomTrailing) {
                // The whole image, when what is shown above is only part of it.
                if odd && !whole && !adjustment.mode.showsWhole && adjustment.mode != .tile {
                    CropInset(img: img, goes: goes, adjustment: adjustment, height: 34, grown: 64, onAdjust: onAdjust)
                }
            }
            .overlay { shape.strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: selected ? 3 : 1) }
            .shadow(color: .black.opacity(0.14), radius: 4, y: 2)
            .contentShape(shape)
            .help(img.name)
    }

    private var pill: some View { QualityPill(img: img, quality: quality, stretch: adjustment.stretch, shown: shown) }

    private func badge(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(.caption2.weight(.semibold)).lineLimit(1)
            .foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.regularMaterial, in: Capsule())
            .padding(8)
    }
}

// The same actions as the preview, on a right-click. They apply to the whole selection when
// the image clicked is part of it.
private struct ImageMenu: View {
    @ObservedObject var m: GalleryModel
    let img: WallImage

    var body: some View {
        let targets = m.targets(for: img)
        // Everything here is in terms of the queue: now, next, or later.
        AimedButton(m: m, title: targets.count == 1 ? "Show Now" : "Show These \(targets.count) Now") { m.showNow(targets, $0) }
        AimedButton(m: m, title: targets.count == 1 ? "Show Next" : "Show These \(targets.count) Next") { m.showNext(targets, $0) }
        AimedButton(m: m, title: "Add to Queue") { m.addToQueue(targets, $0) }
        Divider()
        if targets.count == 1 { Button("Open Preview") { m.openPreview(img) } }
        if targets.count == 1, m.layoutIsConnected { Button("Adjust to Fit…") { m.openPreview(img) } }
        // Fitted by hand: back to how the app fits it by itself.
        let byHand = targets.filter { m.isAdjustedByHand($0) }
        if !byHand.isEmpty {
            Button(byHand.count == 1 ? "Revert to Automatic Fit" : "Revert \(byHand.count) to Automatic Fit") { byHand.forEach { m.resetAdjustment($0) } }
        }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(targets.map(\.url)) }
        Divider()
        if m.inCollection, m.currentCollection?.isHidden != true {
            Button(targets.count == 1 ? "Remove from Collection" : "Remove \(targets.count) from Collection") { m.removeFromCollection(targets) }
        }
        CollectionsMenu(m: m, images: targets, title: targets.count == 1 ? "Add to Collection" : "Add \(targets.count) Images to Collection")
        let allFavourite = targets.allSatisfy { m.isFavourite($0) }
        Button(allFavourite ? (targets.count == 1 ? "Remove from Favourites" : "Remove \(targets.count) from Favourites")
                            : (targets.count == 1 ? "Add to Favourites" : "Add \(targets.count) to Favourites")) { m.toggleFavourite(targets) }
        let allHidden = targets.allSatisfy { m.isHidden($0) }
        Button(allHidden ? (targets.count == 1 ? "Unhide" : "Unhide \(targets.count)")
                         : (targets.count == 1 ? "Hide" : "Hide \(targets.count)")) { m.toggleHidden(targets) }
    }
}

extension Hue {
    // A dot of the colour, drawn as a picture so it shows in colour wherever it is used.
    var swatch: NSImage {
        let colours: [NSColor] = [.systemRed, .systemOrange, .systemYellow, .systemGreen, .systemTeal, .systemBlue, .systemPurple, .systemPink,
                                  NSColor(white: 0.12, alpha: 1), NSColor(white: 0.95, alpha: 1), .systemGray]
        let colour = colours[rawValue]
        let img = NSImage(size: NSSize(width: 13, height: 13), flipped: false) { rect in
            let dot = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
            colour.setFill(); dot.fill()
            NSColor.gray.withAlphaComponent(0.6).setStroke(); dot.lineWidth = 0.5; dot.stroke()
            return true
        }
        img.isTemplate = false
        return img
    }
}

// The Filter view: what is in this folder or collection, gathered into tiles by colour, shape,
// size and collection. Each tile shows a few of its images. Click one to see just those;
// click it again to stop. Choices in different groups combine.
// Two things left out unless asked for, as icons: images that don't fit, and hidden ones.
private struct FilterToggles: View {
    @ObservedObject var m: GalleryModel

    var body: some View {
        // Styled one by one, each with its tooltip after: styled from around them, the
        // tooltips didn't show.
        HStack(spacing: 6) {
            Toggle(isOn: $m.fitOnly) { icon("Fits Layout", "rectangle.badge.checkmark") }
                .toggleStyle(.button)
                .help("Fits layout")
            Toggle(isOn: $m.showHidden) { icon("Show Hidden Images", "eye") }
                .toggleStyle(.button)
                .help("Show/Hide hidden images")
        }
    }

    // The same size on or off: lit shows it is on, so the picture never changes.
    private func icon(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).labelStyle(.iconOnly).frame(width: 22)
    }
}

private struct FilterBrowser: View {
    @ObservedObject var m: GalleryModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Filter \(m.title)").font(.title2.bold())
                        Text(m.filters.isActive ? "Showing \(m.filterSummary), pick more to narrow"
                                                : "Pick tiles to narrow what’s shown")
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    FilterToggles(m: m)
                    Button(m.shown.count == 1 ? "Show 1 Image" : "Show \(m.shown.count) Images") { m.browsing = false }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
                ForEach(m.facets(), id: \.title) { group in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Text(group.title).font(.headline)
                            if let note = group.note { Text(note).font(.callout).foregroundStyle(.secondary).monospacedDigit() }
                        }
                        if group.tiles.isEmpty {
                            Text(group.note == nil ? "Nothing to group here" : "Still reading the images").foregroundStyle(.secondary)
                        } else {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190, maximum: 260), spacing: 14)], alignment: .leading, spacing: 14) {
                                ForEach(group.tiles) { t in Tile(tile: t) }
                            }
                        }
                    }
                }
            }
            .padding(22)
        }
    }

    private struct Tile: View {
        let tile: GalleryModel.FacetTile

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            Button(action: tile.choose) {
                VStack(alignment: .leading, spacing: 7) {
                    // Up to four of its images, as a two-by-two mosaic.
                    Color.clear.aspectRatio(16.0 / 10.0, contentMode: .fit)
                        .overlay {
                            VStack(spacing: 2) {
                                ForEach(0..<2, id: \.self) { row in
                                    HStack(spacing: 2) {
                                        ForEach(0..<2, id: \.self) { col in
                                            let i = row * 2 + col
                                            if i < tile.samples.count { ThumbView(url: tile.samples[i].url) }
                                            else { Rectangle().fill(.quaternary) }
                                        }
                                    }
                                }
                            }
                        }
                        .clipShape(shape)
                        .overlay { shape.strokeBorder(tile.active ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: tile.active ? 3 : 1) }
                        .overlay(alignment: .topTrailing) {
                            if tile.active {
                                Image(systemName: "checkmark.circle.fill").font(.title2)
                                    .symbolRenderingMode(.palette).foregroundStyle(Color.white, Color.accentColor).padding(7)
                            }
                        }
                    HStack(spacing: 6) {
                        if let h = tile.hue { Image(nsImage: h.swatch) }
                        Text(tile.title).fontWeight(.medium).lineLimit(1)
                        Spacer(minLength: 4)
                        Text("\(tile.count)").foregroundStyle(.secondary).monospacedDigit()
                    }
                    .font(.callout)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(tile.title), \(tile.count) images\(tile.active ? ", chosen" : "")")
        }
    }
}

// At the top of Up Next: the screens as they are arranged, each with what it is showing now,
// and a number for each wallpaper. Click one to select it, as in the queue below: its details
// show in the status bar, and the toolbar's Favourite, Hide and Add to Collection act on it.
struct NowShowing: View {
    @ObservedObject var m: GalleryModel
    let width: Double

    var body: some View {
        let _ = Perf.count("NowShowing")
        if let l = m.layout, !l.screens.isEmpty, m.layoutIsConnected {
            let u = l.screens.bounds
            let scale = min(width / u.width, 110 / u.height)
            let picked = m.queueSelection.flatMap { id in m.queue.prefix(m.showingCount).first { $0.id == id } }?.path
            let isPicked = { (key: String) in picked != nil && m.onScreen[key].flatMap { Library.imageID(forWallpaper: $0.path) } == picked }
            // A spanned picture selected is outlined once, around the whole span.
            let spanPicked = l.isSpanning && l.screens.contains { $0.inSpan && isPicked($0.key) }
            ZStack(alignment: .topLeading) {
                ForEach(l.screens) { s in
                    let file = m.onScreen[s.key]
                    let selected = !(l.isSpanning && s.inSpan) && isPicked(s.key)
                    // Screens sharing a wallpaper sit edge to edge, one picture; others stand apart.
                    let joined = l.isSpanning && s.inSpan
                    let gap: CGFloat = joined ? 0 : 1
                    Group {
                        if let file { ThumbView(url: file, exact: true) } else { Rectangle().fill(.quaternary) }
                    }
                    .frame(width: s.w * scale - gap * 2, height: s.h * scale - gap * 2)
                    .clipShape(RoundedRectangle(cornerRadius: joined ? 0 : 3, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: joined ? 0 : 3, style: .continuous)
                            .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 3)
                    }
                    .onTapGesture { select(file) }
                    // Carries its image, to drop on a collection, the queue or a screen.
                    .draggable(file: file.flatMap { Library.imageID(forWallpaper: $0.path) }.map { URL(fileURLWithPath: $0) })
                    .contextMenu {
                        if let id = file.flatMap({ Library.imageID(forWallpaper: $0.path) }) {
                            if let item = m.queue.prefix(m.showingCount).first(where: { $0.path == id }) {
                                Button("Remove from Queue and Show Next") { m.removeFromQueue(item.id) }
                                Divider()
                            }
                            if let img = m.image(id: id) { KeepMenu(m: m, img: img, on: joined ? l.spanTarget : l.target(for: s)) }
                        }
                    }
                    .help(file.flatMap { Library.imageID(forWallpaper: $0.path) }.map { ($0 as NSString).lastPathComponent } ?? s.name)
                    // Laid out in place rather than offset: dragging a picture out starts from
                    // where a view was laid out, not where it was moved to.
                    .padding(.leading, (s.x - u.minX) * scale + gap).padding(.top, (s.y - u.minY) * scale + gap)
                }
                if l.isSpanning, let su = l.spanUnion {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .strokeBorder(spanPicked ? Color.accentColor : Color.primary.opacity(0.25), lineWidth: spanPicked ? 3 : 1)
                        .frame(width: su.width * scale, height: su.height * scale)
                        .offset(x: (su.minX - u.minX) * scale, y: (su.minY - u.minY) * scale)
                        .allowsHitTesting(false)
                }
                // One number for each wallpaper, at its top-left corner.
                ForEach(Array(m.wallpaperAreas.enumerated()), id: \.offset) { i, keys in
                    let r = l.screens.filter { keys.contains($0.key) }.map(\.rect).reduce(CGRect.null) { $0.union($1) }
                    if m.wallpaperAreas.count > 1, !r.isNull {
                        WallpaperBadge(number: i + 1).padding(4)
                            .offset(x: (r.minX - u.minX) * scale, y: (r.minY - u.minY) * scale)
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(width: u.width * scale, height: u.height * scale, alignment: .topLeading)
            // One drop area for the whole drawing, which finds the screen under the pointer:
            // drop areas on the screens themselves sat where they were laid out, before being
            // moved into place, so one caught every drop.
            .dropDestination(for: URL.self) { urls, at in
                guard let s = Screens.under(at, in: l, union: u, scale: scale) else { return false }
                return m.drop(urls, onScreen: s.key)
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("What the screens are showing now")
        }
    }

    // The queue item for what a screen shows, to describe it below.
    private func select(_ file: URL?) {
        guard let id = file.flatMap({ Library.imageID(forWallpaper: $0.path) }),
              let item = m.queue.prefix(m.showingCount).first(where: { $0.path == id }) else { return }
        m.queueSelection = item.id
    }
}

// The same three choices for anything that can be played: a folder, a collection, a source or
// All Folders. `select` shows it first, so the actions act on it.
struct QueueActions: View {
    @ObservedObject var m: GalleryModel
    var select: () -> Void = {}

    var body: some View {
        AimedButton(m: m, title: "Play Now") { select(); m.playThis($0) }
        AimedButton(m: m, title: "Play Next") { select(); m.playViewNext($0) }
        AimedButton(m: m, title: "Add to Queue") { select(); m.addViewToQueue($0) }
    }
}

// A queue action that, with more than one wallpaper, asks which it is for.
struct AimedButton: View {
    @ObservedObject var m: GalleryModel
    let title: String
    let action: (GalleryModel.Aim) -> Void

    var body: some View {
        let n = m.wallpaperAreas.count
        if n > 1, m.layoutIsConnected {
            Menu(title) {
                Button("Any Wallpaper") { action(.any) }
                Divider()
                ForEach(0..<n, id: \.self) { i in Button(m.wallpaperLabel(i)) { action(.wallpaper(i)) } }
            }
        } else {
            Button(title) { action(.unchosen) }
        }
    }
}

// Keeping an image, wherever it is right-clicked: Favourites, a collection, or the Finder;
// and its fit back to the app's own, if it was changed by hand.
struct KeepMenu: View {
    @ObservedObject var m: GalleryModel
    let img: WallImage
    var on: FitTarget? = nil        // the wallpaper it is on, when right-clicked there

    var body: some View {
        // Keeping it or not, together; the collection on show offered first.
        Button(m.isFavourite(img) ? "Remove from Favourites" : "Add to Favourites") { m.toggleFavourite([img]) }
        if let c = m.openCollection(for: [img]) { Button("Add to “\(c.name)”") { m.add([img], to: c.id) } }
        CollectionsMenu(m: m, images: [img], title: "Add to Collection")
        Button(m.isHidden(img) ? "Unhide" : "Hide") { m.toggleHidden([img]) }
        Divider()
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([img.url]) }
        // Fitted by hand: back to how the app fits it by itself.
        if m.isAdjustedByHand(img, on: on) {
            Divider()
            Button("Revert to Automatic Fit") { m.resetAdjustment(img, on: on) }
        }
    }
}

extension View {
    // Dragged as an image file, as a thumbnail is, when there is one.
    @ViewBuilder func draggable(file: URL?) -> some View {
        if let file { draggable(file) } else { self }
    }
}

// A submenu listing the collections, to add some images to one, or to a new one.
struct CollectionsMenu: View {
    @ObservedObject var m: GalleryModel
    let images: [WallImage]
    let title: String

    var body: some View {
        let lists = m.collectionsToAdd(images)
        Menu(title) {
            ForEach(lists) { c in
                Button(c.name) { m.add(images, to: c.id) }
            }
            if !lists.isEmpty { Divider() }
            Button("New Collection…") { m.pendingForNewCollection = images; m.namingCollection = true }
        }
        .disabled(images.isEmpty)
    }
}

// MARK: Preview

private struct PreviewView: View {
    @ObservedObject var m: GalleryModel
    let img: WallImage
    @State private var left: NSImage?
    @State private var right: NSImage?

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
                .overlay(Color.black.opacity(0.3))
                .onTapGesture { m.closePreview() }
                .accessibilityHidden(true)

            VStack(spacing: 12) {
                Group {
                    if adjusting, let t = m.target(for: img) {
                        // As it will look on the wallpaper it is going on.
                        Color.clear.aspectRatio(t.ratio, contentMode: .fit)
                            .overlay {
                                GeometryReader { g in
                                    AdjustedPicture(natural: shape(half: false), size: g.size, adjustment: adj) {
                                        HStack(spacing: 0) {
                                            picture(left, half: img.pairURL != nil)
                                            if img.pairURL != nil { picture(right, half: true) }
                                        }
                                    }
                                    .contentShape(Rectangle())
                                    .gesture(cropDrag(in: g.size), including: adj.mode == .fill ? .all : .subviews)
                                    .pointerStyle(adj.mode == .fill ? .grabIdle : nil)
                                    // Where the spanning screens meet, so nothing important sits on a join.
                                    .overlay(alignment: .topLeading) {
                                        if t.spanning {
                                            ForEach(Array(m.spanSeams(always: true).filter { $0.minX > 0.001 }.enumerated()), id: \.offset) { _, seam in
                                                Rectangle().fill(Color.white.opacity(0.5)).frame(width: 1, height: g.size.height)
                                                    .offset(x: seam.minX * g.size.width)
                                            }
                                            .allowsHitTesting(false)
                                        }
                                    }
                                }
                            }
                            // The whole image, as in the gallery, when only part of it shows.
                            .overlay(alignment: .bottomTrailing) {
                                if !adj.mode.showsWhole, adj.mode != .tile, m.needsAdjusting(img) {
                                    CropInset(img: img, goes: t.ratio, adjustment: adj, height: 80, grown: 130) { m.setAdjustment(img, position: $0) }
                                        .padding(6)
                                }
                            }
                    } else {
                        HStack(spacing: 0) {
                            picture(left, half: img.pairURL != nil)
                            if img.pairURL != nil { picture(right, half: true) }
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .shadow(color: .black.opacity(0.45), radius: 30, y: 12)
                .padding(.horizontal, 76).padding(.top, 28)
                .frame(maxHeight: .infinity)
                .accessibilityLabel(img.name)

                VStack(spacing: 3) {
                    Text(caption).font(.callout).lineLimit(1).truncationMode(.middle)
                    if let c = m.credit(for: img) {
                        HStack(spacing: 6) {
                            Text("\(c.title.isEmpty ? "" : c.title + "   ·   ")\(c.credit)   ·   \(c.licence)").lineLimit(1).truncationMode(.middle)
                            if let u = URL(string: c.link) { Link("Source", destination: u) }
                        }
                        .font(.caption)
                    }
                    if let warning = tooSmall {
                        Label(warning, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.yellow)
                    } else if adjusting {
                        Text(m.quality(of: img).note).font(.caption)
                    }
                }
                .foregroundStyle(.secondary).padding(.horizontal, 40)

                // Grouped and labelled as beneath the Preview in the gallery; in one row, or
                // one group to a row when the window is narrow.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { actions }
                    VStack(spacing: 6) { actions }
                }
                .frame(minWidth: 0)
                Text("← →  Browse   ·   ↩  Show   ·   F  Favourite   ·   H  Hide   ·   Esc  Close")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.bottom, 16)

            HStack {
                arrow("chevron.left", "Previous Image") { m.step(-1) }
                Spacer()
                arrow("chevron.right", "Next Image") { m.step(1) }
            }
            .padding(.horizontal, 16)

            VStack {
                HStack {
                    Spacer()
                    Button { m.closePreview() } label: { Image(systemName: "xmark").frame(width: 18, height: 18) }
                        .buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.large)
                        .accessibilityLabel("Close Preview")
                }
                Spacer()
            }
            .padding(.top, 12).padding(.trailing, 16)
        }
        .task(id: img.id) {
            fitBefore = m.adjustment(for: img)
            left = Thumbnailer.cached(img.url)
            right = img.pairURL.flatMap { Thumbnailer.cached($0) }
            if let big = await Thumbnailer.preview(for: img.url), !Task.isCancelled { left = big }
            if let r = img.pairURL, let big = await Thumbnailer.preview(for: r), !Task.isCancelled { right = big }
        }
    }

    // Only on offer when the image is a different shape from where it is going.
    // Offered for any image, so one that already fits can still be cropped closer or styled.
    // Drag the picture to move the part of it that shows, as it would be grabbed: the image
    // follows the pointer. No room one way, and that way stays put.
    @State private var dragStart: (position: Double, cross: Double)?
    private func cropDrag(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { v in
                let a = adj, n = shape(half: false), wide = n > size.width / max(size.height, 1)
                let start = dragStart ?? (a.position, a.cross)
                dragStart = start
                let coverW = wide ? size.height * n : size.width, coverH = wide ? size.height : size.width / n
                let freeX = coverW * a.zoom - size.width, freeY = coverH * a.zoom - size.height
                let dx = freeX > 1 ? -Double(v.translation.width / freeX) : 0
                let dy = freeY > 1 ? -Double(v.translation.height / freeY) : 0
                m.setAdjustment(img, position: start.position + (wide ? dx : dy), cross: start.cross + (wide ? dy : dx))
            }
            .onEnded { _ in dragStart = nil }
    }

    private var adjusting: Bool { m.layoutIsConnected && m.target(for: img) != nil }

    private var adj: Adjustment { m.adjustment(for: img) }

    @ViewBuilder private func picture(_ image: NSImage?, half: Bool) -> some View {
        if let image, adjusting {
            Image(nsImage: image).resizable()
        } else if let image {
            Image(nsImage: image).resizable().scaledToFit()
        } else {
            Rectangle().fill(.quaternary)
                .aspectRatio(shape(half: half), contentMode: .fit)
        }
    }

    private func shape(half: Bool) -> CGFloat {
        let r = img.h > 0 ? CGFloat(img.w) / CGFloat(img.h) : 16.0 / 9.0
        return half ? r / 2 : r
    }

    private var caption: String {
        var parts = [img.name]
        if img.w > 0 { parts.append("\(img.w) × \(img.h)") }
        if let i = m.previewIndex { parts.append("\(i + 1) of \(m.shown.count)") }
        parts.append(m.timesShown(img).lowercased())
        return parts.joined(separator: "   ·   ")
    }

    // Say so when the image doesn't suit where it is going.
    private var tooSmall: String? {
        guard let t = m.target(for: img), !img.fits(t) else { return nil }
        return "Doesn’t fit \(m.targetName(for: img)) (\(t.w) × \(t.h))"
    }

    // The fit as it was when this image came up here, so a change can be taken back.
    @State private var fitBefore: Adjustment?
    private var fitChanged: Bool { adjusting && fitBefore != nil && fitBefore != adj }

    @ViewBuilder private var actions: some View {
        if adjusting {
            ControlGroupBox("Adjust") {
                FitControls(m: m, img: img, large: true, apply: fitChanged || m.draftChanged ? {
                    if m.draftChanged { m.applyPending() }
                    fitBefore = adj
                } : nil, applyHelp: m.draftChanged ? "Put it up as drawn" : "Keep this fit")
            }
        }
        ControlGroupBox("Queue") {
            Button("Show Now") { m.showNow([img]) }
                .disabled(m.spans(img) && !m.canSpan(), help: "Show on \(m.targetName(for: img)) now (Return)")
            Button("Show Next") { m.showNext([img]) }
            Button("Add to Queue") { m.addToQueue([img]) }
        }
        ControlGroupBox("Image") {
            Button { m.toggleFavourite([img]) } label: {
                Label(m.isFavourite(img) ? "Favourite" : "Add to Favourites", systemImage: m.isFavourite(img) ? "heart.fill" : "heart")
            }
            .help(m.isFavourite(img) ? "Remove from Favourites (F)" : "Add to Favourites (F)")
            Button { m.toggleHidden([img]) } label: {
                Label(m.isHidden(img) ? "Unhide" : "Hide", systemImage: m.isHidden(img) ? "eye" : "eye.slash")
            }
            .help(m.isHidden(img) ? "Unhide (H)" : "Hide (H)")
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([img.url]) }
        }
    }

    private func arrow(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.title3.weight(.semibold)).frame(width: 22, height: 30) }
            .buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.large)
            .accessibilityLabel(label)
    }
}

// Play or Pause as one button: click to start or stop the wallpapers changing by themselves,
// and its arrow opens how often they change.
// The player in the toolbar, grouped as the other buttons are: back, play or pause (with
// how often in its menu) and forward; then shuffle and repeat.
struct PlayerToolbar: ToolbarContent {
    let m: GalleryModel
    static let width: CGFloat = 247     // both groups, end to end
    // Over Up Next the toolbar starts the first item 5 points in, and leaves 21 after an item
    // that is never less than 15 wide; so an empty item before the player, as wide as needed,
    // centres it, over a panel at least this wide.
    static let start: CGFloat = 5, gap: CGFloat = 21, least: CGFloat = 15
    static var narrowest: CGFloat { width + 2 * (start + least + gap) }
    static func lead(over w: CGFloat) -> CGFloat { max(least, (w - width) / 2 - start - gap) }

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button { m.previous() } label: { Label("Previous", systemImage: "backward.fill") }
                .help("Previous wallpapers")
            PlayButton(m: m)
            Button { m.next() } label: { Label("Next", systemImage: "forward.fill") }
                .help("Next wallpapers")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            ShuffleButton(m: m)
            RepeatButton(m: m)
        }
    }
}

struct PlayButton: View {
    @ObservedObject var m: GalleryModel

    var body: some View {
        Menu {
            Picker("Change Every", selection: Binding(get: { m.shuffleEvery }, set: { m.setEvery($0) })) {
                ForEach(ScreensView.intervals, id: \.0) { Text($0.1).tag($0.0) }
            }
            .pickerStyle(.inline)
        } label: {
            Label(m.shuffleOn ? "Pause" : "Play", systemImage: m.shuffleOn ? "pause.fill" : "play.fill").labelStyle(.iconOnly)
        } primaryAction: {
            m.setShuffleOn(!m.shuffleOn)
        }
        .help(m.shuffleOn ? "Pause changing wallpapers" : "Play, changing wallpapers through the queue")
    }
}

// Shuffle: random order, or in order by name. Lit while on.
struct ShuffleButton: View {
    @ObservedObject var m: GalleryModel

    var body: some View {
        Toggle(isOn: Binding(get: { m.random }, set: { m.setRandom($0) })) { Label("Shuffle", systemImage: "shuffle").labelStyle(.iconOnly) }
            .toggleStyle(.button)
            .help(m.random ? "Shuffle on" : "Shuffle off")
    }
}

// Repeat: an image shown goes to the back of the queue instead of leaving it. Lit while on.
struct RepeatButton: View {
    @ObservedObject var m: GalleryModel

    var body: some View {
        Toggle(isOn: Binding(get: { m.repeatOn }, set: { m.setRepeat($0) })) { Label("Repeat", systemImage: "repeat").labelStyle(.iconOnly) }
            .toggleStyle(.button)
            .help(m.repeatOn ? "Repeat on"
                             : "Repeat off")
    }
}

// Up Next: the player, and the queue it plays. Whatever is in the queue is what the screens
// show, in this order, round and round. Drag to reorder; drag images, folders or files in
// from the gallery or the Finder; clear all of it, or from any point on.
private struct QueuePanel: View {
    @ObservedObject var m: GalleryModel
    let width: Double
    @State private var confirmClear = false
    private static let listed = 200

    var body: some View {
        let _ = Perf.count("QueuePanel")
        VStack(alignment: .leading, spacing: 0) {
            // The player: back, play or pause (with how often in its menu), forward; then shuffle.
            Color.clear.frame(height: 10)

            // The heading, as in the sidebar: a name, a count, and its one action.
            HStack(spacing: 6) {
                Text("Queue").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                if !m.queue.isEmpty { Text("\(m.queue.count)").font(.subheadline).foregroundStyle(.tertiary).monospacedDigit() }
                Spacer()
                // A menu, not a button: emptying the queue takes a choice and then a confirmation.
                Menu {
                    Button("Clear All…") { confirmClear = true }
                    Button("Clear Those That Don’t Fit These Screens (\(m.queueUnsuited.count))") { m.clearUnsuited() }.disabled(m.queueUnsuited.isEmpty)
                    Button("Clear Those Made to Fit (\(m.queueAdjusted.count))") { m.clearAdjusted() }.disabled(m.queueAdjusted.isEmpty)
                    Button("Clear Those That Can’t Be Found (\(m.queueMissing.count))") { m.clearMissing() }.disabled(m.queueMissing.isEmpty)
                } label: { Text("Clear") }
                .menuStyle(.button).buttonStyle(.borderless).fixedSize()
                .disabled(m.queue.isEmpty, help: "Clear the queue")
                .confirmationDialog("Clear all \(m.queue.count) images from the queue?", isPresented: $confirmClear) {
                    Button("Clear All", role: .destructive) { m.clearQueue() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Your images stay where they are")
                }
            }
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 4)


            if m.queue.isEmpty {
                Text("Empty")
                    .font(.title3).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .help("Drag images here, or press Play This")
            } else {
                // What is on the screens now, drawn as they are arranged. Dropping an image on
                // one shows it there at once; the gallery's strip is where ideas are tried.
                Text("Now").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).padding(.bottom, 4)
                    .help("On screen now, drop an image to show it")
                NowShowing(m: m, width: width - 28)
                    .padding(.horizontal, 14).padding(.bottom, 10)
                Text("Up Next").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).padding(.bottom, 2)
                List {
                    // Only what is still to come; what is showing is drawn above. A long queue,
                    // such as all of a big folder, lists its first couple of hundred: drawing
                    // every one of thousands made the whole window slow.
                    let head = m.showingCount
                    let upcoming = m.queue.dropFirst(head)
                    ForEach(Array(upcoming.prefix(Self.listed))) { item in
                        row(item, showing: false)
                            // Carries its image, to drop on a collection or a screen above, as a
                            // thumbnail does; reordering still works.
                            .draggable(m.queueImages[item.path]?.url ?? URL(fileURLWithPath: item.path))
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 4, leading: 14, bottom: 4, trailing: 14))
                    }
                    .onMove { from, to in m.moveQueue(from: IndexSet(from.map { $0 + head }), to: to + head) }
                        // Dropped between two rows: images from the gallery, a folder or
                        // collection from the sidebar, or files from the Finder go in there.
                        // The rows are what comes after the showing images, so the index is counted
                        // on from them. The files keep the order they were dragged in.
                        .onInsert(of: [.fileURL, .url]) { index, providers in
                            var urls = [URL?](repeating: nil, count: providers.count)
                            let group = DispatchGroup()
                            for (i, p) in providers.enumerated() {
                                group.enter()
                                _ = p.loadObject(ofClass: URL.self) { url, _ in
                                    DispatchQueue.main.async { urls[i] = url; group.leave() }
                                }
                            }
                            group.notify(queue: .main) { MainActor.assumeIsolated { m.dropOnQueue(urls.compactMap { $0 }, at: index + head) } }
                        }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                if m.queue.count - m.showingCount > Self.listed {
                    Text("and \((m.queue.count - m.showingCount - Self.listed).formatted()) more")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.vertical, 8)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        // Thumbnails from the gallery, or files and folders from the Finder.
        .dropDestination(for: URL.self) { urls, _ in m.dropOnQueue(urls); return true }
    }

    // The image on screen now is first in the list, marked; the rest follow in order.
    private func rowHelp(_ item: QueueItem, showing: Bool, unsuited: Bool) -> String {
        let name = (item.path as NSString).lastPathComponent
        if showing { return name }
        return name + (unsuited ? "\nSkipped as it doesn’t fit the arrangement" : "\nDouble-click to play from here")
    }

    // Each item is its picture. Laid on it: the wallpaper it is aimed at or showing on, whether
    // it is showing now, and a button to take it out. Click it for its details in the status
    // bar; its name is there and in its tooltip.
    private func row(_ item: QueueItem, showing: Bool) -> some View {
        let img = m.queueImages[item.path]
        let unsuited = m.queueUnsuited.contains(item.path)
        let selected = m.queueSelection == item.id
        let number = m.wallpaperNumber(of: item) ?? (showing ? m.showingNumber(of: item) : nil)
        let target = m.queueTarget(for: item, showing: showing)
        let ratio = target.map { CGFloat($0.ratio) } ?? 16.0 / 9.0
        return Group {
            if let img, let target {
                // Across the panel, as it looks on its wallpaper: cut the way it will be.
                GeometryReader { g in FittedImage(img: img, size: g.size, adjustment: Library.effectiveAdjustment(for: img, target: target)) }
            } else { Rectangle().fill(.quaternary) }
        }
        .frame(height: min(max((width - 28) / ratio, 56), 120))
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .opacity(unsuited && !showing ? 0.35 : 1)
        .overlay(alignment: .topLeading) {
            HStack(spacing: 4) {
                if let n = number { WallpaperBadge(number: n) }
                else if item.area != nil { Image(systemName: "display.trianglebadge.exclamationmark").padding(3).background(.regularMaterial, in: Circle()) }
            }
            .padding(5)
        }
        .overlay(alignment: .topTrailing) {
            Button { m.removeFromQueue(item.id) } label: { Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.5)) }
                .buttonStyle(.plain).padding(5)
                .help("Take out of the queue").accessibilityLabel("Remove from queue")
        }
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 3)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel((item.path as NSString).lastPathComponent + (showing ? ", showing now" : "") + (number.map { ", wallpaper \($0)" } ?? ""))
        .contentShape(Rectangle())
        // One click selects; a double-click jumps to here and carries on. Together, as in the
        // grid: a single-click handler on its own would take both clicks.
        .gesture(TapGesture(count: 2).onEnded { if !showing { m.playFrom(queued: item.id) } }
            .simultaneously(with: TapGesture().onEnded { m.queueSelection = item.id }))
        .help(rowHelp(item, showing: showing, unsuited: unsuited))
        .contextMenu {
            if !showing {
                Button("Play from Here") { m.playFrom(queued: item.id) }
                Button("Show Now") { m.showNow(queued: item.id) }
                Button("Show Next") { m.showNext(queued: item.id) }
                Divider()
            }
            if m.wallpaperAreas.count > 1, m.layoutIsConnected {
                Menu("For") {
                    Button { m.setAim(item.id, .any) } label: { Label("Any Wallpaper", systemImage: item.area == nil ? "checkmark" : "") }
                    Divider()
                    ForEach(0..<m.wallpaperAreas.count, id: \.self) { i in
                        Button { m.setAim(item.id, .wallpaper(i)) } label: {
                            Label(m.wallpaperLabel(i), systemImage: m.wallpaperNumber(of: item) == i + 1 ? "checkmark" : "")
                        }
                    }
                }
                Divider()
            }
            if let img { KeepMenu(m: m, img: img, on: target) }
            Divider()
            Button(showing ? "Remove from Queue and Show Next" : "Remove from Queue") { m.removeFromQueue(item.id) }
            Button("Clear from Here Down") { m.clearQueue(from: item.id) }
        }
    }
}

// MARK: Sheets

// First launch: say what the app does, and ask the one thing it can't guess.
private struct WelcomeSheet: View {
    @ObservedObject var m: GalleryModel
    @State private var every = 30

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "photo.on.rectangle.angled").font(.system(size: 44)).foregroundStyle(.tint)
            Text("Welcome to Wallpaper Rail").font(.title.bold())
            VStack(alignment: .leading, spacing: 10) {
                point("folder", "Add folders of wallpapers, matched to screens by shape")
                point("play.fill", "Plays them like music, with Play, Next and Pause")
                point("menubar.rectangle", "Lives in the menu bar, browse and tidy here")
            }
            Form {
                Picker("Change every", selection: $every) {
                    ForEach(ScreensView.intervals, id: \.0) { Text($0.1).tag($0.0) }
                }
                LabeledContent("Folders") {
                    HStack {
                        Text(m.folders.isEmpty ? "None yet" : m.folders.map(\.name).joined(separator: ", "))
                            .foregroundStyle(.secondary).lineLimit(2)
                        Button("Add…") { m.chooseFolders() }
                    }
                }
                Toggle("Open at login", isOn: Binding(get: { m.openAtLogin }, set: { m.setOpenAtLogin($0) }))
            }
            .formStyle(.grouped).scrollDisabled(true).frame(height: 170)
            Button("Get Started") { finish() }
                .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
        }
        .padding(28).frame(width: 520)
    }

    private func finish() {
        m.setEvery(every)
        Settings.shared.launchedBefore = true
        m.showWelcome = false
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: {
            Image(systemName: symbol).foregroundStyle(.tint).frame(width: 24)
        }
    }
}

// MARK: Window

@MainActor
final class GalleryWindowController: NSObject, NSWindowDelegate {
    let model = GalleryModel()
    private var window: NSWindow?
    private var monitor: Any?

    func show(tab: String?) {
        model.watching = true
        model.reload()
        if let tab { model.tab = tab }
        model.filter = ""
        if window == nil {
            let f = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            let w = min(1400, f.width * 0.85), h = min(900, f.height * 0.85)
            let host = NSHostingController(rootView: GalleryView(m: model))
            host.sceneBridgingOptions = [.toolbars, .title]     // SwiftUI's toolbar and title drive the window's
            host.sizingOptions = []
            let win = NSWindow(contentViewController: host)
            win.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
            win.toolbarStyle = .unified
            win.title = model.title         // the view passes on only changes, so a window made again needs it now
            win.isReleasedWhenClosed = false
            win.tabbingMode = .disallowed      // no tabs, so no tab items in the View and Window menus
            win.minSize = NSSize(width: 900, height: 560)
            win.collectionBehavior = [.managed, .participatesInCycle, .fullScreenPrimary]
            win.setContentSize(NSSize(width: w, height: h))
            win.center()
            win.setFrameAutosaveName("Gallery")     // remembers its size and place
            win.delegate = self
            window = win

            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel]) { [weak self] e in
                MainActor.assumeIsolated {
                    guard let self, let win = self.window, e.window === win, win.attachedSheet == nil else { return e }
                    if e.type == .scrollWheel {
                        // ⌘ and the scroll wheel changes the thumbnail size; plain scrolling scrolls.
                        guard e.modifierFlags.contains(.command), self.model.tab != "screens", e.scrollingDeltaY != 0 else { return e }
                        let step = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY / 300 : e.scrollingDeltaY / 20
                        self.model.zoom(by: 1 + max(-0.3, min(0.3, step)))
                        return nil
                    }
                    // Keys belong to the grid unless a text field or the sidebar list has the focus.
                    let typing = win.firstResponder is NSTextView || win.firstResponder is NSTableView
                    return self.model.handleKey(e, typing: typing) ? nil : e
                }
            }
        }
        // A menu-bar-only app's windows are left behind by Show Desktop, Mission Control and
        // ⌘-Tab. While the gallery is open the app is an ordinary one, with a Dock icon.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    var isOpen: Bool { window?.isVisible ?? false }
    func close() { window?.performClose(nil) }
    func focusSearch() { model.searchFocused = true }

    func windowWillClose(_ notification: Notification) {
        model.closePreview()
        model.watching = false
        model.stopWatching()
        if !Settings.shared.storage.keepsGallery { Thumbnailer.forget() }      // kept when set to Faster
        NSApp.setActivationPolicy(.accessory)   // back to living in the menu bar only
        // Let the window go, with every picture it has drawn: the app may sit in the menu
        // bar for days. It is made again, where it was, when next opened.
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated {
                guard window?.isVisible != true else { return }      // opened again meanwhile
                if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
                window?.delegate = nil
                window?.contentViewController = nil
                window = nil
                AppDelegate.shared.releaseGalleryIfClosed()
            }
        }
    }
}

// Naming something: a box that starts with its name as it is now, every time it opens.
// (The system's alert with a text field kept an old name, or none, when opened again.)
struct NameSheet: View {
    let title: String
    var note: String?
    let button: String
    let save: (String) -> Void
    @State private var name: String
    @Environment(\.dismiss) private var dismiss

    init(title: String, note: String? = nil, name: String, button: String = "Rename", save: @escaping (String) -> Void) {
        self.title = title; self.note = note; self.button = button; self.save = save
        _name = State(initialValue: name)
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            if let note { Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            TextField("Name", text: $name).onSubmit(done)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(button) { done() }.keyboardShortcut(.defaultAction).disabled(trimmed.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    private func done() {
        guard !trimmed.isEmpty else { return }
        save(trimmed)
        dismiss()
    }
}

extension View {
    // Disabled, with a tooltip that still shows: SwiftUI gives a disabled control none, yet
    // that is when saying what it is for, or why it is off, helps most.
    func disabled(_ off: Bool, help text: String) -> some View {
        self.disabled(off).help(text)
            .overlay { if off { Color.clear.contentShape(Rectangle()).help(text) } }
    }
}

// Shape and size, with a mark for how well it suits where it is going, and how many times it
// has been a wallpaper. On each thumbnail, and on each wallpaper in the Preview.
struct QualityPill: View {
    let img: WallImage
    let quality: Quality
    let stretch: Bool
    let shown: Int

    var body: some View {
        let (symbol, colour): (String, Color) = {
            switch quality.state {
            case .good: return ("checkmark.circle.fill", .green)
            case .soft: return ("exclamationmark.circle.fill", .orange)
            case .crop: return (stretch ? "arrow.left.and.right.circle.fill" : "crop", .yellow)
            }
        }()
        HStack(spacing: 4) {
            Image(systemName: symbol).foregroundStyle(colour)
            Text(verbatim: "\(quality.shape) · \(quality.size)" + (shown > 0 ? " · \(shown)×" : ""))
        }
        .font(.caption2.weight(.semibold)).monospacedDigit().lineLimit(1)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(.regularMaterial, in: Capsule())
        .padding(7)
        .help("\(img.w) × \(img.h), \(quality.note)" + (shown > 0 ? ", shown \(shown)×" : ""))
    }
}
