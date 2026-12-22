import SwiftUI

/// One tap to the most natural, radio-like DJ: shows when it's on, and plays a sample so you hear the difference
struct RealDJButton: View {
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var library: LibraryStore
    @ObservedObject private var dj = DJProfile.shared
    @ObservedObject private var status = VoiceStatus.shared

    var body: some View {
        let on = dj.isRealDJ(settings)
        Button {
            if !on {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { dj.realDJ(settings) }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                AppModel.shared.showToast("Real DJ sound on. Here's how it sounds…")
            }
            sample()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: on ? "checkmark.seal.fill" : "radio")
                    .foregroundStyle(on ? Theme.green : Theme.accent)
                    .frame(width: 24)
                    .contentTransition(.symbolEffect(.replace))
                VStack(alignment: .leading, spacing: 1) {
                    Text(on ? "Real DJ sound is on" : "Sound like a real DJ").foregroundStyle(.white)
                    Text(on ? "Tap to hear a sample" : (settings.voiceEngine == .elevenLabs
                        ? "Multilingual v2, calm and natural, no reactions"
                        : "Natural radio-style lines"))
                        .font(.caption).foregroundStyle(Theme.text2)
                }
                Spacer()
                if status.busy { ProgressView() }
            }
        }
        .disabled(status.busy)
    }

    private func sample() {
        let next = player.nextTrack ?? library.tracks.randomElement() ?? player.current
        if let next {
            player.voice.testTransition(from: player.current, to: next)
        } else {
            player.voice.say("Okay, switching it up a little. Here's one you've had on a lot lately.", test: true)
        }
    }
}

/// Settings › DJ voice › Personality: who the DJ is and how it talks
struct DJPersonalityPage: View {
    @ObservedObject private var dj = DJProfile.shared
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var player: PlayerController
    @State private var newPhrase = ""

    var body: some View {
        Form {
            Section {
                TextField("DJ name (like DJ Nova)", text: $dj.djName)
                    .autocorrectionDisabled()
                TextField("What it calls you (your name if empty)", text: $dj.nickname)
                    .autocorrectionDisabled()
                Toggle("Says your name now and then", isOn: $dj.useName)
            } header: {
                Text("Names")
            }

            Section {
                ForEach(DJVibe.allCases) { v in
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { dj.apply(v) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(v.title).foregroundStyle(.white)
                                Text(v.blurb).font(.caption).foregroundStyle(Theme.text2)
                            }
                            Spacer()
                            if dj.vibe == v {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                                    .transition(.scale.combined(with: .opacity))
                            }
                        }
                    }
                }
            } header: {
                Text("Vibe")
            } footer: {
                Text("Picking a vibe also sets the voice’s emotion and speed to match (ElevenLabs). You can still change those under DJ voice.")
            }

            Section {
                Picker("Slang", selection: $dj.slang) {
                    ForEach(DJSlang.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("How long it talks", selection: $dj.length) {
                    ForEach(DJLength.allCases) { Text($0.title).tag($0) }
                }
                Picker("How often", selection: $settings.voice) {
                    ForEach(VoiceMode.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Keep it clean", isOn: $dj.clean)
            } header: {
                Text("Talking")
            } footer: {
                Text("Auto length: quick lines when it talks now and then, a bit more when it’s chatty.")
            }

            Section {
                ForEach(dj.hypePhrases.indices, id: \.self) { i in
                    HStack {
                        Text(dj.hypePhrases[i])
                        Spacer()
                        Button {
                            player.voice.say(dj.hypePhrases[i], test: true)
                        } label: {
                            Image(systemName: "play.circle")
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .onDelete { dj.hypePhrases.remove(atOffsets: $0) }
                HStack {
                    TextField("Add one, like “This next one is pretty lit”", text: $newPhrase)
                        .onSubmit(addPhrase)
                    if !newPhrase.isEmpty {
                        Button("Add", action: addPhrase).buttonStyle(.borderless).fontWeight(.semibold)
                    }
                }
                if !dj.hypePhrases.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Use them \(chanceWord)")
                        Slider(value: $dj.hypeChance, in: 0...1)
                    }
                }
            } header: {
                Text("Your hype lines")
            } footer: {
                Text("The DJ works these in now and then, and ties them to the song: “This next one is pretty lit… Lucid Dreams, Juice WRLD.” With an AI writer it puts them in its own words.")
            }

            Section {
                Toggle("Song facts", isOn: $dj.facts)
                Toggle("Talks about the mix (tempo, key)", isOn: $dj.mixTalk)
                Toggle("Knows the time of day", isOn: $dj.timeTalk)
                Toggle("Your listening stats", isOn: $dj.stats)
                if dj.stats {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Stats \(dj.statsChance < 0.2 ? "once in a while" : dj.statsChance < 0.45 ? "every few songs" : "a lot")")
                        Slider(value: $dj.statsChance, in: 0.05...0.8)
                    }
                }
            } header: {
                Text("What it talks about")
            } footer: {
                Text("Stats are things like “You’ve played Juice WRLD for about 6 hours in the last 3 days, let’s keep it up”, your play count for a song, streaks, your top artists this month and time listened today.")
            }

            Section {
                TextField("Like: call me bro, roast my music taste a little, hype up Juice WRLD songs extra", text: $dj.extra, axis: .vertical)
                    .lineLimit(2...6)
            } header: {
                Text("Anything else")
            } footer: {
                Text(settings.aiWriter && Keychain.get("openrouter") != nil
                     ? "Tell the DJ anything in your own words. The AI writer follows it."
                     : "This needs the AI writer (an OpenRouter key under DJ voice › Script). Without it the DJ uses its own lines, which follow everything above except this box.")
            }

            Section {
                NavigationLink { DJTestPage() } label: {
                    Label("Test the DJ", systemImage: "waveform.badge.mic")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("Personality")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var chanceWord: String {
        switch dj.hypeChance {
        case ..<0.05: return "never"
        case ..<0.25: return "once in a while"
        case ..<0.5: return "every few songs"
        case ..<0.8: return "a lot"
        default: return "almost every time"
        }
    }

    private func addPhrase() {
        let p = newPhrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty else { return }
        dj.hypePhrases.append(p)
        newPhrase = ""
    }
}

/// Settings › DJ voice › Test the DJ: hear it in every situation, see what it wrote and what the voice got
struct DJTestPage: View {
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var library: LibraryStore
    @ObservedObject private var status = VoiceStatus.shared
    @ObservedObject private var dj = DJProfile.shared
    @State private var typed = "Okay, switching it up a little. This next one is pretty lit. Here's Lucid Dreams, from Juice WRLD."
    @State private var name = ""
    @State private var ideas: [String] = []
    @State private var thinking = false
    @State private var savedName: String?

    private var sample: Track { player.current ?? library.tracks.randomElement() ?? Self.fallback }
    private var nextSample: Track { player.nextTrack ?? library.tracks.randomElement() ?? Self.fallback }
    private static let fallback = Track(id: "test", title: "Lucid Dreams", artist: "Juice WRLD", album: "Goodbye & Good Riddance",
                                        albumArtist: "", albumKey: "", artistKey: "", index: 1, disc: 1, year: 2018, duration: 240,
                                        partKey: "", container: "", codec: "", thumb: nil, addedAt: 0, genre: "Hip-Hop", rating: 0, bitrate: 0)

    var body: some View {
        Form {
            Section {
                testButton("Session hello", "hand.wave.fill", detail: "\(sample.title) · \(sample.artist)") {
                    player.voice.testIntro(sample)
                }
                testButton("Between two songs", "arrow.triangle.swap", detail: "into \(nextSample.title) · \(nextSample.artist)") {
                    player.voice.testTransition(from: player.current, to: nextSample)
                }
                testButton("With one of your hype lines", "flame.fill", detail: dj.hypePhrases.first ?? "Add some under Personality") {
                    player.voice.testTransition(from: player.current, to: nextSample, hype: true)
                }
                testButton("With one of your stats", "chart.bar.fill", detail: "Hours, play counts, streaks") {
                    player.voice.testTransition(from: player.current, to: nextSample, stat: true)
                }
                testButton("Five in a row", "repeat", detail: "Hear how different each line is") {
                    fiveInARow()
                }
                                testButton("Say the song that’s on", "music.note", detail: "\(sample.title) · \(sample.artist)") {
                    VoiceText.remember(sample.title)
                    player.voice.say("This is \(sample.title), by \(sample.artist).", test: true)
                }
                RealDJButton()
            } header: {
                Text("Hear it")
            } footer: {
                Text(settings.voiceEngine == .elevenLabs ? "Each test uses a few ElevenLabs credits." : "Uses your current voice: \(settings.voiceEngine.title).")
            }

            Section {
                TextField("Type anything", text: $typed, axis: .vertical).lineLimit(1...5)
                HStack {
                    Button {
                        player.voice.say(typed, test: true)
                    } label: {
                        Label("Say it", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderless)
                    .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty || status.busy)
                    if settings.voiceEngine == .elevenLabs, settings.elevenVoiceId != VoiceMaker.defaultElevenVoice {
                        Button {
                            player.voice.say(typed, test: true, voice: VoiceMaker.defaultElevenVoice)
                        } label: {
                            Label("In Brian’s voice", systemImage: "person.wave.2")
                        }
                        .buttonStyle(.borderless)
                        .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty || status.busy)
                    }
                    Spacer()
                    if settings.voiceEngine == .elevenLabs, settings.elevenModel == .v3 {
                        Menu("Add a reaction") {
                            ForEach(["[excited]", "[laughs]", "[chuckles]", "[whispers]", "[sighs]", "[happy]"], id: \.self) { tag in
                                Button(tag) { typed = tag + " " + typed }
                            }
                        }
                        .font(.footnote)
                    }
                }
            } header: {
                Text("Your own line")
            } footer: {
                Text(settings.voiceEngine == .elevenLabs && settings.elevenModel == .v3
                     ? "v3 acts out reactions in brackets, like [laughs] or [excited]."
                     : "Try different punctuation: commas add a breath, an exclamation mark adds energy.")
                     + Text(settings.voiceEngine == .elevenLabs && settings.elevenVoiceId != VoiceMaker.defaultElevenVoice
                        ? " “In Brian’s voice” says the same line in one of ElevenLabs’ own voices: if Brian sounds natural and yours doesn’t, it’s the voice itself (a cloned voice copies how the sample recording talked, including going up at the end)."
                        : "")
            }

            Section {
                if status.busy {
                    HStack { ProgressView(); Text("Making the line…").foregroundStyle(Theme.text2) }
                }
                if let w = status.lastWritten {
                    resultRow("It wrote", w)
                }
                if let s = status.lastSent, s != status.lastWritten {
                    resultRow("The voice got", s)
                }
                if let who = status.lastSpoke {
                    HStack(alignment: .top) {
                        Text("Spoken by").foregroundStyle(Theme.text2)
                        Spacer()
                        Text(who).multilineTextAlignment(.trailing)
                            .foregroundStyle(who.hasPrefix("iPhone") && settings.voiceEngine != .system ? Color.orange : Color.white)
                    }
                }
                if let t = status.lastSeconds {
                    LabeledContent("Took", value: String(format: "%.1f s", t))
                }
                if let lastSpoke = status.lastSpoke, lastSpoke.hasPrefix("iPhone"), settings.voiceEngine != .system {
                    Label("That was the iPhone voice standing in, which always sounds flat. \(status.problem ?? "The cloud voice didn’t answer in time.")",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(.orange)
                } else if let t = status.lastSeconds, t > 5, settings.voiceEngine != .system {
                    Label("That took a while. In a mix the DJ waits about 5 seconds, then the iPhone voice fills in. Flash or Turbo are faster.",
                          systemImage: "clock")
                        .font(.footnote).foregroundStyle(Theme.text2)
                }
            } header: {
                Text("Last line")
            }

            Section {
                TextField("A name it says wrong", text: $name)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                if let t = player.current {
                    Menu {
                        Button(t.artist) { name = t.artist; ideas = [] }
                        Button(t.title) { name = t.title; ideas = [] }
                    } label: {
                        Label("Use the song that’s on", systemImage: "music.note")
                    }
                }
                Button {
                    suggest()
                } label: {
                    HStack {
                        Label("Find spellings that sound right", systemImage: "sparkles")
                        Spacer()
                        if thinking { ProgressView() }
                    }
                }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || thinking)
                ForEach(ideas, id: \.self) { idea in
                    HStack {
                        Button {
                            player.voice.say("Next up, \(idea). Let's go.", raw: true, test: true)
                        } label: {
                            HStack {
                                Image(systemName: "play.circle")
                                Text(idea).foregroundStyle(.white)
                            }
                        }
                        .buttonStyle(.borderless)
                        Spacer()
                        Button(savedName == idea ? "Saved" : "Use this") {
                            var m = Pronounce.custom
                            m[name.trimmingCharacters(in: .whitespaces)] = idea
                            Pronounce.custom = m
                            savedName = idea
                        }
                        .buttonStyle(.borderless)
                        .fontWeight(.semibold)
                        .disabled(savedName == idea)
                    }
                }
                NavigationLink { PronunciationsPage() } label: {
                    LabeledContent("All pronunciations", value: Pronounce.custom.isEmpty ? "Built-in" : "\(Pronounce.custom.count) of yours")
                }
            } header: {
                Text("Fix a name")
            } footer: {
                Text("Tap each spelling to hear it in a sentence, then Use the one that sounds right. The DJ says it that way from then on. \(Keychain.get("openrouter") == nil ? "With an OpenRouter key, an AI suggests more spellings." : "")")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("Test the DJ")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func testButton(_ title: String, _ icon: String, detail: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).foregroundStyle(Theme.accent).frame(width: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).foregroundStyle(.white)
                    Text(detail).font(.caption).foregroundStyle(Theme.text2).lineLimit(1)
                }
            }
        }
        .disabled(status.busy)
    }

    private func resultRow(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(Theme.text2)
            Text(text).font(.callout).textSelection(.enabled)
        }
    }

    /// five transition lines one after another, to hear the variety
    private func fiveInARow() {
        let picks = (0..<5).map { _ in library.tracks.randomElement() ?? Self.fallback }
        Task {
            var prev = player.current
            for t in picks {
                player.voice.testTransition(from: prev, to: t, stat: Bool.random())
                prev = t
                // wait for this one to be made and said
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                while status.busy || player.voice.isTalking { try? await Task.sleep(nanoseconds: 300_000_000) }
                try? await Task.sleep(nanoseconds: 600_000_000)
            }
        }
    }

    private func suggest() {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        thinking = true
        savedName = nil
        Task {
            var list: [String] = []
            let fixed = Pronounce.spoken(n)
            if fixed != n { list.append(fixed) }
            list += await DJWriter.respell(n, model: settings.writerModel)
            list += Pronounce.guesses(n)
            var seen = Set<String>()
            ideas = list.filter { $0.lowercased() != n.lowercased() && seen.insert($0.lowercased()).inserted }
            if ideas.isEmpty { ideas = [n] }
            thinking = false
        }
    }
}
