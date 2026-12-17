import AppIntents
import SwiftUI
import WidgetKit

@main
struct PlayerWidgets: WidgetBundle {
    var body: some Widget {
        NowPlayingWidget()
        QuickPlayWidget()
        ReplayWidget()
    }
}

// MARK: - shared bits

/// how a widget looks (picked when you edit the widget)
enum WidgetLook: String, AppEnum {
    case artwork, accent, dark

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Look"
    static let caseDisplayRepresentations: [WidgetLook: DisplayRepresentation] = [
        .artwork: "Album colors",
        .accent: "Your highlight color",
        .dark: "Dark",
    ]
}

func widgetImage(_ name: String?) -> UIImage? {
    SharedBox.imageData(name).flatMap(UIImage.init(data:))
}

extension WidgetSnapshot {
    var accentColor: Color {
        accent.count == 3 ? Color(red: accent[0], green: accent[1], blue: accent[2]) : .pink
    }

    static let sample: WidgetSnapshot = {
        var s = WidgetSnapshot()
        s.title = "Midnight City"
        s.artist = "M83"
        s.playing = true
        s.nextTitle = "Intro"
        s.mix = "Blend · 16 beats"
        s.minutesMonth = 742
        s.playsMonth = 211
        s.topSong = "Midnight City"
        s.topSongArtist = "M83"
        s.topArtist = "M83"
        s.topArtistPlays = 31
        s.likedCount = 120
        s.signedIn = true
        return s
    }()

    /// what's saved, or the sample while there's nothing yet (in the widget gallery)
    static func current(preview: Bool) -> WidgetSnapshot {
        let s = SharedBox.read()
        if preview, s?.title == nil { return .sample }
        return s ?? WidgetSnapshot()
    }
}

/// the background for a look: blurred artwork, the highlight color, or near-black
struct LookBackground: View {
    let look: WidgetLook
    let snap: WidgetSnapshot
    let art: UIImage?

    var body: some View {
        switch look {
        case .artwork:
            ZStack {
                Color.black
                if let art {
                    Image(uiImage: art).resizable().scaledToFill().blur(radius: 28).opacity(0.85)
                }
                LinearGradient(colors: [.black.opacity(0.05), .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
            }
        case .accent:
            LinearGradient(colors: [snap.accentColor, snap.accentColor.opacity(0.5), .black], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .dark:
            LinearGradient(colors: [Color(white: 0.14), Color(white: 0.05)], startPoint: .top, endPoint: .bottom)
        }
    }
}

struct ArtSquare: View {
    let image: UIImage?
    var corner: CGFloat = 10
    var icon = "music.note"

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                LinearGradient(colors: [Color(white: 0.28), Color(white: 0.12)], startPoint: .top, endPoint: .bottom)
                Image(systemName: icon).font(.title3).foregroundStyle(.white.opacity(0.7))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

struct SignInNote: View {
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "music.note.house").font(.title2)
            Text("Open Player to sign in").font(.caption.weight(.semibold)).multilineTextAlignment(.center)
        }
        .foregroundStyle(.white)
    }
}

// MARK: - Now Playing

struct NowPlayingConfig: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Now Playing"
    static let description = IntentDescription("What's playing, with play, pause and skip.")

    @Parameter(title: "Look", default: .artwork)
    var look: WidgetLook

    @Parameter(title: "Show buttons", default: true)
    var buttons: Bool

    @Parameter(title: "Show the next mix", default: true)
    var showNext: Bool
}

struct NowPlayingEntry: TimelineEntry {
    let date: Date
    let snap: WidgetSnapshot
    let config: NowPlayingConfig
}

struct NowPlayingProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> NowPlayingEntry {
        NowPlayingEntry(date: Date(), snap: .sample, config: NowPlayingConfig())
    }

    func snapshot(for configuration: NowPlayingConfig, in context: Context) async -> NowPlayingEntry {
        NowPlayingEntry(date: Date(), snap: .current(preview: context.isPreview), config: configuration)
    }

    func timeline(for configuration: NowPlayingConfig, in context: Context) async -> Timeline<NowPlayingEntry> {
        // the app asks for a fresh one whenever the song changes
        Timeline(entries: [NowPlayingEntry(date: Date(), snap: .current(preview: false), config: configuration)], policy: .never)
    }
}

struct NowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "NowPlaying", intent: NowPlayingConfig.self, provider: NowPlayingProvider()) { e in
            NowPlayingWidgetView(entry: e)
        }
        .configurationDisplayName("Now Playing")
        .description("What's playing, the next mix, and play, pause and skip.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

struct NowPlayingWidgetView: View {
    let entry: NowPlayingEntry
    @Environment(\.widgetFamily) private var family

    private var s: WidgetSnapshot { entry.snap }
    private var art: UIImage? { widgetImage(s.art) }

    var body: some View {
        content
            .widgetURL(URL(string: "dsoghplayer://nowplaying"))
            .containerBackground(for: .widget) {
                if family.isAccessory { Color.clear } else { LookBackground(look: entry.config.look, snap: s, art: art) }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch family {
        case .accessoryInline:
            Label(s.title.map { "\($0) · \(s.artist ?? "")" } ?? "Player", systemImage: s.playing ? "waveform" : "music.note")
        case .accessoryCircular:
            Button(intent: TogglePlayIntent()) {
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: s.playing ? "pause.fill" : "play.fill").font(.title3)
                }
            }
            .buttonStyle(.plain)
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Label(s.playing ? "Playing" : "Paused", systemImage: s.playing ? "waveform" : "pause.fill")
                    .font(.caption2.weight(.semibold)).widgetAccentable()
                Text(s.title ?? "Nothing playing").font(.headline).lineLimit(1)
                Text(s.artist ?? "Tap to open Player").font(.caption).lineLimit(1).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .systemSmall:
            small
        case .systemLarge:
            large
        default:
            medium
        }
    }

    private var empty: Bool { s.title == nil }

    private var small: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                ArtSquare(image: art, corner: 12).frame(width: 58, height: 58)
                Spacer(minLength: 0)
                if entry.config.buttons { playButton(size: 34) }
            }
            Spacer(minLength: 0)
            Text(s.title ?? (s.signedIn ? "Nothing playing" : "Player")).font(.subheadline.weight(.bold)).lineLimit(2)
            Text(s.artist ?? (s.signedIn ? "Tap to start" : "Open to sign in")).font(.caption).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
        }
        .foregroundStyle(.white)
    }

    private var medium: some View {
        HStack(spacing: 14) {
            ArtSquare(image: art, corner: 14).aspectRatio(1, contentMode: .fit)
            VStack(alignment: .leading, spacing: 3) {
                if let from = s.playingFrom {
                    Text(from.uppercased()).font(.caption2.weight(.bold)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                }
                Text(s.title ?? "Nothing playing").font(.headline).lineLimit(2)
                Text(s.artist ?? "Tap to start the DJ").font(.subheadline).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                Spacer(minLength: 0)
                if entry.config.buttons { controls } else if entry.config.showNext { nextLine }
            }
        }
        .foregroundStyle(.white)
    }

    private var large: some View {
        VStack(alignment: .leading, spacing: 10) {
            ArtSquare(image: art, corner: 18).aspectRatio(1, contentMode: .fit).frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.title ?? "Nothing playing").font(.title3.weight(.bold)).lineLimit(1)
                Text(s.artist ?? "Tap to start the DJ").font(.subheadline).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
            }
            if entry.config.showNext { nextLine }
            if entry.config.buttons { controls.frame(maxWidth: .infinity) }
        }
        .foregroundStyle(.white)
    }

    @ViewBuilder
    private var nextLine: some View {
        if let n = s.nextTitle {
            HStack(spacing: 5) {
                Image(systemName: "dial.medium.fill")
                Text(s.mix.map { "\($0) → \(n)" } ?? "Next: \(n)").lineLimit(1)
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white.opacity(0.8))
        }
    }

    private var controls: some View {
        HStack(spacing: 18) {
            Button(intent: PreviousSongIntent()) { Image(systemName: "backward.fill").font(.title3) }
            playButton(size: 40)
            Button(intent: NextSongIntent()) { Image(systemName: "forward.fill").font(.title3) }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    private func playButton(size: CGFloat) -> some View {
        Button(intent: TogglePlayIntent()) {
            Image(systemName: s.playing ? "pause.fill" : "play.fill")
                .font(.system(size: size * 0.42, weight: .bold))
                .frame(width: size, height: size)
                .background(.white.opacity(0.22), in: Circle())
                .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 0.6))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }
}

private extension WidgetFamily {
    var isAccessory: Bool { [.accessoryCircular, .accessoryRectangular, .accessoryInline].contains(self) }
}

// MARK: - Quick Play

struct QuickPlayConfig: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Quick Play"
    static let description = IntentDescription("One tap to start the DJ, your Liked Songs or a playlist.")

    @Parameter(title: "Look", default: .accent)
    var look: WidgetLook

    @Parameter(title: "First button", default: .dj)
    var kind1: QuickKind
    @Parameter(title: "First button's playlist")
    var playlist1: PlaylistEntity?

    @Parameter(title: "Second button", default: .liked)
    var kind2: QuickKind
    @Parameter(title: "Second button's playlist")
    var playlist2: PlaylistEntity?

    @Parameter(title: "Third button", default: .playlist)
    var kind3: QuickKind
    @Parameter(title: "Third button's playlist")
    var playlist3: PlaylistEntity?

    @Parameter(title: "Fourth button", default: .shuffle)
    var kind4: QuickKind
    @Parameter(title: "Fourth button's playlist")
    var playlist4: PlaylistEntity?
}

struct QuickPlayEntry: TimelineEntry {
    let date: Date
    let snap: WidgetSnapshot
    let config: QuickPlayConfig
}

struct QuickPlayProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> QuickPlayEntry {
        QuickPlayEntry(date: Date(), snap: .sample, config: QuickPlayConfig())
    }

    func snapshot(for configuration: QuickPlayConfig, in context: Context) async -> QuickPlayEntry {
        QuickPlayEntry(date: Date(), snap: .current(preview: context.isPreview), config: configuration)
    }

    func timeline(for configuration: QuickPlayConfig, in context: Context) async -> Timeline<QuickPlayEntry> {
        Timeline(entries: [QuickPlayEntry(date: Date(), snap: .current(preview: false), config: configuration)], policy: .never)
    }
}

struct QuickPlayWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "QuickPlay", intent: QuickPlayConfig.self, provider: QuickPlayProvider()) { e in
            QuickPlayView(entry: e)
        }
        .configurationDisplayName("Quick Play")
        .description("Start the DJ, Liked Songs or your playlists in one tap. Long-press the widget to pick the buttons.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct QuickPlayView: View {
    let entry: QuickPlayEntry
    @Environment(\.widgetFamily) private var family

    private struct Item: Identifiable {
        let id: Int
        let kind: QuickKind
        let playlist: PlaylistEntity?
    }

    private var items: [Item] {
        let c = entry.config
        var out = [Item(id: 0, kind: c.kind1, playlist: c.playlist1), Item(id: 1, kind: c.kind2, playlist: c.playlist2),
                   Item(id: 2, kind: c.kind3, playlist: c.playlist3), Item(id: 3, kind: c.kind4, playlist: c.playlist4)]
        // a "playlist" button with none picked shows one of your playlists
        var spare = entry.snap.playlists.filter { p in !out.contains { $0.playlist?.id == p.id } }
        for i in out.indices where out[i].kind == .playlist && out[i].playlist == nil {
            if !spare.isEmpty {
                let p = spare.removeFirst()
                out[i] = Item(id: i, kind: .playlist, playlist: PlaylistEntity(id: p.id, name: p.name, count: p.count))
            }
        }
        return out
    }

    var body: some View {
        Group {
            if !entry.snap.signedIn {
                SignInNote()
            } else {
                switch family {
                case .systemSmall:
                    tile(items[0], big: true)
                case .systemLarge:
                    VStack(spacing: 10) {
                        header
                        Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                            GridRow { tile(items[0], big: true); tile(items[1], big: true) }
                            GridRow { tile(items[2], big: true); tile(items[3], big: true) }
                        }
                    }
                default:
                    HStack(spacing: 10) {
                        ForEach(items) { tile($0, big: false) }
                    }
                }
            }
        }
        .containerBackground(for: .widget) { LookBackground(look: entry.config.look, snap: entry.snap, art: widgetImage(entry.snap.art)) }
    }

    private var header: some View {
        HStack {
            Image(systemName: "dial.medium.fill")
            Text(entry.snap.profile.map { "\($0)'s Player" } ?? "Player").font(.headline)
            Spacer()
        }
        .foregroundStyle(.white)
    }

    private func info(_ item: Item) -> (title: String, icon: String, art: UIImage?, colors: [Color]) {
        switch item.kind {
        case .dj: return ("DJ", "dial.medium.fill", nil, [entry.snap.accentColor, .purple])
        case .liked: return ("Liked Songs", "heart.fill", nil, [Color(red: 0.36, green: 0.17, blue: 0.94), Color(red: 0.62, green: 0.75, blue: 1)])
        case .shuffle: return ("Shuffle all", "shuffle", nil, [.orange, .pink])
        case .resume: return (entry.snap.title ?? "Resume", "play.fill", widgetImage(entry.snap.art), [.gray, .black])
        case .playlist:
            let p = item.playlist
            let art = entry.snap.playlists.first { $0.id == p?.id }.flatMap { widgetImage($0.art) }
            return (p?.name ?? "Pick a playlist", "music.note.list", art, [.teal, .blue])
        }
    }

    private func tile(_ item: Item, big: Bool) -> some View {
        let i = info(item)
        return Button(intent: QuickPlayIntent(kind: item.kind, playlist: item.playlist)) {
            ZStack(alignment: .bottomLeading) {
                if let art = i.art {
                    Image(uiImage: art).resizable().scaledToFill()
                    LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom)
                } else {
                    LinearGradient(colors: i.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: i.icon).font(.system(size: big ? 30 : 20, weight: .bold)).foregroundStyle(.white.opacity(0.9))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if big || family != .systemMedium {
                    HStack(spacing: 4) {
                        Image(systemName: "play.fill").font(.system(size: 9, weight: .black))
                        Text(i.title).font(.caption.weight(.bold)).lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .padding(8)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: family == .systemSmall ? 18 : 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: family == .systemSmall ? 18 : 14, style: .continuous).stroke(.white.opacity(0.18), lineWidth: 0.6))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Replay

struct ReplayEntry: TimelineEntry {
    let date: Date
    let snap: WidgetSnapshot
}

struct ReplayProvider: TimelineProvider {
    func placeholder(in context: Context) -> ReplayEntry { ReplayEntry(date: Date(), snap: .sample) }
    func getSnapshot(in context: Context, completion: @escaping (ReplayEntry) -> Void) {
        completion(ReplayEntry(date: Date(), snap: .current(preview: context.isPreview)))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<ReplayEntry>) -> Void) {
        let next = Calendar.current.date(byAdding: .hour, value: 3, to: Date()) ?? Date().addingTimeInterval(10800)
        completion(Timeline(entries: [ReplayEntry(date: Date(), snap: .current(preview: false))], policy: .after(next)))
    }
}

struct ReplayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Replay", provider: ReplayProvider()) { e in
            ReplayWidgetView(entry: e)
        }
        .configurationDisplayName("Replay")
        .description("This month's listening: minutes, your top song and artist.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct ReplayWidgetView: View {
    let entry: ReplayEntry
    @Environment(\.widgetFamily) private var family
    private var s: WidgetSnapshot { entry.snap }

    var body: some View {
        Group {
            if family == .systemSmall { small } else { medium }
        }
        .foregroundStyle(.white)
        .widgetURL(URL(string: "dsoghplayer://replay"))
        .containerBackground(for: .widget) {
            LinearGradient(colors: [s.accentColor.opacity(0.9), Color(red: 0.1, green: 0.05, blue: 0.2)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private var monthName: String {
        let f = DateFormatter()
        f.dateFormat = "LLLL"
        return f.string(from: Date())
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("REPLAY · \(monthName.uppercased())").font(.caption2.weight(.heavy)).foregroundStyle(.white.opacity(0.7))
            Spacer(minLength: 0)
            Text("\(s.minutesMonth)").font(.system(size: 38, weight: .black, design: .rounded)).minimumScaleFactor(0.6).lineLimit(1)
            Text("minutes").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.8))
            if let a = s.topArtist {
                Text("Top: \(a)").font(.caption2.weight(.semibold)).lineLimit(1).foregroundStyle(.white.opacity(0.85))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var medium: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("REPLAY · \(monthName.uppercased())").font(.caption2.weight(.heavy)).foregroundStyle(.white.opacity(0.7))
                Spacer(minLength: 0)
                Text("\(s.minutesMonth)").font(.system(size: 40, weight: .black, design: .rounded)).minimumScaleFactor(0.6).lineLimit(1)
                Text("minutes · \(s.playsMonth) plays").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.8))
                if let a = s.topArtist {
                    Label("\(a) · \(s.topArtistPlays)", systemImage: "music.mic").font(.caption2.weight(.semibold)).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 4) {
                ArtSquare(image: widgetImage(s.topSongArt), corner: 12).frame(width: 84, height: 84)
                Text(s.topSong ?? "Play something").font(.caption.weight(.bold)).lineLimit(1)
                Text(s.topSongArtist ?? "").font(.caption2).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
            }
            .frame(width: 90)
        }
    }
}
