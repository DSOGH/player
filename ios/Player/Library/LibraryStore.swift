import Foundation
import SwiftUI

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var tracks: [Track] = []
    @Published private(set) var albums: [Album] = []
    @Published private(set) var artists: [Artist] = []
    @Published private(set) var playlists: [Playlist] = []
    @Published private(set) var likes: Set<String> = []
    @Published private(set) var history: [String] = []          // track ids, newest first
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
    private let historyKey = "history"

    var isEmpty: Bool { tracks.isEmpty }
    var syncing: Bool { syncText != nil }

    // MARK: load / save

    func load() {
        history = UserDefaults.standard.stringArray(forKey: historyKey) ?? []
        guard let data = try? Data(contentsOf: fileURL),
              let snap = try? JSONDecoder().decode(LibrarySnapshot.self, from: data) else { return }
        apply(snap)
    }

    private func apply(_ s: LibrarySnapshot) {
        tracks = s.tracks
        albums = s.albums
        artists = s.artists
        playlists = s.playlists
        likes = Set(s.likes)
        syncedAt = s.syncedAt
        rebuild()
    }

    private func save() {
        let snap = LibrarySnapshot(tracks: tracks, albums: albums, artists: artists, playlists: playlists,
                                   likes: Array(likes), syncedAt: syncedAt)
        let url = fileURL
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(snap) { try? data.write(to: url, options: .atomic) }
        }
    }

    func clear() {
        tracks = []; albums = []; artists = []; playlists = []; likes = []; history = []
        syncedAt = 0
        rebuild()
        try? FileManager.default.removeItem(at: fileURL)
        UserDefaults.standard.removeObject(forKey: historyKey)
    }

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
            likes = newLikes
            syncedAt = Date().timeIntervalSince1970
            rebuild()
            save()
        } catch {
            syncError = error.localizedDescription
        }
    }

    // MARK: likes & history

    func isLiked(_ t: Track) -> Bool { likes.contains(t.id) }

    func toggleLike(_ t: Track, ep: PlexEndpoint?) {
        let loved = !likes.contains(t.id)
        if loved { likes.insert(t.id) } else { likes.remove(t.id) }
        save()
        if let ep { Task { await PlexAPI.rate(ep, key: t.id, loved: loved) } }
    }

    func addHistory(_ t: Track) {
        history.removeAll { $0 == t.id }
        history.insert(t.id, at: 0)
        if history.count > 300 { history.removeLast(history.count - 300) }
        UserDefaults.standard.set(history, forKey: historyKey)
    }

    // MARK: views of the library

    var likedTracks: [Track] { tracks.filter { likes.contains($0.id) } }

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

    var onRepeat: [Track] {
        var counts: [String: Int] = [:]
        for id in history.prefix(200) { counts[id, default: 0] += 1 }
        return counts.filter { $0.value >= 2 }.sorted { $0.value > $1.value }.compactMap { trackById[$0.key] }.prefix(30).map { $0 }
    }

    func tracks(in album: Album) -> [Track] { tracksByAlbum[album.id] ?? [] }
    func albums(by artist: Artist) -> [Album] { albumsByArtist[artist.id] ?? [] }
    func tracks(by artist: Artist) -> [Track] {
        (tracksByArtist[artist.id] ?? []).sorted { ($0.year, $0.album, $0.disc, $0.index) > ($1.year, $1.album, $1.disc, $1.index) }
    }
    func tracks(inGenre g: String) -> [Track] {
        tracks.filter { $0.genre.localizedCaseInsensitiveContains(g) }
    }

    /// Songs to keep the music going after the queue ends ("radio")
    func radio(seed: Track, exclude: Set<String>, count: Int = 30) -> [Track] {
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
