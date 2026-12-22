import SwiftUI

/// One person using Player on this Plex account. The same profile can be opened on the website on a PC:
/// both keep it in the "Player sync" playlist on the Plex server, under its cloud id (`cid`).
struct LocalProfile: Codable, Identifiable, Hashable {
    var id: String
    var cid: String
    var name: String
    var color: Int
    var pin: String            // sha256("player-pin:" + pin), hex — empty for no PIN
    var created: Double
    /// a small JPEG (base64) that friends and your other devices see; the sharp copy stays on this phone
    var photo: String?

    var hasPin: Bool { !pin.isEmpty }
    var initial: String { String(name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased() }
    var gradient: [Color] { ProfileColors.gradient(color) }
}

enum ProfileColors {
    /// the website's account colours, in the same order
    static let all: [(String, String)] = [
        ("#ff4e6a", "#ff9a5a"), ("#7b5cff", "#3fa8ff"), ("#00c48c", "#00a3c4"), ("#ffb400", "#ff6a00"),
        ("#ff5ac8", "#8f5cff"), ("#3d7bff", "#00e0c6"), ("#e94057", "#8a2387"), ("#20bf55", "#01baef"),
    ]
    static func gradient(_ i: Int) -> [Color] {
        let c = all[((i % all.count) + all.count) % all.count]
        return [Color(hex: c.0), Color(hex: c.1)]
    }
}

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        let v = UInt64(s, radix: 16) ?? 0
        self.init(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }
}

/// A playlist that belongs to a profile (not to the Plex server). Same shape as the website's.
struct UserPlaylist: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var trackIds: [String]     // the website's song ids ("px…")
    var created: Double
    var updated: Double
    var desc: String?
    /// a cover you picked (small JPEG, base64): goes to your other devices; a sharp copy stays on this phone
    var cover: String?
    /// friends and the other people on this Plex server can see it
    var isPublic: Bool?
    /// the order before the DJ sorted it, for Undo (stays on this phone)
    var undoOrder: [String]?

    static func make(_ name: String, trackIds: [String] = []) -> UserPlaylist {
        let now = Date().timeIntervalSince1970 * 1000
        return UserPlaylist(id: "pl" + String(Int64(now), radix: 36), name: name, trackIds: trackIds, created: now, updated: now)
    }
}

/// Everything a profile keeps on this phone.
struct ProfileData: Codable {
    var likes: [String] = []                 // website song ids, newest first
    var likedAt: [String: Double] = [:]
    var unliked: [String: Double] = [:]      // so a like removed here isn't brought back by the cloud
    var playlists: [UserPlaylist] = []
    var plDeleted: [String: Double] = [:]
    var history: [String] = []               // Plex rating keys, newest first
    var pulledAt: Double = 0                 // the cloud copy we last merged
    var pushedAt: Double = 0
    var seeded = false                       // Liked Songs filled from Plex ratings once
    var plays: [Play] = []                   // every song started, oldest first (for Replay and "On repeat")
    var hidden: [String] = []                // Plex rating keys the DJ and radio leave out

    init() {}

    // every field optional when reading, so adding fields later never loses anyone's data
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        likes = (try? c.decodeIfPresent([String].self, forKey: .likes)) ?? []
        likedAt = (try? c.decodeIfPresent([String: Double].self, forKey: .likedAt)) ?? [:]
        unliked = (try? c.decodeIfPresent([String: Double].self, forKey: .unliked)) ?? [:]
        playlists = (try? c.decodeIfPresent([UserPlaylist].self, forKey: .playlists)) ?? []
        plDeleted = (try? c.decodeIfPresent([String: Double].self, forKey: .plDeleted)) ?? [:]
        history = (try? c.decodeIfPresent([String].self, forKey: .history)) ?? []
        pulledAt = (try? c.decodeIfPresent(Double.self, forKey: .pulledAt)) ?? 0
        pushedAt = (try? c.decodeIfPresent(Double.self, forKey: .pushedAt)) ?? 0
        seeded = (try? c.decodeIfPresent(Bool.self, forKey: .seeded)) ?? false
        plays = (try? c.decodeIfPresent([Play].self, forKey: .plays)) ?? []
        hidden = (try? c.decodeIfPresent([String].self, forKey: .hidden)) ?? []
    }
}

/// one song started: its Plex rating key, when (seconds since 1970), and how long it was really listened to
/// (seconds of actual playing: pauses and the rest of a skipped song don't count; nil on listens saved before this)
struct Play: Codable, Hashable {
    var k: String
    var t: Double
    var s: Double?
}

// MARK: - friends

struct FriendMe: Codable, Hashable {
    var id: String
    var name: String?
    var bio: String?
    var song: SharedSong?      // your profile song (song.at = where its clip starts)
    var since: Double?
    var last: String?
    var selfKey: String?
    var alts: [String]?
    var altSelf: [String]?
}

struct NowPlayingStatus: Codable, Hashable {
    var title: String
    var artist: String
}

struct Friend: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var key: String
    var kid: String
    var color: String?
    var added: Double?
    var via: String?
    var nick: String?
    var unread: Int?
    var np: NowPlayingStatus?
    var npAt: Double?
    var bio: String?
    var song: SharedSong?
    /// their profile photo (small JPEG, base64), sent with their name
    var photo: String?

    var shownName: String { (nick?.isEmpty == false ? nick : nil) ?? (name.isEmpty ? "Friend" : name) }
    var tint: Color { Color(hex: color ?? FriendColors.forId(id)) }
}

enum FriendColors {
    static let all = ["#ff375f", "#ff9f0a", "#30d158", "#0a84ff", "#bf5af2", "#64d2ff", "#ffd60a", "#5e5ce6"]
    /// same as the website's colorFor()
    static func forId(_ id: String) -> String {
        var h: Int32 = 0
        for c in id.utf16 { h = h &* 31 &+ Int32(c) }
        return all[Int(abs(Int64(h)) % Int64(all.count))]
    }
}

struct PendingInvite: Codable, Hashable {
    var key: String
    var kid: String
    var at: Double
    var via: String?
}

struct SharedSong: Codable, Hashable {
    var title: String
    var artist: String
    var album: String?
    var year: Int?
    var duration: Double?
    var at: Double?
}

struct ChatMessage: Codable, Identifiable, Hashable {
    var mid: String
    var at: Double
    var from: String
    var type: String
    var text: String?
    var note: String?
    var song: SharedSong?
    /// a playlist someone sent
    var pl: PlaylistWire?
    var state: String?
    var id: String { mid }
}

/// A playlist as it travels: in a chat, in a link, or as a friend's public playlist.
/// Songs go as [website id, title, artist] so they're found on the same server instantly and by name on another.
struct PlaylistWire: Codable, Hashable, Identifiable {
    var i: String                // the playlist's id on its owner's side
    var n: String                // name
    var o: String?               // whose it is
    var at: Double?              // last change (ms since 1970)
    var c: String?               // small cover (base64 JPEG)
    var total: Int?              // songs in it (z can hold fewer, to fit in a message)
    var z: String?               // base64 gzip of JSON [[id, title, artist], ...]
    var ids: [String]?           // website song ids only (people on this same Plex server)
    var id: String { (o ?? "") + "/" + i }
}

struct FriendsState: Codable {
    var me: FriendMe?
    var list: [Friend] = []
    var pending: [PendingInvite] = []
    var removed: [String: Double] = [:]
}
