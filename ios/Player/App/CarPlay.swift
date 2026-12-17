import CarPlay
import UIKit

/// Player on the car's screen: start the DJ, your music, and Now Playing with Mix now and Like.
/// (CarPlay only shows apps whose signature carries Apple's CarPlay audio permission: see the README.)
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var ui: CPInterfaceController?
    private var tabs: CPTabBarTemplate?

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController) {
        ui = interfaceController
        Task { @MainActor in self.build() }
    }

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        ui = nil
        tabs = nil
    }

    // MARK: screens

    @MainActor private func build() {
        let dj = CPListTemplate(title: "DJ", sections: djSections())
        dj.tabImage = UIImage(systemName: "dial.medium.fill")
        let library = CPListTemplate(title: "Library", sections: librarySections())
        library.tabImage = UIImage(systemName: "music.note.house.fill")
        let downloads = CPListTemplate(title: "Downloads", sections: [CPListSection(items: trackItems(DownloadStore.shared.tracks.prefix(80).map { $0 }, from: "Downloads"))])
        downloads.tabImage = UIImage(systemName: "arrow.down.circle.fill")
        downloads.emptyViewTitleVariants = ["Nothing downloaded"]
        downloads.emptyViewSubtitleVariants = ["Download albums and playlists on your phone to play them anywhere."]
        let t = CPTabBarTemplate(templates: [dj, library, downloads])
        tabs = t
        ui?.setRootTemplate(t, animated: false, completion: nil)
        setupNowPlaying()
    }

    @MainActor private func djSections() -> [CPListSection] {
        let app = AppModel.shared
        let player = app.player
        var start: [CPListItem] = []
        let pick = CPListItem(text: "DJ’s pick", detailText: "Whatever the DJ feels from your favourites", image: UIImage(systemName: "sparkles"))
        pick.handler = { [weak self] _, done in
            Task { @MainActor in
                let (avoid, artists) = player.sessionAvoid
                if let r = DJBuilder.pick(app.library, n: 60, avoid: avoid, avoidArtists: artists) { player.startDJ(r.0, from: r.1) }
                self?.showNowPlaying()
                done()
            }
        }
        start.append(pick)
        let like = CPListItem(text: "More like this", detailText: "Keep what’s playing going", image: UIImage(systemName: "waveform.path.ecg"))
        like.handler = { [weak self] _, done in
            Task { @MainActor in
                if let cur = player.current {
                    let (avoid, artists) = player.sessionAvoid
                    let more = app.library.radio(seed: cur, exclude: [cur.id], count: 60, strict: true, avoid: avoid, avoidArtists: artists)
                    player.startDJ(more, from: "DJ · like \(cur.title)", keepCurrent: true)
                } else if let r = DJBuilder.pick(app.library, n: 60, avoid: [], avoidArtists: []) {
                    player.startDJ(r.0, from: r.1)
                }
                self?.showNowPlaying()
                done()
            }
        }
        start.append(like)
        let liked = CPListItem(text: "Liked Songs · DJ set", detailText: "\(app.library.likedTracks.count) songs, mixed", image: UIImage(systemName: "heart.fill"))
        liked.handler = { [weak self] _, done in
            Task { @MainActor in
                player.playDJSet(app.library.likedTracks, from: "Liked Songs · DJ set")
                self?.showNowPlaying()
                done()
            }
        }
        start.append(liked)
        var genres: [CPListItem] = []
        for (g, n) in app.library.genreCounts.prefix(12) {
            let item = CPListItem(text: g, detailText: "\(n) songs", image: UIImage(systemName: "guitars.fill"))
            item.handler = { [weak self] _, done in
                Task { @MainActor in
                    let (avoid, artists) = player.sessionAvoid
                    let (set, from) = DJBuilder.genres(app.library, [g], n: 60, avoid: avoid, avoidArtists: artists)
                    player.startDJ(set, from: from)
                    self?.showNowPlaying()
                    done()
                }
            }
            genres.append(item)
        }
        return [CPListSection(items: start, header: "Start the DJ", sectionIndexTitle: nil),
                CPListSection(items: genres, header: "By genre", sectionIndexTitle: nil)]
    }

    @MainActor private func librarySections() -> [CPListSection] {
        let lib = AppModel.shared.library
        var items: [CPListItem] = []
        let liked = CPListItem(text: "Liked Songs", detailText: "\(lib.likedTracks.count) songs", image: UIImage(systemName: "heart.fill"))
        liked.accessoryType = .disclosureIndicator
        liked.handler = { [weak self] _, done in
            Task { @MainActor in
                self?.pushTracks("Liked Songs", lib.likedTracks)
                done()
            }
        }
        items.append(liked)
        for p in lib.userPlaylists.prefix(30) {
            let item = CPListItem(text: p.name, detailText: "\(p.trackIds.count) songs", image: UIImage(systemName: "music.note.list"))
            item.accessoryType = .disclosureIndicator
            item.handler = { [weak self] _, done in
                Task { @MainActor in
                    self?.pushTracks(p.name, lib.tracks(in: p))
                    done()
                }
            }
            items.append(item)
        }
        var albums: [CPListItem] = []
        for a in lib.recentAlbums.prefix(20) {
            let item = CPListItem(text: a.title, detailText: a.artist, image: UIImage(systemName: "opticaldisc"))
            item.accessoryType = .disclosureIndicator
            loadArt(a.thumb, into: item)
            item.handler = { [weak self] _, done in
                Task { @MainActor in
                    self?.pushTracks(a.title, lib.tracks(in: a))
                    done()
                }
            }
            albums.append(item)
        }
        return [CPListSection(items: items, header: "Playlists", sectionIndexTitle: nil),
                CPListSection(items: albums, header: "Jump back in", sectionIndexTitle: nil)]
    }

    @MainActor private func pushTracks(_ title: String, _ tracks: [Track]) {
        let shuffle = CPListItem(text: "Shuffle", detailText: nil, image: UIImage(systemName: "shuffle"))
        shuffle.handler = { [weak self] _, done in
            Task { @MainActor in
                AppModel.shared.player.play(tracks, from: title, shuffle: true)
                self?.showNowPlaying()
                done()
            }
        }
        let djSet = CPListItem(text: "DJ set", detailText: "Mixed in the best order", image: UIImage(systemName: "dial.medium.fill"))
        djSet.handler = { [weak self] _, done in
            Task { @MainActor in
                AppModel.shared.player.playDJSet(tracks, from: "\(title) · DJ set")
                self?.showNowPlaying()
                done()
            }
        }
        let max = min(CPListTemplate.maximumItemCount, 120)
        let t = CPListTemplate(title: title, sections: [CPListSection(items: [shuffle, djSet]),
                                                        CPListSection(items: trackItems(Array(tracks.prefix(max)), from: title))])
        ui?.pushTemplate(t, animated: true, completion: nil)
    }

    @MainActor private func trackItems(_ tracks: [Track], from: String) -> [CPListItem] {
        tracks.enumerated().map { i, t in
            let item = CPListItem(text: t.title, detailText: t.artist, image: nil)
            loadArt(t.thumb, into: item)
            item.handler = { [weak self] _, done in
                Task { @MainActor in
                    AppModel.shared.player.play(tracks, start: i, from: from)
                    self?.showNowPlaying()
                    done()
                }
            }
            return item
        }
    }

    private func loadArt(_ thumb: String?, into item: CPListItem) {
        guard let thumb else { return }
        Task { @MainActor in
            guard let ep = AppModel.shared.endpoint, let img = await ImageCache.shared.image(thumb, size: 120, ep: ep) else { return }
            item.setImage(img)
        }
    }

    // MARK: Now Playing

    @MainActor private func setupNowPlaying() {
        let np = CPNowPlayingTemplate.shared
        let player = AppModel.shared.player
        let mix = CPNowPlayingImageButton(image: UIImage(systemName: "dial.medium.fill") ?? UIImage()) { _ in
            Task { @MainActor in player.mixNow() }
        }
        let like = CPNowPlayingImageButton(image: UIImage(systemName: "heart") ?? UIImage()) { _ in
            Task { @MainActor in
                if let t = player.current { AppModel.shared.library.toggleLike(t) }
            }
        }
        let more = CPNowPlayingImageButton(image: UIImage(systemName: "waveform.path.ecg") ?? UIImage()) { _ in
            Task { @MainActor in
                guard let cur = player.current else { return }
                let (avoid, artists) = player.sessionAvoid
                let set = AppModel.shared.library.radio(seed: cur, exclude: [cur.id], count: 60, strict: true, avoid: avoid, avoidArtists: artists)
                player.startDJ(set, from: "DJ · like \(cur.title)", keepCurrent: true)
            }
        }
        np.updateNowPlayingButtons([mix, like, more])
        np.isUpNextButtonEnabled = false
        np.isAlbumArtistButtonEnabled = false
    }

    @MainActor private func showNowPlaying() {
        guard let ui else { return }
        if ui.topTemplate !== CPNowPlayingTemplate.shared {
            ui.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
        }
    }
}
