import AppIntents
import Combine
import SwiftUI
import UIKit
import WidgetKit

/// Keeps the widgets up to date: what's playing, your playlists and this month's listening,
/// written to the app group's folder (only when something a widget shows has changed).
@MainActor
final class WidgetBridge {
    static let shared = WidgetBridge()

    private var bag: Set<AnyCancellable> = []
    private var task: Task<Void, Never>?
    private var lastKey = ""
    private var artFor: String?
    private var lastShortcutsUpdate: Date = .distantPast

    func start() {
        guard bag.isEmpty else { return }
        let app = AppModel.shared
        app.player.objectWillChange
            .debounce(for: .seconds(1.2), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.schedule() }
            .store(in: &bag)
        app.library.objectWillChange
            .debounce(for: .seconds(4), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.schedule(force: true) }
            .store(in: &bag)
        schedule(force: true)
    }

    func schedule(force: Bool = false) {
        task?.cancel()
        task = Task { [weak self] in await self?.write(force: force) }
    }

    private func write(force: Bool) async {
        guard SharedBox.available else { return }
        let app = AppModel.shared, p = app.player, lib = app.library
        var s = SharedBox.read() ?? WidgetSnapshot()
        s.signedIn = app.account?.server != nil
        s.profile = app.profiles.active?.name
        s.title = p.current?.title
        s.artist = p.current?.artist
        s.album = p.current?.album
        s.playing = p.isPlaying
        s.playingFrom = p.playingFrom.isEmpty ? nil : p.playingFrom
        s.nextTitle = p.nextTrack?.title
        s.mix = p.plan?.title
        let ui = UIColor(AccentStore.color)
        var r: CGFloat = 1, g: CGFloat = 0.2, b: CGFloat = 0.3, a: CGFloat = 1
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        s.accent = [Double(r), Double(g), Double(b)]

        let st = Settings.shared
        s.look = st.widgetLook
        s.showButtons = st.widgetButtons
        s.showNext = st.widgetNext
        s.quick = st.widgetQuick
        // while music plays Player is awake; after a pause, for a while; the widget's buttons work in place till then
        if !st.widgetKeepAwake {
            s.awakeUntil = nil      // buttons open Player and do it there
        } else if p.isPlaying {
            s.awakeUntil = Date().addingTimeInterval(3 * 3600).timeIntervalSince1970
        } else {
            s.awakeUntil = p.awakeUntil?.timeIntervalSince1970
        }
        let key = [s.title, s.artist, s.playing ? "1" : "0", s.nextTitle, s.mix, s.profile, s.awakeUntil == nil ? "z" : "a"].map { $0 ?? "" }.joined(separator: "|")
        guard force || key != lastKey else { return }

        // now playing artwork (a small copy)
        if let t = p.current, artFor != t.id, let thumb = t.thumb, let ep = app.endpoint,
           let img = await ImageCache.shared.image(thumb, size: 360, ep: ep) {
            artFor = t.id
            s.art = save(img, as: "np-\(String(stableHash(t.id), radix: 36)).jpg", replacing: s.art)
        } else if p.current == nil {
            s.art = nil
        }
        guard !Task.isCancelled else { return }

        if force {
            // playlists (for Quick Play and Siri), with a picture each
            var lists: [WidgetSnapshot.List] = []
            for pl in lib.userPlaylists.prefix(24) {
                var art: String?
                let name = "pl-\(String(stableHash(pl.id + (pl.cover ?? "")), radix: 36)).jpg"
                if SharedBox.file(name).map({ FileManager.default.fileExists(atPath: $0.path) }) == true {
                    art = name
                } else if let img = PlaylistCovers.image(pl.cover) {
                    art = save(img, as: name, replacing: nil)
                } else if let thumb = lib.tracks(in: pl).first?.thumb, let ep = app.endpoint,
                          let img = await ImageCache.shared.image(thumb, size: 240, ep: ep) {
                    art = save(img, as: name, replacing: nil)
                }
                lists.append(.init(id: pl.id, name: pl.name, count: pl.trackIds.count, art: art))
            }
            s.playlists = lists
            s.likedCount = lib.user.likes.count

            // this month's Replay
            let cal = Calendar.current
            let month = cal.date(from: cal.dateComponents([.year, .month], from: Date())) ?? Date()
            let rep = lib.replay(since: month)
            s.minutesMonth = rep.minutes
            s.playsMonth = rep.plays
            if let top = rep.songs.first {
                s.topSong = top.track.title
                s.topSongArtist = top.track.artist
                if let thumb = top.track.thumb, let ep = app.endpoint, let img = await ImageCache.shared.image(thumb, size: 300, ep: ep) {
                    s.topSongArt = save(img, as: "top.jpg", replacing: nil)
                }
            } else {
                s.topSong = nil
                s.topSongArt = nil
            }
            s.topArtist = rep.artists.first?.name
            s.topArtistPlays = rep.artists.first?.count ?? 0

            // Siri learns your playlist names (not too often)
            if Date().timeIntervalSince(lastShortcutsUpdate) > 60 {
                lastShortcutsUpdate = Date()
                PlayerShortcuts.updateAppShortcutParameters()
            }
        }
        guard !Task.isCancelled else { return }
        s.updated = Date().timeIntervalSince1970
        SharedBox.write(s)
        lastKey = key
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func save(_ img: UIImage, as name: String, replacing old: String?) -> String? {
        guard let u = SharedBox.file(name) else { return nil }
        let side: CGFloat = 300
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        let small = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: f).image { _ in
            let w = img.size.width, h = img.size.height, k = side / max(1, min(w, h))
            img.draw(in: CGRect(x: (side - w * k) / 2, y: (side - h * k) / 2, width: w * k, height: h * k))
        }
        guard let d = small.jpegData(compressionQuality: 0.8) else { return nil }
        try? d.write(to: u, options: .atomic)
        if let old, old != name, let ou = SharedBox.file(old) { try? FileManager.default.removeItem(at: ou) }
        return name
    }
}
