import AppIntents
import AVFoundation
import SwiftUI

/// Settings, iPhone-style: your profile on top, then a page for each part of the app
struct SettingsView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var profiles: ProfileStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var downloads = DownloadStore.shared

    var body: some View {
        List {
            if let p = profiles.active {
                Section {
                    NavigationLink { ProfileSettingsPage() } label: {
                        HStack(spacing: 14) {
                            ProfileAvatar(profile: p, size: 58)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(p.name).font(.title3.weight(.semibold))
                                Text(cloudLine).font(.caption).foregroundStyle(Theme.text2).lineLimit(2)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                .listRowBackground(Theme.card)
            }

            Section {
                row("Playback", "play.fill", .red, value: settings.transition.title) { PlaybackSettingsPage() }
                row("DJ", "dial.medium.fill", .purple, value: settings.djStyle.title) { DJSettingsPage() }
                row("DJ voice", "waveform", .pink, value: settings.voice == .off ? "Off" : settings.voiceEngine.title.components(separatedBy: " (").first) {
                    VoiceSettingsView()
                }
                row("Sound & EQ", "slider.vertical.3", .orange, value: settings.eqOn ? "EQ on" : nil) { SoundSettingsPage() }
            }
            .listRowBackground(Theme.card)

            Section {
                row("Appearance", "paintbrush.fill", .blue, value: settings.playerStyle.title.components(separatedBy: " (").first) { AppearanceSettingsPage() }
                row("Downloads", "arrow.down.circle.fill", .green, value: downloads.offlineMode ? "Offline mode" : "\(downloads.done.count) songs") {
                    DownloadSettingsPage()
                }
                row("Siri & Shortcuts", "mic.fill", .indigo, value: nil) { SiriSettingsPage() }
                row("Widgets", "square.grid.2x2.fill", .cyan, value: nil) { WidgetSettingsPage() }
                row("Notifications", "bell.badge.fill", .red, value: settings.notifyMessages ? "On" : "Off") { NotificationSettingsPage() }
                row("Friends", "person.2.fill", .teal, value: nil) { FriendSettingsPage() }
            }
            .listRowBackground(Theme.card)

            Section {
                row("Screens & car", "car.fill", .gray, value: nil) { ScreenSettingsPage() }
                row("Plex & library", "server.rack", .yellow, value: app.account?.server?.name) { PlexSettingsPage() }
                row("Add music", "plus.rectangle.on.folder.fill", .indigo, value: nil) { AddMusicPage() }
                row("Storage", "internaldrive.fill", .gray, value: nil) { StorageSettingsPage() }
                row("About", "info.circle.fill", .blue, value: version) { AboutPage() }
            }
            .listRowBackground(Theme.card)

            Section {
                row("Share Player", "square.and.arrow.up.fill", .pink, value: nil) { SharePlayerPage() }
            } footer: {
                Text("Get Player for your friends: show them the code or send them the link.")
            }
            .listRowBackground(Theme.card)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }

    }

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }

    private var cloudLine: String {
        if let e = profiles.cloudError { return e }
        if profiles.cloudBusy { return "Saving to Plex…" }
        if let d = profiles.lastSaved { return "Saved to Plex \(d.formatted(.relative(presentation: .named)))" }
        return settings.cloudSync ? "Kept on your Plex server" : "Only on this iPhone"
    }

    private func row<D: View>(_ title: String, _ icon: String, _ color: Color, value: String?, @ViewBuilder _ dest: @escaping () -> D) -> some View {
        NavigationLink { dest() } label: {
            HStack(spacing: 12) {
                SettingsIcon(icon: icon, color: color)
                Text(title)
                Spacer()
                if let value { Text(value).foregroundStyle(Theme.text2).lineLimit(1) }
            }
        }
    }
}

/// a page friends can scan or get sent, to install Player themselves
struct SharePlayerPage: View {
    static let link = URL(string: "https://dsogh.github.io/player/get/")!
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                VStack(spacing: 6) {
                    Text("Get Player").font(.title.bold())
                    Text("Your friend scans this with their iPhone Camera and follows the steps. It’s free.")
                        .font(.subheadline).foregroundStyle(Theme.text2).multilineTextAlignment(.center)
                }
                .padding(.horizontal, 24)

                PlainQR(text: Self.link.absoluteString)
                    .frame(width: 230, height: 230)
                    .padding(18)
                    .background(.white, in: RoundedRectangle(cornerRadius: 26, style: .continuous))

                VStack(spacing: 10) {
                    ShareLink(item: Self.link, subject: Text("Get Player"),
                              message: Text("Get Player 🎧 It mixes your music like a DJ. Follow the steps here:")) {
                        Label("Send the link", systemImage: "square.and.arrow.up")
                            .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .foregroundStyle(.white)
                    }
                    Button {
                        UIPasteboard.general.url = Self.link
                        copied = true
                    } label: {
                        Label(copied ? "Copied" : "Copy link", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
                .padding(.horizontal, 24)

                VStack(alignment: .leading, spacing: 10) {
                    Text("What they’ll need").font(.headline)
                    Text("• SideStore, which installs Player with a free Apple ID. They need a computer once to set it up.")
                    Text("• Music on Plex. If they don’t have a Plex server, share yours: on Plex go to Settings › Manage Library Access and add their Plex account.")
                    Text("• After that, Player updates from SideStore like any app.")
                }
                .font(.subheadline).foregroundStyle(Theme.text2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.horizontal, 24)
            }
            .padding(.vertical, 24)
        }
        .background(Theme.bg)
        .navigationTitle("Share Player")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// a plain square QR code that the Camera app reads
struct PlainQR: View {
    let text: String
    var body: some View {
        let m = QRMatrix.make(text) ?? []
        Canvas { ctx, size in
            guard let n = m.first?.count, n > 0 else { return }
            let cell = min(size.width, size.height) / CGFloat(n)
            var path = Path()
            for (y, row) in m.enumerated() {
                for (x, on) in row.enumerated() where on {
                    path.addRect(CGRect(x: CGFloat(x) * cell, y: CGFloat(y) * cell, width: cell + 0.5, height: cell + 0.5))
                }
            }
            ctx.fill(path, with: .color(.black))
        }
    }
}

/// the little colored square in front of each settings row
struct SettingsIcon: View {
    let icon: String
    let color: Color
    var body: some View {
        Image(systemName: icon)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 29, height: 29)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// a settings page: dark form, title
private struct Page<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    var body: some View {
        Form { content }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - pages

struct PlaybackSettingsPage: View {
    @EnvironmentObject var settings: Settings
    var body: some View {
        Page(title: "Playback") {
            Section {
                Picker("Between songs", selection: $settings.transition) {
                    ForEach(TransitionMode.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("Between songs")
            } footer: {
                Text("DJ Mix blends songs like a DJ would. Crossfade fades one into the next. Gapless plays them straight through.")
            }
            .listRowBackground(Theme.card)
            if settings.transition == .crossfade {
                Section {
                    VStack(alignment: .leading) {
                        Text("Crossfade: \(Int(settings.crossfadeSeconds)) seconds")
                        Slider(value: $settings.crossfadeSeconds, in: 1...15, step: 1)
                    }
                }
                .listRowBackground(Theme.card)
            }
            Section {
                Toggle("Trim silence between songs", isOn: $settings.skipSilence)
                Toggle("Keep albums gapless", isOn: $settings.gaplessAlbums)
                Toggle("Keep playing similar music", isOn: $settings.autoplay)
            } footer: {
                Text("When your queue ends, the DJ keeps going with songs that fit.")
            }
            .listRowBackground(Theme.card)
            Section {
                Toggle("Report plays to Plex", isOn: $settings.reportPlays)
            } footer: {
                Text("Plex counts plays and shows what’s playing on your server.")
            }
            .listRowBackground(Theme.card)
        }
    }
}

struct DJSettingsPage: View {
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var library: LibraryStore
    var body: some View {
        Page(title: "DJ") {
            Section {
                Picker("Style", selection: $settings.djStyle) {
                    ForEach(DJStyle.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(settings.djStyle.blurb).font(.caption).foregroundStyle(Theme.text2)
            } header: { Text("Mixing style") }
            .listRowBackground(Theme.card)
            Section {
                Toggle("Beat-match", isOn: $settings.beatMatch)
                if settings.beatMatch {
                    VStack(alignment: .leading) {
                        Text("Change tempo by up to \(Int(settings.maxTempoChange))%")
                        Slider(value: $settings.maxTempoChange, in: 2...12, step: 1)
                    }
                }
                Toggle("Key lock", isOn: $settings.keyLock)
            } footer: {
                Text(settings.keyLock
                     ? "Keeps each song’s key when the tempo changes. Costs a little sound quality during mixes."
                     : "Tempo changes work like a turntable (cleanest sound). A few percent of pitch change is barely noticeable.")
            }
            .listRowBackground(Theme.card)
            Section {
                Toggle("Custom transitions", isOn: $settings.customTransitions)
                NavigationLink { CustomTransitionsPage() } label: {
                    LabeledContent("My transitions", value: "\(CustomMixes.shared.all.count)")
                }
            } header: {
                Text("Custom transitions")
            } footer: {
                Text("Make your own transition from one song into another: where they meet, how long, the move, or your own curves for volume, bass, highs, filter and echo. The DJ plays it whenever those two songs come up back to back.")
            }
            .listRowBackground(Theme.card)
            Section {
                VStack(alignment: .leading) {
                    Text("Mix now lets the song play \(Int(settings.mixNowLead)) more seconds")
                    Slider(value: $settings.mixNowLead, in: 2...16, step: 1)
                }
            } footer: {
                Text("Then it mixes on the next bar line. Press Mix now again while it waits to go straight away.")
            }
            .listRowBackground(Theme.card)
            Section {
                Toggle("Stay in the same kind of music", isOn: $settings.genreLock)
                Toggle("Learn from songs I skip", isOn: $settings.learnSkips)
            } header: {
                Text("Picking songs")
            } footer: {
                Text("With the first on, the DJ’s picks stay in one lane — no rock after rap. Songs you skip early stay away for the rest of that listening session (not for ever), and an artist you skip twice sits out too.")
            }
            .listRowBackground(Theme.card)
            Section {
                LabeledContent("Hidden from the DJ", value: "\(library.user.hidden.count) songs")
                if !library.user.hidden.isEmpty {
                    Button("Let the DJ play them again") { library.unhideAll() }
                }
            } footer: {
                Text("Long-press any song › Hide from DJ & radio. You can still play hidden songs yourself.")
            }
            .listRowBackground(Theme.card)
        }
    }
}

struct SoundSettingsPage: View {
    @EnvironmentObject var settings: Settings
    var body: some View {
        Page(title: "Sound & EQ") {
            Section {
                Toggle("Volume leveling", isOn: $settings.leveling)
            } footer: {
                Text("Every song plays at about the same loudness, so mixes stay even.")
            }
            .listRowBackground(Theme.card)
            Section {
                Toggle("Equalizer", isOn: $settings.eqOn)
                if settings.eqOn {
                    Picker("Preset", selection: Binding(get: {
                        EQPreset.all.first { $0.gains == settings.eqGains }?.name ?? "Custom"
                    }, set: { name in
                        if let p = EQPreset.all.first(where: { $0.name == name }) {
                            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { settings.eqGains = p.gains }
                        }
                    })) {
                        ForEach(EQPreset.all) { Text($0.name).tag($0.name) }
                        if !EQPreset.all.contains(where: { $0.gains == settings.eqGains }) { Text("Custom").tag("Custom") }
                    }
                    EQSliders()
                }
            }
            .listRowBackground(Theme.card)
            Section {
                VStack(alignment: .leading) {
                    Text("Music under the DJ’s voice: \(Int(settings.voiceDuck * 100))%")
                    Slider(value: $settings.voiceDuck, in: 0.1...0.8, step: 0.05)
                }
            }
            .listRowBackground(Theme.card)
        }
    }
}

struct AppearanceSettingsPage: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var player: PlayerController
    @ViewBuilder
    private func swatch(_ a: AccentChoice) -> some View {
        switch a {
        case .rgb:
            Circle().fill(AngularGradient(colors: [.red, .orange, .yellow, .green, .cyan, .blue, .purple, .pink, .red], center: .center))
                .overlay(Circle().fill(.white.opacity(0.08)))
        case .album:
            Circle().fill(LinearGradient(colors: [a.color, a.color.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(Image(systemName: "opticaldisc").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white.opacity(0.9)))
        default:
            Circle().fill(a.color.gradient)
        }
    }

    var body: some View {
        Page(title: "Appearance") {
            Section {
                HStack(spacing: 12) {
                    ForEach(PlayerStyle.allCases) { s in
                        Button {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { settings.playerStyle = s }
                        } label: {
                            VStack(spacing: 8) {
                                StylePreview(style: s)
                                    .frame(height: 150)
                                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(settings.playerStyle == s ? Theme.accent : .white.opacity(0.1), lineWidth: 2.5))
                                    .scaleEffect(settings.playerStyle == s ? 1 : 0.95)
                                Text(s.title).font(.footnote.weight(.semibold))
                                    .foregroundStyle(settings.playerStyle == s ? .white : Theme.text2)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 6)
            } header: {
                Text("Player")
            } footer: {
                Text("Classic is the website’s player: a DJ Mix button, and the next mix sliding in underneath with “Hear it”.")
            }
            .listRowBackground(Theme.card)
            Section {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 14) {
                    ForEach(AccentChoice.allCases) { a in
                        Button {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { settings.accent = a }
                        } label: {
                            swatch(a)
                                .frame(width: 42, height: 42)
                                .overlay(Circle().stroke(.white, lineWidth: settings.accent == a ? 3 : 0).padding(-4))
                                .overlay { if settings.accent == a { Image(systemName: "checkmark").font(.footnote.weight(.heavy)) } }
                        }
                        .buttonStyle(PressableStyle(scale: 0.85))
                    }
                }
                .padding(.vertical, 6)
            } header: {
                Text("Highlight color")
            } footer: {
                Text("RGB slowly cycles through the rainbow, like RGB lighting. Album takes its color from the artwork of the song that's playing and glides to the next one with each song.")
            }
            .listRowBackground(Theme.card)
            Section("Now Playing") {
                Toggle("Moving artwork background", isOn: $settings.animatedBackground)
                Toggle("Artwork pulses with the beat", isOn: $settings.beatPulse)
                Toggle("Artwork shrinks when paused", isOn: $settings.shrinkArtOnPause)
                Toggle("Show the next mix", isOn: $settings.showNextMix)
                Toggle("Lossless badge", isOn: $settings.showFormatBadge)
                Toggle("Tempo and key", isOn: $settings.showBpm)
            }
            .listRowBackground(Theme.card)
            Section("Mini player") {
                Toggle("Previous button", isOn: $settings.miniPrev)
            }
            .listRowBackground(Theme.card)
            Section {
                Toggle("Haptics", isOn: $settings.haptics)
            } footer: {
                Text("Little taps under your finger when you like, swipe or pick something.")
            }
            .listRowBackground(Theme.card)
        }
    }
}

/// a tiny drawing of each player style
private struct StylePreview: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    let style: PlayerStyle
    var body: some View {
        ZStack {
            LinearGradient(colors: [Theme.accent.opacity(0.55), Theme.bg], startPoint: .top, endPoint: .bottom)
            VStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.35)).frame(width: 64, height: 64)
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Capsule().fill(.white).frame(width: style == .classic ? 52 : 44, height: style == .classic ? 6 : 5)
                        Capsule().fill(.white.opacity(0.5)).frame(width: 34, height: 4)
                    }
                    Spacer()
                    Circle().fill(.white.opacity(style == .classic ? 0.25 : 0)).frame(width: 14, height: 14)
                        .overlay(Image(systemName: "heart").font(.system(size: 7)))
                }
                .padding(.horizontal, 12)
                Capsule().fill(.white.opacity(0.3)).frame(height: 3).padding(.horizontal, 12)
                HStack(spacing: style == .classic ? 9 : 14) {
                    if style == .classic { Image(systemName: "shuffle") }
                    Image(systemName: "backward.fill")
                    Image(systemName: "play.fill").font(.system(size: 13))
                    Image(systemName: "forward.fill")
                    if style == .classic { Image(systemName: "repeat") }
                }
                .font(.system(size: 8))
                if style == .classic {
                    Capsule().fill(.white.opacity(0.22)).frame(width: 44, height: 12)
                        .overlay(Text("✦ DJ Mix").font(.system(size: 6, weight: .bold)))
                } else {
                    Capsule().fill(Theme.accent).frame(width: 40, height: 10)
                }
            }
            .foregroundStyle(.white)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct DownloadSettingsPage: View {
    @ObservedObject private var downloads = DownloadStore.shared
    var body: some View {
        Page(title: "Downloads") {
            Section {
                NavigationLink { DownloadsView() } label: {
                    LabeledContent("Downloaded", value: "\(downloads.done.count) songs · \(ByteCountFormatter.string(fromByteCount: downloads.bytes, countStyle: .file))")
                }
                Toggle("Offline mode", isOn: $downloads.offlineMode)
            } footer: {
                Text("Offline mode plays only your downloads, even with a connection — handy on a plane or to save data.")
            }
            .listRowBackground(Theme.card)
            Section {
                Picker("Quality", selection: $downloads.original) {
                    Text("Original (lossless when you have it)").tag(true)
                    Text("High · 320 kbps MP3").tag(false)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("Download quality")
            } footer: {
                Text("Original files sound best; 320 kbps takes about a third of the space. Changing this only affects new downloads.")
            }
            .listRowBackground(Theme.card)
            Section {
                Toggle("Download using cellular", isOn: $downloads.cellular)
            }
            .listRowBackground(Theme.card)
        }
        .task { await downloads.measure() }
    }
}

struct NotificationSettingsPage: View {
    @EnvironmentObject var settings: Settings
    @ObservedObject private var notifier = Notifier.shared
    var body: some View {
        Page(title: "Notifications") {
            if notifier.allowed == false {
                Section {
                    Button("Turn notifications on in iOS Settings") {
                        if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                    }
                } footer: {
                    Text("Notifications for Player are switched off in iOS Settings.")
                }
                .listRowBackground(Theme.card)
            } else if notifier.allowed == nil {
                Section {
                    Button("Allow notifications") { notifier.ask() }
                }
                .listRowBackground(Theme.card)
            }
            Section {
                Toggle("Messages from friends", isOn: $settings.notifyMessages)
                Toggle("Show what they said", isOn: $settings.notifyPreview).disabled(!settings.notifyMessages)
                Toggle("When friends start listening", isOn: $settings.notifyFriends)
            } footer: {
                Text("While Player is open or playing music, messages arrive instantly. When it's closed, iOS doesn't let it check for messages, except now and then if Background App Refresh is on. For alerts that always come through, use the ntfy app below.")
            }
            .listRowBackground(Theme.card)
            ClosedAppAlertsSection()
        }
        .task { await notifier.refreshStatus() }
        .onChange(of: settings.notifyMessages) { on in if on, notifier.allowed == nil { notifier.ask() } }
        .onChange(of: settings.notifyFriends) { on in if on, notifier.allowed == nil { notifier.ask() } }
    }
}

/// Alerts while Player is closed, through the free ntfy app: friends' phones ring your topic with
/// "Name sent you a message" (never the message itself), and tapping it opens the chat in Player.
struct ClosedAppAlertsSection: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var friends: FriendsService
    @State private var copied: String?

    var body: some View {
        Section {
            Link(destination: URL(string: "https://apps.apple.com/app/ntfy/id1625396347")!) {
                Label("Get the ntfy app (free)", systemImage: "arrow.down.app.fill")
            }
            ForEach(friends.bellTopics, id: \.self) { topic in
                Button {
                    UIPasteboard.general.string = topic
                    withAnimation { copied = topic }
                    if settings.haptics { UINotificationFeedbackGenerator().notificationOccurred(.success) }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Your alert topic").foregroundStyle(.white)
                            Text(topic).font(.caption.monospaced()).foregroundStyle(Theme.text2).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Image(systemName: copied == topic ? "checkmark.circle.fill" : "doc.on.doc")
                            .foregroundStyle(copied == topic ? Theme.green : Theme.accent)
                    }
                }
            }
            Toggle("I get alerts from the ntfy app", isOn: $settings.ntfyAlerts)
        } header: {
            Text("When Player is closed")
        } footer: {
            Text("1. Install ntfy. 2. Copy your alert topic above. 3. In ntfy tap +, paste it" + (settings.relayBase == "https://ntfy.sh" ? "" : ", turn on “Use another server” and enter \(settings.relayBase)") + ", and subscribe. Friends using this version of Player then ring it with who sent something (never what they said; messages stay encrypted), and tapping the alert opens the chat. Turn on the switch so Player doesn't buzz twice.")
        }
        .listRowBackground(Theme.card)
    }
}

struct FriendSettingsPage: View {
    @EnvironmentObject var settings: Settings
    var body: some View {
        Page(title: "Friends") {
            Section {
                Toggle("Show friends what I’m playing", isOn: $settings.shareNowPlaying)
            }
            .listRowBackground(Theme.card)
            Section {
                TextField("Relay", text: $settings.friendRelay).autocorrectionDisabled().textInputAutocapitalization(.never).font(.footnote)
            } header: {
                Text("Relay")
            } footer: {
                Text("Messages are end-to-end encrypted and pass through a ntfy relay (ntfy.sh unless you change it — use the same one as the website).")
            }
            .listRowBackground(Theme.card)
        }
    }
}

struct ScreenSettingsPage: View {
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Page(title: "Screens & car") {
            Section {
                Toggle("Side by side on big screens", isOn: $settings.splitLayout)
                if settings.splitLayout {
                    Toggle("Player first", isOn: $settings.splitSwap)
                    VStack(alignment: .leading) {
                        Text("Space for the fold: \(Int(settings.splitGap)) pt")
                        Slider(value: $settings.splitGap, in: 0...60, step: 2)
                    }
                }
            } footer: {
                Text("On a foldable opened up (or an iPad) the library and the player sit side by side. iOS doesn’t tell apps where the fold is, so the split is in the middle — add space if the crease covers something.")
            }
            .listRowBackground(Theme.card)
            Section {
                Toggle("Car mode when connected to a car", isOn: $settings.carModeAuto)
                Button("Open Car mode") { app.showSettings = false; app.carMode = true }
            } footer: {
                Text("CarPlay: the Player-CarPlay.ipa build has a full CarPlay app (DJ, your music, Mix now). CarPlay only shows it when the app’s signature carries Apple’s CarPlay permission, which works with TrollStore; other sideloading tools remove it, and then Player shows up in CarPlay’s Now Playing.")
            }
            .listRowBackground(Theme.card)
        }
    }
}

struct PlexSettingsPage: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var library: LibraryStore
    var body: some View {
        Page(title: "Plex & library") {
            Section {
                if let a = app.account {
                    LabeledContent("Signed in as", value: a.username)
                    if let s = a.server { LabeledContent("Server", value: s.name) }
                    if let b = a.base, let host = URL(string: b)?.host {
                        LabeledContent("Address", value: host).font(.caption)
                    }
                }
                LabeledContent("Songs", value: library.tracks.count.formatted())
                LabeledContent("Albums", value: library.albums.count.formatted())
                LabeledContent("Artists", value: library.artists.count.formatted())
            }
            .listRowBackground(Theme.card)
            Section {
                Button(library.syncing ? "Syncing…" : "Sync library now") { Task { await app.refresh() } }
                    .disabled(library.syncing)
                Button("Change server") { app.showSettings = false; app.changeServer() }
                Button("Sign out", role: .destructive) { app.showSettings = false; app.signOut() }
            }
            .listRowBackground(Theme.card)
        }
    }
}

struct StorageSettingsPage: View {
    @EnvironmentObject var settings: Settings
    @ObservedObject private var downloads = DownloadStore.shared
    @State private var cacheSize: Int64 = 0
    var body: some View {
        Page(title: "Storage") {
            Section {
                Toggle("Remember what I search", isOn: $settings.rememberSearches)
                Button("Clear recent searches", role: .destructive) { RecentSearches.shared.clear() }
            } footer: {
                Text("Recent searches show at the top of Search. Swipe one away to remove just that one.")
            }
            .listRowBackground(Theme.card)
            Section {
                LabeledContent("Downloads", value: ByteCountFormatter.string(fromByteCount: downloads.bytes, countStyle: .file))
                LabeledContent("Played songs", value: ByteCountFormatter.string(fromByteCount: cacheSize, countStyle: .file))
                Picker("Delete played songs", selection: $settings.songCleanup) {
                    ForEach(SongCleanup.allCases) { Text($0.title).tag($0) }
                }
                if settings.songCleanup == .keepRecent {
                    Picker("Keep up to", selection: $settings.cacheLimitGB) {
                        Text("1 GB").tag(1.0)
                        Text("2 GB").tag(2.0)
                        Text("5 GB").tag(5.0)
                        Text("10 GB").tag(10.0)
                    }
                }
                Toggle("Delete them when I close the app", isOn: $settings.cleanOnClose)
            } footer: {
                Text("To mix, the DJ fetches each song (and the next one) before it plays. Played ones are deleted as you go; the song that's on and the next one always stay. Downloads are kept separately and never deleted.")
            }
            .listRowBackground(Theme.card)
            Section {
                Button("Clear recently played songs") {
                    Task {
                        await TrackCache.shared.clear()
                        cacheSize = await TrackCache.shared.sizeOnDisk()
                    }
                }
                Button("Forget song analysis") { Task { await AnalysisStore.shared.clear() } }
            } footer: {
                Text("Analysis (tempo, key, where songs start and end) is measured again as songs play.")
            }
            .listRowBackground(Theme.card)
        }
        .task {
            cacheSize = await TrackCache.shared.sizeOnDisk()
            await downloads.measure()
        }
    }
}

struct ProfileSettingsPage: View {
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var profiles: ProfileStore
    @EnvironmentObject var app: AppModel
    @State private var editing = false
    var body: some View {
        Page(title: "Profile") {
            if let p = profiles.active {
                Section {
                    HStack {
                        Spacer()
                        VStack(spacing: 10) {
                            ProfileAvatar(profile: p, size: 96)
                            Text(p.name).font(.title2.bold())
                            Button("Edit name & photo") { editing = true }.font(.subheadline.weight(.semibold))
                        }
                        Spacer()
                    }
                    .padding(.vertical, 8)
                }
                .listRowBackground(Color.clear)
                .sheet(isPresented: $editing) { ProfileEditor(profile: p, suggestedName: "") }
            }
            Section {
                Toggle("Keep profiles on Plex", isOn: $settings.cloudSync)
                Button(profiles.cloudBusy ? "Saving…" : "Sync profile now") { Task { await profiles.sync() } }
                    .disabled(profiles.cloudBusy)
                Button("Switch profile") { app.showSettings = false; profiles.switchProfile() }
            } footer: {
                Text("Likes, your playlists and friends are kept in a playlist called “Player sync” on your Plex server, the same place the Player website keeps them — so you can sign in to your profile on your PC too.")
            }
            .listRowBackground(Theme.card)
        }
    }
}

struct AboutPage: View {
    var body: some View {
        Page(title: "About") {
            Section {
                LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
                LabeledContent("Build", value: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1")
            }
            .listRowBackground(Theme.card)
            Section {
                Link("The Player website", destination: URL(string: FriendsService.site)!)
            } footer: {
                Text("Player for iPhone: your Plex library with a DJ that mixes. API keys you add live only in this iPhone’s Keychain.")
            }
            .listRowBackground(Theme.card)
        }
    }
}

/// What to say to Siri, and how to make your own words work
struct SiriSettingsPage: View {
    @EnvironmentObject var settings: Settings
    @ObservedObject private var installer = ShortcutInstaller.shared
    @State private var refreshed = false
    @State private var copied: String?
    private let links: [(String, String)] = [
        ("Start the DJ", "dsoghplayer://do/dj"),
        ("Liked Songs", "dsoghplayer://do/liked"),
        ("Play or pause", "dsoghplayer://do/toggle"),
        ("Next song", "dsoghplayer://do/next"),
        ("Shuffle everything", "dsoghplayer://do/shuffle"),
        ("A playlist (put its name at the end)", "dsoghplayer://do/playlist/"),
        ("A song or artist (put it after q=)", "dsoghplayer://do/song?q="),
        ("Queue a song (put it after q=)", "dsoghplayer://do/queue?q="),
    ]
    private let phrases: [(String, String)] = [
        ("dial.medium.fill", "“Start the DJ in Player”"),
        ("text.append", "“Queue a song in Player”, then say the song"),
        ("play.fill", "“Song request in Player”, then say a song or artist"),
        ("music.note.list", "“Play my playlist … in Player”"),
        ("heart.fill", "“Play my liked songs in Player”"),
        ("heart", "“Like this song in Player”"),
        ("text.badge.plus", "“Add this song to a playlist in Player”"),
        ("waveform", "“What's playing in Player”"),
    ]

    var body: some View {
        List {
            SideStoreSigningNote()

            Section {
                Text("One shortcut for everything. It works with the phone locked and in CarPlay, never opens Player, and is the same for everyone, so you can share it with friends who have Player. Make it in the Shortcuts app:")
                    .font(.footnote)
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. **Ask for Input**: prompt “What do you want to hear?”")
                    Text("2. **URL Encode**: Provided Input")
                    Text("3. **URL**: paste the link below, then tap **URL Encoded Text** above the keyboard to add it at the end")
                    Text("4. **Get Contents of URL** (not Open URLs)")
                    Text("5. Name it **DJ request**")
                }
                .font(.footnote)
                Text(LocalServer.sayURL)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                Button {
                    UIPasteboard.general.string = LocalServer.sayURL
                    copied = LocalServer.sayURL
                } label: {
                    Label(copied == LocalServer.sayURL ? "Copied" : "Copy the link", systemImage: copied == LocalServer.sayURL ? "checkmark" : "doc.on.doc")
                }
            } header: {
                Text("DJ request (locked phone, CarPlay, friends)")
            } footer: {
                Text("Then “Hey Siri, DJ request” and say anything: “play Lucid Dreams”, “queue All Girls Are the Same”, “skip”, “pause”, “like this”, “add this to my gym playlist”, “sleep in 20 minutes”. Siri says what Player did. The link only reaches Player on the same iPhone, while Player is open or playing music (open it once if it's been paused a long time).\n\nTo share: in Shortcuts, press and hold DJ request › Share › Copy iCloud Link, and send that to friends who have Player.")
            }
            .listRowBackground(Theme.card)

            if installer.items.isEmpty {
                Section {
                    Text("17 ready-made Siri shortcuts (“Hey Siri, DJ request”, “DJ time”, “Switch it up”…) have to be signed on a Mac before iOS will add them. Send this to anyone with a Mac. They paste it into Terminal and press Return, and the shortcuts show up here by themselves.\n\nAdded the first batch already? Those had names Siri sends to its own music commands, so pause and skip never reached Player. Run the command again for the new ones, and delete the old ones in Shortcuts.")
                        .font(.footnote)
                    Text(installer.command)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                    HStack {
                        ShareLink(item: "Can you run this in Terminal on your Mac? It signs my Siri shortcuts for Player (needs the Mac signed into iCloud):\n\n\(installer.command)") {
                            Label("Send", systemImage: "square.and.arrow.up")
                        }
                        Spacer()
                        Button {
                            UIPasteboard.general.string = installer.command
                            copied = installer.command
                        } label: {
                            Label(copied == installer.command ? "Copied" : "Copy", systemImage: copied == installer.command ? "checkmark" : "doc.on.doc")
                        }
                    }
                    .buttonStyle(.borderless)
                    Button {
                        Task { await installer.checkForSigned() }
                    } label: {
                        HStack {
                            Label("Check now", systemImage: "arrow.down.circle")
                            Spacer()
                            if installer.checking { ProgressView() }
                        }
                    }
                    if let st = installer.status {
                        Text(st).font(.caption).foregroundStyle(Theme.text2)
                    }
                } header: {
                    Text("Siri shortcuts")
                }
                .listRowBackground(Theme.card)
            }

            if !installer.items.isEmpty {
                Section {
                    Button {
                        if installer.current != nil { installer.stop() } else { installer.addAll() }
                    } label: {
                        Label(installer.current.map { "Adding “\($0.id)”… (tap to stop)" }
                                ?? (installer.allAdded ? "Add them all again" : "Add all to Shortcuts"),
                              systemImage: installer.allAdded ? "arrow.clockwise" : "square.and.arrow.down.on.square.fill")
                            .font(.body.weight(.semibold))
                    }
                    ForEach(installer.items) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("“Hey Siri, \(item.id)”").font(.subheadline.weight(.semibold))
                                Text(item.does).font(.caption).foregroundStyle(Theme.text2)
                            }
                            Spacer()
                            if installer.added.contains(item.id) {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            } else {
                                Button("Add") { installer.add(item) }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            }
                        }
                    }
                } header: {
                    Text("Siri shortcuts that work")
                } footer: {
                    Text("Tap Add all: pick Shortcuts, tap Add Shortcut, then come back to Player and the next one opens. Then say its name, like “Hey Siri, DJ request”. If you rename one, keep words like play, pause, skip, shuffle and Player out of the name: Siri sends those to its own music commands instead.")
                }
                .listRowBackground(Theme.card)
            }

            Section {
                Toggle("Go back after a shortcut", isOn: $settings.returnAfterLinks)
                Toggle("DJ says what it found", isOn: $settings.announceRequests)
            } footer: {
                Text("A shortcut has to open Player to do something. With the first one on, Player does it and goes straight back to where you were, music still playing. With the second, the DJ voice says the song it picked (“Here's Lucid Dreams, by Juice WRLD”).")
            }
            .listRowBackground(Theme.card)

            Section {
                ForEach(phrases, id: \.1) { p in
                    Label(p.1, systemImage: p.0)
                }
            } header: {
                Text("Say to Siri")
            } footer: {
                Text("You can say “DJ Player” instead of “Player”. Siri sends “Play [song] in Player” to Apple's music system, which only App Store apps can use, so for one song say “Song request in Player” and Siri asks what to play.")
            }
            .listRowBackground(Theme.card)

            Section {
                ForEach(links, id: \.0) { l in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(l.0).font(.subheadline.weight(.semibold))
                            Text(l.1).font(.caption.monospaced()).foregroundStyle(Theme.text2).lineLimit(1)
                        }
                        Spacer()
                        Button { UIPasteboard.general.string = l.1; copied = l.1 } label: {
                            Image(systemName: copied == l.1 ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                    }
                }
            } header: {
                Text("If Siri says “Done” and nothing plays")
            } footer: {
                Text("Make your own Siri command: in Shortcuts tap +, add the “Open URLs” action, paste a link from here, and name the shortcut what you'll say (like “DJ time”). For a song request, add “Ask for Input” first and put the answer after q= in the song link. Then say “Hey Siri, DJ time”.")
            }
            .listRowBackground(Theme.card)

            Section {
                SiriTipView(intent: StartDJIntent())
                    .listRowInsets(EdgeInsets())
                ShortcutsLink()
                    .shortcutsLinkStyle(.automaticOutline)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            } footer: {
                Text("Want your own words, like “Hey Siri, DJ time”? In the Shortcuts app tap +, add a Player action (Start the DJ, Song Request…), and name the shortcut what you'll say. Siri runs it by its name.")
            }
            .listRowBackground(Theme.card)

            Section {
                Button {
                    PlayerShortcuts.updateAppShortcutParameters()
                    refreshed = true
                } label: {
                    Label(refreshed ? "Sent to Siri" : "Refresh Siri phrases", systemImage: refreshed ? "checkmark" : "arrow.clockwise")
                }
                LabeledContent("Installed as", value: Bundle.main.bundleIdentifier ?? "?")
                    .textSelection(.enabled)
                LabeledContent("Widget sharing", value: SharedBox.available ? "Working (\(SharedBox.groupInUse ?? ""))" : "Off")
                LabeledContent("Widget signed with", value: {
                    switch SharedBox.widgetSigning {
                    case .own: return "Its own App ID"
                    case .sharesPlayers: return "Player's profile"
                    case .noWidget: return "No widget installed"
                    case .unknown: return "Unknown"
                    }
                }())
                LabeledContent("Version", value: (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "?")
            } header: {
                Text("Details")
            }
            .listRowBackground(Theme.card)

            Section {
                let log = IntentLog.read().suffix(15).reversed()
                if log.isEmpty {
                    Text("Nothing yet. Ask Siri something, then come back here.").foregroundStyle(Theme.text2)
                } else {
                    ForEach(Array(log.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
            } header: {
                Text("What Siri asked (newest first)")
            } footer: {
                Text("Take a screenshot of this after trying Siri, so the problem can be found.")
            }
            .listRowBackground(Theme.card)

            Section {
                Text("If Siri says Player doesn't support the request, open Player once after installing or updating, then wait a minute: that's when the phone learns the phrases. Check they're there in Shortcuts › App Shortcuts › Player.")
                    .font(.footnote)
                    .foregroundStyle(Theme.text2)
            }
            .listRowBackground(Theme.card)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("Siri & Shortcuts")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // while this page is open, watch for the shortcuts coming back from the Mac
            while !Task.isCancelled && installer.items.isEmpty {
                await installer.checkForSigned()
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        }
    }
}

/// How the Home Screen widgets look and what Quick Play's buttons start
/// Shown when SideStore signed the widget with Player's profile ("Use Main Profile"):
/// iOS then doesn't run the widget's buttons, and seemingly not Player's Siri actions either.
struct SideStoreSigningNote: View {
    var body: some View {
        if SharedBox.widgetSigning == .sharesPlayers {
            Section {
                Label {
                    Text("SideStore installed Player with “Keep App Extensions (Use Main Profile)”. With that, iOS ignores the widget buttons, and likely Siri too.")
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                }
                Text("To fix it, update Player in SideStore and pick “Keep App Extensions (Register App ID for Each Extension)”. Your music, playlists and sign-in stay. It uses one more of the 10 App IDs a free Apple ID gets each week.")
                    .font(.footnote)
                    .foregroundStyle(Theme.text2)
            } header: {
                Text("Widget buttons and Siri")
            }
            .listRowBackground(Theme.card)
        }
    }
}

struct WidgetSettingsPage: View {
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var library: LibraryStore

    private var choices: [(String, String)] {
        [("dj", "The DJ"), ("liked", "Liked Songs"), ("shuffle", "Shuffle everything"), ("resume", "Resume"), ("playlist:", "A playlist (any)")]
            + library.userPlaylists.map { ("playlist:\($0.id)", "Playlist: \($0.name)") }
    }

    var body: some View {
        Page(title: "Widgets") {
            SideStoreSigningNote()
            Section {
                Picker("Look", selection: $settings.widgetLook) {
                    Text("Album colors").tag("artwork")
                    Text("Highlight color").tag("accent")
                    Text("Dark").tag("dark")
                }
                Toggle("Play / skip buttons", isOn: $settings.widgetButtons)
                Toggle("Show the next mix", isOn: $settings.widgetNext)
                Toggle("Go straight back after a button", isOn: $settings.returnAfterLinks)
                Toggle("Try buttons without opening Player", isOn: $settings.widgetKeepAwake)
            } header: {
                Text("Now Playing")
            } footer: {
                Text("iOS doesn't run Player's own button code on this install (that's why Player isn't in the Shortcuts app), so a widget button opens Player to do it. With “Go straight back” on, Player flashes up, does it, and drops you back on the Home Screen with the music still going. “Try buttons without opening Player” is for if that ever changes: when it's on and iOS doesn't run them, buttons do nothing.")
            }
            .listRowBackground(Theme.card)
            Section {
                ForEach(0..<4, id: \.self) { i in
                    Picker(["First", "Second", "Third", "Fourth"][i] + " button", selection: Binding(
                        get: { settings.widgetQuick.indices.contains(i) ? settings.widgetQuick[i] : "dj" },
                        set: { v in
                            var q = settings.widgetQuick
                            while q.count < 4 { q.append("dj") }
                            q[i] = v
                            settings.widgetQuick = q
                        })) {
                        ForEach(choices, id: \.0) { Text($0.1).tag($0.0) }
                    }
                }
            } header: {
                Text("Quick Play")
            } footer: {
                Text("Add widgets from the Home Screen: press and hold, tap Edit › Add Widget, and pick Player. A widget's buttons open Player and start the music.")
            }
            .listRowBackground(Theme.card)
        }
    }
}
