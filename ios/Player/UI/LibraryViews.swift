import SwiftUI

struct LibraryView: View {
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var app: AppModel

    var body: some View {
        List {
            Section {
                row("Playlists", "music.note.list", .playlists)
                row("Artists", "music.mic", .artists)
                row("Albums", "square.stack", .albums)
                row("Songs", "music.note", .songs)
                row("Genres", "guitars", .genres)
                row("Loved", "heart", .liked)
                row("History", "clock.arrow.circlepath", .history)
            }
            .listRowBackground(Theme.bg)
            Section {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 18) {
                    ForEach(library.recentlyAdded.prefix(10)) { a in
                        NavigationLink(value: Route.album(a)) { AlbumCard(album: a) }.buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 6)
            } header: {
                Text("Recently added").font(.title3.bold()).foregroundStyle(.white).textCase(nil)
            }
            .listRowBackground(Theme.bg)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("Library")
        .refreshable { await app.refresh() }
        .libraryDestinations()
    }

    private func row(_ title: String, _ icon: String, _ r: Route) -> some View {
        NavigationLink(value: r) {
            Label {
                Text(title).font(.title3)
            } icon: {
                Image(systemName: icon).foregroundStyle(Theme.accent)
            }
            .padding(.vertical, 4)
        }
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
        List(library.playlists) { p in
            NavigationLink(value: Route.playlist(p)) {
                HStack(spacing: 12) {
                    ArtworkView(thumb: p.thumb, size: 160, corner: 6).frame(width: 56, height: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.title)
                        Text("\(p.count) songs\(p.smart ? " · Smart" : "")").font(.caption).foregroundStyle(Theme.text2)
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
                if !results.playlists.isEmpty {
                    Section("Playlists") {
                        ForEach(results.playlists) { p in
                            NavigationLink(value: Route.playlist(p)) { Text(p.title) }.listRowBackground(Theme.bg)
                        }
                    }
                }
                if !results.tracks.isEmpty {
                    Section("Songs") {
                        ForEach(Array(results.tracks.enumerated()), id: \.element.id) { i, t in
                            Button { player.play(results.tracks, start: i, from: "Search") } label: { TrackRow(track: t) }
                                .buttonStyle(.plain)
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
