import Foundation
import SwiftUI

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var tracks: [Track] = []
    @Published private(set) var albums: [Album] = []
    @Published private(set) var artists: [Artist] = []
    @Published private(set) var playlists: [Playlist] = []
    /// the active profile's own things: likes, playlists, history
    @Published private(set) var user = ProfileData()
    /// liked songs as Plex rating keys (for quick lookups)
    @Published private(set) var likes: Set<String> = []
    var history: [String] { user.history }
    /// songs loved in Plex itself (used to fill a brand-new profile's Liked Songs)
    private(set) var plexLoved: [String] = []
    @Published private(set) var syncText: String?
    @Published private(set) var syncError: String?
    @Published private(set) var syncedAt: Double = 0

    // lookups
    private(set) var trackById: [String: Track] = [:]
    private(set) var albumById: [String: Album] = [:]
    private(set) var artistById: [String: Artist] = [:]
    private(set) var tracksByAlbum: [String: [Track]] = [:]
    private(set) var albumsByArtist: [String: [Album]] = [:]
    private(set) var tracksByArtist: [String: [Track]] = [:]
    private(set) var genres: [Genre] = []

    private let fileURL = FileManager.appSupport.appendingPathComponent("library.json")
    private(set) var profileId: String?
    /// the Plex server's id: part of the website's song ids
    var serverId = "" { didSet { if serverId != oldValue { rebuild() } } }
    private(set) var webIdToKey: [String: String] = [:]
    /// called when the profile's likes / playlists change (so they're saved to the cloud)
    var onUserChange: (() -> Void)?

    var isEmpty: Bool { tracks.isEmpty }
    var syncing: Bool { syncText != nil }

    // MARK: load / save

    func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let snap = try? JSONDecoder().decode(LibrarySnapshot.self, from: data) else { return }
        apply(snap)
    }

    private func apply(_ s: LibrarySnapshot) {
        tracks = s.tracks
        albums = s.albums
        artists = s.artists
        playlists = s.playlists
        plexLoved = s.likes
        syncedAt = s.syncedAt
        rebuild()
    }

    private func save() {
        let snap = LibrarySnapshot(tracks: tracks, albums: albums, artists: artists, playlists: playlists,
                                   likes: plexLoved, syncedAt: syncedAt)
        let url = fileURL
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(snap) { try? data.write(to: url, options: .atomic) }
        }
    }

    func clear() {
        tracks = []; albums = []; artists = []; playlists = []; plexLoved = []
        syncedAt = 0
        rebuild()
        try? FileManager.default.removeItem(at: fileURL)
    }

    // MARK: the active profile

    private func userURL(_ id: String) -> URL { FileManager.appSupport.appendingPathComponent("profile-\(id).json") }

    func loadUser(_ id: String?) {
        profileId = id
        if let id, let d = try? Data(contentsOf: userURL(id)), let u = try? JSONDecoder().decode(ProfileData.self, from: d) {
            user = u
        } else {
            user = ProfileData()
        }
        refreshLikes()
    }

    func deleteUser(_ id: String) { try? FileManager.default.removeItem(at: userURL(id)) }

    /// change the profile's data (saved, and later pushed to the cloud)
    func updateUser(sync: Bool = true, _ change: (inout ProfileData) -> Void) {
        var u = user
        change(&u)
        user = u
        refreshLikes()
        saveUser()
        if sync { onUserChange?() }
    }

    func saveUser() {
        guard let id = profileId else { return }
        let u = user, url = userURL(id)
        Task.detached(priority: .utility) {
            if let d = try? JSONEncoder().encode(u) { try? d.write(to: url, options: .atomic) }
        }
    }

    private func refreshLikes() {
        likes = Set(user.likes.compactMap { webIdToKey[$0] })
    }

    func webId(_ t: Track) -> String { Codec.webTrackId(server: serverId, key: t.id) }
    func track(webId: String) -> Track? { webIdToKey[webId].flatMap { trackById[$0] } }

    private func rebuild() {
        trackById = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        albumById = Dictionary(albums.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        artistById = Dictionary(artists.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var byAlbum: [String: [Track]] = [:], byArtist: [String: [Track]] = [:]
        for t in tracks {
            byAlbum[t.albumKey, default: []].append(t)
            byArtist[t.artistKey, default: []].append(t)
        }
        for (k, v) in byAlbum { byAlbum[k] = v.sorted { ($0.disc, $0.index) < ($1.disc, $1.index) } }
        tracksByAlbum = byAlbum
        tracksByArtist = byArtist
        var albArt: [String: [Album]] = [:]
        for a in albums { albArt[a.artistKey, default: []].append(a) }
        for (k, v) in albArt { albArt[k] = v.sorted { $0.year > $1.year } }
        albumsByArtist = albArt
        var g: [String: Int] = [:]
        for t in tracks {
            for name in t.genre.split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) }) where !name.isEmpty {
                g[name, default: 0] += 1
            }
        }
        genres = g.map { Genre(name: $0.key, count: $0.value) }.sorted { $0.count > $1.count }
        var w: [String: String] = [:]
        if !serverId.isEmpty { for t in tracks { w[Codec.webTrackId(server: serverId, key: t.id)] = t.id } }
        webIdToKey = w
        refreshLikes()
    }

    // MARK: sync

    func sync(_ ep: PlexEndpoint) async {
        guard syncText == nil else { return }
        syncText = tracks.isEmpty ? "Loading your library…" : "Updating library…"
        syncError = nil
        defer { syncText = nil }
        do {
            let sections = try await PlexAPI.musicSections(ep)
            if sections.isEmpty { throw PlexError.noMusic }
            var newTracks: [Track] = [], newAlbums: [Album] = [], newArtists: [Artist] = []
            var newLikes = Set<String>()
            for sec in sections {
                syncText = "Reading albums…"
                let albumItems = try await PlexAPI.pageAll(ep, "/library/sections/\(sec.key)/all", ["type": "9"])
                var genreByAlbum: [String: String] = [:]
                for a in albumItems {
                    guard let k = a.str("ratingKey") else { continue }
                    let genre = a.arr("Genre").compactMap { $0.str("tag") }.joined(separator: "; ")
                    genreByAlbum[k] = genre
                    newAlbums.append(Album(id: k, title: a.str("title") ?? "Unknown Album",
                                           artist: a.str("parentTitle") ?? "Unknown Artist",
                                           artistKey: a.str("parentRatingKey") ?? "",
                                           year: Int(a.num("year") ?? 0), thumb: a.str("thumb"),
                                           addedAt: a.num("addedAt") ?? 0, genre: genre))
                }
                syncText = "Reading artists…"
                let artistItems = (try? await PlexAPI.pageAll(ep, "/library/sections/\(sec.key)/all", ["type": "8"])) ?? []
                for a in artistItems {
                    guard let k = a.str("ratingKey") else { continue }
                    newArtists.append(Artist(id: k, title: a.str("title") ?? "Unknown Artist", thumb: a.str("thumb")))
                }
                syncText = "Reading songs…"
                let items = try await PlexAPI.pageAll(ep, "/library/sections/\(sec.key)/all", ["type": "10"]) { n, total in
                    Task { @MainActor in self.syncText = "Reading songs… \(n.formatted()) of \(total.formatted())" }
                }
                for it in items {
                    guard let t = PlexAPI.track(from: it, genres: genreByAlbum) else { continue }
                    if t.rating >= 8 { newLikes.insert(t.id) }
                    newTracks.append(t)
                }
            }
            let pls = (try? await PlexAPI.playlists(ep)) ?? []
            tracks = newTracks
            albums = newAlbums.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            artists = newArtists.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            playlists = pls
            plexLoved = Array(newLikes)
            syncedAt = Date().timeIntervalSince1970
            rebuild()
            save()
        } catch {
            syncError = error.localizedDescription
        }
    }

    // MARK: likes & history

    func isLiked(_ t: Track) -> Bool { likes.contains(t.id) }

    /// likes belong to the profile (each person has their own Liked Songs)
    func toggleLike(_ t: Track, ep: PlexEndpoint? = nil) {
        let w = webId(t)
        let loved = !likes.contains(t.id)
        updateUser { u in
            u.likes.removeAll { $0 == w }
            let now = Date().timeIntervalSince1970 * 1000
            if loved {
                u.likes.insert(w, at: 0)
                u.likedAt[w] = now
                u.unliked[w] = nil
            } else {
                u.likedAt[w] = nil
                u.unliked[w] = now
            }
        }
    }

    /// a new profile starts with the songs loved in Plex
    func seedLikesFromPlex() {
        guard !user.seeded, profileId != nil, !tracks.isEmpty, !serverId.isEmpty else { return }
        let ids = plexLoved.compactMap { trackById[$0] }.map { webId($0) }
        updateUser(sync: false) { u in
            for w in ids where !u.likes.contains(w) { u.likes.append(w) }
            u.seeded = true
        }
    }

    func addHistory(_ t: Track) {
        updateUser(sync: false) { u in
            u.history.removeAll { $0 == t.id }
            u.history.insert(t.id, at: 0)
            if u.history.count > 300 { u.history.removeLast(u.history.count - 300) }
            u.plays.append(Play(k: t.id, t: Date().timeIntervalSince1970))
            if u.plays.count > 8000 { u.plays.removeFirst(u.plays.count - 8000) }
        }
    }

    // MARK: Replay (your listening, like Apple Music Replay / Spotify Wrapped)

    struct CountedTrack: Identifiable {
        let track: Track
        let count: Int
        var id: String { track.id }
    }

    struct CountedArtist: Identifiable {
        let name: String
        let artist: Artist?
        let thumb: String?
        let count: Int
        var id: String { name }
    }

    struct Replay {
        var minutes = 0
        var plays = 0
        var songs: [CountedTrack] = []
        var artists: [CountedArtist] = []
        var albums: Int = 0
    }

    /// what you listened to since a time (nil = everything this phone remembers)
    func replay(since: Date?) -> Replay {
        let from = since?.timeIntervalSince1970 ?? 0
        var counts: [String: Int] = [:]
        var r = Replay()
        var seconds = 0.0
        for p in user.plays where p.t >= from {
            guard let t = trackById[p.k] else { continue }
            counts[p.k, default: 0] += 1
            seconds += t.duration
            r.plays += 1
        }
        r.minutes = Int(seconds / 60)
        r.songs = counts.compactMap { k, n in trackById[k].map { CountedTrack(track: $0, count: n) } }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.track.title < $1.track.title }
        var byArtist: [String: (Int, Track)] = [:]
        var albums = Set<String>()
        for c in r.songs {
            let name = c.track.albumArtist.isEmpty ? c.track.artist : c.track.albumArtist
            let old = byArtist[name]
            byArtist[name] = ((old?.0 ?? 0) + c.count, old?.1 ?? c.track)
            albums.insert(c.track.albumKey)
        }
        r.albums = albums.count
        r.artists = byArtist.map { (name, v) -> CountedArtist in
            let a = artist(of: v.1)
            return CountedArtist(name: name, artist: a, thumb: a.thumb ?? v.1.thumb, count: v.0)
        }
        .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
        return r
    }

    func playCount(_ t: Track) -> Int { user.plays.reduce(0) { $0 + ($1.k == t.id ? 1 : 0) } }
    func lastPlayed(_ t: Track) -> Date? { user.plays.last { $0.k == t.id }.map { Date(timeIntervalSince1970: $0.t) } }

    // MARK: hidden from the DJ

    func isHidden(_ t: Track) -> Bool { user.hidden.contains(t.id) }

    func toggleHidden(_ t: Track) {
        updateUser(sync: false) { u in
            if let i = u.hidden.firstIndex(of: t.id) { u.hidden.remove(at: i) } else { u.hidden.append(t.id) }
        }
    }

    func unhideAll() { updateUser(sync: false) { $0.hidden = [] } }

    // MARK: profile playlists

    var userPlaylists: [UserPlaylist] { user.playlists.sorted { $0.updated > $1.updated } }

    func userPlaylist(_ id: String) -> UserPlaylist? { user.playlists.first { $0.id == id } }

    func tracks(in p: UserPlaylist) -> [Track] { p.trackIds.compactMap { track(webId: $0) } }

    @discardableResult
    func createPlaylist(_ name: String, tracks: [Track] = []) -> UserPlaylist {
        let p = UserPlaylist.make(name.isEmpty ? "My playlist #\(user.playlists.count + 1)" : name, trackIds: tracks.map { webId($0) })
        updateUser { $0.playlists.append(p) }
        return p
    }

    func editPlaylist(_ id: String, _ change: (inout UserPlaylist) -> Void) {
        updateUser { u in
            guard let i = u.playlists.firstIndex(where: { $0.id == id }) else { return }
            change(&u.playlists[i])
            u.playlists[i].updated = Date().timeIntervalSince1970 * 1000
        }
    }

    /// adds the songs that aren't already in it; returns how many were added
    @discardableResult
    func add(_ tracks: [Track], to id: String) -> Int {
        var added = 0
        editPlaylist(id) { p in
            for t in tracks {
                let w = webId(t)
                if !p.trackIds.contains(w) { p.trackIds.append(w); added += 1 }
            }
        }
        return added
    }

    func deletePlaylist(_ id: String) {
        updateUser { u in
            u.playlists.removeAll { $0.id == id }
            u.plDeleted[id] = Date().timeIntervalSince1970 * 1000
        }
    }

    // MARK: views of the library

    /// newest like first
    var likedTracks: [Track] { user.likes.compactMap { track(webId: $0) } }

    var recentlyAdded: [Album] { Array(albums.sorted { $0.addedAt > $1.addedAt }.prefix(20)) }

    var recentAlbums: [Album] {
        var seen = Set<String>(), out: [Album] = []
        for id in history {
            guard let t = trackById[id], !seen.contains(t.albumKey), let a = albumById[t.albumKey] else { continue }
            seen.insert(t.albumKey); out.append(a)
            if out.count >= 20 { break }
        }
        return out
    }

    /// songs you've played most in the last month (at least twice)
    var onRepeat: [Track] {
        let since = Date().timeIntervalSince1970 - 30 * 86400
        var counts: [String: Int] = [:]
        for p in user.plays.suffix(3000) where p.t >= since { counts[p.k, default: 0] += 1 }
        return counts.filter { $0.value >= 2 }.sorted { $0.value > $1.value }.compactMap { trackById[$0.key] }.prefix(30).map { $0 }
    }

    func tracks(in album: Album) -> [Track] { tracksByAlbum[album.id] ?? [] }

    /// the album a song is on (made up from the song if the library doesn't list it)
    func album(of t: Track) -> Album {
        if let a = albums.first(where: { $0.id == t.albumKey }) { return a }
        return Album(id: t.albumKey, title: t.album, artist: t.albumArtist.isEmpty ? t.artist : t.albumArtist,
                     artistKey: t.artistKey, year: t.year, thumb: t.thumb, addedAt: t.addedAt, genre: t.genre)
    }

    /// the artist of a song
    func artist(of t: Track) -> Artist {
        if let a = artistById[t.artistKey] { return a }
        let name = t.albumArtist.isEmpty ? t.artist : t.albumArtist
        if let a = artists.first(where: { $0.title.caseInsensitiveCompare(name) == .orderedSame }) { return a }
        return Artist(id: t.artistKey, title: name, thumb: nil)
    }
    func albums(by artist: Artist) -> [Album] { albumsByArtist[artist.id] ?? [] }
    func tracks(by artist: Artist) -> [Track] {
        (tracksByArtist[artist.id] ?? []).sorted { ($0.year, $0.album, $0.disc, $0.index) > ($1.year, $1.album, $1.disc, $1.index) }
    }
    func tracks(inGenre g: String) -> [Track] {
        tracks.filter { $0.genre.localizedCaseInsensitiveContains(g) }
    }

    /// Songs to keep the music going after the queue ends ("radio")
    func radio(seed: Track, exclude: Set<String>, count: Int = 30) -> [Track] {
        let exclude = exclude.union(user.hidden)
        var pool: [Track] = []
        let sameArtist = (tracksByArtist[seed.artistKey] ?? []).filter { !exclude.contains($0.id) }.shuffled().prefix(4)
        pool += sameArtist
        let genresOfSeed = seed.genre.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        if !genresOfSeed.isEmpty {
            let similar = tracks.filter { t in
                !exclude.contains(t.id) && t.artistKey != seed.artistKey &&
                    genresOfSeed.contains(where: { t.genre.lowercased().contains($0) })
            }.shuffled().prefix(count)
            pool += similar
        }
        if pool.count < count {
            let ids = Set(pool.map(\.id))
            pool += tracks.filter { !exclude.contains($0.id) && !ids.contains($0.id) }.shuffled().prefix(count - pool.count)
        }
        return Array(pool.shuffled().prefix(count))
    }

    struct SearchResults {
        var artists: [Artist] = []
        var albums: [Album] = []
        var tracks: [Track] = []
        var playlists: [Playlist] = []
        var isEmpty: Bool { artists.isEmpty && albums.isEmpty && tracks.isEmpty && playlists.isEmpty }
    }

    func search(_ q: String) -> SearchResults {
        let q = q.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return SearchResults() }
        func m(_ s: String) -> Bool { s.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        var r = SearchResults()
        r.artists = Array(artists.filter { m($0.title) }.prefix(12))
        r.albums = Array(albums.filter { m($0.title) || m($0.artist) }.prefix(24))
        r.tracks = Array(tracks.filter { m($0.title) || m($0.artist) || m($0.album) }.prefix(80))
        r.playlists = Array(playlists.filter { m($0.title) }.prefix(10))
        return r
    }
}
