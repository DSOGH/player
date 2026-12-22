import AVFoundation
import SwiftUI

/// The queue, inside the player
struct QueuePanel: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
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
                Button {
                    // what's playing and everything after it, as a playlist
                    AppModel.shared.addToPlaylist = TrackList((player.current.map { [$0] } ?? []) + player.upNext)
                } label: { Image(systemName: "text.badge.plus") }
                    .padding(.leading, 14)
                    .disabled(player.current == nil)
                    .accessibilityLabel("Save queue as a playlist")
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
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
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

/// fix how the DJ says a name: "written like this" → "say it like this"
struct PronunciationsPage: View {
    @EnvironmentObject var player: PlayerController
    @State private var mine: [String: String] = Pronounce.custom
    @State private var written = ""
    @State private var said = ""
    @State private var showBuiltIn = false

    var body: some View {
        Form {
            Section {
                TextField("Written as (like Lil Yachty)", text: $written)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                TextField("Say it like (like Lil Yah-tee)", text: $said)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                HStack {
                    Button {
                        player.voice.say(said.isEmpty ? written : said)
                    } label: {
                        Label("Hear it", systemImage: "play.circle")
                    }
                    .buttonStyle(.borderless)
                    .disabled(said.isEmpty && written.isEmpty)
                    Spacer()
                    Button("Save") { save() }
                        .buttonStyle(.borderless)
                        .fontWeight(.semibold)
                        .disabled(written.trimmingCharacters(in: .whitespaces).isEmpty || said.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let t = player.current {
                    Menu {
                        Button(t.artist) { pick(t.artist) }
                        Button(t.title) { pick(t.title) }
                        if !t.album.isEmpty, t.album != t.title { Button(t.album) { pick(t.album) } }
                    } label: {
                        Label("Use the song that’s on", systemImage: "music.note")
                    }
                }
            } header: {
                Text("Add a fix")
            } footer: {
                Text("Spell it the way it sounds. Hyphens between parts help: “Yah-tee”, “Ten-tah-see-on”. With ElevenLabs, each listen uses a few credits.")
            }

            if !mine.isEmpty {
                Section("Yours") {
                    ForEach(mine.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }, id: \.self) { k in
                        Button {
                            player.voice.say("Here’s \(k).")
                        } label: {
                            row(k, mine[k] ?? "")
                        }
                        .swipeActions {
                            Button(role: .destructive) { remove(k) } label: { Label("Delete", systemImage: "trash") }
                            Button { written = k; said = mine[k] ?? "" } label: { Label("Edit", systemImage: "pencil") }.tint(.blue)
                        }
                    }
                }
            }

            Section {
                DisclosureGroup("Already fixed (\(builtIn.count))", isExpanded: $showBuiltIn) {
                    ForEach(builtIn.map { $0.written }, id: \.self) { k in
                        Button {
                            player.voice.say("Here’s \(k).")
                        } label: {
                            row(k, Pronounce.builtIn[k] ?? "")
                        }
                    }
                }
            } footer: {
                Text("Tap a name to hear the DJ say it. To change one of these, add a fix with the same name.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("Pronunciations")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var builtIn: [(written: String, said: String)] {
        Pronounce.builtIn.filter { $0.key != $0.value && $0.key.count > 3 }
            .sorted { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }
            .map { (written: $0.key, said: $0.value) }
    }

    private func row(_ w: String, _ s: String) -> some View {
        HStack {
            Text(w).foregroundStyle(.white)
            Spacer()
            Text(s).foregroundStyle(Theme.text2)
            Image(systemName: "speaker.wave.2").font(.caption).foregroundStyle(Theme.text3)
        }
    }

    private func pick(_ name: String) {
        written = name
        if said.isEmpty { said = Pronounce.spoken(name) }
    }

    private func save() {
        let w = written.trimmingCharacters(in: .whitespaces), s = said.trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty, !s.isEmpty else { return }
        mine[w] = s
        Pronounce.custom = mine
        written = ""; said = ""
    }

    private func remove(_ k: String) {
        mine[k] = nil
        Pronounce.custom = mine
    }
}

/// a labelled slider with words at each end
struct VoiceSlider: View {
    let title: String
    let left: String
    let right: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            Slider(value: $value, in: range)
            HStack {
                Text(left)
                Spacer()
                Text(right)
            }
            .font(.caption2).foregroundStyle(Theme.text3)
        }
        .padding(.vertical, 2)
    }
}

struct VoiceSettingsView: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    @ObservedObject private var dj = DJProfile.shared
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var player: PlayerController
    @State private var keys: [String: String] = [:]
    @State private var saved: [String: Bool] = [:]
    @State private var elevenVoices: [VoiceOption] = []
    @State private var elevenCredits: (used: Int, limit: Int)?
    @State private var pasted = ""
    @State private var personalAllowed = false
    @ObservedObject private var status = VoiceStatus.shared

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

            Section {
                NavigationLink { DJPersonalityPage() } label: {
                    LabeledContent("Personality", value: dj.djName.isEmpty ? dj.vibe.title : "\(dj.djName) · \(dj.vibe.title)")
                }
                NavigationLink { DJTestPage() } label: {
                    Label("Test the DJ", systemImage: "waveform.badge.mic")
                }
            } footer: {
                Text("Name your DJ, pick how it talks, add your own hype lines, then try it out.")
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
                Section {
                    if DJVoice.personalVoiceAllowed || personalAllowed {
                        Label("Personal Voice allowed: pick it above", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Theme.green)
                    } else {
                        Button {
                            Task {
                                personalAllowed = await DJVoice.askForPersonalVoice()
                                if personalAllowed, let v = DJVoice.bestSystemVoices().first(where: { $0.voiceTraits.contains(.isPersonalVoice) }) {
                                    settings.systemVoiceId = v.identifier
                                }
                            }
                        } label: {
                            Label("Use my Personal Voice", systemImage: "person.wave.2.fill")
                        }
                    }
                } header: {
                    Text("Your own voice")
                } footer: {
                    Text("The DJ can talk in your voice: make a Personal Voice in Settings › Accessibility › Personal Voice, then allow it here. Siri's own voices can't be used: Apple keeps them for Siri, so no other app can speak with them. Premium voices or ElevenLabs are the closest.")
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
                    HStack {
                        TextField("Or paste a voice ID or link", text: $pasted)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                            .font(.footnote)
                            .onSubmit(usePasted)
                        if !pasted.isEmpty { Button("Use", action: usePasted).font(.footnote.weight(.semibold)) }
                    }
                    if !settings.elevenVoiceId.isEmpty, !elevenPicks.contains(where: { $0.id == settings.elevenVoiceId }) {
                        HStack {
                            Text("Using").foregroundStyle(Theme.text2)
                            Spacer()
                            Text(elevenVoices.first { $0.id == settings.elevenVoiceId }?.name ?? settings.elevenVoiceId)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        .font(.footnote)
                    }
                } header: {
                    Text("Voice")
                } footer: {
                    Text("Pick one, then “Hear it” below (each listen uses a few credits). The voices listed here work on every plan. Voices you add from the ElevenLabs Voice Library (marked with a type, like “professional”) only work from apps on a paid plan; on the free plan Brian fills in.")
                }
                Section {
                    Picker("Model", selection: $settings.elevenModel) {
                        ForEach(ElevenModel.allCases) { Text($0.title).tag($0) }
                    }
                    if settings.elevenModel == .v3 {
                        Toggle("Reactions (laughs, excitement)", isOn: $dj.reactions)
                    }
                    VoiceSlider(title: "Emotion", left: "Steady", right: "Lots of feeling",
                                value: Binding(get: { 1 - dj.stability }, set: { dj.stability = 1 - $0 }), range: 0...1)
                    if settings.elevenModel != .v3 {
                        VoiceSlider(title: "Acting", left: "Plain", right: "Acted out", value: $dj.style, range: 0...1)
                    }
                    VoiceSlider(title: "Speed", left: "Slower", right: "Faster", value: $dj.speed, range: 0.8...1.15)
                    Menu {
                        ForEach(DJVibe.allCases) { v in
                            Button(v.title) { dj.apply(v) }
                        }
                    } label: {
                        Label("Match the voice to a vibe", systemImage: "wand.and.stars")
                    }
                    Button {
                        withAnimation { dj.realDJ(settings) }
                    } label: {
                        Label("Sound like a real DJ", systemImage: "radio")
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
                    Text("“Sound like a real DJ” sets the calm, natural radio sound: Multilingual v2 with moderate emotion. v3 is the most expressive but less predictable (odd endings now and then). Flash and Turbo are cheaper but flatter. If it sounds flat, turn Emotion up; if it rushes or wobbles, turn Emotion and Acting down. A DJ line is about 100–200 characters of credits.")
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
                NavigationLink { PronunciationsPage() } label: {
                    HStack {
                        Text("Name pronunciations")
                        Spacer()
                        let n = Pronounce.custom.count
                        Text(n == 0 ? "Built-in" : "\(n) of yours").foregroundStyle(Theme.text2)
                    }
                }
            } footer: {
                Text("Says names like Juice WRLD and Lil Yachty the right way. Add your own for any artist or song it gets wrong.")
            }

            Section {
                Button {
                    player.voice.preview(player.current)
                } label: {
                    HStack {
                        Label(status.busy ? "Making the line…" : "Hear it", systemImage: "play.circle.fill")
                        Spacer()
                        if status.busy { ProgressView() }
                    }
                }
                .disabled(status.busy)
                if let last = status.lastSpoke {
                    HStack {
                        Text("Last line").foregroundStyle(Theme.text2)
                        Spacer()
                        Text(last).multilineTextAlignment(.trailing)
                    }
                    .font(.footnote)
                }
                if let problem = status.problem, settings.voiceEngine != .system {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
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
        case _ where v.voiceTraits.contains(.isPersonalVoice): return "Personal Voice"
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

    private func usePasted() {
        let id = VoiceMaker.voiceId(from: pasted)
        guard !id.isEmpty else { return }
        settings.elevenVoiceId = id
        pasted = ""
        status.report(nil)
    }

    private func save(_ name: String) {
        Keychain.set(name, keys[name])
        saved[name] = Keychain.get(name) != nil
        keys[name] = ""
    }
}
