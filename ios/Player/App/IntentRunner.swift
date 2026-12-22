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

    /// letters and digits only ("Lucid Dreams (Forget Me)" → "lucid dreams")
    static func key(_ s: String) -> String { LibraryStore.norm(s) }

    /// the same without vowels or spaces, so spoken and stylised names meet: "juice world" ≈ "Juice WRLD", "the weekend" ≈ "The Weeknd"
    static func loose(_ s: String) -> String { String(key(s).filter { !"aeiou ".contains($0) }) }

    /// drops what people say around a name: "can you play …", "… please", "the song …"
    static func clean(_ said: String) -> String {
        var s = said.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let starts = ["can you play ", "could you play ", "please play ", "i want to hear ", "i wanna hear ", "let me hear ",
                      "put on ", "play me ", "play the song ", "play some ", "play ", "the song ", "some "]
        for p in starts where s.lowercased().hasPrefix(p) {
            s = String(s.dropFirst(p.count))
            break
        }
        for e in [" please", " for me", " in player", " on player", " right now", " now"] where s.lowercased().hasSuffix(e) {
            s = String(s.dropLast(e.count))
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    private static let versions = ["remix", "live", "instrumental", "acapella", "sped up", "slowed", "karaoke", "edit", "version", "mix"]

    /// what was said, worked out once (not once per song)
    @MainActor
    private struct Query {
        let qk: String, ql: String          // the title part
        let ak: String?, al: String?        // after "by", if said
        let wk: String, wl: String          // all of it
        init(title: String, artist: String?, whole: String) {
            qk = IntentRunner.key(title); ql = IntentRunner.loose(title)
            ak = artist.map(IntentRunner.key); al = artist.map(IntentRunner.loose)
            wk = IntentRunner.key(whole); wl = IntentRunner.loose(whole)
        }
    }

    /// how well a song fits what was said (0 = not at all)
    private static func score(_ t: Track, _ q: Query) -> Int {
        let tk = key(t.title)
        let qk = q.qk
        guard tk.count >= 2, !qk.isEmpty else { return 0 }
        let tl = String(tk.filter { !"aeiou ".contains($0) })
        var s: Int
        if tk == qk {
            s = 100
        } else if tl == q.ql, q.ql.count >= 3 {
            s = 90
        } else if tk.count >= 3, (" " + qk + " ").contains(" " + tk + " ") {
            // the whole title was said, with more words around it (often the artist): longer titles win
            s = 55 + min(tk.count, 30)
        } else if qk.count >= 4, (" " + tk + " ").contains(" " + qk + " ") || (qk.count >= 6 && tk.hasPrefix(qk)) {
            // part of the title was said
            s = 45 + min(qk.count, 20) - min((tk.count - qk.count) / 3, 15)
        } else {
            return 0
        }
        let ak = key(t.artist)
        let al = String(ak.filter { !"aeiou ".contains($0) })
        if let k = q.ak, let l = q.al {
            if ak == k || (al == l && l.count >= 3) { s += 40 }
            else if !k.isEmpty, ak.contains(k) || k.contains(ak) || (l.count >= 3 && (al.contains(l) || l.contains(al))) { s += 25 }
            else { s -= 30 }
        } else if ak.count >= 3 {
            // "lucid dreams juice wrld": the artist was said too, without "by"
            if (" " + q.wk + " ").contains(" " + ak + " ") || (al.count >= 4 && q.wl.contains(al) && !tl.contains(al)) { s += 35 }
        }
        // the plain version unless a remix / live one was asked for
        let words = " " + tk + " ", asked = " " + q.wk + " "
        for v in versions where words.contains(" \(v) ") && !asked.contains(" \(v) ") { s -= 8; break }
        if app.library.isLiked(t) { s += 3 }
        return s
    }

    /// "Blinding Lights", "Blinding Lights by The Weeknd", "lucid dreams juice world": songs with how well each fits, best first
    static func rankSongs(_ said: String) -> [(Track, Int)] {
        let lib = app.library
        var results: [String: (Track, Int)] = [:]
        for phrase in Set([said, clean(said)]) where !phrase.isEmpty {
            var title = phrase, artist: String?
            if let r = phrase.range(of: " by ", options: [.caseInsensitive, .backwards]) {
                title = String(phrase[..<r.lowerBound])
                artist = String(phrase[r.upperBound...])
            }
            let q = Query(title: title, artist: artist, whole: phrase)
            for t in lib.tracks {
                let s = score(t, q)
                if s > 0, s > (results[t.id]?.1 ?? 0) { results[t.id] = (t, s) }
            }
        }
        let best = results.values.sorted { $0.1 > $1.1 }
        if let top = best.first {
            IntentLog.add("“\(said)” → \(top.0.title) by \(top.0.artist) (\(top.1))" + (best.count > 1 ? ", then \(best[1].0.title) (\(best[1].1))" : ""))
        }
        return best
    }

    static func findSongs(_ said: String) -> [Track] { rankSongs(said).map(\.0) }

    /// an artist matching what was said, with their songs ("juice world" finds Juice WRLD)
    static func findArtist(_ said: String) -> (name: String, tracks: [Track])? {
        let lib = app.library
        var name = clean(said)
        for prefix in ["songs by ", "music by ", "stuff by ", "the artist ", "artist "] where name.lowercased().hasPrefix(prefix) {
            name = String(name.dropFirst(prefix.count))
        }
        for e in [" songs", " music", " mix"] where name.lowercased().hasSuffix(e) { name = String(name.dropLast(e.count)) }
        let n = key(name), l = loose(name)
        guard !n.isEmpty else { return nil }
        let a = lib.artists.first(where: { key($0.title) == n })
            ?? lib.artists.first(where: { l.count >= 3 && loose($0.title) == l })
            ?? lib.artists.filter({ n.count >= 4 && key($0.title).hasPrefix(n) }).min(by: { $0.title.count < $1.title.count })
        guard let a else { return nil }
        let tracks = lib.tracksByArtist[a.id] ?? []
        return tracks.isEmpty ? nil : (a.title, tracks)
    }

    /// a playlist of yours with this name (exact first, then close)
    static func findPlaylist(_ said: String) -> UserPlaylist? {
        let lib = app.library
        var n = clean(said)
        for e in [" playlist", " play list"] where n.lowercased().hasSuffix(e) { n = String(n.dropLast(e.count)) }
        for p in ["my ", "the "] where n.lowercased().hasPrefix(p) { n = String(n.dropFirst(p.count)) }
        let k = key(n), l = loose(n)
        guard !k.isEmpty else { return nil }
        return lib.userPlaylist(said)
            ?? lib.userPlaylists.first { key($0.name) == k }
            ?? lib.userPlaylists.first { l.count >= 3 && loose($0.name) == l }
            ?? lib.userPlaylists.first { k.count >= 3 && key($0.name).contains(k) }
    }
}

// MARK: - links that do something (widgets, and Shortcuts' "Open URLs")

/// dsoghplayer://do/dj · liked · shuffle · resume · toggle · pause · next · previous · like · radio · sleep?q=30
/// playlist?q=<id or name> · song?q=<song or artist> · artist?q= · queue?q=<song> · addto?q=<playlist> · whatsplaying
/// say?q=<anything: "play lucid dreams", "skip", "my gym playlist", "sleep in 20 minutes"…>
enum URLActions {
    /// when Player last came to the front (a widget button or a shortcut opening it)
    private static var cameForwardAt = Date.distantPast

    static func watchVisits() {
        cameForwardAt = Date()
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            cameForwardAt = Date()
        }
    }

    /// what a request said back when it couldn't do it (stay in Player then, so it can be read)
    static func isProblem(_ said: String) -> Bool {
        ["Open Player", "Couldn", "Nothing's playing", "There's nothing", "Your library is still loading", "I didn't catch"]
            .contains { said.hasPrefix($0) }
    }

    /// Back to the Home Screen (or wherever you were), with the music still going. Not something App Store apps may do;
    /// Player is sideloaded, and it's the nearest thing to widget buttons that work in place on installs where iOS won't run them.
    static func goBack() {
        IntentLog.add("back to the Home Screen")
        UIControl().sendAction(#selector(NSXPCConnection.suspend), to: UIApplication.shared, for: nil)
    }

    @MainActor
    static func handle(_ url: URL) -> Bool {
        guard url.scheme == "dsoghplayer", url.host == "do" else { return false }
        let parts = url.pathComponents.filter { $0 != "/" }
        let what = parts.first?.lowercased() ?? ""
        let rest = parts.dropFirst().joined(separator: "/")
        let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value ?? rest
        let fromOutside = Date().timeIntervalSince(cameForwardAt) < 4
        IntentLog.add("link: \(what) \(q)" + (fromOutside ? " (from outside)" : ""))
        Task { @MainActor in
            // keep running for a bit after going back, so the music has time to start
            let bg = UIApplication.shared.beginBackgroundTask(withName: "link") {}
            let work = Task { @MainActor in await perform(what, q) }
            if fromOutside, Settings.shared.returnAfterLinks {
                // wait a moment: if it failed straight away, stay so the reason can be read
                let early: String? = await withTaskGroup(of: String?.self) { g in
                    g.addTask { await work.value }
                    g.addTask { try? await Task.sleep(nanoseconds: 1_200_000_000); return nil }
                    let first = await g.next() ?? nil
                    g.cancelAll()
                    return first
                }
                if !(early.map(isProblem) ?? false) { goBack() }
            }
            let said = await work.value
            IntentLog.add("→ \(said)")
            AppModel.shared.showToast(said)
            UIApplication.shared.endBackgroundTask(bg)
        }
        return true
    }

    /// the DJ voice says it (Siri requests), a beat after Siri's own "Done"
    @MainActor
    private static func announce(_ text: String) {
        guard Settings.shared.announceRequests else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if let t = AppModel.shared.player.current { VoiceText.remember(t.title) }
            for t in AppModel.shared.player.upNext.prefix(3) { VoiceText.remember(t.title) }
            AppModel.shared.player.voice.say(text)
        }
    }

    /// does one action ("dj", "toggle", "playlist" + id or name, "song" + words…) and says how it went
    @MainActor
    static func perform(_ what: String, _ q: String) async -> String {
        let app = AppModel.shared
        var said: String
        switch what {
        case "say", "ask", "dj-request":
            let (w, rest) = interpret(q)
            IntentLog.add("understood “\(q)” as \(w) \(rest)")
            return await perform(w, rest)
        case "toggle", "playpause": said = await IntentRunner.togglePlay()
        case "pause":
            if app.player.isPlaying { app.player.pause(); said = "Paused." } else { said = "Already paused." }
        case "next", "skip": said = await IntentRunner.next()
        case "previous", "back": said = await IntentRunner.previous()
        case "liked": said = await IntentRunner.quickPlay(.liked, playlistId: nil)
        case "shuffle": said = await IntentRunner.quickPlay(.shuffle, playlistId: nil)
        case "resume", "play": said = await IntentRunner.quickPlay(.resume, playlistId: nil)
        case "playlist":
            if let why = await IntentRunner.notReady() { said = why; break }
            guard let pl = IntentRunner.findPlaylist(q) else {
                said = q.isEmpty ? await IntentRunner.quickPlay(.playlist, playlistId: nil) : "Couldn’t find a playlist called “\(q)”"
                break
            }
            said = await IntentRunner.quickPlay(.playlist, playlistId: pl.id)
            if !isProblem(said) { announce("Here's your \(pl.name) playlist.") }
        case "song", "artist":
            if let why = await IntentRunner.notReady() { said = why; break }
            let q = q.trimmingCharacters(in: .whitespacesAndNewlines)
            if q.isEmpty { said = "I didn't catch a song name."; break }
            let ranked = IntentRunner.rankSongs(q)
            let sure = ranked.first?.1 ?? 0
            let artist = IntentRunner.findArtist(q)
            let cq = IntentRunner.clean(q)
            let exactArtist = artist.map { IntentRunner.key($0.name) == IntentRunner.key(cq) || IntentRunner.loose($0.name) == IntentRunner.loose(cq) } ?? false
            if let t = ranked.first?.0, sure >= 90 {
                // the exact title
                app.player.startRadio(t)
                said = "Playing \(t.title) by \(t.artist)."
                announce("Here's \(t.title), by \(t.artist).")
            } else if let a = artist, exactArtist || what == "artist" || sure < 55 {
                app.player.playDJSet(a.tracks, from: "\(a.name) mix")
                said = "Mixing \(a.name)."
                announce("Here's a \(a.name) mix.")
            } else if let t = ranked.first?.0 {
                app.player.startRadio(t)
                said = "Playing \(t.title) by \(t.artist)."
                announce("Here's \(t.title), by \(t.artist).")
            } else {
                said = "Couldn’t find “\(q)” in your library"
            }
        case "queue":
            if let why = await IntentRunner.notReady() { said = why; break }
            if let t = IntentRunner.findSongs(q).first {
                app.player.addToQueue([t])
                said = "Added \(t.title) to play next"
                announce("\(t.title) is up next.")
            } else {
                said = "Couldn’t find “\(q)” in your library"
            }
        case "like":
            guard let t = app.player.current else { said = "Nothing's playing right now."; break }
            if app.library.isLiked(t) { said = "\(t.title) is already in your Liked Songs."; break }
            app.library.toggleLike(t, ep: app.endpoint)
            said = "Added \(t.title) to your Liked Songs."
            announce("Liked it.")
        case "addto":
            guard let t = app.player.current else { said = "Nothing's playing right now."; break }
            guard let pl = IntentRunner.findPlaylist(q) else { said = "Couldn’t find a playlist called “\(q)”"; break }
            let n = app.library.add([t], to: pl.id)
            said = n == 0 ? "\(t.title) is already in \(pl.name)." : "Added \(t.title) to \(pl.name)."
            announce(n == 0 ? "It's already in \(pl.name)." : "Added to \(pl.name).")
        case "addsong":
            if let why = await IntentRunner.notReady() { said = why; break }
            let parts = q.components(separatedBy: "\n")
            guard parts.count == 2, let pl = IntentRunner.findPlaylist(parts[1]) else { said = "Couldn’t find that playlist"; break }
            guard let t = IntentRunner.findSongs(parts[0]).first else { said = "Couldn’t find “\(parts[0])” in your library"; break }
            let n = app.library.add([t], to: pl.id)
            said = n == 0 ? "\(t.title) is already in \(pl.name)." : "Added \(t.title) to \(pl.name)."
            announce(n == 0 ? "\(t.title) is already in \(pl.name)." : "Added \(t.title), by \(t.artist), to \(pl.name).")
        case "likesong":
            if let why = await IntentRunner.notReady() { said = why; break }
            guard let t = IntentRunner.findSongs(q).first else { said = "Couldn’t find “\(q)” in your library"; break }
            if app.library.isLiked(t) { said = "\(t.title) is already in your Liked Songs."; break }
            app.library.toggleLike(t, ep: app.endpoint)
            said = "Added \(t.title) to your Liked Songs."
            announce("Liked \(t.title), by \(t.artist).")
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
            said = "\(t.title) by \(t.artist)"
            // said out loud even with announcements off: that's the point of asking
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                VoiceText.remember(t.title)
                app.player.voice.say("This is \(t.title), by \(t.artist).")
            }
        default: said = await IntentRunner.startDJ()
        }
        return said
    }

    /// what a spoken request means: "skip" → next, "play lucid dreams" → song, "my gym playlist" → playlist…
    @MainActor
    static func interpret(_ raw: String) -> (String, String) {
        let text = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let words = text.replacingOccurrences(of: "[^a-z0-9' ]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        func any(_ options: [String]) -> Bool { options.contains(words) }
        if words.isEmpty { return ("dj", "") }
        if any(["pause", "stop", "hold on", "hold up", "wait", "break", "pause it", "stop it", "stop the music", "pause the music"]) { return ("pause", "") }
        if any(["play", "resume", "unpause", "continue", "keep going", "keep playing", "start it again", "play it"]) { return ("resume", "") }
        if any(["skip", "next", "next song", "skip it", "skip this", "skip this song", "skip song", "next one", "switch it up"]) { return ("next", "") }
        if any(["back", "go back", "previous", "previous song", "last song", "run it back", "play that again", "again"]) { return ("previous", "") }
        if any(["like", "like this", "like this song", "like it", "save this", "save this song", "save it", "i like this", "i love this", "love this"]) { return ("like", "") }
        if any(["more like this", "keep this vibe", "similar", "something similar", "play similar", "radio", "song radio"]) { return ("radio", "") }
        if any(["what's this", "what is this", "what's playing", "what is playing", "what song is this", "what's this song", "who is this", "who's this", "track check"]) { return ("whatsplaying", "") }
        if any(["dj", "start the dj", "start dj", "dj time", "the dj", "dj mode", "mix", "start a mix", "surprise me", "anything", "whatever"]) { return ("dj", "") }
        if any(["shuffle", "shuffle everything", "shuffle all", "shuffle my music", "shuffle my library", "mix it all"]) { return ("shuffle", "") }
        if any(["liked songs", "my liked songs", "play my liked songs", "my likes", "my favorites", "my favourites", "favorites", "liked"]) { return ("liked", "") }
        if let r = words.range(of: "^(set a )?sleep( timer)?( in| for)? ([0-9]+)", options: .regularExpression) {
            return ("sleep", String(words[r]).filter(\.isNumber))
        }
        if words.hasPrefix("sleep") { return ("sleep", "30") }
        if let r = words.range(of: "^add (this|it|this song) to (my |the )?", options: .regularExpression) {
            let list = String(words[r.upperBound...]).replacingOccurrences(of: " playlist$", with: "", options: .regularExpression)
            return ["liked songs", "likes", "liked", "favorites", "favourites"].contains(list) ? ("like", "") : ("addto", list)
        }
        // "add lucid dreams to my gym playlist" (a song by name, not the one that's on)
        if let m = words.firstMatch(of: #/^(?:add|put|save) (.+) (?:to|in|on|into) (?:my |the )?(.+?)(?: playlist| play list)?$/#) {
            let song = String(m.1), list = String(m.2)
            let likes = ["liked songs", "likes", "liked", "favorites", "favourites"]
            if likes.contains(list) { return ("likesong", song) }
            if !["queue", "up next", "the queue"].contains(list), IntentRunner.findPlaylist(list) != nil {
                return ("addsong", song + "\n" + list)
            }
        }
        if let m = words.firstMatch(of: #/^(?:like|heart) (.+)$/#), !["this", "it", "this song", "that", "that song"].contains(String(m.1)) {
            return ("likesong", String(m.1))
        }
        for p in ["queue up ", "queue ", "add ", "play next ", "up next ", "put next "] where words.hasPrefix(p) {
            let what = String(words.dropFirst(p.count))
                .replacingOccurrences(of: "( to (the|my) queue| next)$", with: "", options: [.regularExpression, .caseInsensitive])
            return ("queue", what)
        }
        // "my gym playlist", "play the chill playlist"
        if words.hasSuffix(" playlist") || words.hasSuffix(" play list") { return ("playlist", raw) }
        var song = IntentRunner.clean(raw)
        // "songs by drake", "drake songs" → that artist
        if words.hasPrefix("songs by ") || words.hasPrefix("music by ") || words.hasSuffix(" songs") || words.hasSuffix(" mix") {
            return ("artist", song)
        }
        // a playlist's exact name beats a song with that word in it
        if let pl = IntentRunner.findPlaylist(song), IntentRunner.key(pl.name) == IntentRunner.key(song) { return ("playlist", pl.name) }
        if song.isEmpty { song = raw }
        return ("song", song)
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
