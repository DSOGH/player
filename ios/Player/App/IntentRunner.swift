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

    static func togglePlay() async {
        if app.player.current == nil {
            _ = await ready()
            if app.player.current == nil { startDJ(); return }
        }
        app.player.togglePlay()
    }

    static func next() async {
        guard app.player.current != nil else { return }
        app.player.next()
    }

    static func previous() async {
        guard app.player.current != nil else { return }
        app.player.previous()
    }

    static func quickPlay(_ kind: QuickKind, playlistId: String?) async {
        guard await ready() else { return }
        let lib = app.library, p = app.player
        switch kind {
        case .dj:
            startDJ()
        case .liked:
            let t = lib.likedTracks
            if t.isEmpty { startDJ() } else { p.play(t, from: "Liked Songs", shuffle: true) }
        case .shuffle:
            p.play(Array(lib.tracks.shuffled().prefix(400)), from: "Your library")
        case .playlist:
            if let id = playlistId, let pl = lib.userPlaylist(id), !lib.tracks(in: pl).isEmpty {
                p.play(lib.tracks(in: pl), from: pl.name)
            } else {
                startDJ()
            }
        case .resume:
            if p.current == nil { startDJ() } else if !p.isPlaying { p.resume() }
        }
    }

    /// a DJ set from what you like and play most, topped up from the whole library
    static func startDJ() {
        let lib = app.library
        var seen = Set<String>()
        var pool: [Track] = []
        for t in lib.likedTracks + lib.onRepeat + lib.history.compactMap({ lib.trackById[$0] }) where seen.insert(t.id).inserted {
            pool.append(t)
        }
        if pool.count < 40 {
            for t in lib.tracks.shuffled().prefix(200) where seen.insert(t.id).inserted { pool.append(t) }
        }
        guard !pool.isEmpty else { return }
        app.player.startDJ(Array(pool.shuffled().prefix(120)), from: "DJ")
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
