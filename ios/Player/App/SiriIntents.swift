import AppIntents
import Foundation

// What you can ask Siri (and use in Shortcuts). Each one runs in the background: no need to open Player.

struct AddSongToQueueIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Add a Song to the Queue"
    static let description = IntentDescription("Finds a song in your library and plays it next.")

    @Parameter(title: "Song", requestValueDialog: "Which song?")
    var song: String

    static var parameterSummary: some ParameterSummary { Summary("Add \(\.$song) to the queue") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        IntentLog.add("AddSongToQueueIntent started")
        if let why = await IntentRunner.notReady() { return .result(dialog: "\(why)") }
        guard let t = IntentRunner.findSongs(song).first else {
            return .result(dialog: "I couldn't find “\(song)” in your library.")
        }
        AppModel.shared.player.addToQueue([t])
        return .result(dialog: "Added \(t.title) by \(t.artist). It plays next.")
    }
}

struct PlaySongIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play a Song or Artist"
    static let description = IntentDescription("Plays a song from your library, or mixes an artist's songs.")

    @Parameter(title: "Song or artist", requestValueDialog: "What should I play?")
    var what: String

    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$what)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        IntentLog.add("PlaySongIntent started")
        if let why = await IntentRunner.notReady() { return .result(dialog: "\(why)") }
        let p = AppModel.shared.player
        if let a = IntentRunner.findArtist(what) {
            p.playDJSet(a.tracks, from: "\(a.name) mix")
            return .result(dialog: "Mixing \(a.name).")
        }
        guard let t = IntentRunner.findSongs(what).first else {
            return .result(dialog: "I couldn't find “\(what)” in your library.")
        }
        // the song, then similar ones after it (like radio)
        p.startRadio(t)
        return .result(dialog: "Playing \(t.title) by \(t.artist).")
    }
}

struct PlayPlaylistIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play a Playlist"

    @Parameter(title: "Playlist", requestValueDialog: "Which playlist?")
    var playlist: PlaylistEntity

    @Parameter(title: "As a DJ set", default: false)
    var mixed: Bool

    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$playlist)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        IntentLog.add("PlayPlaylistIntent started")
        if let why = await IntentRunner.notReady() { return .result(dialog: "\(why)") }
        let lib = AppModel.shared.library
        guard let pl = lib.userPlaylist(playlist.id), !lib.tracks(in: pl).isEmpty else {
            return .result(dialog: "That playlist is empty.")
        }
        if mixed {
            AppModel.shared.player.playDJSet(lib.tracks(in: pl), from: "\(pl.name) · DJ set")
        } else {
            AppModel.shared.player.play(lib.tracks(in: pl), from: pl.name)
        }
        return .result(dialog: "Playing \(pl.name).")
    }
}

struct AddPlayingToPlaylistIntent: AppIntent {
    static let title: LocalizedStringResource = "Add This Song to a Playlist"

    @Parameter(title: "Playlist", requestValueDialog: "Which playlist?")
    var playlist: PlaylistEntity

    static var parameterSummary: some ParameterSummary { Summary("Add the song that's playing to \(\.$playlist)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        IntentLog.add("AddPlayingToPlaylistIntent started")
        let app = AppModel.shared
        guard let t = app.player.current else { return .result(dialog: "Nothing's playing right now.") }
        guard app.library.userPlaylist(playlist.id) != nil else { return .result(dialog: "I couldn't find that playlist.") }
        let n = app.library.add([t], to: playlist.id)
        return .result(dialog: n == 0 ? "\(t.title) is already in \(playlist.name)." : "Added \(t.title) to \(playlist.name).")
    }
}

struct LikePlayingIntent: AppIntent {
    static let title: LocalizedStringResource = "Like This Song"

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        IntentLog.add("LikePlayingIntent started")
        let app = AppModel.shared
        guard let t = app.player.current else { return .result(dialog: "Nothing's playing right now.") }
        if app.library.isLiked(t) { return .result(dialog: "\(t.title) is already in your Liked Songs.") }
        app.library.toggleLike(t, ep: app.endpoint)
        return .result(dialog: "Added \(t.title) to your Liked Songs.")
    }
}

struct WhatsPlayingIntent: AppIntent {
    static let title: LocalizedStringResource = "What's Playing"

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        IntentLog.add("WhatsPlayingIntent started")
        let p = AppModel.shared.player
        guard let t = p.current else { return .result(dialog: "Nothing's playing right now.") }
        var s = "\(t.title) by \(t.artist)."
        if let n = p.nextTrack { s += " Next up: \(n.title)" + (p.plan.map { ", with a \($0.title.lowercased())." } ?? ".") }
        return .result(dialog: "\(s)")
    }
}

struct StartDJIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Start the DJ"

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        IntentLog.add("StartDJIntent started")
        if let why = await IntentRunner.notReady() { return .result(dialog: "\(why)") }
        let said = await IntentRunner.startDJ()
        return .result(dialog: "\(said)")
    }
}

struct PlayLikedIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Liked Songs"

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        IntentLog.add("PlayLikedIntent started")
        let said = await IntentRunner.quickPlay(.liked, playlistId: nil)
        return .result(dialog: "\(said)")
    }
}

/// The phrases Siri knows without any setup (they show in the Shortcuts app too)
struct PlayerShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AddSongToQueueIntent(), phrases: [
            "Add a song to my queue in \(.applicationName)",
            "Queue a song in \(.applicationName)",
            "Queue up a song in \(.applicationName)",
            "Add a song to \(.applicationName)",
            "Add to my \(.applicationName) queue",
            "\(.applicationName) queue a song",
        ], shortTitle: "Queue a Song", systemImageName: "text.append")
        AppShortcut(intent: PlaySongIntent(), phrases: [
            "Request a song in \(.applicationName)",
            "Song request in \(.applicationName)",
            "\(.applicationName) song request",
            "Find a song in \(.applicationName)",
            "Put on a song in \(.applicationName)",
            "Play a song in \(.applicationName)",
            "Play something in \(.applicationName)",
        ], shortTitle: "Song Request", systemImageName: "play.fill")
        AppShortcut(intent: PlayPlaylistIntent(), phrases: [
            "Play \(\.$playlist) in \(.applicationName)",
            "Play my playlist \(\.$playlist) in \(.applicationName)",
            "Play a playlist in \(.applicationName)",
        ], shortTitle: "Play a Playlist", systemImageName: "music.note.list")
        AppShortcut(intent: AddPlayingToPlaylistIntent(), phrases: [
            "Add this song to \(\.$playlist) in \(.applicationName)",
            "Add this song to a playlist in \(.applicationName)",
        ], shortTitle: "Add to Playlist", systemImageName: "text.badge.plus")
        AppShortcut(intent: LikePlayingIntent(), phrases: [
            "Like this song in \(.applicationName)",
            "I like this song in \(.applicationName)",
        ], shortTitle: "Like This Song", systemImageName: "heart.fill")
        AppShortcut(intent: StartDJIntent(), phrases: [
            "Start the DJ in \(.applicationName)",
            "Start the \(.applicationName) DJ",
            "\(.applicationName) DJ",
            "DJ in \(.applicationName)",
            "Turn on the DJ in \(.applicationName)",
            "Start a DJ set in \(.applicationName)",
            "Mix my music in \(.applicationName)",
            "Mix my music with \(.applicationName)",
        ], shortTitle: "Start the DJ", systemImageName: "dial.medium.fill")
        AppShortcut(intent: PlayLikedIntent(), phrases: [
            "Play my liked songs in \(.applicationName)",
            "Shuffle my liked songs in \(.applicationName)",
            "My liked songs in \(.applicationName)",
        ], shortTitle: "Liked Songs", systemImageName: "heart.circle.fill")
        AppShortcut(intent: WhatsPlayingIntent(), phrases: [
            "What's playing in \(.applicationName)",
            "What song is this in \(.applicationName)",
        ], shortTitle: "What's Playing", systemImageName: "waveform")
    }
}
