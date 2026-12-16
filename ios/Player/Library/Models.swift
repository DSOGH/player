import Foundation

struct Track: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var artist: String
    var album: String
    var albumArtist: String
    var albumKey: String
    var artistKey: String
    var index: Int
    var disc: Int
    var year: Int
    var duration: Double
    var partKey: String
    var container: String
    var codec: String
    var thumb: String?
    var addedAt: Double
    var genre: String
    var rating: Double
    var bitrate: Int

    var formatBadge: String? {
        switch codec {
        case "flac", "alac": return "Lossless"
        default: return nil
        }
    }
}

struct Album: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var artist: String
    var artistKey: String
    var year: Int
    var thumb: String?
    var addedAt: Double
    var genre: String
}

struct Artist: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var thumb: String?
}

struct Playlist: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var count: Int
    var thumb: String?
    var duration: Double
    var smart: Bool
}

struct Genre: Identifiable, Hashable {
    var name: String
    var count: Int
    var id: String { name }
}

/// What gets saved to disk between launches
struct LibrarySnapshot: Codable {
    var tracks: [Track]
    var albums: [Album]
    var artists: [Artist]
    var playlists: [Playlist]
    var likes: [String]
    var syncedAt: Double
}
