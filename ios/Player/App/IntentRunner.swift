import AppIntents
import UIKit

/// Does what Siri, the widgets' buttons and the Home Screen quick actions ask for, inside the app.
/// (iOS wakes the app in the background for these, so music starts without opening it.)
@MainActor
enum IntentRunner {
    private static var app: AppModel { AppModel.shared }

    /// the library is loaded and a profile is open (a profile with a PIN has to be opened in the app first)
    static func ready() async -> Bool {
        for _ in 0..<60 {
            if !app.library.tracks.isEmpty, app.profiles.active != nil { return true }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return !app.library.tracks.isEmpty
    }

    /// why nothing can play yet, or nil when it can
    static func notReady() async -> String? {
        IntentLog.add("checking: signed in \(app.account?.server != nil), songs \(app.library.tracks.count), profile \(app.profiles.active?.name ?? "none")")
        if app.account?.server == nil { return "Open Player and sign in to Plex first." }
        if await ready() { return nil }
        if app.profiles.active == nil, !app.profiles.profiles.isEmpty { return "Open Player and pick your profile first." }
        return "Your library is still loading. Open Player once, then try again."
    }

    /// waits a moment for music to actually start, and says so
    static func started(_ what: String) async -> String {
        defer { IntentLog.add("playing: \(app.player.isPlaying), song: \(app.player.current?.title ?? "none")") }
        for _ in 0..<40 {
            if app.player.isPlaying { return what }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return app.player.current == nil ? "Couldn't start the music. Open Player and try again." : "\(what) It's loading."
    }

    @discardableResult
    static func togglePlay() async -> String {
        if app.player.current == nil {
            if let why = await notReady() { return why }
            if app.player.current == nil { return await startDJ() }
        }
        let was = app.player.isPlaying
        app.player.togglePlay()
        return was ? "Paused." : await started("Playing.")
    }

    @discardableResult
    static func next() async -> String {
        guard app.player.current != nil else { return "Nothing's playing." }
        app.player.next()
        return "Next song."
    }

    @discardableResult
    static func previous() async -> String {
        guard app.player.current != nil else { return "Nothing's playing." }
        app.player.previous()
        return "Going back."
    }

    @discardableResult
    static func quickPlay(_ kind: QuickKind, playlistId: String?) async -> String {
        if let why = await notReady() { return why }
        let lib = app.library, p = app.player
        switch kind {
        case .dj:
            return await startDJ()
        case .liked:
            let t = lib.likedTracks
            if t.isEmpty { return await startDJ() }
            p.play(t, from: "Liked Songs", shuffle: true)
            return await started("Playing your Liked Songs.")
        case .shuffle:
            p.play(Array(lib.tracks.shuffled().prefix(400)), from: "Your library")
            return await started("Shuffling your library.")
        case .playlist:
            if let id = playlistId, let pl = lib.userPlaylist(id), !lib.tracks(in: pl).isEmpty {
                p.play(lib.tracks(in: pl), from: pl.name)
                return await started("Playing \(pl.name).")
            }
            return await startDJ()
        case .resume:
            if p.current == nil { return await startDJ() }
            if !p.isPlaying { p.resume() }
            return await started("Playing.")
        }
    }

    /// starts the DJ and says how it went
    @discardableResult
    static func startDJ() async -> String {
        guard startDJSet() else { return "There's nothing in your library to play yet." }
        return await started("Starting the DJ.")
    }

    /// a DJ set from what you like and play most, topped up from the whole library
    @discardableResult
    static func startDJSet() -> Bool {
        let lib = app.library
        var seen = Set<String>()
        var pool: [Track] = []
        for t in lib.likedTracks + lib.onRepeat + lib.history.compactMap({ lib.trackById[$0] }) where seen.insert(t.id).inserted {
            pool.append(t)
        }
        if pool.count < 40 {
            for t in lib.tracks.shuffled().prefix(200) where seen.insert(t.id).inserted { pool.append(t) }
        }
        guard !pool.isEmpty else { return false }
        app.player.startDJ(Array(pool.shuffled().prefix(120)), from: "DJ")
        return true
    }

    // MARK: finding what was said

    /// "Blinding Lights", "Blinding Lights by The Weeknd", "something by Drake"
    static func findSongs(_ said: String) -> [Track] {
        let lib = app.library
        var title = said, artist: String?
        if let r = said.range(of: " by ", options: [.caseInsensitive, .backwards]) {
            title = String(said[..<r.lowerBound])
            artist = String(said[r.upperBound...])
        }
        let nt = LibraryStore.norm(title), na = artist.map(LibraryStore.norm)
        var scored: [(Track, Int)] = []
        for t in lib.tracks {
            let tt = LibraryStore.norm(t.title)
            var s = 0
            if tt == nt { s += 6 } else if !nt.isEmpty, tt.contains(nt) || nt.contains(tt), tt.count > 2 { s += 3 } else { continue }
            if let na {
                let ta = LibraryStore.norm(t.artist)
                if ta == na { s += 5 } else if ta.contains(na) || na.contains(ta) { s += 3 } else { s -= 3 }
            }
            if lib.isLiked(t) { s += 1 }
            scored.append((t, s))
        }
        return scored.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// an artist matching what was said, with their songs
    static func findArtist(_ said: String) -> (name: String, tracks: [Track])? {
        let lib = app.library
        var name = said
        for prefix in ["songs by ", "music by ", "some ", "the artist "] where name.lowercased().hasPrefix(prefix) {
            name = String(name.dropFirst(prefix.count))
        }
        let n = LibraryStore.norm(name)
        guard !n.isEmpty, let a = lib.artists.first(where: { LibraryStore.norm($0.title) == n }) else { return nil }
        let tracks = lib.tracksByArtist[a.id] ?? []
        return tracks.isEmpty ? nil : (a.title, tracks)
    }
}

// MARK: - links that do something (widgets, and Shortcuts' "Open URLs")

/// dsoghplayer://do/dj · liked · shuffle · resume · toggle · next · previous · playlist/<id or name>
/// dsoghplayer://do/song?q=<song or artist> · dsoghplayer://do/queue?q=<song>
enum URLActions {
    @MainActor
    static func handle(_ url: URL) -> Bool {
        guard url.scheme == "dsoghplayer", url.host == "do" else { return false }
        let parts = url.pathComponents.filter { $0 != "/" }
        let what = parts.first?.lowercased() ?? ""
        let rest = parts.dropFirst().joined(separator: "/")
        let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value ?? rest
        IntentLog.add("link: \(what) \(q)")
        Task { @MainActor in
            let said = await perform(what, q)
            IntentLog.add("→ \(said)")
            AppModel.shared.showToast(said)
        }
        return true
    }

    /// does one action ("dj", "toggle", "playlist" + id or name, "song" + words…) and says how it went
    @MainActor
    static func perform(_ what: String, _ q: String) async -> String {
        let app = AppModel.shared
        var said: String
        switch what {
        case "toggle", "playpause": said = await IntentRunner.togglePlay()
        case "next", "skip": said = await IntentRunner.next()
        case "previous", "back": said = await IntentRunner.previous()
        case "liked": said = await IntentRunner.quickPlay(.liked, playlistId: nil)
        case "shuffle": said = await IntentRunner.quickPlay(.shuffle, playlistId: nil)
        case "resume", "play": said = await IntentRunner.quickPlay(.resume, playlistId: nil)
        case "playlist":
            if let why = await IntentRunner.notReady() { said = why; break }
            let lib = app.library
            let pl = lib.userPlaylist(q) ?? lib.userPlaylists.first { $0.name.caseInsensitiveCompare(q) == .orderedSame }
                ?? lib.userPlaylists.first { $0.name.localizedCaseInsensitiveContains(q) }
            said = await IntentRunner.quickPlay(.playlist, playlistId: pl?.id)
        case "song", "artist":
            if let why = await IntentRunner.notReady() { said = why; break }
            if let a = IntentRunner.findArtist(q) {
                app.player.playDJSet(a.tracks, from: "\(a.name) mix")
                said = "Mixing \(a.name)."
            } else if let t = IntentRunner.findSongs(q).first {
                app.player.startRadio(t)
                said = "Playing \(t.title)."
            } else {
                said = "Couldn’t find “\(q)” in your library"
            }
        case "queue":
            if let why = await IntentRunner.notReady() { said = why; break }
            if let t = IntentRunner.findSongs(q).first {
                app.player.addToQueue([t])
                said = "Added \(t.title) to play next"
            } else {
                said = "Couldn’t find “\(q)” in your library"
            }
        case "like":
            guard let t = app.player.current else { said = "Nothing's playing right now."; break }
            if app.library.isLiked(t) { said = "\(t.title) is already in your Liked Songs."; break }
            app.library.toggleLike(t, ep: app.endpoint)
            said = "Added \(t.title) to your Liked Songs."
        case "addto":
            guard let t = app.player.current else { said = "Nothing's playing right now."; break }
            let lib = app.library
            guard let pl = lib.userPlaylists.first(where: { $0.name.caseInsensitiveCompare(q) == .orderedSame })
                    ?? lib.userPlaylists.first(where: { $0.name.localizedCaseInsensitiveContains(q) }) else {
                said = "Couldn’t find a playlist called “\(q)”"; break
            }
            let n = lib.add([t], to: pl.id)
            said = n == 0 ? "\(t.title) is already in \(pl.name)." : "Added \(t.title) to \(pl.name)."
        case "radio":
            guard let t = app.player.current else { said = "Nothing's playing right now."; break }
            app.player.startRadio(t)
            said = "Playing more like \(t.title)."
        case "sleep":
            let mins = Int(q.filter(\.isNumber)) ?? 30
            app.player.setSleep(minutes: mins)
            said = "Music stops in \(mins) minutes."
        case "whatsplaying", "nowplaying":
            guard let t = app.player.current else { said = "Nothing's playing right now."; break }
            app.player.showNowPlaying = true
            said = "\(t.title) by \(t.artist)"
        default: said = await IntentRunner.startDJ()
        }
        return said
    }
}

// MARK: - Home Screen quick actions (press and hold the app icon)

@MainActor
enum QuickActions {
    static func handle(_ type: String) {
        let app = AppModel.shared
        switch type.components(separatedBy: ".").last ?? "" {
        case "search":
            app.player.showNowPlaying = false
            app.tab = 1
        case "liked":
            Task { await IntentRunner.quickPlay(.liked, playlistId: nil) }
        case "resume":
            Task { await IntentRunner.quickPlay(.resume, playlistId: nil) }
        default:
            Task { await IntentRunner.quickPlay(.dj, playlistId: nil) }
        }
    }
}

/// Only here to hear the quick actions: SwiftUI still runs the window.
final class QuickActionSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        if let item = connectionOptions.shortcutItem {
            let type = item.type
            Task { @MainActor in
                // the app just launched: give it a moment to open the library
                try? await Task.sleep(nanoseconds: 600_000_000)
                QuickActions.handle(type)
            }
        }
    }

    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        let type = shortcutItem.type
        Task { @MainActor in QuickActions.handle(type) }
        completionHandler(true)
    }
}
