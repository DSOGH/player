import SwiftUI

/// "Your Library", Spotify-style: Liked Songs pinned on top, your playlists, the server's playlists,
/// artists and albums, with filter chips.
struct LibraryView: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var profiles: ProfileStore
    @ObservedObject private var downloads = DownloadStore.shared
    @State private var filter: Filter?
    @State private var sort: Sort = .recent
    @State private var newPlaylist = false
    @State private var newName = ""

    enum Filter: String, CaseIterable { case playlists = "Playlists", artists = "Artists", albums = "Albums" }
    enum Sort: String, CaseIterable { case recent = "Recents", alpha = "Alphabetical" }

    var body: some View {
        List {
            chips
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            OfflineBanner()
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            if filter == nil || filter == .playlists {
                NavigationLink(value: Route.liked) {
                    row(title: "Liked Songs", sub: "Playlist · \(library.user.likes.count) songs", pinned: true) {
                        LikedArt(size: 58)
                    }
                }
                .listRowBackground(Color.clear)
                NavigationLink(value: Route.downloads) {
                    row(title: "Downloads", sub: "\(downloads.done.count) songs on this phone", pinned: true) {
                        DownloadsArt(size: 58)
                    }
                }
                .listRowBackground(Color.clear)
                ForEach(sortedUser) { p in
                    NavigationLink(value: Route.userPlaylist(p.id)) {
                        row(title: p.name, sub: "Playlist · \(profiles.active?.name ?? "You")") {
                            PlaylistMosaic(tracks: library.tracks(in: p), size: 58)
                        }
                    }
                    .listRowBackground(Color.clear)
                }
            }
            if filter == .artists {
                ForEach(library.artists) { a in
                    NavigationLink(value: Route.artist(a)) {
                        row(title: a.title, sub: "Artist") {
                            ArtworkView(thumb: a.thumb, size: 160, corner: 29).frame(width: 58, height: 58)
                        }
                    }
                    .listRowBackground(Color.clear)
                }
            }
            if filter == .albums {
                ForEach(sort == .recent ? library.albums.sorted { $0.addedAt > $1.addedAt } : library.albums) { a in
                    NavigationLink(value: Route.album(a)) {
                        row(title: a.title, sub: "Album · \(a.artist)") {
                            ArtworkView(thumb: a.thumb, size: 160, corner: 6).frame(width: 58, height: 58)
                        }
                    }
                    .listRowBackground(Color.clear)
                }
            }
            if filter == nil {
                Section {
                    shortcut("Songs", "music.note", .songs)
                    shortcut("Genres", "guitars", .genres)
                    shortcut("History", "clock.arrow.circlepath", .history)
                    shortcut("Friends", "person.2.fill", .friends)
                }
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("Your Library")
        .refreshable { await app.refresh() }
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) { ProfileButton() }
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Picker("Sort", selection: $sort) { ForEach(Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                } label: { Image(systemName: "arrow.up.arrow.down") }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { newName = ""; newPlaylist = true } label: { Image(systemName: "plus") }
            }
        }
        .alert("Give your playlist a name", isPresented: $newPlaylist) {
            TextField("My playlist", text: $newName)
            Button("Create") { library.createPlaylist(newName) }
            Button("Cancel", role: .cancel) {}
        }
        .libraryDestinations()
    }

    private var sortedUser: [UserPlaylist] {
        sort == .recent ? library.userPlaylists : library.userPlaylists.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }


    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if filter != nil {
                    Button { withAnimation { filter = nil } } label: {
                        Image(systemName: "xmark").font(.caption.bold()).frame(width: 32, height: 32).background(Theme.card2, in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                ForEach(Filter.allCases, id: \.self) { f in
                    if filter == nil || filter == f {
                        Button { withAnimation { filter = filter == f ? nil : f } } label: {
                            Text(f.rawValue).font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14).padding(.vertical, 7)
                                .background(filter == f ? Theme.accent : Theme.card2, in: Capsule())
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func row<Art: View>(title: String, sub: String, pinned: Bool = false, @ViewBuilder art: () -> Art) -> some View {
        HStack(spacing: 12) {
            art()
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.medium)).lineLimit(1)
                HStack(spacing: 4) {
                    if pinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(Theme.accent).rotationEffect(.degrees(45)) }
                    Text(sub).font(.caption).foregroundStyle(Theme.text2).lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func shortcut(_ title: String, _ icon: String, _ r: Route) -> some View {
        NavigationLink(value: r) {
            Label { Text(title) } icon: { Image(systemName: icon).foregroundStyle(Theme.accent) }
        }
    }
}

/// The Downloads cover: green with an arrow
struct DownloadsArt: View {
    let size: CGFloat
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.1, style: .continuous)
            .fill(LinearGradient(colors: [Theme.green, Color(hex: "#0d5c3a")], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(Image(systemName: "arrow.down.circle.fill").font(.system(size: size * 0.42)).foregroundStyle(.white))
            .frame(width: size, height: size)
    }
}

/// The Liked Songs cover: a purple-blue gradient with a heart
struct LikedArt: View {
    var size: CGFloat
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.1, style: .continuous)
            .fill(LinearGradient(colors: [Color(hex: "#4a1fd8"), Color(hex: "#8fb4f0")], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(Image(systemName: "heart.fill").font(.system(size: size * 0.38)).foregroundStyle(.white))
            .frame(width: size, height: size)
    }
}

/// A playlist cover made from its first four albums
struct PlaylistMosaic: View {
    let tracks: [Track]
    var size: CGFloat

    var body: some View {
        let thumbs = Array(NSOrderedSet(array: tracks.compactMap(\.thumb)).array.compactMap { $0 as? String }.prefix(4))
        Group {
            if thumbs.count >= 4 {
                VStack(spacing: 0) {
                    HStack(spacing: 0) { cell(thumbs[0]); cell(thumbs[1]) }
                    HStack(spacing: 0) { cell(thumbs[2]); cell(thumbs[3]) }
                }
            } else if let t = thumbs.first {
                ArtworkView(thumb: t, size: Int(size * 2), corner: 0)
            } else {
                Rectangle().fill(Theme.card2).overlay(Image(systemName: "music.note.list").font(.system(size: size * 0.35)).foregroundStyle(Theme.text3))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.08, style: .continuous))
    }

    private func cell(_ t: String) -> some View {
        ArtworkView(thumb: t, size: Int(size), corner: 0).frame(width: size / 2, height: size / 2)
    }
}

struct AlbumsView: View {
    @EnvironmentObject var library: LibraryStore
    enum Sort: String, CaseIterable { case title = "Title", artist = "Artist", added = "Recently added", year = "Year" }
    @State private var sort: Sort = .title
    @State private var query = ""

    private var albums: [Album] {
        var list = library.albums
        if !query.isEmpty { list = list.filter { $0.title.localizedCaseInsensitiveContains(query) || $0.artist.localizedCaseInsensitiveContains(query) } }
        switch sort {
        case .title: return list
        case .artist: return list.sorted { ($0.artist.lowercased(), $0.year) < ($1.artist.lowercased(), $1.year) }
        case .added: return list.sorted { $0.addedAt > $1.addedAt }
        case .year: return list.sorted { $0.year > $1.year }
        }
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 18) {
                ForEach(albums) { a in
                    NavigationLink(value: Route.album(a)) { AlbumCard(album: a) }.buttonStyle(.plain)
                }
            }
            .padding()
        }
        .background(Theme.bg)
        .navigationTitle("Albums")
        .searchable(text: $query, prompt: "Filter albums")
        .toolbar {
            Menu {
                Picker("Sort", selection: $sort) { ForEach(Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            } label: { Image(systemName: "arrow.up.arrow.down") }
        }
    }
}

struct AlbumDetailView: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    let album: Album
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var player: PlayerController
    @State private var tint: Color = Theme.card

    var body: some View {
        let tracks = library.tracks(in: album)
        List {
            VStack(spacing: 12) {
                ArtworkView(thumb: album.thumb, size: 600, corner: 12)
                    .frame(width: 250)
                    .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
                Text(album.title).font(.title2.bold()).multilineTextAlignment(.center)
                if let artist = library.artistById[album.artistKey] {
                    NavigationLink(value: Route.artist(artist)) {
                        Text(album.artist).font(.title3).foregroundStyle(Theme.accent)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(album.artist).font(.title3).foregroundStyle(Theme.accent)
                }
                Text([album.genre.split(separator: ";").first.map(String.init), album.year > 0 ? "\(album.year)" : nil]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(Theme.text2)
                HStack(spacing: 10) {
                    PillButton(title: "Play", icon: "play.fill", filled: true) { player.play(tracks, from: album.title) }
                    PillButton(title: "Shuffle", icon: "shuffle") { player.play(tracks, from: album.title, shuffle: true) }
                    PillButton(title: "DJ Set", icon: "dial.medium.fill") { player.playDJSet(tracks, from: "\(album.title) · DJ set") }
                }
                DownloadToggle(listId: "album:\(album.id)", title: album.title, thumb: album.thumb, tracks: tracks)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                Button { player.play(tracks, start: i, from: album.title) } label: {
                    TrackRow(track: t, number: t.index > 0 ? t.index : i + 1)
                }
                .buttonStyle(.plain)
                .trackSwipes(t)
                .listRowBackground(Color.clear)
            }
            if !tracks.isEmpty {
                Text("\(tracks.count) songs, \(Int(tracks.reduce(0) { $0 + $1.duration } / 60)) minutes")
                    .font(.footnote).foregroundStyle(Theme.text3)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(LinearGradient(colors: [tint.opacity(0.55), Theme.bg], startPoint: .top, endPoint: .center).ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .task(id: album.id) {
            guard let thumb = album.thumb, let ep = AppModel.shared.endpoint,
                  let img = await ImageCache.shared.image(thumb, size: 600, ep: ep) else { return }
            withAnimation { tint = ArtworkTint.color(of: img) }
        }
    }
}

struct ArtistsView: View {
    @EnvironmentObject var library: LibraryStore
    @State private var query = ""

    var body: some View {
        let list = query.isEmpty ? library.artists : library.artists.filter { $0.title.localizedCaseInsensitiveContains(query) }
        List(list) { a in
            NavigationLink(value: Route.artist(a)) {
                HStack(spacing: 12) {
                    ArtworkView(thumb: a.thumb, size: 120, corner: 26).frame(width: 52, height: 52)
                    Text(a.title).font(.body)
                }
            }
            .listRowBackground(Theme.bg)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("Artists")
        .searchable(text: $query, prompt: "Filter artists")
    }
}

struct ArtistDetailView: View {
    let artist: Artist
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var player: PlayerController

    var body: some View {
        let albums = library.albums(by: artist)
        let songs = library.tracks(by: artist)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(spacing: 12) {
                    ArtworkView(thumb: artist.thumb, size: 500, corner: 110).frame(width: 220)
                    Text(artist.title).font(.largeTitle.bold()).multilineTextAlignment(.center)
                    HStack(spacing: 10) {
                        PillButton(title: "Play", icon: "play.fill", filled: true) { player.play(songs, from: artist.title) }
                        PillButton(title: "Shuffle", icon: "shuffle") { player.play(songs, from: artist.title, shuffle: true) }
                        PillButton(title: "DJ Set", icon: "dial.medium.fill") { player.playDJSet(songs, from: "\(artist.title) · DJ set") }
                    }
                    .padding(.horizontal)
                }
                .frame(maxWidth: .infinity)

                if !albums.isEmpty {
                    SectionHeader(title: "Albums")
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 18) {
                        ForEach(albums) { a in
                            NavigationLink(value: Route.album(a)) { AlbumCard(album: a) }.buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                }
                if !songs.isEmpty {
                    SectionHeader(title: "Songs")
                    LazyVStack(spacing: 10) {
                        ForEach(Array(songs.prefix(50).enumerated()), id: \.element.id) { i, t in
                            Button { player.play(songs, start: i, from: artist.title) } label: { TrackRow(track: t) }
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                }
            }
            .padding(.vertical)
        }
        .background(Theme.bg)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct SongsView: View {
    enum Source: Hashable { case all, liked, history, genre(String) }
    let title: String
    let source: Source
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var player: PlayerController
    @State private var query = ""

    private var tracks: [Track] {
        var list: [Track]
        switch source {
        case .all: list = library.tracks.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .liked: list = library.likedTracks
        case .history: list = library.history.compactMap { library.trackById[$0] }
        case .genre(let g): list = library.tracks(inGenre: g)
        }
        if !query.isEmpty {
            list = list.filter { $0.title.localizedCaseInsensitiveContains(query) || $0.artist.localizedCaseInsensitiveContains(query) }
        }
        return list
    }

    var body: some View {
        let list = tracks
        List {
            HStack(spacing: 10) {
                PillButton(title: "Shuffle", icon: "shuffle", filled: true) { player.play(list, from: title, shuffle: true) }
                PillButton(title: "DJ Set", icon: "dial.medium.fill") { player.playDJSet(list, from: "\(title) · DJ set") }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            ForEach(Array(list.enumerated()), id: \.element.id) { i, t in
                Button { player.play(list, start: i, from: title) } label: { TrackRow(track: t) }
                    .buttonStyle(.plain)
                    .trackSwipes(t)
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle(title)
        .searchable(text: $query, prompt: "Filter songs")
    }
}

struct PlaylistsView: View {
    @EnvironmentObject var library: LibraryStore
    var body: some View {
        List(library.userPlaylists) { p in
            NavigationLink(value: Route.userPlaylist(p.id)) {
                HStack(spacing: 12) {
                    PlaylistMosaic(tracks: library.tracks(in: p), size: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.name)
                        Text("\(p.trackIds.count) songs").font(.caption).foregroundStyle(Theme.text2)
                    }
                }
            }
            .listRowBackground(Theme.bg)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("Playlists")
    }
}

struct PlaylistDetailView: View {
    let playlist: Playlist
    @EnvironmentObject var player: PlayerController
    @State private var tracks: [Track] = []
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        List {
            VStack(spacing: 12) {
                ArtworkView(thumb: playlist.thumb, size: 600, corner: 12).frame(width: 230)
                Text(playlist.title).font(.title2.bold())
                Text("\(playlist.count) songs").font(.caption).foregroundStyle(Theme.text2)
                HStack(spacing: 10) {
                    PillButton(title: "Play", icon: "play.fill", filled: true) { player.play(tracks, from: playlist.title) }
                    PillButton(title: "Shuffle", icon: "shuffle") { player.play(tracks, from: playlist.title, shuffle: true) }
                    PillButton(title: "DJ Set", icon: "dial.medium.fill") { player.playDJSet(tracks, from: "\(playlist.title) · DJ set") }
                }
                .disabled(tracks.isEmpty)
            }
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            if loading { ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear) }
            if let error { Text(error).foregroundStyle(.orange).listRowBackground(Color.clear) }
            ForEach(Array(tracks.enumerated()), id: \.offset) { i, t in
                Button { player.play(tracks, start: i, from: playlist.title) } label: { TrackRow(track: t) }
                    .buttonStyle(.plain)
                    .trackSwipes(t)
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard let ep = AppModel.shared.endpoint else { return }
            do { tracks = try await PlexAPI.playlistItems(ep, id: playlist.id) } catch { self.error = error.localizedDescription }
            loading = false
        }
    }
}

struct GenresView: View {
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var player: PlayerController
    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(Array(library.genres.enumerated()), id: \.element.id) { i, g in
                    NavigationLink(value: Route.genre(g.name)) {
                        GenreTile(name: g.name, index: i).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding()
        }
        .background(Theme.bg)
        .navigationTitle("Genres")
    }
}

struct SearchView: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var player: PlayerController
    @State private var query = ""
    @State private var results = LibraryStore.SearchResults()

    var body: some View {
        List {
            if query.isEmpty {
                Section {
                    ForEach(Array(library.genres.prefix(20).enumerated()), id: \.element.id) { i, g in
                        NavigationLink(value: Route.genre(g.name)) {
                            HStack {
                                Circle().fill(LinearGradient(colors: [Theme.accent, Theme.accent2], startPoint: .top, endPoint: .bottom)).frame(width: 10, height: 10)
                                Text(g.name)
                                Spacer()
                                Text("\(g.count)").foregroundStyle(Theme.text3).font(.caption)
                            }
                        }
                        .listRowBackground(Theme.bg)
                        .id(i)
                    }
                } header: { Text("Browse genres") }
            } else if results.isEmpty {
                Text("No results for “\(query)”").foregroundStyle(Theme.text2).listRowBackground(Theme.bg)
            } else {
                if !results.artists.isEmpty {
                    Section("Artists") {
                        ForEach(results.artists) { a in
                            NavigationLink(value: Route.artist(a)) {
                                HStack(spacing: 12) {
                                    ArtworkView(thumb: a.thumb, size: 120, corner: 22).frame(width: 44, height: 44)
                                    Text(a.title)
                                }
                            }
                            .listRowBackground(Theme.bg)
                        }
                    }
                }
                if !results.albums.isEmpty {
                    Section("Albums") {
                        ForEach(results.albums) { a in
                            NavigationLink(value: Route.album(a)) {
                                HStack(spacing: 12) {
                                    ArtworkView(thumb: a.thumb, size: 120, corner: 5).frame(width: 44, height: 44)
                                    VStack(alignment: .leading) {
                                        Text(a.title).lineLimit(1)
                                        Text(a.artist).font(.caption).foregroundStyle(Theme.text2)
                                    }
                                }
                            }
                            .listRowBackground(Theme.bg)
                        }
                    }
                }
                if !results.tracks.isEmpty {
                    Section("Songs") {
                        ForEach(Array(results.tracks.enumerated()), id: \.element.id) { i, t in
                            Button { player.play(results.tracks, start: i, from: "Search") } label: { TrackRow(track: t) }
                                .buttonStyle(.plain)
                                .trackSwipes(t)
                                .listRowBackground(Theme.bg)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("Search")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Artists, albums, songs")
        .autocorrectionDisabled()
        .onChange(of: query) { q in results = library.search(q) }
        .libraryDestinations()
    }
}


// MARK: - Liked Songs

struct LikedSongsView: View {
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var player: PlayerController
    @State private var query = ""

    var body: some View {
        let all = library.likedTracks
        let list = query.isEmpty ? all : all.filter { $0.title.localizedCaseInsensitiveContains(query) || $0.artist.localizedCaseInsensitiveContains(query) }
        List {
            VStack(alignment: .leading, spacing: 14) {
                LikedArt(size: 190).frame(maxWidth: .infinity).shadow(color: Color(hex: "#4a1fd8").opacity(0.6), radius: 30, y: 12)
                Text("Liked Songs").font(.system(size: 30, weight: .heavy))
                Text("\(all.count) songs").font(.subheadline).foregroundStyle(Theme.text2)
                HStack(spacing: 10) {
                    PillButton(title: "Play", icon: "play.fill", filled: true) { player.play(list, from: "Liked Songs") }
                    PillButton(title: "Shuffle", icon: "shuffle") { player.play(list, from: "Liked Songs", shuffle: true) }
                    PillButton(title: "DJ Set", icon: "dial.medium.fill") { player.playDJSet(list, from: "Liked Songs · DJ set") }
                }
                .disabled(list.isEmpty)
                DownloadToggle(listId: "liked:\(library.profileId ?? "default")", title: "Liked Songs", thumb: nil, tracks: all)
            }
            .padding(.vertical, 8)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            if all.isEmpty {
                Text("Songs you like will show up here. Tap ♥ on anything playing.").foregroundStyle(Theme.text2).listRowBackground(Color.clear)
            }
            ForEach(Array(list.enumerated()), id: \.element.id) { i, t in
                Button { player.play(list, start: i, from: "Liked Songs") } label: { TrackRow(track: t) }
                    .buttonStyle(.plain)
                    .trackSwipes(t, like: false)
                    .listRowBackground(Color.clear)
                    .swipeActions { Button("Unlike", role: .destructive) { library.toggleLike(t) } }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(LinearGradient(colors: [Color(hex: "#4a1fd8").opacity(0.55), Theme.bg], startPoint: .top, endPoint: .center).ignoresSafeArea())
        .searchable(text: $query, prompt: "Find in Liked Songs")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - your playlists

struct UserPlaylistView: View {
    let id: String
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var profiles: ProfileStore
    @Environment(\.dismiss) private var dismiss
    @State private var renaming = false
    @State private var name = ""
    @State private var adding = false
    @State private var confirmDelete = false

    var body: some View {
        if let p = library.userPlaylist(id) {
            let tracks = library.tracks(in: p)
            List {
                VStack(spacing: 12) {
                    PlaylistMosaic(tracks: tracks, size: 210).shadow(color: .black.opacity(0.5), radius: 24, y: 10)
                    Text(p.name).font(.title2.bold()).multilineTextAlignment(.center)
                    HStack(spacing: 6) {
                        if let a = profiles.active { ProfileAvatar(profile: a, size: 20) }
                        Text("\(profiles.active?.name ?? "You") · \(tracks.count) songs · \(Int(tracks.reduce(0) { $0 + $1.duration } / 60)) min")
                            .font(.caption).foregroundStyle(Theme.text2)
                    }
                    HStack(spacing: 10) {
                        PillButton(title: "Play", icon: "play.fill", filled: true) { player.play(tracks, from: p.name) }
                        PillButton(title: "Shuffle", icon: "shuffle") { player.play(tracks, from: p.name, shuffle: true) }
                        PillButton(title: "DJ Set", icon: "dial.medium.fill") { player.playDJSet(tracks, from: "\(p.name) · DJ set") }
                    }
                    .disabled(tracks.isEmpty)
                    DownloadToggle(listId: "user:\(p.id)", title: p.name, thumb: tracks.first?.thumb, tracks: tracks)
                    Button { adding = true } label: {
                        Label("Add songs", systemImage: "plus").font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16).padding(.vertical, 8).overlay(Capsule().stroke(.white.opacity(0.4)))
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                ForEach(Array(tracks.enumerated()), id: \.offset) { i, t in
                    Button { player.play(tracks, start: i, from: p.name) } label: { TrackRow(track: t) }
                        .buttonStyle(.plain)
                        .trackSwipes(t, like: false) {
                            let w = library.webId(t)
                            library.editPlaylist(id) { pl in
                                if let k = pl.trackIds.firstIndex(of: w) { pl.trackIds.remove(at: k) }
                            }
                        }
                        .listRowBackground(Color.clear)
                }
                .onDelete { idx in
                    let ids = idx.map { tracks[$0] }.map { library.webId($0) }
                    library.editPlaylist(id) { pl in pl.trackIds.removeAll { ids.contains($0) } }
                }
                .onMove { from, to in
                    library.editPlaylist(id) { pl in
                        // songs not in this library stay where they are, at the end
                        var known = tracks.map { library.webId($0) }
                        let other = pl.trackIds.filter { !known.contains($0) }
                        known.move(fromOffsets: from, toOffset: to)
                        pl.trackIds = known + other
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(LinearGradient(colors: [Theme.accent2.opacity(0.4), Theme.bg], startPoint: .top, endPoint: .center).ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button { name = p.name; renaming = true } label: { Label("Rename", systemImage: "pencil") }
                        Button { adding = true } label: { Label("Add songs", systemImage: "plus") }
                        EditButton()
                        Button(role: .destructive) { confirmDelete = true } label: { Label("Delete playlist", systemImage: "trash") }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
            .alert("Rename playlist", isPresented: $renaming) {
                TextField("Name", text: $name)
                Button("Save") { if !name.trimmingCharacters(in: .whitespaces).isEmpty { library.editPlaylist(id) { $0.name = name } } }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Delete “\(p.name)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { library.deletePlaylist(id); dismiss() }
            }
            .sheet(isPresented: $adding) { AddSongsSheet(playlistId: id) }
        } else {
            Text("This playlist was deleted.").foregroundStyle(Theme.text2).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.bg)
        }
    }
}

/// Search the library and add songs to one of your playlists
struct AddSongsSheet: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    let playlistId: String
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            let inList = Set(library.userPlaylist(playlistId)?.trackIds ?? [])
            let results = query.isEmpty ? Array(library.history.compactMap { library.trackById[$0] }.prefix(40)) : library.search(query).tracks
            List {
                if query.isEmpty, !results.isEmpty { Text("Recently played").font(.footnote).foregroundStyle(Theme.text2).listRowBackground(Color.clear) }
                ForEach(results) { t in
                    HStack {
                        TrackRow(track: t)
                        let has = inList.contains(library.webId(t))
                        Button { if !has { library.add([t], to: playlistId) } } label: {
                            Image(systemName: has ? "checkmark.circle.fill" : "plus.circle").font(.title2).foregroundStyle(has ? Theme.accent : .white)
                        }
                        .buttonStyle(.plain)
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search songs")
            .navigationTitle("Add songs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// "Add to playlist" from any song's menu
struct AddToPlaylistSheet: View {
    let tracks: [Track]
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var naming = false
    @State private var name = ""
    @State private var done: String?

    var body: some View {
        NavigationStack {
            List {
                Button { name = ""; naming = true } label: {
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 6).fill(Theme.card2).frame(width: 52, height: 52)
                            .overlay(Image(systemName: "plus").font(.title2))
                        Text("New playlist").font(.body.weight(.semibold)).foregroundStyle(.white)
                    }
                }
                .listRowBackground(Color.clear)
                ForEach(library.userPlaylists) { p in
                    Button {
                        let n = library.add(tracks, to: p.id)
                        done = n == 0 ? "Already in \(p.name)" : "Added to \(p.name)"
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { dismiss() }
                    } label: {
                        HStack(spacing: 12) {
                            PlaylistMosaic(tracks: library.tracks(in: p), size: 52)
                            VStack(alignment: .leading) {
                                Text(p.name).foregroundStyle(.white)
                                Text("\(p.trackIds.count) songs").font(.caption).foregroundStyle(Theme.text2)
                            }
                        }
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle(tracks.count == 1 ? "Add to playlist" : "Add \(tracks.count) songs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .overlay(alignment: .bottom) {
                if let done {
                    Text(done).font(.subheadline.weight(.semibold)).padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule()).padding(.bottom, 30)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(), value: done)
            .alert("Give your playlist a name", isPresented: $naming) {
                TextField("My playlist", text: $name)
                Button("Create") {
                    let p = library.createPlaylist(name, tracks: tracks)
                    done = "Added to \(p.name)"
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { dismiss() }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }
}
