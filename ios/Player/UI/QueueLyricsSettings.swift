import AVFoundation
import SwiftUI

struct QueueView: View {
    @EnvironmentObject var player: PlayerController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let t = player.current {
                    Section("Now playing") {
                        TrackRow(track: t).listRowBackground(Theme.card)
                    }
                }
                Section {
                    if let d = player.djOrdering {
                        HStack { ProgressView(); Text(d).font(.footnote).foregroundStyle(Theme.text2) }.listRowBackground(Theme.card)
                    }
                    ForEach(Array(player.upNext.enumerated()), id: \.offset) { i, t in
                        Button { player.jump(toUpNext: i) } label: { TrackRow(track: t) }
                            .buttonStyle(.plain)
                            .listRowBackground(Theme.card)
                    }
                    .onDelete { player.removeUpNext(at: $0) }
                    .onMove { player.moveUpNext(from: $0, to: $1) }
                } header: {
                    HStack {
                        Text("Up next")
                        Spacer()
                        Button { Task { await player.djOrderQueue() } } label: { Label("DJ Order", systemImage: "wand.and.stars") }
                            .disabled(player.djOrdering != nil)
                        Button { player.shuffleUpNext() } label: { Image(systemName: "shuffle") }
                            .padding(.leading, 8)
                    }
                    .font(.footnote.weight(.semibold))
                    .textCase(nil)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle("Queue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { EditButton() }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .bottomBar) {
                    Button("Clear up next", role: .destructive) { player.clearUpNext() }.disabled(player.upNext.isEmpty)
                }
            }
        }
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

struct LyricsView: View {
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var clock: PlaybackClock
    @Environment(\.dismiss) private var dismiss
    @State private var lines: [LyricLine] = []
    @State private var loading = true
    @State private var loadedFor: String?

    private var synced: Bool { lines.contains { $0.time != nil } }
    private var currentLine: Int? {
        guard synced else { return nil }
        return lines.lastIndex { ($0.time ?? .infinity) <= clock.position + 0.25 }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if loading {
                            ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
                        } else if lines.isEmpty {
                            Text("No lyrics for this song.").foregroundStyle(Theme.text2).frame(maxWidth: .infinity).padding(.top, 60)
                        }
                        ForEach(lines) { l in
                            Text(l.text.isEmpty ? "♪" : l.text)
                                .font(.system(size: synced ? 26 : 19, weight: .bold))
                                .foregroundStyle(!synced ? Color.white.opacity(0.85) : (currentLine == l.id ? Color.white : Color.white.opacity(0.3)))
                                .scaleEffect(currentLine == l.id ? 1.0 : 0.97, anchor: .leading)
                                .animation(.easeOut(duration: 0.25), value: currentLine)
                                .id(l.id)
                                .onTapGesture { if let t = l.time { player.seek(to: t) } }
                        }
                    }
                    .padding(24)
                }
                .onChange(of: currentLine) { i in
                    if let i { withAnimation(.easeInOut(duration: 0.4)) { proxy.scrollTo(i, anchor: .center) } }
                }
            }
            .background(LinearGradient(colors: [Theme.accent.opacity(0.35), Theme.bg], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
            .navigationTitle(player.current?.title ?? "Lyrics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task(id: player.current?.id) { await load() }
        }
    }

    private func load() async {
        guard let t = player.current, loadedFor != t.id else { return }
        loading = true
        lines = []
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
                Section("Voice") {
                    if elevenVoices.isEmpty {
                        TextField("Voice ID", text: $settings.elevenVoiceId).autocorrectionDisabled().textInputAutocapitalization(.never)
                    } else {
                        Picker("Voice", selection: $settings.elevenVoiceId) {
                            ForEach(elevenVoices) { Text($0.name).tag($0.id) }
                        }
                    }
                }
                .task { elevenVoices = await VoiceMaker.elevenVoices() }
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
