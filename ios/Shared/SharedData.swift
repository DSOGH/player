import Foundation

/// What the app shares with its widgets (and with Siri): a small snapshot in the app group's folder.
/// The app writes it; widgets and the Siri playlist picker read it.
enum SharedBox {
    static let defaultGroup = "group.com.dsogh.player"

    /// AltStore / SideStore give the app group a new name when they sign the app, and leave the real one in
    /// Info.plist (ALTAppGroups). A widget looks in its own Info.plist, then in the app's.
    static var groupIds: [String] {
        var ids: [String] = []
        if let g = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] { ids += g }
        let appURL = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        if appURL.pathExtension == "app", let info = NSDictionary(contentsOf: appURL.appendingPathComponent("Info.plist")),
           let g = info["ALTAppGroups"] as? [String] { ids += g }
        ids.append(defaultGroup)
        return ids
    }

    static let dir: URL? = {
        for id in groupIds {
            if let u = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) { return u }
        }
        return nil
    }()

    static var available: Bool { dir != nil }

    static func file(_ name: String) -> URL? { dir?.appendingPathComponent(name) }

    static func read() -> WidgetSnapshot? {
        guard let u = file("widget.json"), let d = try? Data(contentsOf: u) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: d)
    }

    static func write(_ s: WidgetSnapshot) {
        guard let u = file("widget.json"), let d = try? JSONEncoder().encode(s) else { return }
        try? d.write(to: u, options: .atomic)
    }

    static func imageData(_ name: String?) -> Data? {
        guard let name, let u = file(name) else { return nil }
        return try? Data(contentsOf: u)
    }
}

/// Everything a widget shows
struct WidgetSnapshot: Codable {
    struct List: Codable, Hashable {
        var id: String
        var name: String
        var count: Int
        var art: String?          // picture file in the group folder
    }

    var updated: Double = 0
    var title: String?
    var artist: String?
    var album: String?
    var playing = false
    var art: String?              // now playing artwork file
    var accent: [Double] = [1, 0.18, 0.33]
    var nextTitle: String?
    var mix: String?              // the next transition, e.g. "Echo out"
    var playingFrom: String?
    var profile: String?
    var playlists: [List] = []
    var likedCount = 0
    var minutesMonth = 0
    var playsMonth = 0
    var topSong: String?
    var topSongArtist: String?
    var topSongArt: String?
    var topArtist: String?
    var topArtistPlays = 0
    var signedIn = false
}
