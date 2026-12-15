import SwiftUI

// A source that is turned off: what it is, and a way to turn it on.
struct SourceOffPage: View {
    @ObservedObject var m: GalleryModel
    let s: Source

    var body: some View {
        ContentUnavailableView {
            Label(s.name, systemImage: s.kind.symbol)
        } description: {
            Text(s.kind == .photos ? "Turn on to copy this album’s photos"
                 : s.kind == .custom && s.query.isEmpty ? "Add an address in Settings, then turn on"
                 : "Turn on to fetch new wallpapers daily")
            Text(s.kind.terms).font(.callout)
        } actions: {
            HStack {
                Button("Turn On") { m.setSource(s.id, on: true) }
                    .buttonStyle(.borderedProminent)
                    .disabled(s.kind == .custom && s.query.isEmpty)
                Button("Settings…") { m.editingSource = s.id }
            }
        }
    }
}

// Above the images from a source that is on: when it last fetched, and what went wrong if anything did.
struct SourceBar: View {
    @ObservedObject var m: GalleryModel
    let s: Source
    private var album: Bool { s.kind == .photos }

    var body: some View {
        HStack(spacing: 10) {
            if m.isFetching(s) {
                ProgressView().controlSize(.small)
                Text(album ? "Copying from Photos…" : "Fetching new images…")
            } else if let p = s.problem {
                Label("\(album ? "Couldn’t copy" : "Couldn’t fetch") · \(p)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            } else if let d = s.lastFetched {
                Text("\(album ? "Matched to the album" : "Fetched") \(d.formatted(.relative(presentation: .named)))").foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(album ? "Update Now" : "Fetch Now") { m.refreshSource(s.id) }.disabled(m.isFetching(s))
            Button("Settings…") { m.editingSource = s.id }
        }
        .font(.callout)
        .padding(.horizontal, 18).padding(.vertical, 7)
    }
}

// How a source behaves: what it fetches, what it keeps, and how big an image has to be.
struct SourceSheet: View {
    @ObservedObject var m: GalleryModel
    let id: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var query = ""

    private var s: Source? { m.sources.first { $0.id == id } }

    var body: some View {
        if let s {
            VStack(alignment: .leading, spacing: 0) {
                Form {
                    Section {
                        if s.kind == .custom {
                            TextField("Name", text: $name).onSubmit { save() }
                            TextField("Address", text: $query, prompt: Text("https://…")).onSubmit { save() }
                            Text("An image, RSS or Atom feed, or JSON list")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        if s.kind == .nasa {
                            TextField("Search for", text: $query, prompt: Text("nebula, galaxy, aurora")).onSubmit { save() }
                            Text("Search terms, separated by commas")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Toggle(s.kind == .photos ? "Keep matched to the album" : "Fetch new images every day", isOn: Binding(get: { s.on }, set: { save(); m.setSource(id, on: $0) }))
                            .disabled(s.kind == .custom && query.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    Section("What to take") {
                        Picker("Smallest size", selection: Binding(get: { s.minSize }, set: { v in m.changeSource(id) { $0.minSize = v } })) {
                            Text("Any size").tag(0)
                            Text("1920 pixels across (HD)").tag(1920)
                            Text("2560 pixels across (QHD)").tag(2560)
                            Text("3840 pixels across (4K)").tag(3840)
                            Text("5120 pixels across (5K)").tag(5120)
                        }
                        Toggle("Landscape images only", isOn: Binding(get: { s.landscapeOnly }, set: { v in m.changeSource(id) { $0.landscapeOnly = v } }))
                        // A cap on every source, so none can fill the disk; an album is the
                        // user's own choice of photos, so may be copied whole.
                        Picker("Keep", selection: Binding(get: { s.keep }, set: { v in m.changeSource(id) { $0.keep = v } })) {
                            if s.kind == .photos {
                                Text("The newest 100").tag(100)
                                Text("The newest 250").tag(250)
                                Text("The newest 500").tag(500)
                                Text("The newest 1,000").tag(1000)
                                Text("The whole album").tag(0)
                            } else {
                                Text("The newest 25").tag(25)
                                Text("The newest 50").tag(50)
                                Text("The newest 100").tag(100)
                                Text("The newest 250").tag(250)
                                Text("The newest 500").tag(500)
                            }
                        }
                        Text(s.kind == .photos ? "Only copies are removed, Photos keeps the originals" : "Older downloads are deleted, favourites stay")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Section(s.kind == .photos ? "About" : "Licence") {
                        Text(s.kind.terms).font(.callout)
                    }
                }
                .formStyle(.grouped)
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([s.url]) }
                        .disabled(!FileManager.default.fileExists(atPath: s.url.path))
                    if s.on { Button(s.kind == .photos ? "Update Now" : "Fetch Now") { save(); m.refreshSource(id) }.disabled(m.isFetching(s)) }
                    Spacer()
                    Button("Done") { save(); dismiss() }.keyboardShortcut(.defaultAction)
                }
                .padding(16)
            }
            .frame(width: 520)
            .navigationTitle(s.name)
            .onAppear { name = s.name; query = s.query }
        }
    }

    private func save() {
        let n = name.trimmingCharacters(in: .whitespaces), q = query.trimmingCharacters(in: .whitespaces)
        m.changeSource(id) { s in
            if s.kind == .custom, !n.isEmpty { s.name = n }
            s.query = q
        }
    }
}

// Choosing a Photos album to add as a source. Asks for access to Photos the first time.
struct AlbumPicker: View {
    @ObservedObject var m: GalleryModel
    @Environment(\.dismiss) private var dismiss
    @State private var albums: [PhotosSource.Album]?
    @State private var refused = false
    @State private var picked: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add a Photos Album").font(.headline)
            Text("Photos are copied and kept matched, on this Mac")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Group {
                if refused {
                    ContentUnavailableView {
                        Label("No Access to Photos", systemImage: "lock")
                    } description: {
                        Text(PhotosSource.notAllowed)
                    } actions: {
                        Button("Open Privacy Settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")!)
                        }
                    }
                } else if let albums {
                    let have = Set(m.sources.filter { $0.kind == .photos }.map(\.query))
                    List(selection: $picked) {
                        let mine = albums.filter { !$0.smart }, made = albums.filter(\.smart)
                        if !mine.isEmpty { Section("Albums") { ForEach(mine) { row($0, added: have.contains($0.id)) } } }
                        if !made.isEmpty { Section("Made by Photos") { ForEach(made) { row($0, added: have.contains($0.id)) } } }
                    }
                    .listStyle(.inset)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: 320)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Add Album") {
                    if let a = albums?.first(where: { $0.id == picked }) { m.addAlbum(a) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(picked == nil || m.sources.contains { $0.kind == .photos && $0.query == picked })
            }
        }
        .padding(20)
        .frame(width: 460)
        .task {
            guard await PhotosSource.allowed() else { refused = true; return }
            albums = await Task.detached(priority: .userInitiated) { PhotosSource.albums() }.value
        }
    }

    private func row(_ a: PhotosSource.Album, added: Bool) -> some View {
        HStack {
            Label(a.title, systemImage: a.smart ? "gearshape" : "rectangle.stack")
            Spacer()
            Text(added ? "Added" : "\(a.count)").foregroundStyle(.secondary).monospacedDigit()
        }
        .tag(a.id)
        .selectionDisabled(added)
    }
}
