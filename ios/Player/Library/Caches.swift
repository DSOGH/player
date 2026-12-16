import AVFoundation
import CryptoKit
import SwiftUI
import UIKit

/// Song files downloaded from Plex. The DJ engine needs the whole file to mix (beat-matching
/// and analysis), so the current and the next song are kept here, plus recently played ones.
actor TrackCache {
    static let shared = TrackCache()

    private var inflight: [String: Task<URL, Error>] = [:]
    private let dir: URL = {
        let d = FileManager.caches.appendingPathComponent("tracks", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    /// formats iOS decodes on its own; anything else is converted to MP3 by the Plex server
    static let decodable: Set<String> = ["mp3", "flac", "m4a", "mp4", "aac", "alac", "wav", "aif", "aiff", "aifc", "caf"]

    static func needsTranscode(_ t: Track) -> Bool {
        if t.container.isEmpty { return false }
        return !decodable.contains(t.container)
    }

    private static func safe(_ id: String) -> String {
        id.components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
    }

    private func originalURL(_ t: Track) -> URL {
        var ext = t.container.isEmpty ? "audio" : t.container
        if ext == "mp4" { ext = "m4a" }
        return dir.appendingPathComponent("\(Self.safe(t.id)).\(ext)")
    }

    private func transcodedURL(_ t: Track) -> URL {
        dir.appendingPathComponent("\(Self.safe(t.id)).tc.mp3")
    }

    /// the local file, if it's already downloaded
    func cached(_ t: Track) -> URL? {
        for u in [originalURL(t), transcodedURL(t)] where FileManager.default.fileExists(atPath: u.path) { return u }
        return nil
    }

    func fetch(_ t: Track, ep: PlexEndpoint) async throws -> URL {
        if let u = cached(t) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: u.path)
            return u
        }
        if let task = inflight[t.id] { return try await task.value }
        let orig = originalURL(t), tc = transcodedURL(t)
        let task = Task<URL, Error> {
            if !Self.needsTranscode(t) {
                if (try? await Self.download(PlexAPI.partURL(ep, partKey: t.partKey), to: orig, token: ep.token)) != nil {
                    if (try? AVAudioFile(forReading: orig)) != nil { return orig }
                    try? FileManager.default.removeItem(at: orig)
                }
            }
            // the phone can't play this format (or the original failed): let Plex convert it
            try await Self.download(PlexAPI.transcodeURL(ep, key: t.id, bitrate: 320), to: tc, token: ep.token)
            _ = try AVAudioFile(forReading: tc)
            return tc
        }
        inflight[t.id] = task
        do {
            let u = try await task.value
            inflight[t.id] = nil
            prune()
            return u
        } catch {
            inflight[t.id] = nil
            throw error
        }
    }

    /// A small (96 kbps MP3) copy just for measuring tempo / key, used to plan DJ sets ahead.
    func fetchLite(_ t: Track, ep: PlexEndpoint) async throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("lite-\(Self.safe(t.id)).mp3")
        try await Self.download(PlexAPI.transcodeURL(ep, key: t.id, bitrate: 96), to: u, token: ep.token)
        return u
    }

    static func download(_ url: URL, to dest: URL, token: String) async throws {
        var req = URLRequest(url: url, timeoutInterval: 60)
        for (k, v) in PlexAPI.headers(token) { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue("*/*", forHTTPHeaderField: "Accept")
        let (tmp, resp) = try await URLSession.shared.download(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            try? FileManager.default.removeItem(at: tmp)
            throw PlexError.http(code)
        }
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
    }

    func sizeOnDisk() -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    func clear() {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for f in files { try? FileManager.default.removeItem(at: f) }
    }

    /// keep the cache under the size limit, oldest first (the newest few are always kept)
    private func prune() {
        let limit = Int64(UserDefaults.standard.double(forKey: "cacheLimitGB") * 1_073_741_824)
        guard limit > 0 else { return }
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)) ?? []
        var list = files.map { u -> (URL, Int64, Date) in
            let v = try? u.resourceValues(forKeys: Set(keys))
            return (u, Int64(v?.fileSize ?? 0), v?.contentModificationDate ?? .distantPast)
        }
        var total = list.reduce(0) { $0 + $1.1 }
        guard total > limit else { return }
        list.sort { $0.2 < $1.2 }
        for (u, size, _) in list.dropLast(4) where total > limit {
            try? FileManager.default.removeItem(at: u)
            total -= size
        }
    }
}

/// Artwork from Plex, kept in memory and on disk.
final class ImageCache {
    static let shared = ImageCache()
    private let mem = NSCache<NSString, UIImage>()
    private let dir: URL = {
        let d = FileManager.caches.appendingPathComponent("art", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    init() { mem.countLimit = 400 }

    private func key(_ thumb: String, _ size: Int) -> String {
        let digest = SHA256.hash(data: Data("\(thumb)@\(size)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func memory(_ thumb: String, size: Int) -> UIImage? { mem.object(forKey: key(thumb, size) as NSString) }

    func image(_ thumb: String, size: Int, ep: PlexEndpoint) async -> UIImage? {
        let k = key(thumb, size)
        if let img = mem.object(forKey: k as NSString) { return img }
        let file = dir.appendingPathComponent(k + ".jpg")
        if let data = try? Data(contentsOf: file), let img = UIImage(data: data) {
            mem.setObject(img, forKey: k as NSString)
            return img
        }
        let url = thumb.hasPrefix("http") ? URL(string: thumb) : PlexAPI.artURL(ep, thumb: thumb, size: size)
        guard let url, let result = try? await URLSession.shared.data(from: url),
              (result.1 as? HTTPURLResponse)?.statusCode == 200,
              let img = UIImage(data: result.0) else { return nil }
        let data = result.0
        let prepared = img.preparingForDisplay() ?? img
        mem.setObject(prepared, forKey: k as NSString)
        try? data.write(to: file)
        return prepared
    }
}
