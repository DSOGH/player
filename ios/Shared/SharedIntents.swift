import AppIntents
import Foundation

// App Intents used by both the widgets (their buttons) and Siri / Shortcuts.
// The widget only shows them: the work happens in the app, which iOS wakes up in the background
// (they're audio playback intents), so `IntentRunner` exists in the app only.

/// one of your playlists, as Siri, Shortcuts and the widget settings see it
struct PlaylistEntity: AppEntity, Identifiable, Hashable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Playlist"
    static let defaultQuery = PlaylistQuery()

    var id: String
    var name: String
    var count: Int

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(count) songs")
    }
}

struct PlaylistQuery: EntityStringQuery {
    /// in the app: straight from the library; in the widget: from what the app shared
    private func all() async -> [PlaylistEntity] {
        #if WIDGET
        return (SharedBox.read()?.playlists ?? []).map { PlaylistEntity(id: $0.id, name: $0.name, count: $0.count) }
        #else
        return await MainActor.run {
            AppModel.shared.library.userPlaylists.map { PlaylistEntity(id: $0.id, name: $0.name, count: $0.trackIds.count) }
        }
        #endif
    }

    func entities(for identifiers: [String]) async throws -> [PlaylistEntity] {
        await all().filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [PlaylistEntity] {
        let q = string.lowercased()
        return await all().filter { $0.name.lowercased().contains(q) || q.contains($0.name.lowercased()) }
    }

    func suggestedEntities() async throws -> [PlaylistEntity] { await all() }
}

/// what a Quick Play button starts
enum QuickKind: String, AppEnum {
    case dj, liked, shuffle, playlist, resume

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "What to play"
    static let caseDisplayRepresentations: [QuickKind: DisplayRepresentation] = [
        .dj: DisplayRepresentation(title: "The DJ", image: .init(systemName: "dial.medium.fill")),
        .liked: DisplayRepresentation(title: "Liked Songs", image: .init(systemName: "heart.fill")),
        .shuffle: DisplayRepresentation(title: "Shuffle everything", image: .init(systemName: "shuffle")),
        .playlist: DisplayRepresentation(title: "A playlist", image: .init(systemName: "music.note.list")),
        .resume: DisplayRepresentation(title: "Resume", image: .init(systemName: "play.fill")),
    ]
}

struct TogglePlayIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play or Pause"
    static let description = IntentDescription("Pauses Player, or carries on where it left off.")

    func perform() async throws -> some IntentResult {
        #if !WIDGET
        await IntentRunner.togglePlay()
        #endif
        return .result()
    }
}

struct NextSongIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Next Song"
    static let description = IntentDescription("Mixes into the next song.")

    func perform() async throws -> some IntentResult {
        #if !WIDGET
        await IntentRunner.next()
        #endif
        return .result()
    }
}

struct PreviousSongIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Previous Song"

    func perform() async throws -> some IntentResult {
        #if !WIDGET
        await IntentRunner.previous()
        #endif
        return .result()
    }
}

struct QuickPlayIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Quick Play"
    static let description = IntentDescription("Starts the DJ, your Liked Songs, a playlist or everything on shuffle.")

    @Parameter(title: "What", default: .dj)
    var kind: QuickKind

    @Parameter(title: "Playlist")
    var playlist: PlaylistEntity?

    init() {}

    init(kind: QuickKind, playlist: PlaylistEntity? = nil) {
        self.kind = kind
        self.playlist = playlist
    }

    func perform() async throws -> some IntentResult {
        #if !WIDGET
        await IntentRunner.quickPlay(kind, playlistId: playlist?.id)
        #endif
        return .result()
    }
}
