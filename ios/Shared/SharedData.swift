import Foundation

/// What the app shares with its widgets (and with Siri): a small snapshot in the app group's folder.
/// The app writes it; widgets and the Siri playlist picker read it.
enum SharedBox {
    static let defaultGroup = "group.com.dsogh.player"

    /// AltStore / SideStore give the app group a new name when they sign the app (SideStore: the name plus your
    /// team ID). Old AltStore leaves it in Info.plist (ALTAppGroups); SideStore only puts it in the signing profile.
    /// So: look in both, for the widget and for the app around it, then guess from the team ID.
    static var groupIds: [String] {
        var ids: [String] = []
        let own = Bundle.main.bundleURL
        let appURL = own.deletingLastPathComponent().deletingLastPathComponent()
        let bundles = appURL.pathExtension == "app" ? [own, appURL] : [own]
        var teams: [String] = []
        for b in bundles {
            if let info = NSDictionary(contentsOf: b.appendingPathComponent("Info.plist")) {
                if let g = info["ALTAppGroups"] as? [String] { ids += g }
                if let bid = info["CFBundleIdentifier"] as? String, b == appURL || appURL.pathExtension != "app" {
                    ids.append("group." + bid)
                }
            }
            let p = profile(b)
            ids += p.groups
            teams += p.teams
        }
        if let bid = Bundle.main.bundleIdentifier, appURL.pathExtension != "app" { ids.append("group." + bid) }
        for t in teams { ids.append(defaultGroup + "." + t) }
        ids.append(defaultGroup)
        var seen = Set<String>()
        return ids.filter { !$0.contains("*") && seen.insert($0).inserted }
    }

    /// a bundle's embedded.mobileprovision, as a dictionary
    private static func provision(_ bundle: URL) -> [String: Any]? {
        guard let d = try? Data(contentsOf: bundle.appendingPathComponent("embedded.mobileprovision")),
              let s = d.range(of: Data("<?xml".utf8)),
              let e = d.range(of: Data("</plist>".utf8), in: s.lowerBound..<d.endIndex)
        else { return nil }
        return try? PropertyListSerialization.propertyList(from: d.subdata(in: s.lowerBound..<e.upperBound), format: nil) as? [String: Any]
    }

    /// the app groups and team in a bundle's embedded.mobileprovision
    private static func profile(_ bundle: URL) -> (groups: [String], teams: [String]) {
        guard let p = provision(bundle) else { return ([], []) }
        let ent = p["Entitlements"] as? [String: Any]
        return ((ent?["com.apple.security.application-groups"] as? [String]) ?? [], (p["TeamIdentifier"] as? [String]) ?? [])
    }

    /// How SideStore signed the widget. With "Keep App Extensions (Use Main Profile)" the widget is signed as if it
    /// were Player itself, and iOS then doesn't run its buttons (or, it seems, Player's Siri actions).
    enum WidgetSigning { case own, sharesPlayers, noWidget, unknown }

    static var widgetSigning: WidgetSigning {
        guard let plugins = Bundle.main.builtInPlugInsURL,
              let appex = (try? FileManager.default.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil))?
                .first(where: { $0.pathExtension == "appex" })
        else { return .noWidget }
        guard let bid = NSDictionary(contentsOf: appex.appendingPathComponent("Info.plist"))?["CFBundleIdentifier"] as? String,
              let appId = (provision(appex)?["Entitlements"] as? [String: Any])?["application-identifier"] as? String
        else { return .unknown }
        if appId.hasSuffix("." + bid) { return .own }
        if let main = Bundle.main.bundleIdentifier, appId.hasSuffix("." + main) { return .sharesPlayers }
        return .unknown
    }

    /// which group is in use (for the Siri & Shortcuts page)
    static var groupInUse: String?

    static let dir: URL? = {
        for id in groupIds {
            if let u = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) {
                groupInUse = id
                return u
            }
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

    // set in Player › Settings › Widgets (optional: older snapshots don't have them)
    var look: String?             // "artwork", "accent", "dark"
    var showButtons: Bool?
    var showNext: Bool?
    var quick: [String]?          // four of "dj", "liked", "shuffle", "resume", "playlist:<id>"
    /// until when Player is awake in the background, so widget buttons work without opening it
    var awakeUntil: Double?
}

/// Widget buttons talk to Player through a small mailbox in the shared folder plus a system-wide ping
enum WidgetMailbox {
    static let ping = "com.dsogh.player.widgetcmd"

    struct Command: Codable {
        var cmd: String
        var at: Double
    }

    private static var url: URL? { SharedBox.file("commands.json") }

    /// from the widget: leave the command and ping Player
    static func send(_ cmd: String) {
        var l = read()
        l.append(Command(cmd: cmd, at: Date().timeIntervalSince1970))
        write(Array(l.suffix(10)))
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(ping as CFString), nil, nil, true)
    }

    /// in the app: what's waiting (and empty the mailbox)
    static func take() -> [Command] {
        let l = read()
        if !l.isEmpty { write([]) }
        return l
    }

    private static func read() -> [Command] {
        guard let url, let d = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Command].self, from: d)) ?? []
    }

    private static func write(_ l: [Command]) {
        guard let url, let d = try? JSONEncoder().encode(l) else { return }
        try? d.write(to: url, options: .atomic)
    }
}

/// What a widget tap does: opens Player with an action (works on every install, no App Intents needed)
enum WidgetLinks {
    static func action(_ what: String) -> URL { URL(string: "dsoghplayer://do/\(what)")! }
    static let toggle = action("toggle")
    static let next = action("next")
    static let previous = action("previous")
    static let nowPlaying = URL(string: "dsoghplayer://nowplaying")!
}

/// A short record of what Siri, Shortcuts and the widgets asked for and where it ran, shown on the Siri page
enum IntentLog {
    #if WIDGET
    static let place = "widget"
    #else
    static let place = "app"
    #endif

    private static var url: URL? { SharedBox.file("intents.log") }

    static func add(_ what: String) {
        let f = DateFormatter()
        f.dateFormat = "MMM d HH:mm:ss"
        let line = "\(f.string(from: Date())) · \(place) · \(what)"
        var lines = read()
        lines.append(line)
        let text = lines.suffix(30).joined(separator: "\n")
        if let url { try? text.write(to: url, atomically: true, encoding: .utf8) }
        UserDefaults.standard.set(text, forKey: "intentLog-\(place)")
    }

    static func read() -> [String] {
        if let url, let s = try? String(contentsOf: url, encoding: .utf8) { return s.split(separator: "\n").map(String.init) }
        return (UserDefaults.standard.string(forKey: "intentLog-\(place)") ?? "").split(separator: "\n").map(String.init)
    }
}
