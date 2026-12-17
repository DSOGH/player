import PhotosUI
import SwiftUI
import UIKit

// MARK: - covers you pick

/// Playlist covers: a sharp copy on this phone, and a small one (a couple of KB) that travels with the playlist
/// to your other devices and to friends.
enum PlaylistCovers {
    private static let cache = NSCache<NSString, UIImage>()

    private static func file(_ small: String) -> URL {
        FileManager.appSupport.appendingPathComponent("plcover-\(String(stableHash(small), radix: 36)).jpg")
    }

    static func image(_ small: String?) -> UIImage? {
        guard let small, !small.isEmpty else { return nil }
        let key = "\(small.count):\(small.suffix(32))" as NSString
        if let i = cache.object(forKey: key) { return i }
        var img = (try? Data(contentsOf: file(small))).flatMap(UIImage.init(data:))
        if img == nil { img = ProfilePhotos.decode(small) }
        if let img { cache.setObject(img, forKey: key) }
        return img
    }

    /// keep a picture as a cover; returns the small copy that travels
    static func save(_ img: UIImage) -> String? {
        let sharp = ProfilePhotos.square(img, side: 640)
        guard let small = ProfilePhotos.small(sharp) else { return nil }
        if let d = sharp.jpegData(compressionQuality: 0.85) { try? d.write(to: file(small), options: .atomic) }
        return small
    }

    static func remove(_ small: String?) {
        guard let small else { return }
        try? FileManager.default.removeItem(at: file(small))
        cache.removeAllObjects()
    }
}

/// a playlist's cover: the one you picked, or a mosaic of its albums
struct PlaylistCover: View {
    let playlist: UserPlaylist
    let size: CGFloat
    @EnvironmentObject var library: LibraryStore

    var body: some View {
        CoverOrMosaic(cover: playlist.cover, tracks: { library.tracks(in: playlist) }, size: size)
    }
}

struct CoverOrMosaic: View {
    let cover: String?
    let tracks: () -> [Track]
    let size: CGFloat

    var body: some View {
        if let img = PlaylistCovers.image(cover) {
            Image(uiImage: img).resizable().scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.08, style: .continuous))
        } else {
            PlaylistMosaic(tracks: tracks(), size: size)
        }
    }
}

// MARK: - playlists that travel

extension LibraryStore {
    /// A playlist ready to send. `limit` is the most characters its songs and cover may take
    /// (a relay message holds about 4 KB, so long playlists go with their first songs only).
    func wire(_ p: UserPlaylist, owner: String?, limit: Int? = nil) -> PlaylistWire {
        let rows: [[String]] = p.trackIds.map { w in
            if let t = track(webId: w) { return [w, t.title, t.artist] }
            return [w]
        }
        var w = PlaylistWire(i: p.id, n: p.name, o: owner, at: p.updated, c: p.cover, total: p.trackIds.count, z: nil, ids: nil)
        func pack(_ n: Int) -> String? {
            JSONTools.data(Array(rows.prefix(n))).flatMap(Codec.gzip)?.base64EncodedString()
        }
        var n = rows.count
        var z = pack(n)
        if let limit {
            if (z?.count ?? 0) + (w.c?.count ?? 0) > limit { w.c = nil }
            while n > 0, (z?.count ?? 0) > limit {
                n = n > 8 ? n * 4 / 5 : n - 1
                z = pack(n)
            }
        }
        w.z = z
        return w
    }

    /// [[id, title, artist], ...] of a playlist someone shared
    func rows(_ w: PlaylistWire) -> [[String]] {
        if let z = w.z, let g = Data(base64Encoded: z), let d = Codec.gunzip(g),
           let a = (try? JSONSerialization.jsonObject(with: d)) as? [[String]] { return a }
        return (w.ids ?? []).map { [$0] }
    }

    static func norm(_ x: String) -> String {
        x.lowercased()
            .replacingOccurrences(of: "\\(.*?\\)|\\[.*?\\]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// the songs of a shared playlist that are on this server: the same song, or one with the same title and artist
    func resolve(_ w: PlaylistWire) -> (tracks: [Track], missing: Int) {
        let r = rows(w)
        var index: [String: [Track]]?
        var out: [Track] = []
        var missing = 0
        for row in r {
            if let id = row.first, let t = track(webId: id) { out.append(t); continue }
            guard row.count >= 3 else { missing += 1; continue }
            if index == nil { index = Dictionary(grouping: tracks, by: { Self.norm($0.title) }) }
            let cands = index?[Self.norm(row[1])] ?? []
            let na = Self.norm(row[2])
            let hit = cands.first { Self.norm($0.artist) == na }
                ?? cands.first { let a = Self.norm($0.artist); return !a.isEmpty && !na.isEmpty && (a.contains(na) || na.contains(a)) }
            if let hit { out.append(hit) } else { missing += 1 }
        }
        return (out, missing + max(0, (w.total ?? r.count) - r.count))
    }

    /// Songs that would fit a playlist: the same artists first, then the same kinds of music,
    /// never more than three by one artist. `seed` gives a fresh handful.
    func suggestions(for p: UserPlaylist, count: Int = 12, seed: Int = 0) -> [Track] {
        let inList = Set(p.trackIds.compactMap { webIdToKey[$0] })
        let pt = tracks(in: p)
        if pt.isEmpty {
            return Array(history.compactMap { trackById[$0] }.filter { !inList.contains($0.id) }.prefix(count))
        }
        var artistW: [String: Int] = [:], genreW: [String: Int] = [:]
        for t in pt {
            artistW[t.artistKey, default: 0] += 1
            for g in GenreFamily.of(t.genre) { genreW[g, default: 0] += 1 }
        }
        let hidden = Set(user.hidden)
        var rng = SeededRandom(stableHash(p.id) &+ UInt64(seed) &* 7919)
        var scored: [(Track, Double)] = []
        for t in tracks where !inList.contains(t.id) && !hidden.contains(t.id) {
            let a = artistW[t.artistKey] ?? 0
            var g = 0
            for f in GenreFamily.of(t.genre) { g += genreW[f] ?? 0 }
            guard a > 0 || g > 0 else { continue }
            let s = min(Double(a), 4) * 2 + Double(g) / Double(pt.count) * 5 + rng.next() * 4
            scored.append((t, s))
        }
        scored.sort { $0.1 > $1.1 }
        var perArtist: [String: Int] = [:]
        var out: [Track] = []
        for (t, _) in scored {
            guard (perArtist[t.artistKey] ?? 0) < 3 else { continue }
            perArtist[t.artistKey, default: 0] += 1
            out.append(t)
            if out.count >= count { break }
        }
        return out
    }
}

/// dsoghplayer://playlist?d=… — opens a playlist someone shared
enum PlaylistLink {
    static func url(_ w: PlaylistWire) -> URL? {
        var lean = w
        lean.c = nil                    // keeps the link short
        guard let d = try? JSONEncoder().encode(lean) else { return nil }
        var c = URLComponents()
        c.scheme = "dsoghplayer"
        c.host = "playlist"
        c.queryItems = [URLQueryItem(name: "d", value: Codec.b64u(d))]
        return c.url
    }

    static func parse(_ url: URL) -> PlaylistWire? {
        guard url.scheme == "dsoghplayer", url.host == "playlist",
              let v = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "d" })?.value,
              let d = Codec.unb64u(v) else { return nil }
        return try? JSONDecoder().decode(PlaylistWire.self, from: d)
    }
}

// MARK: - DJ order, with Undo

/// Listens to a playlist's songs (tempo, key, energy), then puts them in the order a DJ would play them.
/// The old order is kept so it can be put back.
@MainActor
final class PlaylistDJ: ObservableObject {
    @Published private(set) var progress: String?
    @Published private(set) var fraction: Double = 0
    private var task: Task<Void, Never>?

    var running: Bool { task != nil }

    func run(_ id: String, library: LibraryStore) {
        guard task == nil, let p = library.userPlaylist(id), let ep = AppModel.shared.endpoint else { return }
        let work = Array(library.tracks(in: p).prefix(250))
        guard work.count > 2 else { return }
        progress = "Listening to the songs…"
        fraction = 0
        // keeps going if you leave the page; the playlist is sorted when it's done
        task = Task { [self] in
            var analyses: [String: Analysis] = [:]
            var done = 0
            await withTaskGroup(of: (String, Analysis?).self) { group in
                var it = work.makeIterator()
                for _ in 0..<4 {
                    if let t = it.next() { group.addTask { (t.id, await AnalysisStore.shared.ensure(t, ep: ep)) } }
                }
                while let r = await group.next() {
                    if Task.isCancelled { group.cancelAll(); break }
                    done += 1
                    if let a = r.1 { analyses[r.0] = a }
                    self.progress = "Listening to the songs… \(done) of \(work.count)"
                    self.fraction = Double(done) / Double(work.count)
                    if let t = it.next() { group.addTask { (t.id, await AnalysisStore.shared.ensure(t, ep: ep)) } }
                }
            }
            defer { self.task = nil; self.progress = nil }
            guard !Task.isCancelled else { return }
            let ordered = DJSet.order(work, analyses: analyses, after: nil)
            let newIds = ordered.map { library.webId($0) }
            withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                library.editPlaylist(id) { pl in
                    let old = pl.trackIds
                    let set = Set(newIds)
                    pl.trackIds = newIds + old.filter { !set.contains($0) }
                    if pl.trackIds != old { pl.undoOrder = old }
                }
            }
            AppModel.shared.showToast(analyses.isEmpty ? "Couldn’t listen to the songs right now" : "In DJ order")
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        progress = nil
    }

    /// back to how it was before the DJ sorted it (songs added since stay, at the end)
    static func undo(_ id: String, library: LibraryStore) {
        withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
            library.editPlaylist(id) { pl in
                guard let old = pl.undoOrder else { return }
                let now = Set(pl.trackIds), was = Set(old)
                pl.trackIds = old.filter { now.contains($0) } + pl.trackIds.filter { !was.contains($0) }
                pl.undoOrder = nil
            }
        }
    }

    static func keep(_ id: String, library: LibraryStore) {
        withAnimation { library.editPlaylist(id) { $0.undoOrder = nil } }
    }
}

// MARK: - a playlist someone shared (a friend's public one, a link, a chat)

struct SharedPlaylistView: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    let wire: PlaylistWire
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var app: AppModel
    @State private var tracks: [Track] = []
    @State private var missing = 0
    @State private var loaded = false
    @State private var savedId: String?

    var body: some View {
        List {
            VStack(spacing: 12) {
                CoverOrMosaic(cover: wire.c, tracks: { tracks }, size: 210)
                    .shadow(color: .black.opacity(0.5), radius: 24, y: 10)
                Text(wire.n).font(.title2.bold()).multilineTextAlignment(.center)
                HStack(spacing: 6) {
                    Image(systemName: "globe").font(.caption2)
                    Text([wire.o.map { "By \($0)" }, "\(wire.total ?? tracks.count) songs"].compactMap { $0 }.joined(separator: " · "))
                }
                .font(.caption).foregroundStyle(Theme.text2)
                if loaded, missing > 0 {
                    Text(tracks.isEmpty ? "None of these songs are on your server" : "\(missing) song\(missing == 1 ? " isn’t" : "s aren’t") on your server")
                        .font(.caption2).foregroundStyle(Theme.text3)
                }
                HStack(spacing: 10) {
                    PillButton(title: "Play", icon: "play.fill", filled: true) { player.play(tracks, from: wire.n) }
                    PillButton(title: "Shuffle", icon: "shuffle") { player.play(tracks, from: wire.n, shuffle: true) }
                    PillButton(title: "DJ Set", icon: "dial.medium.fill") { player.playDJSet(tracks, from: "\(wire.n) · DJ set") }
                }
                .disabled(tracks.isEmpty)
                Button {
                    if let id = savedId { app.open(.userPlaylist(id)); return }
                    let p = library.createPlaylist(wire.n, tracks: tracks)
                    if let c = wire.c { library.editPlaylist(p.id) { $0.cover = c } }
                    withAnimation { savedId = p.id }
                    app.showToast("Saved to Your Library")
                } label: {
                    Label(savedId == nil ? "Save to Your Library" : "Saved · Open", systemImage: savedId == nil ? "plus.circle" : "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .glassSurface(Capsule(), tint: savedId == nil ? nil : Theme.accent.opacity(0.35), interactive: true)
                }
                .buttonStyle(PressableStyle())
                .disabled(tracks.isEmpty)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            if !loaded {
                ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
            }
            ForEach(Array(tracks.enumerated()), id: \.offset) { i, t in
                Button { player.play(tracks, start: i, from: wire.n) } label: { TrackRow(track: t) }
                    .buttonStyle(.plain)
                    .trackSwipes(t)
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(LinearGradient(colors: [Theme.accent.opacity(0.35), Theme.bg], startPoint: .top, endPoint: .center).ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let url = PlaylistLink.url(wire) {
                ToolbarItem(placement: .navigationBarTrailing) {
                    ShareLink(item: url, subject: Text(wire.n), message: Text("🎶 \(wire.n) — open it in Player")) {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
            }
        }
        .task(id: wire) {
            let r = library.resolve(wire)
            withAnimation(.easeOut(duration: 0.25)) {
                tracks = r.tracks
                missing = r.missing
                loaded = true
            }
            savedId = library.userPlaylists.first { $0.name == wire.n && Set($0.trackIds) == Set(r.tracks.map { library.webId($0) }) }?.id
        }
    }
}

/// Public playlists from friends and the other people on this Plex server
struct PublicPlaylistsShelf: View {
    @EnvironmentObject var friends: FriendsService
    @EnvironmentObject var profiles: ProfileStore
    @EnvironmentObject var library: LibraryStore

    static func all(friends: FriendsService, profiles: ProfileStore) -> [PlaylistWire] {
        var out = profiles.publicHere
        for f in friends.list {
            for var w in friends.pubs[f.id] ?? [] {
                w.o = f.shownName
                out.append(w)
            }
        }
        return out.sorted { ($0.at ?? 0) > ($1.at ?? 0) }
    }

    var body: some View {
        let lists = Self.all(friends: friends, profiles: profiles)
        if !lists.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "Friends’ playlists")
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 14) {
                        ForEach(lists) { w in
                            NavigationLink(value: Route.shared(w)) {
                                VStack(alignment: .leading, spacing: 5) {
                                    CoverOrMosaic(cover: w.c, tracks: { Array(library.resolveQuick(w).prefix(4)) }, size: 140)
                                    Text(w.n).font(.subheadline.weight(.medium)).lineLimit(1).frame(width: 140, alignment: .leading)
                                    Text("By \(w.o ?? "a friend")").font(.caption).foregroundStyle(Theme.text2).lineLimit(1)
                                        .frame(width: 140, alignment: .leading)
                                }
                            }
                            .buttonStyle(PressableStyle())
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }
}

extension LibraryStore {
    /// just the songs found by id (fast enough for a cover)
    func resolveQuick(_ w: PlaylistWire) -> [Track] {
        var out: [Track] = []
        for row in rows(w) {
            if let id = row.first, let t = track(webId: id) { out.append(t) }
            if out.count >= 8 { break }
        }
        return out
    }
}

/// Send one of your playlists to a friend's chat
struct SendPlaylistSheet: View {
    let playlistId: String
    @EnvironmentObject var friends: FriendsService
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var profiles: ProfileStore
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if friends.list.isEmpty {
                    Text("Add a friend first (Friends, then the + button).").foregroundStyle(Theme.text2).listRowBackground(Color.clear)
                }
                ForEach(friends.list) { f in
                    Button {
                        guard let p = library.userPlaylist(playlistId) else { return }
                        friends.sendPlaylist(f, library.wire(p, owner: profiles.active?.name, limit: 2000))
                        app.showToast("Sent to \(f.shownName)")
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            FriendAvatar(friend: f, size: 40)
                            Text(f.shownName).foregroundStyle(.white)
                            Spacer()
                            Image(systemName: "paperplane.fill").foregroundStyle(Theme.accent)
                        }
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle("Send to a friend")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
