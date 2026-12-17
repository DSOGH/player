import AVFoundation
import SwiftUI

/// The queue, inside the player
struct QueuePanel: View {
    @EnvironmentObject var player: PlayerController
    @State private var editing = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Up next").font(.headline)
                    if !player.playingFrom.isEmpty {
                        Text("From \(player.playingFrom)").font(.caption).foregroundStyle(Theme.text2).lineLimit(1)
                    }
                }
                Spacer()
                Button { Task { await player.djOrderQueue() } } label: { Image(systemName: "wand.and.stars") }
                    .disabled(player.djOrdering != nil)
                Button { player.shuffleUpNext() } label: { Image(systemName: "shuffle") }.padding(.leading, 14)
                Button(editing ? "Done" : "Edit") { withAnimation { editing.toggle() } }
                    .font(.subheadline.weight(.semibold)).padding(.leading, 14)
            }
            .foregroundStyle(.white)
            .padding(.vertical, 10)
            if let d = player.djOrdering {
                HStack { ProgressView(); Text(d).font(.footnote).foregroundStyle(Theme.text2) }.padding(.bottom, 6)
            }
            List {
                let up = player.upNext
                let q = min(player.queuedCount, up.count)
                if q > 0 {
                    Section {
                        ForEach(Array(up.prefix(q).enumerated()), id: \.offset) { i, t in
                            row(t, i)
                        }
                        .onDelete { player.removeUpNext(at: $0) }
                        .onMove { player.moveUpNext(from: $0, to: min($1, q)) }
                    } header: {
                        HStack {
                            Text("Next in queue").font(.subheadline.bold()).foregroundStyle(.white)
                            Spacer()
                            Button("Clear queue") { withAnimation { player.clearQueued() } }
                                .font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                        }
                        .textCase(nil)
                    }
                }
                Section {
                    ForEach(Array(up.dropFirst(q).enumerated()), id: \.offset) { i, t in
                        row(t, i + q)
                    }
                    .onDelete { player.removeUpNext(at: IndexSet($0.map { $0 + q })) }
                    .onMove { from, to in player.moveUpNext(from: IndexSet(from.map { $0 + q }), to: to + q) }
                    if up.isEmpty {
                        Text("Nothing queued. The DJ keeps similar music going.").font(.footnote).foregroundStyle(Theme.text2)
                            .listRowBackground(Color.clear)
                    } else if editing {
                        Button("Clear up next", role: .destructive) { player.clearUpNext() }.listRowBackground(Color.clear)
                    }
                } header: {
                    if q > 0, up.count > q {
                        Text(player.playingFrom.isEmpty ? "Next up" : "Next from: \(player.playingFrom)")
                            .font(.subheadline.bold()).foregroundStyle(.white).textCase(nil).lineLimit(1)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, .constant(editing ? .active : .inactive))
        }
    }
}

extension QueuePanel {
    fileprivate func row(_ t: Track, _ i: Int) -> some View {
        Button { player.jump(toUpNext: i) } label: { TrackRow(track: t) }
            .buttonStyle(.plain)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
    }
}

// MARK: - Lyrics

struct LyricLine: Identifiable {
    let id: Int
    let time: Double?
    let text: String
}

enum LRC {
    static func parse(_ s: String) -> [LyricLine] {
        var out: [(Double?, String)] = []
        let pattern = try? NSRegularExpression(pattern: "\\[(\\d+):(\\d+(?:[.:]\\d+)?)\\]")
        var synced = false
        for raw in s.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let ns = line as NSString
            let matches = pattern?.matches(in: line, range: NSRange(location: 0, length: ns.length)) ?? []
            if matches.isEmpty {
                if line.hasPrefix("["), line.hasSuffix("]") { continue } // tags like [ar:...]
                out.append((nil, line))
                continue
            }
            synced = true
            let text = ns.substring(from: matches.last!.range.location + matches.last!.range.length).trimmingCharacters(in: .whitespaces)
            for m in matches {
                let mm = Double(ns.substring(with: m.range(at: 1))) ?? 0
                let ss = Double(ns.substring(with: m.range(at: 2)).replacingOccurrences(of: ":", with: ".")) ?? 0
                out.append((mm * 60 + ss, text))
            }
        }
        if synced { out = out.filter { $0.0 != nil }.sorted { ($0.0 ?? 0) < ($1.0 ?? 0) } }
        return out.enumerated().map { LyricLine(id: $0.offset, time: $0.element.0, text: $0.element.1) }
    }
}

/// Lyrics, inside the player: the current line lights up and stays in the middle
struct LyricsPanel: View {
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var clock: PlaybackClock
    @State private var lines: [LyricLine] = []
    @State private var loading = true
    @State private var loadedFor: String?
    @State private var userScrolled = false

    private var synced: Bool { lines.contains { $0.time != nil } }
    private var currentLine: Int? {
        guard synced else { return nil }
        return lines.lastIndex { ($0.time ?? .infinity) <= clock.position + 0.25 }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    Color.clear.frame(height: 30)
                    if loading {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                    } else if lines.isEmpty {
                        Text("No lyrics for this song.").foregroundStyle(Theme.text2).frame(maxWidth: .infinity).padding(.top, 40)
                    }
                    ForEach(lines) { l in
                        let on = currentLine == l.id
                        let past = (currentLine ?? -1) > l.id
                        Text(l.text.isEmpty ? "♪" : l.text)
                            .font(.system(size: synced ? 28 : 20, weight: .bold))
                            .foregroundStyle(!synced ? Color.white.opacity(0.88) : (on ? Color.white : Color.white.opacity(past ? 0.42 : 0.3)))
                            .blur(radius: synced && !on && !userScrolled ? 0.6 : 0)
                            .scaleEffect(on ? 1.0 : 0.96, anchor: .leading)
                            .animation(.spring(response: 0.4, dampingFraction: 0.8), value: currentLine)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(l.id)
                            .onTapGesture { if let t = l.time { player.seek(to: t); userScrolled = false } }
                    }
                    Color.clear.frame(height: 120)
                }
            }
            .simultaneousGesture(DragGesture().onChanged { _ in userScrolled = true })
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08),
                                         .init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .onChange(of: currentLine) { i in
                guard let i, !userScrolled else { return }
                withAnimation(.easeInOut(duration: 0.45)) { proxy.scrollTo(i, anchor: UnitPoint(x: 0, y: 0.35)) }
            }
            .overlay(alignment: .bottomTrailing) {
                if userScrolled, synced {
                    Button {
                        userScrolled = false
                        if let i = currentLine { withAnimation { proxy.scrollTo(i, anchor: UnitPoint(x: 0, y: 0.35)) } }
                    } label: {
                        Label("Back to the song", systemImage: "arrow.down.to.line").font(.caption.weight(.semibold))
                            .padding(.horizontal, 12).padding(.vertical, 8).background(.ultraThinMaterial, in: Capsule())
                    }
                    .padding(8)
                }
            }
        }
        .task(id: player.current?.id) { await load() }
    }

    private func load() async {
        guard let t = player.current, loadedFor != t.id else { return }
        loading = true
        lines = []
        userScrolled = false
        var text: String?
        if let ep = AppModel.shared.endpoint { text = await PlexAPI.lyrics(ep, key: t.id) }
        if text == nil { text = await PlexAPI.lrclib(t) }
        guard player.current?.id == t.id else { return }
        lines = text.map { LRC.parse($0) } ?? []
        loadedFor = t.id
        loading = false
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var profiles: ProfileStore
    @Environment(\.dismiss) private var dismiss
    @State private var cacheSize: Int64 = 0

    var body: some View {
        Form {
            Section("Transitions") {
                Picker("Mode", selection: $settings.transition) {
                    ForEach(TransitionMode.allCases) { Text($0.title).tag($0) }
                }
                if settings.transition == .dj {
                    Picker("DJ style", selection: $settings.djStyle) {
                        ForEach(DJStyle.allCases) { Text($0.title).tag($0) }
                    }
                    Text(settings.djStyle.blurb).font(.caption).foregroundStyle(Theme.text2)
                    Toggle("Beat-match", isOn: $settings.beatMatch)
                    if settings.beatMatch {
                        VStack(alignment: .leading) {
                            Text("Change tempo by up to \(Int(settings.maxTempoChange))%")
                            Slider(value: $settings.maxTempoChange, in: 2...12, step: 1)
                        }
                    }
                    Toggle("Keep albums gapless", isOn: $settings.gaplessAlbums)
                    Toggle("Key lock", isOn: $settings.keyLock)
                    Text(settings.keyLock
                         ? "Keeps each song's key when the tempo changes. Costs a little sound quality during mixes."
                         : "Tempo changes work like a turntable (cleanest sound). A few percent of pitch change is barely noticeable.")
                        .font(.caption).foregroundStyle(Theme.text2)
                }
                if settings.transition == .crossfade {
                    VStack(alignment: .leading) {
                        Text("Crossfade: \(Int(settings.crossfadeSeconds)) seconds")
                        Slider(value: $settings.crossfadeSeconds, in: 1...15, step: 1)
                    }
                }
                Toggle("Trim silence between songs", isOn: $settings.skipSilence)
                Toggle("Keep playing similar music", isOn: $settings.autoplay)
            }

            Section {
                Picker("DJ talks", selection: $settings.voice) {
                    ForEach(VoiceMode.allCases) { Text($0.title).tag($0) }
                }
                NavigationLink {
                    VoiceSettingsView()
                } label: {
                    LabeledContent("Voice", value: settings.voiceEngine.title)
                }
            } header: {
                Text("DJ voice")
            } footer: {
                Text("A radio-style DJ that talks over the start of the next song now and then. Turn it off for transitions only.")
            }

            Section("Sound") {
                Toggle("Volume leveling", isOn: $settings.leveling)
                Toggle("Equalizer", isOn: $settings.eqOn)
                if settings.eqOn {
                    Picker("Preset", selection: Binding(get: {
                        EQPreset.all.first { $0.gains == settings.eqGains }?.name ?? "Custom"
                    }, set: { name in
                        if let p = EQPreset.all.first(where: { $0.name == name }) { settings.eqGains = p.gains }
                    })) {
                        ForEach(EQPreset.all) { Text($0.name).tag($0.name) }
                        if !EQPreset.all.contains(where: { $0.gains == settings.eqGains }) { Text("Custom").tag("Custom") }
                    }
                    EQSliders()
                }
                Toggle("Artwork pulses with the beat", isOn: $settings.beatPulse)
            }

            Section {
                if let p = profiles.active {
                    HStack(spacing: 12) {
                        ProfileAvatar(profile: p, size: 40)
                        VStack(alignment: .leading) {
                            Text(p.name).font(.headline)
                            Text(cloudLine).font(.caption).foregroundStyle(Theme.text2)
                        }
                    }
                    Button("Switch profile") { dismiss(); profiles.switchProfile() }
                }
                Toggle("Keep profiles on Plex", isOn: $settings.cloudSync)
                Button(profiles.cloudBusy ? "Saving…" : "Sync profile now") { Task { await profiles.sync() } }
                    .disabled(profiles.cloudBusy)
            } header: {
                Text("Profile")
            } footer: {
                Text("Likes, your playlists and friends are kept in a playlist called “Player sync” on your Plex server, the same place the Player website keeps them — so you can sign in to your profile on your PC too.")
            }

            if !library.user.hidden.isEmpty {
                Section {
                    LabeledContent("Hidden from the DJ", value: "\(library.user.hidden.count) songs")
                    Button("Let the DJ play them again") { library.unhideAll() }
                } footer: {
                    Text("Long-press any song › Hide from DJ & radio. You can still play hidden songs yourself.")
                }
            }

            Section {
                Toggle("Show friends what I’m playing", isOn: $settings.shareNowPlaying)
                TextField("Relay", text: $settings.friendRelay).autocorrectionDisabled().textInputAutocapitalization(.never).font(.footnote)
            } header: {
                Text("Friends")
            } footer: {
                Text("Messages are end-to-end encrypted and pass through a ntfy relay (ntfy.sh unless you change it — use the same one as the website).")
            }

            Section {
                Toggle("Side by side on big screens", isOn: $settings.splitLayout)
                if settings.splitLayout {
                    Toggle("Player first", isOn: $settings.splitSwap)
                    VStack(alignment: .leading) {
                        Text("Space for the fold: \(Int(settings.splitGap)) pt")
                        Slider(value: $settings.splitGap, in: 0...60, step: 2)
                    }
                }
                Toggle("Car mode when connected to a car", isOn: $settings.carModeAuto)
                Button("Open Car mode") { dismiss(); app.carMode = true }
            } header: {
                Text("Screens")
            } footer: {
                Text("On a foldable opened up (or an iPad) the library and the player sit side by side; folded, it’s the normal phone layout. iOS doesn’t tell apps where the fold is, so the split is in the middle — add space if the crease covers something. A full CarPlay app needs an Apple permission that sideloaded apps can’t get, so CarPlay shows Player in its Now Playing screen, and Car mode is on the phone.")
            }

            Section("Plex") {
                if let a = app.account {
                    LabeledContent("Signed in as", value: a.username)
                    if let s = a.server { LabeledContent("Server", value: s.name) }
                    if let b = a.base, let host = URL(string: b)?.host {
                        LabeledContent("Address", value: host).font(.caption)
                    }
                }
                LabeledContent("Songs", value: library.tracks.count.formatted())
                Toggle("Report plays to Plex", isOn: $settings.reportPlays)
                Button(library.syncing ? "Syncing…" : "Sync library now") { Task { await app.refresh() } }
                    .disabled(library.syncing)
                Button("Change server") { dismiss(); app.changeServer() }
                Button("Sign out", role: .destructive) { dismiss(); app.signOut() }
            }

            Section {
                LabeledContent("Downloaded songs", value: ByteCountFormatter.string(fromByteCount: cacheSize, countStyle: .file))
                Picker("Keep up to", selection: $settings.cacheLimitGB) {
                    Text("1 GB").tag(1.0)
                    Text("2 GB").tag(2.0)
                    Text("5 GB").tag(5.0)
                    Text("10 GB").tag(10.0)
                }
                Button("Clear downloaded songs") {
                    Task {
                        await TrackCache.shared.clear()
                        cacheSize = await TrackCache.shared.sizeOnDisk()
                    }
                }
                Button("Forget song analysis") { Task { await AnalysisStore.shared.clear() } }
            } header: {
                Text("Storage")
            } footer: {
                Text("To mix, the DJ downloads each song before it plays. Recent songs stay on the phone so they start instantly.")
            }

            Section {
                LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .task { cacheSize = await TrackCache.shared.sizeOnDisk() }
    }

    private var cloudLine: String {
        if let e = profiles.cloudError { return e }
        if profiles.cloudBusy { return "Saving to Plex…" }
        if let d = profiles.lastSaved { return "Saved to Plex \(d.formatted(.relative(presentation: .named)))" }
        return settings.cloudSync ? "Kept on your Plex server" : "Only on this iPhone"
    }
}

struct EQSliders: View {
    @EnvironmentObject var settings: Settings
    var body: some View {
        HStack(alignment: .bottom, spacing: 4) {
            ForEach(0..<10, id: \.self) { i in
                VStack(spacing: 4) {
                    Text(String(format: "%+.0f", settings.eqGains[i])).font(.system(size: 9).monospacedDigit()).foregroundStyle(Theme.text2)
                    VerticalSlider(value: Binding(get: { settings.eqGains[i] }, set: { v in
                        var g = settings.eqGains
                        g[i] = (v * 2).rounded() / 2
                        settings.eqGains = g
                    }))
                    .frame(height: 120)
                    Text(label(EQPreset.bands[i])).font(.system(size: 9)).foregroundStyle(Theme.text3)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, 6)
    }

    private func label(_ f: Float) -> String { f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))" }
}

struct VerticalSlider: View {
    @Binding var value: Float
    var range: ClosedRange<Float> = -12...12

    var body: some View {
        GeometryReader { g in
            let h = g.size.height
            let frac = CGFloat((value - range.lowerBound) / (range.upperBound - range.lowerBound))
            ZStack(alignment: .bottom) {
                Capsule().fill(.white.opacity(0.12)).frame(width: 4)
                Capsule().fill(Theme.accent).frame(width: 4, height: max(0, h * frac))
                Circle().fill(.white).frame(width: 16, height: 16)
                    .offset(y: -(h * frac) + 8)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let f = Float(clamp(1 - v.location.y / h, 0, 1))
                value = range.lowerBound + f * (range.upperBound - range.lowerBound)
            })
        }
    }
}


// MARK: - DJ voice

struct VoiceSettingsView: View {
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var player: PlayerController
    @State private var keys: [String: String] = [:]
    @State private var saved: [String: Bool] = [:]
    @State private var elevenVoices: [VoiceOption] = []
    @State private var elevenCredits: (used: Int, limit: Int)?

    /// the DJ picks that are on your account (all of them until the account list has loaded)
    private var elevenPicks: [VoiceOption] {
        guard !elevenVoices.isEmpty else { return VoiceMaker.elevenPicks }
        let mine = Set(elevenVoices.map(\.id))
        let have = VoiceMaker.elevenPicks.filter { mine.contains($0.id) }
        return have.isEmpty ? VoiceMaker.elevenPicks : have
    }

    var body: some View {
        Form {
            Section {
                Picker("Voice", selection: $settings.voiceEngine) {
                    ForEach(VoiceEngine.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } footer: {
                Text(engineNote)
            }

            switch settings.voiceEngine {
            case .system:
                Section {
                    Picker("iPhone voice", selection: Binding(get: { settings.systemVoiceId ?? "" }, set: { settings.systemVoiceId = $0.isEmpty ? nil : $0 })) {
                        Text("Best available").tag("")
                        ForEach(DJVoice.bestSystemVoices(), id: \.identifier) { v in
                            Text("\(v.name) · \(quality(v)) · \(v.language)").tag(v.identifier)
                        }
                    }
                } footer: {
                    Text(DJVoice.hasNaturalSystemVoice
                         ? "Premium voices sound the most natural."
                         : "For a much more natural voice, download a Premium one: Settings › Accessibility › Spoken Content › Voices › English, then pick one marked Premium (like Zoe or Evan). It's free.")
                }
            case .openRouter, .openAI:
                keySection(settings.voiceEngine.keyName!, title: settings.voiceEngine == .openAI ? "OpenAI API key" : "OpenRouter API key")
                Section("Voice") {
                    Picker("Voice", selection: $settings.cloudVoice) {
                        ForEach(settings.voiceEngine.voices) { Text($0.name).tag($0.id) }
                    }
                }
            case .elevenLabs:
                keySection("elevenlabs", title: "ElevenLabs API key")
                Section {
                    ForEach(elevenPicks) { v in
                        Button {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { settings.elevenVoiceId = v.id }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(v.name.components(separatedBy: " · ").first ?? v.name).foregroundStyle(.white)
                                    if v.name.contains(" · ") {
                                        Text(v.name.components(separatedBy: " · ").dropFirst().joined(separator: " · "))
                                            .font(.caption).foregroundStyle(Theme.text2)
                                    }
                                }
                                Spacer()
                                if settings.elevenVoiceId == v.id {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                                        .transition(.scale.combined(with: .opacity))
                                }
                            }
                        }
                    }
                    let mine = elevenVoices.filter { v in !VoiceMaker.elevenPicks.contains { $0.id == v.id } }
                    if !mine.isEmpty {
                        Picker("Your other voices", selection: $settings.elevenVoiceId) {
                            Text("—").tag("")
                            ForEach(mine) { Text($0.name).tag($0.id) }
                        }
                    }
                    TextField("Or paste a voice ID", text: $settings.elevenVoiceId).autocorrectionDisabled().textInputAutocapitalization(.never)
                        .font(.footnote)
                } header: {
                    Text("Voice")
                } footer: {
                    Text("Pick one, then “Hear it” below (each listen uses a few credits). Voices from the ElevenLabs Voice Library can be used once you add them to your account (paid plans).")
                }
                Section {
                    Picker("Delivery", selection: $settings.voiceDelivery) {
                        ForEach(VoiceDelivery.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Model", selection: $settings.elevenModel) {
                        ForEach(ElevenModel.allCases) { Text($0.title).tag($0) }
                    }
                    if let c = elevenCredits {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Credits this month")
                                Spacer()
                                Text("\((c.limit - c.used).formatted()) left").foregroundStyle(Theme.text2)
                            }
                            ProgressView(value: Double(c.used), total: Double(max(1, c.limit))).tint(Theme.accent)
                        }
                    }
                } header: {
                    Text("Style")
                } footer: {
                    Text("On the free plan, Flash costs half as many credits per line, so the DJ talks twice as long. A DJ line is about 100–200 characters. v3 is the most expressive; if your plan can’t use it, Multilingual is used instead.")
                }
                .task {
                    elevenVoices = await VoiceMaker.elevenVoices()
                    elevenCredits = await VoiceMaker.elevenCredits()
                }
            }

            Section {
                Toggle("AI writes what the DJ says", isOn: $settings.aiWriter)
                if settings.aiWriter {
                    if settings.voiceEngine != .openRouter { keyFields("openrouter", title: "OpenRouter API key") }
                    TextField("Model", text: $settings.writerModel).autocorrectionDisabled().textInputAutocapitalization(.never)
                }
            } header: {
                Text("Script")
            } footer: {
                Text("With an OpenRouter key, an AI writes a fresh line for every song — what you'd hear from a real host. Without one, the DJ uses its own hand-written lines.")
            }

            Section {
                Button {
                    player.voice.preview(player.current)
                } label: {
                    Label("Hear it", systemImage: "play.circle.fill")
                }
            } footer: {
                Text("Lines and their recordings are made during the song before, so the DJ comes in right on the mix. Recordings are kept on the phone, so nothing is paid for twice.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("DJ voice")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var engineNote: String {
        switch settings.voiceEngine {
        case .system: return "Free and works offline. Sounds best with a Premium voice installed."
        case .openRouter: return "Uses your OpenRouter key for the voice too. Experimental: if a line doesn't come back as audio, the iPhone voice reads it."
        case .openAI: return "Very natural, and costs a fraction of a cent per line."
        case .elevenLabs: return "The most human-sounding voices. Uses characters from your ElevenLabs plan."
        }
    }

    private func quality(_ v: AVSpeechSynthesisVoice) -> String {
        switch v.quality {
        case .premium: return "Premium"
        case .enhanced: return "Enhanced"
        default: return "Basic"
        }
    }

    private func keySection(_ name: String, title: String) -> some View {
        Section { keyFields(name, title: title) } header: { Text("Key") } footer: {
            Text("Saved in the iPhone's Keychain — never in the app's code, and it stays through updates.")
        }
    }

    @ViewBuilder
    private func keyFields(_ name: String, title: String) -> some View {
        let has = saved[name] ?? (Keychain.get(name) != nil)
        HStack {
            SecureField(has ? "Saved ••••••••" : title, text: Binding(get: { keys[name] ?? "" }, set: { keys[name] = $0 }))
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .onSubmit { save(name) }
            if !(keys[name] ?? "").isEmpty {
                Button("Save") { save(name) }
            } else if has {
                Button("Remove", role: .destructive) {
                    Keychain.set(name, nil)
                    saved[name] = false
                }
                .font(.footnote)
            }
        }
    }

    private func save(_ name: String) {
        Keychain.set(name, keys[name])
        saved[name] = Keychain.get(name) != nil
        keys[name] = ""
    }
}
