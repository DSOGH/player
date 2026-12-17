import SwiftUI

/// What you opened from Search (songs, albums, artists, playlists) and what you searched for, per profile
@MainActor
final class RecentSearches: ObservableObject {
    static let shared = RecentSearches()

    enum Kind: String, Codable, CaseIterable, Identifiable {
        case song, album, artist, playlist, query
        var id: String { rawValue }
        var title: String {
            switch self {
            case .song: return "Songs"
            case .album: return "Albums"
            case .artist: return "Artists"
            case .playlist: return "Playlists"
            case .query: return "Searches"
            }
        }
    }

    struct Item: Codable, Identifiable, Hashable {
        var kind: Kind
        var ref: String          // track / album / artist / playlist id, or the words searched
        var at: Double
        var id: String { kind.rawValue + ":" + ref }
    }

    @Published private(set) var items: [Item] = []
    private var loadedFor: String?

    private var key: String { "recentSearches-\(AppModel.shared.library.profileId ?? "default")" }

    /// (re)reads the list when the profile changed
    func refresh() {
        guard loadedFor != key else { return }
        loadedFor = key
        items = (UserDefaults.standard.data(forKey: key)).flatMap { try? JSONDecoder().decode([Item].self, from: $0) } ?? []
    }

    func add(_ kind: Kind, _ ref: String) {
        refresh()
        let r = kind == .query ? ref.trimmingCharacters(in: .whitespacesAndNewlines) : ref
        guard !r.isEmpty, Settings.shared.rememberSearches else { return }
        items.removeAll { $0.kind == kind && $0.ref.caseInsensitiveCompare(r) == .orderedSame }
        items.insert(Item(kind: kind, ref: r, at: Date().timeIntervalSince1970), at: 0)
        if items.count > 40 { items.removeLast(items.count - 40) }
        save()
    }

    func remove(_ item: Item) {
        items.removeAll { $0.id == item.id }
        save()
    }

    /// everything, or only one kind (just the songs, just the albums…)
    func clear(_ kind: Kind? = nil) {
        if let kind { items.removeAll { $0.kind == kind } } else { items = [] }
        save()
    }

    private func save() {
        if let d = try? JSONEncoder().encode(items) { UserDefaults.standard.set(d, forKey: key) }
    }
}

/// The "Recent" part of Search: filter chips, the list, swipe to remove one, Clear
struct RecentSearchesSection: View {
    @ObservedObject var recents = RecentSearches.shared
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var player: PlayerController
    @Binding var query: String
    @State private var filter: RecentSearches.Kind?
    @State private var confirmClear = false

    private var shown: [RecentSearches.Item] {
        recents.items.filter { filter == nil || $0.kind == filter }.filter(resolves)
    }

    private var kindsPresent: [RecentSearches.Kind] {
        RecentSearches.Kind.allCases.filter { k in recents.items.contains { $0.kind == k } }
    }

    var body: some View {
        if !recents.items.isEmpty {
            Section {
                if kindsPresent.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            chip("All", nil)
                            ForEach(kindsPresent) { chip($0.title, $0) }
                        }
                        .padding(.vertical, 2)
                    }
                    .listRowBackground(Theme.bg)
                    .listRowSeparator(.hidden)
                }
                ForEach(shown) { item in
                    row(item)
                        .listRowBackground(Theme.bg)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) { withAnimation { recents.remove(item) } } label: {
                                Label("Remove", systemImage: "xmark")
                            }
                        }
                }
            } header: {
                HStack {
                    Text("Recent")
                    Spacer()
                    Button(filter == nil ? "Clear all" : "Clear \(filter!.title.lowercased())") { confirmClear = true }
                        .font(.subheadline.weight(.semibold))
                        .textCase(nil)
                }
            }
            .confirmationDialog(filter == nil ? "Clear all recent searches?" : "Clear recent \(filter!.title.lowercased())?",
                                isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Clear", role: .destructive) {
                    withAnimation {
                        recents.clear(filter)
                        filter = nil
                    }
                }
            }
        }
    }

    private func chip(_ title: String, _ k: RecentSearches.Kind?) -> some View {
        Button { withAnimation(.snappy) { filter = k } } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(filter == k ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.card2), in: Capsule())
                .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
    }

    private func resolves(_ i: RecentSearches.Item) -> Bool {
        switch i.kind {
        case .song: return library.trackById[i.ref] != nil
        case .album: return library.albumById[i.ref] != nil
        case .artist: return library.artistById[i.ref] != nil
        case .playlist: return library.userPlaylist(i.ref) != nil
        case .query: return true
        }
    }

    @ViewBuilder
    private func row(_ i: RecentSearches.Item) -> some View {
        HStack(spacing: 0) {
            Group {
                switch i.kind {
                case .song:
                    if let t = library.trackById[i.ref] {
                        Button {
                            recents.add(.song, t.id)
                            player.play([t], from: "Search")
                        } label: { TrackRow(track: t) }
                        .buttonStyle(.plain)
                    }
                case .album:
                    if let a = library.albumById[i.ref] {
                        NavigationLink(value: Route.album(a)) {
                            label(ArtworkView(thumb: a.thumb, size: 120, corner: 5), a.title, "Album · \(a.artist)")
                        }
                    }
                case .artist:
                    if let a = library.artistById[i.ref] {
                        NavigationLink(value: Route.artist(a)) {
                            label(ArtworkView(thumb: a.thumb, size: 120, corner: 22), a.title, "Artist")
                        }
                    }
                case .playlist:
                    if let p = library.userPlaylist(i.ref) {
                        NavigationLink(value: Route.userPlaylist(p.id)) {
                            label(PlaylistCover(playlist: p, size: 44), p.name, "Playlist · \(p.trackIds.count) songs")
                        }
                    }
                case .query:
                    Button { query = i.ref } label: {
                        label(Image(systemName: "magnifyingglass").font(.headline).foregroundStyle(Theme.text2)
                                .frame(width: 44, height: 44).background(Theme.card, in: RoundedRectangle(cornerRadius: 8)),
                              i.ref, nil)
                    }
                    .buttonStyle(.plain)
                }
            }
            Button { withAnimation { recents.remove(i) } } label: {
                Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(Theme.text3).padding(10)
            }
            .buttonStyle(.borderless)
        }
    }

    private func label<A: View>(_ art: A, _ title: String, _ sub: String?) -> some View {
        HStack(spacing: 12) {
            art.frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1)
                if let sub { Text(sub).font(.caption).foregroundStyle(Theme.text2).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}
