import Foundation

typealias JSON = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func str(_ k: String) -> String? {
        if let s = self[k] as? String { return s }
        if let n = self[k] as? NSNumber { return n.stringValue }
        return nil
    }
    func num(_ k: String) -> Double? {
        if let n = self[k] as? NSNumber { return n.doubleValue }
        if let s = self[k] as? String { return Double(s) }
        return nil
    }
    func bool(_ k: String) -> Bool {
        if let b = self[k] as? Bool { return b }
        if let n = self[k] as? NSNumber { return n.boolValue }
        if let s = self[k] as? String { return s == "1" || s == "true" }
        return false
    }
    func arr(_ k: String) -> [JSON] { self[k] as? [JSON] ?? [] }
}

struct PlexEndpoint: Hashable {
    let base: String
    let token: String
}

struct PlexConnection: Codable, Hashable {
    var uri: String
    var local: Bool
    var relay: Bool
}

struct PlexServer: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var token: String
    var owned: Bool
    var connections: [PlexConnection]
}

enum PlexError: LocalizedError {
    case network
    case http(Int)
    case expired
    case unreachable(String)
    case noMusic
    case bad

    var errorDescription: String? {
        switch self {
        case .network: return "Couldn’t reach Plex. Check your internet connection."
        case .http(let c): return c == 401 ? "Your Plex sign-in expired. Sign in again." : "Plex responded with an error (\(c))."
        case .expired: return "The sign-in code expired. Try again."
        case .unreachable(let n): return "Couldn’t reach “\(n)”. Make sure it’s on and Remote Access is enabled in Plex."
        case .noMusic: return "This server has no music library."
        case .bad: return "Plex sent something unexpected."
        }
    }
}

enum PlexAPI {
    static let product = "Player"
    static let version = "1.0"
    static let tv = "https://plex.tv"

    static var clientId: String {
        let k = "plexClientId"
        if let s = UserDefaults.standard.string(forKey: k) { return s }
        let s = UUID().uuidString.lowercased()
        UserDefaults.standard.set(s, forKey: k)
        return s
    }

    static func headers(_ token: String? = nil) -> [String: String] {
        var h = [
            "Accept": "application/json",
            "X-Plex-Product": product,
            "X-Plex-Version": version,
            "X-Plex-Client-Identifier": clientId,
            "X-Plex-Platform": "iOS",
            "X-Plex-Device": "iPhone",
            "X-Plex-Device-Name": "Player (iPhone)",
            "X-Plex-Model": "Player",
        ]
        if let token { h["X-Plex-Token"] = token }
        return h
    }

    static func request(_ url: URL, token: String? = nil, method: String = "GET", timeout: TimeInterval = 30, accept: String? = nil) -> URLRequest {
        var r = URLRequest(url: url, timeoutInterval: timeout)
        r.httpMethod = method
        for (k, v) in headers(token) { r.setValue(v, forHTTPHeaderField: k) }
        if let accept { r.setValue(accept, forHTTPHeaderField: "Accept") }
        return r
    }

    static func data(_ req: URLRequest) async throws -> Data {
        let data: Data, resp: URLResponse
        do { (data, resp) = try await URLSession.shared.data(for: req) } catch { throw PlexError.network }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw PlexError.http(code) }
        return data
    }

    static func json(_ req: URLRequest) async throws -> Any {
        let d = try await data(req)
        if d.isEmpty { return JSON() }
        do { return try JSONSerialization.jsonObject(with: d) } catch { throw PlexError.bad }
    }

    static func url(_ ep: PlexEndpoint, _ path: String, _ params: [String: String] = [:]) -> URL {
        guard var c = URLComponents(string: ep.base + path) else { return URL(string: ep.base)! }
        var items = c.queryItems ?? []
        for (k, v) in params.sorted(by: { $0.key < $1.key }) { items.append(URLQueryItem(name: k, value: v)) }
        items.append(URLQueryItem(name: "X-Plex-Token", value: ep.token))
        c.queryItems = items
        // keep "+" literal in values from turning into spaces on the server
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url ?? URL(string: ep.base)!
    }

    static func container(_ ep: PlexEndpoint, _ path: String, _ params: [String: String] = [:], timeout: TimeInterval = 30) async throws -> JSON {
        let j = try await json(request(url(ep, path, params), token: ep.token, timeout: timeout)) as? JSON
        return j?["MediaContainer"] as? JSON ?? JSON()
    }

    // MARK: sign-in (PIN)

    static func createPin() async throws -> (id: Int, code: String) {
        let j = try await json(request(URL(string: "\(tv)/api/v2/pins?strong=false")!, method: "POST")) as? JSON ?? JSON()
        guard let id = j.num("id"), let code = j.str("code") else { throw PlexError.bad }
        return (Int(id), code)
    }

    static func authURL(code: String) -> URL {
        let q = "clientID=\(clientId)&code=\(code)&context%5Bdevice%5D%5Bproduct%5D=\(product)&context%5Bdevice%5D%5Bplatform%5D=iOS"
        return URL(string: "https://app.plex.tv/auth#?" + q)!
    }

    /// nil while the user hasn't approved yet
    static func checkPin(_ id: Int) async throws -> String? {
        do {
            let j = try await json(request(URL(string: "\(tv)/api/v2/pins/\(id)")!)) as? JSON
            if let t = j?.str("authToken"), !t.isEmpty { return t }
            return nil
        } catch PlexError.http(404) {
            throw PlexError.expired
        }
    }

    static func user(token: String) async throws -> (name: String, thumb: String?) {
        let j = try await json(request(URL(string: "\(tv)/api/v2/user")!, token: token)) as? JSON ?? JSON()
        return (j.str("friendlyName") ?? j.str("username") ?? j.str("title") ?? "Plex user", j.str("thumb"))
    }

    static func servers(token: String) async throws -> [PlexServer] {
        let u = URL(string: "\(tv)/api/v2/resources?includeHttps=1&includeRelay=1&includeIPv6=1")!
        let list = try await json(request(u, token: token, timeout: 15)) as? [JSON] ?? []
        return list.filter { ($0.str("provides") ?? "").contains("server") }.map { d in
            PlexServer(
                id: d.str("clientIdentifier") ?? UUID().uuidString,
                name: d.str("name") ?? "Plex Media Server",
                token: d.str("accessToken") ?? token,
                owned: d.bool("owned"),
                connections: d.arr("connections").compactMap { c in
                    guard let uri = c.str("uri") else { return nil }
                    return PlexConnection(uri: uri.hasSuffix("/") ? String(uri.dropLast()) : uri, local: c.bool("local"), relay: c.bool("relay"))
                }
            )
        }
    }

    static func ping(_ base: String, token: String, timeout: TimeInterval = 5) async -> Bool {
        guard let u = URL(string: base + "/identity") else { return false }
        var r = request(u, token: token, timeout: timeout)
        r.cachePolicy = .reloadIgnoringLocalCacheData
        return (try? await data(r)) != nil
    }

    /// Try every address of the server at once (home network first, then remote, then Plex Relay)
    /// and use the first that answers.
    static func pickConnection(_ s: PlexServer) async throws -> String {
        func rank(_ c: PlexConnection) -> Int { c.relay ? 2 : c.local ? 0 : 1 }
        let conns = s.connections.sorted { rank($0) < rank($1) }
        guard !conns.isEmpty else { throw PlexError.unreachable(s.name) }
        let result: String? = await withTaskGroup(of: String?.self) { group in
            for (i, c) in conns.enumerated() {
                group.addTask {
                    let delay = Double(rank(c)) * 0.5 + Double(i) * 0.05
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    if Task.isCancelled { return nil }
                    return await ping(c.uri, token: s.token, timeout: 8) ? c.uri : nil
                }
            }
            for await r in group {
                if let r {
                    group.cancelAll()
                    return r
                }
            }
            return nil
        }
        guard let result else { throw PlexError.unreachable(s.name) }
        return result
    }

    // MARK: library

    static func musicSections(_ ep: PlexEndpoint) async throws -> [(key: String, title: String)] {
        let mc = try await container(ep, "/library/sections", timeout: 15)
        return mc.arr("Directory").filter { $0.str("type") == "artist" }.compactMap { d in
            guard let k = d.str("key") else { return nil }
            return (k, d.str("title") ?? "Music")
        }
    }

    static func pageAll(_ ep: PlexEndpoint, _ path: String, _ params: [String: String] = [:], progress: ((Int, Int) -> Void)? = nil) async throws -> [JSON] {
        var out: [JSON] = []
        var start = 0
        let size = 1000
        while true {
            var p = params
            p["X-Plex-Container-Start"] = "\(start)"
            p["X-Plex-Container-Size"] = "\(size)"
            let mc = try await container(ep, path, p, timeout: 90)
            let items = mc.arr("Metadata")
            out += items
            start += items.count
            let total = mc.num("totalSize").map { Int($0) }
            progress?(out.count, total ?? out.count)
            if items.isEmpty { break }
            if let total { if start >= total { break } } else if items.count < size { break }
        }
        return out
    }

    static func track(from it: JSON, genres: [String: String] = [:]) -> Track? {
        guard let key = it.str("ratingKey"),
              let media = it.arr("Media").first,
              let part = media.arr("Part").first,
              let partKey = part.str("key") else { return nil }
        let albumKey = it.str("parentRatingKey") ?? ""
        return Track(
            id: key,
            title: it.str("title") ?? "Untitled",
            artist: it.str("originalTitle") ?? it.str("grandparentTitle") ?? "Unknown Artist",
            album: it.str("parentTitle") ?? "Unknown Album",
            albumArtist: it.str("grandparentTitle") ?? "",
            albumKey: albumKey,
            artistKey: it.str("grandparentRatingKey") ?? "",
            index: Int(it.num("index") ?? 0),
            disc: Int(it.num("parentIndex") ?? 1),
            year: Int(it.num("parentYear") ?? it.num("year") ?? 0),
            duration: (it.num("duration") ?? media.num("duration") ?? 0) / 1000,
            partKey: partKey,
            container: (part.str("container") ?? media.str("container") ?? "").lowercased(),
            codec: (media.str("audioCodec") ?? "").lowercased(),
            thumb: it.str("parentThumb") ?? it.str("thumb") ?? it.str("grandparentThumb"),
            addedAt: it.num("addedAt") ?? 0,
            genre: genres[albumKey] ?? "",
            rating: it.num("userRating") ?? 0,
            bitrate: Int(media.num("bitrate") ?? 0)
        )
    }

    static func playlists(_ ep: PlexEndpoint) async throws -> [Playlist] {
        let mc = try await container(ep, "/playlists", ["playlistType": "audio"])
        return mc.arr("Metadata").compactMap { m in
            guard let k = m.str("ratingKey") else { return nil }
            // the website's / app's own storage playlists aren't music
            let title = m.str("title") ?? ""
            if title == "Player sync" || title.hasPrefix("Player analysis") { return nil }
            return Playlist(id: k, title: m.str("title") ?? "Playlist", count: Int(m.num("leafCount") ?? 0),
                            thumb: m.str("composite") ?? m.str("thumb"), duration: (m.num("duration") ?? 0) / 1000,
                            smart: m.bool("smart"))
        }
    }

    static func playlistItems(_ ep: PlexEndpoint, id: String) async throws -> [Track] {
        try await pageAll(ep, "/playlists/\(id)/items").compactMap { track(from: $0) }
    }

    // MARK: media URLs

    static func artURL(_ ep: PlexEndpoint, thumb: String, size: Int) -> URL {
        url(ep, "/photo/:/transcode", ["width": "\(size)", "height": "\(size)", "minSize": "1", "upscale": "1", "url": thumb])
    }

    static func partURL(_ ep: PlexEndpoint, partKey: String) -> URL {
        url(ep, partKey, ["download": "1"])
    }

    static func transcodeURL(_ ep: PlexEndpoint, key: String, bitrate: Int) -> URL {
        url(ep, "/music/:/transcode/universal/start.mp3", [
            "path": "/library/metadata/\(key)", "mediaIndex": "0", "partIndex": "0", "protocol": "http",
            "directPlay": "0", "directStream": "0", "hasMDE": "1",
            "musicBitrate": "\(bitrate)", "audioBitrate": "\(bitrate)",
            "session": "\(clientId)-\(key)-\(bitrate)",
            "X-Plex-Client-Identifier": clientId, "X-Plex-Product": product, "X-Plex-Platform": "iOS",
        ])
    }

    /// a short part of a song (a post's sound clip), starting at `offset` seconds
    static func clipURL(_ ep: PlexEndpoint, key: String, offset: Double) -> URL {
        url(ep, "/music/:/transcode/universal/start.mp3", [
            "path": "/library/metadata/\(key)", "mediaIndex": "0", "partIndex": "0", "protocol": "http",
            "directPlay": "0", "directStream": "0", "hasMDE": "1", "offset": "\(Int(max(0, offset)))",
            "musicBitrate": "192", "audioBitrate": "192",
            "session": "\(clientId)-clip-\(key)-\(Int(offset))",
            "X-Plex-Client-Identifier": clientId, "X-Plex-Product": product, "X-Plex-Platform": "iOS",
        ])
    }

    // MARK: play reporting, loves

    static func timeline(_ ep: PlexEndpoint, track: Track, state: String, time: Double) async {
        let u = url(ep, "/:/timeline", [
            "ratingKey": track.id, "key": "/library/metadata/\(track.id)", "state": state,
            "time": "\(Int(time * 1000))", "duration": "\(Int(track.duration * 1000))",
        ])
        _ = try? await data(request(u, token: ep.token, timeout: 10))
    }

    static func scrobble(_ ep: PlexEndpoint, key: String) async {
        let u = url(ep, "/:/scrobble", ["identifier": "com.plexapp.plugins.library", "key": key])
        _ = try? await data(request(u, token: ep.token, timeout: 10))
    }

    static func rate(_ ep: PlexEndpoint, key: String, loved: Bool) async {
        let u = url(ep, "/:/rate", ["identifier": "com.plexapp.plugins.library", "key": key, "rating": loved ? "10" : "-1"])
        _ = try? await data(request(u, token: ep.token, method: "PUT", timeout: 10))
    }

    // MARK: lyrics

    /// Lyrics from Plex (LRC or plain text), or nil
    static func lyrics(_ ep: PlexEndpoint, key: String) async -> String? {
        guard let mc = try? await container(ep, "/library/metadata/\(key)", timeout: 10),
              let item = mc.arr("Metadata").first else { return nil }
        for media in item.arr("Media") {
            for part in media.arr("Part") {
                for s in part.arr("Stream") where Int(s.num("streamType") ?? 0) == 4 {
                    guard let k = s.str("key") else { continue }
                    let r = request(url(ep, k), token: ep.token, timeout: 10, accept: "text/plain")
                    if let d = try? await data(r), let txt = String(data: d, encoding: .utf8), !txt.isEmpty {
                        // some servers wrap it in JSON
                        if txt.hasPrefix("{"), let j = try? JSONSerialization.jsonObject(with: d) as? JSON,
                           let mc = j["MediaContainer"] as? JSON {
                            let lines = mc.arr("Lyrics").first?.arr("Line") ?? []
                            let text = lines.compactMap { l -> String? in
                                let t = l.arr("Span").compactMap { $0.str("text") }.joined()
                                if let ms = l.num("startOffset") {
                                    let s = ms / 1000
                                    return String(format: "[%02d:%05.2f]%@", Int(s) / 60, s.truncatingRemainder(dividingBy: 60), t)
                                }
                                return t
                            }.joined(separator: "\n")
                            if !text.isEmpty { return text }
                        } else {
                            return txt
                        }
                    }
                }
            }
        }
        return nil
    }

    /// Lyrics from LRCLIB (a free public lyrics database)
    static func lrclib(_ t: Track) async -> String? {
        var c = URLComponents(string: "https://lrclib.net/api/get")!
        c.queryItems = [
            URLQueryItem(name: "track_name", value: t.title),
            URLQueryItem(name: "artist_name", value: t.artist),
            URLQueryItem(name: "album_name", value: t.album),
            URLQueryItem(name: "duration", value: "\(Int(t.duration.rounded()))"),
        ]
        guard let u = c.url else { return nil }
        var r = URLRequest(url: u, timeoutInterval: 10)
        r.setValue("Player/1.0", forHTTPHeaderField: "User-Agent")
        guard let result = try? await URLSession.shared.data(for: r),
              (result.1 as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: result.0) as? JSON else { return nil }
        if let s = j.str("syncedLyrics"), !s.isEmpty { return s }
        if let s = j.str("plainLyrics"), !s.isEmpty { return s }
        return nil
    }
}
