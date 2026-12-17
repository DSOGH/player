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

/// how a widget looks (picked in Player › Settings › Widgets)
enum WidgetLook: String {
    case artwork, accent, dark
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

// MARK: - buttons that work in place

/// A widget button: runs in the widget itself, leaves the command for Player and pings it (Player is awake
/// in the background while music plays and for a while after a pause). No App Intent has to run in the app.
struct WidgetCommandIntent: AppIntent {
    static let title: LocalizedStringResource = "Player Button"
    static var isDiscoverable: Bool { false }

    @Parameter(title: "Command")
    var cmd: String

    init() {}
    init(_ cmd: String) { self.cmd = cmd }

    func perform() async throws -> some IntentResult {
        IntentLog.add("pressed \(cmd)")
        WidgetMailbox.send(cmd)
        // show the change straight away (Player confirms it a moment later)
        if cmd == "toggle", var s = SharedBox.read() {
            s.playing.toggle()
            SharedBox.write(s)
        }
        return .result()
    }
}

extension WidgetSnapshot {
    /// Player can hear a button press right now
    func awake(at d: Date) -> Bool { (awakeUntil ?? 0) > d.timeIntervalSince1970 }
}

/// a button that works in place while Player is awake, and opens Player when it isn't
struct ActionButton<Label: View>: View {
    let cmd: String
    let awake: Bool
    @ViewBuilder let label: () -> Label

    var body: some View {
        if awake {
            Button(intent: WidgetCommandIntent(cmd)) { label() }.buttonStyle(.plain)
        } else {
            Link(destination: WidgetLinks.action(cmd)) { label() }
        }
    }
}

// MARK: - Now Playing

struct SnapEntry: TimelineEntry {
    let date: Date
    let snap: WidgetSnapshot
}

/// the app asks for fresh ones whenever something changes
struct SnapProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapEntry { SnapEntry(date: Date(), snap: .sample) }
    func getSnapshot(in context: Context, completion: @escaping (SnapEntry) -> Void) {
        completion(SnapEntry(date: Date(), snap: .current(preview: context.isPreview)))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapEntry>) -> Void) {
        let snap = WidgetSnapshot.current(preview: false)
        var entries = [SnapEntry(date: Date(), snap: snap)]
        // when Player goes to sleep, the buttons switch to opening it
        if let a = snap.awakeUntil, a > Date().timeIntervalSince1970 {
            entries.append(SnapEntry(date: Date(timeIntervalSince1970: a + 1), snap: snap))
        }
        completion(Timeline(entries: entries, policy: .after(Date().addingTimeInterval(3600))))
    }
}

extension WidgetSnapshot {
    var widgetLook: WidgetLook { look.flatMap(WidgetLook.init(rawValue:)) ?? .artwork }
}

struct NowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NowPlayingLinks", provider: SnapProvider()) { e in
            NowPlayingWidgetView(entry: e)
        }
        .configurationDisplayName("Now Playing")
        .description("What's playing and the next mix. Change its look in Player › Settings › Widgets.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

struct NowPlayingWidgetView: View {
    let entry: SnapEntry
    @Environment(\.widgetFamily) private var family

    private var s: WidgetSnapshot { entry.snap }
    private var art: UIImage? { widgetImage(s.art) }
    private var buttons: Bool { s.showButtons ?? true }
    private var showNext: Bool { s.showNext ?? true }

    var body: some View {
        content
            .widgetURL(family == .accessoryCircular ? WidgetLinks.toggle : WidgetLinks.nowPlaying)
            .containerBackground(for: .widget) {
                if family.isAccessory { Color.clear } else { LookBackground(look: s.widgetLook, snap: s, art: art) }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch family {
        case .accessoryInline:
            Label(s.title.map { "\($0) · \(s.artist ?? "")" } ?? "Player", systemImage: s.playing ? "waveform" : "music.note")
        case .accessoryCircular:
            if s.awake(at: entry.date) {
                Button(intent: WidgetCommandIntent("toggle")) {
                    ZStack {
                        AccessoryWidgetBackground()
                        Image(systemName: s.playing ? "pause.fill" : "play.fill").font(.title3)
                    }
                }
                .buttonStyle(.plain)
            } else {
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: s.playing ? "pause.fill" : "play.fill").font(.title3)
                }
            }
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

    private var small: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                ArtSquare(image: art, corner: 12).frame(width: 58, height: 58)
                Spacer(minLength: 0)
                if buttons, s.title != nil, s.awake(at: entry.date) {
                    Button(intent: WidgetCommandIntent("toggle")) {
                        Image(systemName: s.playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 15, weight: .bold))
                            .frame(width: 36, height: 36)
                            .background(.white.opacity(0.22), in: Circle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Image(systemName: s.playing ? "waveform" : "pause.fill")
                        .font(.system(size: 14, weight: .bold)).foregroundStyle(.white.opacity(0.8))
                }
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
                if buttons { controls } else if showNext { nextLine }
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
            if showNext { nextLine }
            if buttons { controls.frame(maxWidth: .infinity) }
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
        let awake = s.awake(at: entry.date)
        return HStack(spacing: 18) {
            ActionButton(cmd: "previous", awake: awake) { Image(systemName: "backward.fill").font(.title3).frame(width: 34, height: 34) }
            ActionButton(cmd: s.title == nil ? "dj" : "toggle", awake: awake) {
                Image(systemName: s.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 17, weight: .bold))
                    .frame(width: 40, height: 40)
                    .background(.white.opacity(0.22), in: Circle())
                    .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 0.6))
                    .contentTransition(.symbolEffect(.replace))
            }
            ActionButton(cmd: "next", awake: awake) { Image(systemName: "forward.fill").font(.title3).frame(width: 34, height: 34) }
        }
        .foregroundStyle(.white)
    }
}

private extension WidgetFamily {
    var isAccessory: Bool { [.accessoryCircular, .accessoryRectangular, .accessoryInline].contains(self) }
}

// MARK: - Quick Play

struct QuickPlayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "QuickPlayLinks", provider: SnapProvider()) { e in
            QuickPlayView(entry: e)
        }
        .configurationDisplayName("Quick Play")
        .description("Start the DJ, Liked Songs or a playlist in one tap. Pick the buttons in Player › Settings › Widgets.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct QuickPlayView: View {
    let entry: SnapEntry
    @Environment(\.widgetFamily) private var family

    private struct Item: Identifiable {
        let id: Int
        let action: String           // "dj", "liked", "playlist:<id>"…
        var playlist: WidgetSnapshot.List?
    }

    private var items: [Item] {
        let raw = (entry.snap.quick ?? ["dj", "liked", "playlist:", "shuffle"]) + ["dj", "liked", "shuffle", "resume"]
        var out = raw.prefix(4).enumerated().map { Item(id: $0.offset, action: $0.element) }
        var spare = entry.snap.playlists
        for i in out.indices where out[i].action.hasPrefix("playlist:") {
            let id = String(out[i].action.dropFirst("playlist:".count))
            if let p = entry.snap.playlists.first(where: { $0.id == id }) {
                out[i].playlist = p
                spare.removeAll { $0.id == id }
            }
        }
        // a playlist button with none picked shows one of your playlists
        for i in out.indices where out[i].action.hasPrefix("playlist:") && out[i].playlist == nil {
            if !spare.isEmpty { out[i].playlist = spare.removeFirst() }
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
        .widgetURL(family == .systemSmall && !entry.snap.awake(at: entry.date) ? link(items[0]) : nil)
        .containerBackground(for: .widget) { LookBackground(look: entry.snap.widgetLook, snap: entry.snap, art: widgetImage(entry.snap.art)) }
    }

    private var header: some View {
        HStack {
            Image(systemName: "dial.medium.fill")
            Text(entry.snap.profile.map { "\($0)'s Player" } ?? "Player").font(.headline)
            Spacer()
        }
        .foregroundStyle(.white)
    }

    private func link(_ item: Item) -> URL {
        if let p = item.playlist { return WidgetLinks.action("playlist/\(p.id)") }
        if item.action.hasPrefix("playlist:") { return WidgetLinks.action("dj") }
        return WidgetLinks.action(item.action)
    }

    private func info(_ item: Item) -> (title: String, icon: String, art: UIImage?, colors: [Color]) {
        if let p = item.playlist { return (p.name, "music.note.list", widgetImage(p.art), [.teal, .blue]) }
        switch item.action {
        case "liked": return ("Liked Songs", "heart.fill", nil, [Color(red: 0.36, green: 0.17, blue: 0.94), Color(red: 0.62, green: 0.75, blue: 1)])
        case "shuffle": return ("Shuffle all", "shuffle", nil, [.orange, .pink])
        case "resume": return (entry.snap.title ?? "Resume", "play.fill", widgetImage(entry.snap.art), [.gray, .black])
        default: return ("DJ", "dial.medium.fill", nil, [entry.snap.accentColor, .purple])
        }
    }

    private func command(_ item: Item) -> String {
        if let p = item.playlist { return "playlist/\(p.id)" }
        if item.action.hasPrefix("playlist:") { return "dj" }
        return item.action
    }

    @ViewBuilder
    private func tile(_ item: Item, big: Bool) -> some View {
        let face = tileFace(item, big: big)
        if entry.snap.awake(at: entry.date) {
            Button(intent: WidgetCommandIntent(command(item))) { face }.buttonStyle(.plain)
        } else if family == .systemSmall {
            face
        } else {
            Link(destination: link(item)) { face }
        }
    }

    private func tileFace(_ item: Item, big: Bool) -> some View {
        let i = info(item)
        return ZStack(alignment: .bottomLeading) {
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
