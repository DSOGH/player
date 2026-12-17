import SwiftUI

enum Route: Hashable {
    case album(Album)
    case artist(Artist)
    case playlist(Playlist)
    case songs
    case liked
    case albums
    case artists
    case playlists
    case genres
    case genre(String)
    case history
    case userPlaylist(String)
    case friends
    case chat(String)
    case replay
    case downloads
    case shared(PlaylistWire)
    /// "me" or a friend's id
    case profile(String)
    /// a friend's profile opened from their chat (Message goes back to it)
    case profileFromChat(String)
    case feed
}

extension View {
    func libraryDestinations() -> some View {
        navigationDestination(for: Route.self) { r in
            Group {
            switch r {
            case .album(let a): AlbumDetailView(album: a)
            case .artist(let a): ArtistDetailView(artist: a)
            case .playlist(let p): PlaylistDetailView(playlist: p)
            case .songs: SongsView(title: "Songs", source: .all)
            case .liked: LikedSongsView()
            case .history: SongsView(title: "History", source: .history)
            case .genre(let g): SongsView(title: g, source: .genre(g))
            case .albums: AlbumsView()
            case .artists: ArtistsView()
            case .playlists: PlaylistsView()
            case .genres: GenresView()
            case .userPlaylist(let id): UserPlaylistView(id: id)
            case .friends: FriendsView()
            case .profile(let who): ProfilePageView(who: who)
            case .profileFromChat(let who): ProfilePageView(who: who, fromChat: true)
            case .feed: PostsFeedView()
            case .chat(let id): ChatView(friendId: id)
            case .replay: ReplayView()
            case .downloads: DownloadsView()
            case .shared(let w): SharedPlaylistView(wire: w)
            }
            }
            .miniBar()
        }
    }
}

struct HomeView: View {
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var app: AppModel

    private var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        if h < 5 { return "Late night" }
        if h < 12 { return "Good morning" }
        if h < 18 { return "Good afternoon" }
        return "Good evening"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if let s = library.syncText ?? app.status {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(s).font(.subheadline).foregroundStyle(Theme.text2)
                    }
                    .padding(.horizontal)
                }
                if let e = library.syncError ?? app.errorText {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(e).font(.subheadline).foregroundStyle(.orange)
                        Button("Try again") { Task { await app.refresh() } }.font(.subheadline.bold())
                    }
                    .padding(.horizontal)
                }
                OfflineBanner()
                    .padding(.horizontal)
                QuickGrid()
                    .padding(.horizontal)
                DJCard()
                    .padding(.horizontal)
                ReplayBanner()
                    .padding(.horizontal)
                FriendsListeningShelf()

                if !library.recentAlbums.isEmpty {
                    AlbumShelf(title: "Jump back in", albums: library.recentAlbums)
                }
                if !library.onRepeat.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeader(title: "On repeat")
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 14) {
                                ForEach(library.onRepeat) { t in
                                    Button { player.play(library.onRepeat, start: library.onRepeat.firstIndex(of: t) ?? 0, from: "On repeat") } label: {
                                        VStack(alignment: .leading, spacing: 5) {
                                            ArtworkView(thumb: t.thumb, size: 300, corner: 12).frame(width: 140, height: 140)
                                                .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                                            Text(t.title).font(.subheadline.weight(.medium)).lineLimit(1).frame(width: 140, alignment: .leading)
                                            Text(t.artist).font(.caption).foregroundStyle(Theme.text2).lineLimit(1).frame(width: 140, alignment: .leading)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu { TrackMenu(track: t) }
                                }
                            }
                            .padding(.horizontal)
                        }
                    }
                }
                let forgotten = library.forgottenFavorites
                if forgotten.count >= 3 {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline) {
                            SectionHeader(title: "Forgotten favorites")
                            Spacer()
                            Button { player.playDJSet(forgotten, from: "Forgotten favorites") } label: {
                                Label("Mix them", systemImage: "dial.medium.fill").font(.footnote.weight(.semibold))
                            }
                            .padding(.trailing)
                        }
                        Text("You had these on repeat a while ago").font(.subheadline).foregroundStyle(Theme.text2).padding(.horizontal)
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 14) {
                                ForEach(Array(forgotten.enumerated()), id: \.element.id) { i, t in
                                    Button { player.play(forgotten, start: i, from: "Forgotten favorites") } label: {
                                        VStack(alignment: .leading, spacing: 5) {
                                            ArtworkView(thumb: t.thumb, size: 300, corner: 12).frame(width: 140, height: 140)
                                                .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                                            Text(t.title).font(.subheadline.weight(.medium)).lineLimit(1).frame(width: 140, alignment: .leading)
                                            Text(t.artist).font(.caption).foregroundStyle(Theme.text2).lineLimit(1).frame(width: 140, alignment: .leading)
                                        }
                                    }
                                    .buttonStyle(PressableStyle())
                                    .contextMenu { TrackMenu(track: t) }
                                }
                            }
                            .padding(.horizontal)
                        }
                    }
                }
                if !library.recentlyAdded.isEmpty {
                    AlbumShelf(title: "Recently added", albums: library.recentlyAdded)
                }
                if !library.genres.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeader(title: "DJ mixes")
                        Text("A DJ set from each genre, ordered by tempo and key.")
                            .font(.subheadline).foregroundStyle(Theme.text2).padding(.horizontal)
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 12) {
                                ForEach(Array(library.genres.prefix(12).enumerated()), id: \.element.id) { i, g in
                                    Button { player.playDJSet(library.tracks(inGenre: g.name), from: "\(g.name) mix") } label: {
                                        GenreTile(name: g.name, index: i)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal)
                        }
                    }
                }
                if !library.userPlaylists.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeader(title: "Your playlists")
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 14) {
                                ForEach(library.userPlaylists) { p in
                                    NavigationLink(value: Route.userPlaylist(p.id)) {
                                        VStack(alignment: .leading, spacing: 5) {
                                            PlaylistCover(playlist: p, size: 140)
                                            Text(p.name).font(.subheadline.weight(.medium)).lineLimit(1).frame(width: 140, alignment: .leading)
                                            Text("\(p.trackIds.count) songs").font(.caption).foregroundStyle(Theme.text2)
                                        }
                                    }
                                    .buttonStyle(PressableStyle())
                                }
                            }
                            .padding(.horizontal)
                        }
                    }
                }
                PublicPlaylistsShelf()
                if library.isEmpty, library.syncText == nil {
                    Text("Your library is empty. Pull down to refresh.").foregroundStyle(Theme.text2).padding(.horizontal)
                }
            }
            .padding(.vertical)
        }
        .refreshable { await app.refresh() }
        .background(Theme.bg)
        .navigationTitle(greeting)
        .toolbar {
            // both on the left: the top-right corner can be under the clock on some screens
            ToolbarItemGroup(placement: .navigationBarLeading) {
                ProfileButton()
                Button { app.showSettings = true } label: {
                    Image(systemName: "gearshape.fill").frame(width: 36, height: 36).contentShape(Rectangle())
                }
            }
        }
        .libraryDestinations()
    }
}

struct GenreTile: View {
    let name: String
    let index: Int
    private static let palette: [(Color, Color)] = [
        (.pink, .purple), (.orange, .red), (.teal, .blue), (.indigo, .purple), (.green, .teal),
        (.yellow, .orange), (.red, .pink), (.blue, .cyan), (.purple, .pink), (.mint, .green),
    ]
    var body: some View {
        let c = Self.palette[index % Self.palette.count]
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [c.0, c.1], startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: "dial.medium.fill").font(.system(size: 54)).foregroundStyle(.white.opacity(0.18))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(10)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.headline).lineLimit(2)
                Text("DJ mix").font(.caption.weight(.semibold)).opacity(0.85)
            }
            .foregroundStyle(.white)
            .padding(12)
        }
        .frame(width: 150, height: 150)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct AlbumShelf: View {
    let title: String
    let albums: [Album]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: title)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(albums) { a in
                        NavigationLink(value: Route.album(a)) { AlbumCard(album: a).frame(width: 150) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
            }
        }
    }
}

/// The big "start the DJ" card
struct DJCard: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var settings: Settings
    @State private var spin = false
    @State private var starting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("DJ").font(.system(size: 44, weight: .black))
                    Text("Your library, mixed live. Beat-matched blends, filter fades and echo-outs, picked for every pair of songs.")
                        .font(.subheadline).foregroundStyle(.white.opacity(0.85))
                }
                Spacer()
                Image(systemName: "record.circle")
                    .font(.system(size: 64, weight: .light))
                    .rotationEffect(.degrees(spin ? 360 : 0))
                    .animation(player.isPlaying ? .linear(duration: 1.8).repeatForever(autoreverses: false) : .default, value: spin)
                    .onAppear { spin = player.isPlaying }
                    .onChange(of: player.isPlaying) { p in spin = p }
            }
            if let d = player.djOrdering {
                HStack(spacing: 8) { ProgressView().tint(.white); Text(d).font(.caption) }
            }
            HStack(spacing: 10) {
                Button {
                    starting = true
                } label: {
                    Label("Start the DJ", systemImage: "play.fill")
                        .font(.headline)
                        .padding(.horizontal, 18).padding(.vertical, 11)
                        .background(.white, in: Capsule())
                        .foregroundStyle(.black)
                }
                Menu {
                    Picker("Style", selection: $settings.djStyle) {
                        ForEach(DJStyle.allCases) { s in Text(s.title).tag(s) }
                    }
                    Picker("Voice", selection: $settings.voice) {
                        ForEach(VoiceMode.allCases) { v in Text(v.title).tag(v) }
                    }
                } label: {
                    Label("\(settings.djStyle.title)\(settings.voice == .off ? "" : " · Voice on")", systemImage: "slider.horizontal.3")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14).padding(.vertical, 11)
                        .glassSurface(Capsule(), tint: .white, interactive: true)
                        .foregroundStyle(.white)
                }
            }
        }
        .padding(18)
        .foregroundStyle(.white)
        .background {
            ZStack {
                LinearGradient(colors: [Theme.accent, Theme.accent2], startPoint: .topLeading, endPoint: .bottomTrailing)
                // a soft light that drifts across while music plays
                TimelineView(.animation(minimumInterval: 1 / 20, paused: !player.isPlaying)) { ctx in
                    let t = ctx.date.timeIntervalSinceReferenceDate
                    RadialGradient(colors: [.white.opacity(0.28), .clear], center: UnitPoint(x: 0.5 + 0.45 * cos(t / 4), y: 0.3 + 0.35 * sin(t / 5)),
                                   startRadius: 4, endRadius: 220)
                }
                LinearGradient(colors: [.white.opacity(0.14), .clear], startPoint: .top, endPoint: .center)
            }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(.white.opacity(0.18), lineWidth: 0.8))
        .shadow(color: Theme.accent.opacity(0.4), radius: 24, y: 10)
        .sheet(isPresented: $starting) { DJStartView().presentationDetents([.large]) }
    }
}


/// Spotify-style shortcuts at the top of Home: Liked Songs and your playlists
struct QuickGrid: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    @EnvironmentObject var library: LibraryStore

    private struct Item: Identifiable {
        let id: String
        let title: String
        let route: Route
        let art: AnyView
    }

    private var items: [Item] {
        var out = [Item(id: "liked", title: "Liked Songs", route: .liked,
                        art: AnyView(TileArt(icon: "heart.fill", colors: [Color(hex: "#5b2bf0"), Color(hex: "#9ec0ff")])))]
        for p in library.userPlaylists.prefix(5) {
            out.append(Item(id: p.id, title: p.name, route: .userPlaylist(p.id), art: AnyView(
                PlaylistCover(playlist: p, size: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 48 * 0.22, style: .continuous)))))
        }
        if out.count < 6, !DownloadStore.shared.done.isEmpty {
            out.append(Item(id: "downloads", title: "Downloads", route: .downloads,
                            art: AnyView(TileArt(icon: "arrow.down", colors: [Theme.green, Color(hex: "#0b6b45")]))))
        }
        if out.count % 2 == 1 {
            out.append(Item(id: "history", title: "Recently played", route: .history,
                            art: AnyView(TileArt(icon: "clock.arrow.circlepath", colors: [Color(hex: "#ff8a3d"), Color(hex: "#e0245e")]))))
        }
        return out
    }

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            ForEach(items) { it in
                NavigationLink(value: it.route) {
                    HStack(spacing: 10) {
                        it.art
                        Text(it.title).font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
                            .minimumScaleFactor(0.85)
                        Spacer(minLength: 0)
                    }
                    .padding(6)
                    .frame(height: 60)
                    .glassSurface(RoundedRectangle(cornerRadius: 16, style: .continuous), interactive: true)
                    .foregroundStyle(.white)
                }
                .buttonStyle(PressableStyle(scale: 0.96))
            }
        }
    }
}


/// Friends listening right now, at a glance (tap one to open your chat)
struct FriendsListeningShelf: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    @EnvironmentObject var friends: FriendsService
    @EnvironmentObject var app: AppModel

    private var listening: [Friend] {
        let now = Date().timeIntervalSince1970 * 1000
        return friends.list
            .filter { f in f.np != nil && (f.npAt.map { now - $0 < 15 * 60 * 1000 } ?? false) }
            .sorted { ($0.npAt ?? 0) > ($1.npAt ?? 0) }
    }

    var body: some View {
        if !listening.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    SectionHeader(title: "Friends listening")
                    if friends.live { LiveBars(color: Theme.green).padding(.bottom, 2) }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(listening) { f in
                            Button { app.open(.chat(f.id)) } label: {
                                HStack(spacing: 10) {
                                    FriendAvatar(friend: f, size: 40)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(f.shownName).font(.subheadline.weight(.semibold)).lineLimit(1)
                                        ListeningLine(title: f.np?.title ?? "", artist: f.np?.artist ?? "", at: f.npAt ?? 0)
                                    }
                                    .frame(maxWidth: 190, alignment: .leading)
                                }
                                .padding(10)
                                .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .foregroundStyle(.white)
                            }
                            .buttonStyle(PressableStyle())
                            .transition(.scale(scale: 0.9).combined(with: .opacity))
                        }
                    }
                    .padding(.horizontal)
                    .animation(.spring(response: 0.4, dampingFraction: 0.8), value: listening.map(\.id))
                }
            }
        }
    }
}
