import AVFoundation
import UIKit
import CryptoKit
import Security

/// What happened the last time the DJ tried to talk in a cloud voice (shown in Settings, and once as a toast)
@MainActor
final class VoiceStatus: ObservableObject {
    static let shared = VoiceStatus()
    /// the last problem the voice service reported, in plain words (nil when the last line worked)
    @Published var problem: String?
    /// what read the last line, e.g. "ElevenLabs · Brian" or "iPhone voice"
    @Published var lastSpoke: String?
    @Published var busy = false
    /// the last line as written, what the voice was given, and how long the voice took to make it
    @Published var lastWritten: String?
    @Published var lastSent: String?
    @Published var lastSeconds: Double?
    private var toasted: Set<String> = []

    func report(_ problem: String?) {
        self.problem = problem
    }

    /// tell the listener once per kind of problem (not on every song)
    func toastOnce(_ text: String) {
        guard toasted.insert(text).inserted else { return }
        AppModel.shared.showToast(text)
    }
}

struct VoiceOption: Identifiable, Hashable {
    let id: String
    let name: String
}

/// Who speaks for the DJ.
enum VoiceEngine: String, CaseIterable, Identifiable {
    case system, openRouter, openAI, elevenLabs
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return "iPhone voice (free)"
        case .openRouter: return "OpenRouter (experimental)"
        case .openAI: return "OpenAI"
        case .elevenLabs: return "ElevenLabs (most human)"
        }
    }
    var shortName: String {
        switch self {
        case .system: return "iPhone"
        case .openRouter: return "OpenRouter"
        case .openAI: return "OpenAI"
        case .elevenLabs: return "ElevenLabs"
        }
    }
    /// which saved key it needs
    var keyName: String? {
        switch self {
        case .system: return nil
        case .openRouter: return "openrouter"
        case .openAI: return "openai"
        case .elevenLabs: return "elevenlabs"
        }
    }
    var voices: [VoiceOption] {
        switch self {
        case .openAI, .openRouter:
            return [("ash", "Ash · warm, low"), ("ballad", "Ballad · smooth"), ("coral", "Coral · bright"),
                    ("echo", "Echo · calm"), ("sage", "Sage · easy"), ("verse", "Verse · lively"),
                    ("alloy", "Alloy · neutral"), ("shimmer", "Shimmer · soft"), ("nova", "Nova · upbeat"),
                    ("onyx", "Onyx · deep")].map { VoiceOption(id: $0.0, name: $0.1) }
        default: return []
        }
    }
}

/// API keys live in the iPhone's Keychain (never in the app's code or in iCloud backups).
enum Keychain {
    private static let service = "com.dsogh.player.keys"

    static func get(_ name: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: name, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        let s = String(data: d, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return s?.isEmpty == false ? s : nil
    }

    static func set(_ name: String, _ value: String?) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: name]
        SecItemDelete(q as CFDictionary)
        guard let v = value?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return }
        var add = q
        add[kSecValueData as String] = Data(v.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// A radio-style DJ who talks over the start of the next song (the music ducks under it).
/// Lines are written (by an AI, if you've added an OpenRouter key) and turned into speech while the
/// current song is still playing, so the DJ comes in right on the mix.
@MainActor
final class DJVoice: NSObject {
    private let synth = AVSpeechSynthesizer()
    private var audio: AVAudioPlayer?
    private var count = 0
    private var spokeIntro = false
    /// a DJ session started over a song that was already on: say hello on the very next mix
    private var welcomeOnMix = false
    private var recent: [String] = []
    private var prepared: [String: Prepared] = [:]
    private let settings = Settings.shared
    /// true while talking (the player ducks the music)
    var onTalking: ((Bool) -> Void)?
    /// the listener's first name, for a personal hello now and then
    var listenerName: String?

    final class Prepared {
        let trackId: String
        let fallback: String
        var text: String?
        var file: URL?
        var done = false
        /// how long the line took to write and record
        var seconds: Double?
        /// the mix it was written for, and whether it talks about it ("smooth blend on that one")
        var plan: MixPlan?
        var mentionsMix = false
        var task: Task<Void, Never>?
        init(trackId: String, fallback: String) {
            self.trackId = trackId
            self.fallback = fallback
        }
    }

    struct Context {
        var prev: Track?
        var track: Track
        var plan: MixPlan?
        var analysis: Analysis?
        var intro: Bool
        /// work one of your hype lines in (a test in Settings)
        var hype: Bool = false
        /// mention one of your listening stats (a test in Settings)
        var stat: Bool = false
    }

    /// the chosen iPhone voice, kept from when the app was open
    private var heldVoice: AVSpeechSynthesisVoice?

    override init() {
        super.init()
        recent = UserDefaults.standard.stringArray(forKey: "dj.recentLines") ?? []
        synth.delegate = self
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.holdVoice() }
        }
        holdVoice()
    }

    var isTalking: Bool { synth.isSpeaking || audio?.isPlaying == true }

    func stop() {
        if synth.isSpeaking { synth.stopSpeaking(at: .word) }
        if let a = audio, a.isPlaying {
            a.setVolume(0, fadeDuration: 0.25)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                a.stop()
                if self?.audio === a { self?.audio = nil; self?.onTalking?(false) }
            }
        }
    }

    func reset() {
        count = 0
        spokeIntro = false
        welcomeOnMix = false
        for p in prepared.values { p.task?.cancel() }
        prepared = [:]
    }

    /// A new DJ session. If a song is already playing (no intro to talk over), the DJ says hi on the first mix
    /// instead of waiting for its usual turn.
    func startSession(onNextMix: Bool) {
        reset()
        if onNextMix {
            spokeIntro = true
            welcomeOnMix = true
        }
    }

    // MARK: - when to talk

    private func willTalk(after n: Int, mode: VoiceMode) -> Bool {
        switch mode {
        case .off: return false
        case .short: return n % 4 == 0
        case .chatty: return n % 2 == 0
        }
    }

    /// Get the line for the next transition ready (call as soon as the next song and the mix are known).
    func prepare(from prev: Track?, to t: Track, plan: MixPlan?, analysis: Analysis?, mode: VoiceMode) {
        guard mode != .off, welcomeOnMix || willTalk(after: count + 1, mode: mode) else { return }
        if let p = prepared[t.id], p.task != nil { return }
        start(Context(prev: prev, track: t, plan: plan, analysis: analysis, intro: welcomeOnMix), mode: mode)
    }

    /// First song of a session
    func intro(_ t: Track, mode: VoiceMode) {
        guard mode != .off, !spokeIntro else { return }
        spokeIntro = true
        let p = prepared[t.id] ?? start(Context(prev: nil, track: t, plan: nil, analysis: nil, intro: true), mode: mode)
        // a cloud voice needs a moment longer the first time (the line is written, then recorded)
        speak(p, waitUpTo: settings.voiceEngine == .system ? 5 : 9)
    }

    /// Start writing an intro for the first song while it downloads.
    func prepareIntro(_ t: Track, mode: VoiceMode) {
        guard mode != .off, !spokeIntro, prepared[t.id] == nil else { return }
        start(Context(prev: nil, track: t, plan: nil, analysis: nil, intro: true), mode: mode)
    }

    /// After a transition, over the new song's intro
    func afterMix(from prev: Track?, to t: Track, plan: MixPlan?, analysis: Analysis?, mode: VoiceMode) {
        guard mode != .off else { return }
        count += 1
        let welcome = welcomeOnMix
        guard welcome || willTalk(after: count, mode: mode) else { return }
        welcomeOnMix = false
        var ready = prepared[t.id]
        // written for a smooth blend, but the song was cut off (a skip) or mixed another way: don't describe a mix
        // that didn't happen. A quick new line (no AI wait) instead.
        if let old = ready, old.mentionsMix, old.plan != plan || !DJWriter.smooth(plan) {
            old.task?.cancel()
            ready = nil
        }
        let fresh = ready == nil && prepared[t.id] != nil
        let p = ready ?? start(Context(prev: prev, track: t, plan: plan, analysis: analysis, intro: welcome), mode: mode, fast: fresh)
        speak(p, waitUpTo: welcome ? 7 : (settings.voiceEngine == .system ? 3 : 5))
        // old ones are no use any more
        prepared = prepared.filter { $0.key == t.id }
    }

    /// Say one short line now, in the chosen voice (what a Siri request found, the song that's on)
    /// `raw`: say it exactly as typed, without the name fixes (for trying spellings)
    func say(_ text: String, waitUpTo: Double = 5, raw: Bool = false, test: Bool = false, voice: String? = nil) {
        if test { stop() }
        let p = Prepared(trackId: "say-\(UUID().uuidString)", fallback: text)
        p.text = text
        let engine = settings.voiceEngine
        let t0 = Date()
        if test { VoiceStatus.shared.busy = true }
        p.task = Task {
            if engine != .system { p.file = await VoiceMaker.audio(for: text, engine: engine, raw: raw, voiceOverride: voice) }
            p.seconds = Date().timeIntervalSince(t0)
            p.done = true
        }
        if engine == .system { p.done = true }
        speak(p, waitUpTo: test ? 25 : waitUpTo, preview: test, raw: raw)
    }

    /// Settings › Test the DJ: a line between two songs, as you'd hear it in a mix
    func testTransition(from prev: Track?, to next: Track, hype: Bool = false, stat: Bool = false) {
        stop()
        prepared[next.id] = nil
        let p = start(Context(prev: prev, track: next, plan: nil, analysis: nil, intro: false, hype: hype, stat: stat), mode: settings.voice == .off ? .chatty : settings.voice)
        VoiceStatus.shared.busy = true
        speak(p, waitUpTo: 25, preview: true)
    }

    /// Settings › Test the DJ: the hello at the start of a session
    func testIntro(_ t: Track) {
        stop()
        prepared[t.id] = nil
        let p = start(Context(prev: nil, track: t, plan: nil, analysis: nil, intro: true), mode: settings.voice == .off ? .chatty : settings.voice)
        VoiceStatus.shared.busy = true
        speak(p, waitUpTo: 25, preview: true)
    }

    /// Hear the voice now (Settings)
    func preview(_ t: Track?) {
        stop()
        let track = t ?? Track(id: "preview", title: "Blinding Lights", artist: "The Weeknd", album: "After Hours", albumArtist: "",
                               albumKey: "", artistKey: "", index: 1, disc: 1, year: 2020, duration: 200, partKey: "",
                               container: "", codec: "", thumb: nil, addedAt: 0, genre: "Pop", rating: 0, bitrate: 0)
        prepared[track.id] = nil
        let p = start(Context(prev: nil, track: track, plan: nil, analysis: nil, intro: true), mode: .chatty)
        VoiceStatus.shared.busy = true
        speak(p, waitUpTo: 20, preview: true)
    }

    @discardableResult
    private func start(_ c: Context, mode: VoiceMode, fast: Bool = false) -> Prepared {
        let dj = DJProfile.shared
        let length: DJLength = dj.length == .auto ? (mode == .short ? .quick : .normal) : dj.length
        let name = dj.name(listener: listenerName)
        var c = c
        let yours = dj.hypePhrases.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let hype = c.hype ? (yours.randomElement() ?? "This one's lit") : dj.maybeHype()
        if hype != nil { c.hype = true }
        // one of your listening stats, now and then ("you've played Juice WRLD for 6 hours in the last 3 days")
        var fact: DJStats.Fact?
        if dj.stats || c.stat, hype == nil || c.stat, c.stat || Fresh.maybe(dj.statsChance) {
            let all = DJStats.facts(for: c.track, library: AppModel.shared.library)
            // the most interesting ones come first: lean towards them, but mix it up
            fact = all.isEmpty ? nil : all[Int.random(in: 0..<min(all.count, 3))]
        }
        let p = Prepared(trackId: c.track.id, fallback: DJWriter.template(c, length: length, listener: name, hype: hype, stat: fact?.line))
        let statNote = fact?.note
        p.plan = c.plan
        p.mentionsMix = dj.mixTalk && DJWriter.smooth(c.plan)
        VoiceText.remember(c.track.title)
        if let prev = c.prev { VoiceText.remember(prev.title) }
        prepared[c.track.id] = p
        let engine = settings.voiceEngine
        let wantsAI = !fast && settings.aiWriter && Keychain.get("openrouter") != nil
        let recentLines = recent
        let model = settings.writerModel
        let tags = engine == .elevenLabs && settings.elevenModel == .v3 && dj.reactions
        let t0 = Date()
        let ctx = c
        p.task = Task {
            var text: String?
            if wantsAI {
                text = await DJWriter.write(ctx, length: length, recent: recentLines, listener: name, model: model, hype: hype, tags: tags, stat: statNote)
            }
            let line = text ?? p.fallback
            p.text = line
            if engine != .system, !Task.isCancelled { p.file = await VoiceMaker.audio(for: line, engine: engine) }
            p.seconds = Date().timeIntervalSince(t0)
            p.done = true
        }
        return p
    }

    // MARK: - speaking

    private func speak(_ p: Prepared, waitUpTo seconds: Double, preview: Bool = false, raw: Bool = false) {
        Task {
            // wait for the line (and its voice) to be ready, but not forever: a late line is worse than a plain one
            let deadline = Date().addingTimeInterval(seconds)
            while !p.done, Date() < deadline {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            let status = VoiceStatus.shared
            status.busy = false
            let engine = settings.voiceEngine
            let text = p.text ?? p.fallback
            remember(VoiceText.display(text))
            status.lastWritten = VoiceText.display(text)
            let tags = engine == .elevenLabs && settings.elevenModel == .v3
            status.lastSent = raw ? VoiceText.finish(VoiceText.display(text)) : VoiceText.forVoice(text, keepTags: tags)
            status.lastSeconds = p.done ? p.seconds : nil
            if p.text == text, let f = p.file, play(f) {
                status.lastSpoke = VoiceMaker.lastVoiceLabel ?? engine.title
                return
            }
            sayWithSystemVoice(text, raw: raw)
            if engine == .system || p.file == nil { status.lastSent = raw ? VoiceText.finish(VoiceText.display(text)) : VoiceText.forVoice(text, keepTags: false) }
            guard engine != .system else {
                status.lastSpoke = "iPhone voice"
                return
            }
            let why: String
            if !p.done {
                why = "\(engine.shortName) took too long"
            } else if Keychain.get(engine.keyName ?? "") == nil {
                why = "no \(engine.shortName) key saved"
                status.report("Add your \(engine.shortName) API key in Settings › DJ voice.")
            } else {
                why = "\(engine.shortName) didn't make it"
            }
            status.lastSpoke = "iPhone voice (\(why))"
            if !preview, let problem = status.problem {
                status.toastOnce("DJ voice: \(problem)")
            }
        }
    }

    private func remember(_ text: String) {
        recent.append(text)
        if recent.count > 15 { recent.removeFirst(recent.count - 15) }
        // kept between visits, so tomorrow's lines don't sound like today's
        UserDefaults.standard.set(recent, forKey: "dj.recentLines")
    }

    private func play(_ url: URL) -> Bool {
        guard let a = try? AVAudioPlayer(contentsOf: url) else { return false }
        a.delegate = self
        a.volume = 1
        audio?.stop()
        audio = a
        onTalking?(true)
        // a beat for the music to duck first
        a.play(atTime: a.deviceCurrentTime + 0.35)
        return true
    }

    private func sayWithSystemVoice(_ line: String, raw: Bool = false) {
        let text = raw ? VoiceText.finish(VoiceText.display(line)) : VoiceText.forVoice(line, keepTags: false)
        // sentence by sentence, with small pauses: sounds far less robotic than one long utterance
        let parts = text.split(whereSeparator: { ".!?".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let v = systemVoice
        onTalking?(true)
        for (i, s) in (parts.isEmpty ? [text] : parts).enumerated() {
            let u = AVSpeechUtterance(string: s + ".")
            u.voice = v
            u.rate = v?.quality == .premium ? 0.5 : 0.52
            u.pitchMultiplier = 1.0
            u.preUtteranceDelay = i == 0 ? 0.35 : 0.05
            u.postUtteranceDelay = 0.18
            synth.speak(u)
        }
    }

    /// the best voice on the phone: Premium > Enhanced > default, the one chosen in Settings if any
    var systemVoice: AVSpeechSynthesisVoice? {
        if let id = settings.systemVoiceId {
            if let v = heldVoice, v.identifier == id { return v }
            if let v = AVSpeechSynthesisVoice(identifier: id) ?? AVSpeechSynthesisVoice.speechVoices().first(where: { $0.identifier == id }) {
                heldVoice = v
                return v
            }
        }
        return Self.bestSystemVoices().first ?? AVSpeechSynthesisVoice(language: "en-US")
    }

    /// looks the chosen voice up while the app is open (a Personal Voice isn't always handed out in the background)
    func holdVoice() {
        heldVoice = nil
        _ = systemVoice
    }

    static func bestSystemVoices() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { v in
                // your own Personal Voice (once you allow it) is always offered
                if v.voiceTraits.contains(.isPersonalVoice) { return true }
                guard v.language.hasPrefix("en") else { return false }
                return !v.voiceTraits.contains(.isNoveltyVoice)
            }
            .sorted { a, b in
                func score(_ v: AVSpeechSynthesisVoice) -> Int {
                    var s = v.quality.rawValue * 10
                    if v.language == Locale.current.identifier.replacingOccurrences(of: "_", with: "-") { s += 4 }
                    if v.language == "en-US" { s += 3 }
                    if v.language == "en-GB" { s += 2 }
                    return s
                }
                return score(a) > score(b)
            }
    }

    /// asks to use the Personal Voice you made in Settings › Accessibility › Personal Voice
    static func askForPersonalVoice() async -> Bool {
        await withCheckedContinuation { c in
            AVSpeechSynthesizer.requestPersonalVoiceAuthorization { c.resume(returning: $0 == .authorized) }
        }
    }

    static var personalVoiceAllowed: Bool { AVSpeechSynthesizer.personalVoiceAuthorizationStatus == .authorized }

    static var hasNaturalSystemVoice: Bool { bestSystemVoices().first.map { $0.quality != .default } ?? false }
}

extension DJVoice: AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in if !self.synth.isSpeaking { self.onTalking?(false) } }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.onTalking?(false) }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            if self.audio === player { self.audio = nil }
            self.onTalking?(false)
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in self.onTalking?(false) }
    }
}

// MARK: - what the DJ says

enum DJWriter {
    static let referer = "https://dsogh.github.io/player/"

    private static func timeOfDay() -> String {
        let h = Calendar.current.component(.hour, from: Date())
        switch h {
        case 5..<12: return "morning"
        case 12..<17: return "afternoon"
        case 17..<22: return "evening"
        default: return "late night"
        }
    }

    private static func describe(_ c: Context, dj: DJProfile) -> String {
        let t = c.track
        var s = "Next song: \"\(t.title)\" by \(t.artist)"
        if !t.album.isEmpty, t.album != t.title { s += ", from the album \"\(t.album)\"" }
        if t.year > 0 { s += " (\(t.year))" }
        if !t.genre.isEmpty { s += ". Genre: \(t.genre)" }
        s += "."
        if let p = c.prev { s += " The song before it: \"\(p.title)\" by \(p.artist)." }
        if dj.mixTalk, smooth(c.plan), let plan = c.plan {
            s += " The mix between them: \(plan.title)."
            if let a = plan.bpmA, let b = plan.bpmB {
                if b > a * 1.06 { s += " The tempo goes up." } else if b < a * 0.94 { s += " The tempo comes down." }
            }
        }
        if dj.timeTalk { s += " It's \(timeOfDay()) for the listener." }
        return s
    }

    typealias Context = DJVoice.Context

    /// a mix worth mentioning: a real blend, not a quick fade after a skip or a hard cut
    static func smooth(_ plan: MixPlan?) -> Bool {
        guard let plan else { return false }
        return plan.style != .cut && plan.style != .brake && plan.overlap >= 3
    }

    private static func lengthRule(_ l: DJLength) -> (String, Int) {
        switch l {
        case .quick: return ("one short sentence, under 12 words", 50)
        case .long: return ("two or three sentences, under 50 words", 150)
        default: return ("one or two short sentences, under 30 words", 100)
        }
    }

    /// An AI writes the line (OpenRouter). nil if it couldn't, in time.
    /// a different way into the line each time, so it never settles into one pattern
    private static let angles = [
        "React to the song like you're genuinely excited it came on.",
        "Say something about the vibe or the feeling of this song.",
        "Keep it really short and punchy this time.",
        "Talk to the listener directly, like a friend in the car with them.",
        "Connect it to the song that just played.",
        "Hype the artist up a little.",
        "Mention the time of day or what the listener might be doing right now.",
        "Ask the listener a quick rhetorical question, then answer it yourself.",
        "Say it like you're letting them in on a secret.",
        "Be a little playful or funny.",
        "Tell them why this song is a good pick right now.",
        "Start mid-thought, like you were already talking.",
        "Give a tiny bit of the song's background, only if you're sure it's true.",
        "Say just the song and artist in a fresh way, plus a quick reaction.",
    ]

    static func write(_ c: Context, length: DJLength, recent: [String], listener: String?, model: String,
                      hype: String?, tags: Bool, stat: String? = nil) async -> String? {
        guard let key = Keychain.get("openrouter") else { return nil }
        let dj = DJProfile.shared
        let (rule, maxTokens) = lengthRule(length)
        let me = dj.djName.trimmingCharacters(in: .whitespaces)
        var system = """
        You are \(me.isEmpty ? "the DJ" : me), the DJ inside a music app, talking to one listener between songs. \
        Write exactly what you say out loud over the first seconds of the next song. A voice will read it, so write it \
        the way a real person talks, not the way people write.
        Personality: \(dj.vibe.prompt)
        \(dj.slang.prompt) \(dj.clean ? "Keep it clean: no swearing." : "Light swearing is fine if it fits.")
        Length: \(rule).
        Sound like a real DJ on a streaming app or the radio: relaxed, warm, conversational and unhurried, like you're \
        talking to one person you know. Short, complete sentences with contractions. Commas where you'd breathe. \
        Vary how you start; don't open with "Alright" or "Up next" every time.
        Say the song and artist as a calm statement, like "Here's Lucid Dreams, from Juice WRLD." Ending on the song \
        is fine. Don't tack a slogan or catchphrase on the end just to finish; the last sentence should simply feel \
        complete, like you're handing the moment over to the music. End with a period (an exclamation mark only if \
        you're genuinely excited).
        The tone, as examples only (never copy them): "Okay, switching gears a little. You've had this one on a lot \
        lately. Here's Lucid Dreams, from Juice WRLD." / "This next one's a late night favorite of yours. It's Snooze, \
        by SZA." / "Still riding that wave. Let's keep it going with some Travis Scott."
        \(dj.facts ? "You may add one small true detail (the era, the album, the vibe) only if you're certain it's accurate; never make up facts, chart positions or quotes." : "Don't add facts about the song or the artist.")
        No emojis, hashtags, stage directions, sound effects, quotation marks or parentheses.
        Never describe the transition (smooth, blend, mix, slid in) unless a mix is described below.
        """
        if tags {
            system += "\nThe voice can act out reactions: you may add one (at most two) audio tags in square brackets right before the words they affect, where a real person would react, chosen from [excited], [laughs], [chuckles], [sighs], [whispers], [happy], [curious]. Don't overdo it."
        }
        if !me.isEmpty { system += "\nYour name is \(me); you can say it now and then, especially when saying hi." }
        if let listener, !listener.isEmpty {
            system += c.intro ? "\nThe listener's name is \(listener); greet them by it." : "\nThe listener's name is \(listener); use it only once in a while."
        }
        if let hype { system += "\nWork this phrase in, in your own words if you like, and tie it to this song: \"\(hype)\"." }
        if let stat {
            system += "\nA true stat about the listener's listening: \(stat). Mention it naturally, round numbers like a person would, and react to it (like: let's keep it up)."
        }
        if hype == nil, stat == nil { system += "\nThis time: \(Fresh.pick(angles, "angle"))" }
        let extra = dj.extra.trimmingCharacters(in: .whitespacesAndNewlines)
        if !extra.isEmpty { system += "\nThe listener asked for this, follow it: \(extra)" }
        if !recent.isEmpty {
            system += "\nThings you've said recently. Don't repeat their wording, their openings or their closing phrases: " + recent.suffix(10).joined(separator: " | ")
        }
        let user = (c.intro ? "This is the first song of the session: say hi and kick it off. " : "") + describe(c, dj: dj)
        let body: [String: Any] = [
            "model": model.isEmpty ? "openai/gpt-4o-mini" : model,
            "messages": [["role": "system", "content": system], ["role": "user", "content": user]],
            "max_tokens": maxTokens,
            "temperature": 1.0,
            "frequency_penalty": 0.6,
            "presence_penalty": 0.5,
        ]
        var r = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!, timeoutInterval: 12)
        r.httpMethod = "POST"
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        r.setValue(referer, forHTTPHeaderField: "HTTP-Referer")
        r.setValue("Player", forHTTPHeaderField: "X-Title")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let res = try? await URLSession.shared.data(for: r),
              (res.1 as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: res.0) as? [String: Any],
              let msg = ((j["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String
        else { return nil }
        var line = msg.trimmingCharacters(in: .whitespacesAndNewlines)
        line = line.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”'"))
        line = line.replacingOccurrences(of: "\\*[^*]*\\*", with: "", options: .regularExpression) // *stage directions*
        line = line.replacingOccurrences(of: "\\([^)]*\\)", with: "", options: .regularExpression)
        line = line.replacingOccurrences(of: "[\"“”]", with: "", options: .regularExpression)
        if !tags { line = line.replacingOccurrences(of: VoiceText.tagPattern, with: "", options: .regularExpression) }
        line = line.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        guard line.count >= 4, line.count <= 400 else { return nil }
        return VoiceText.finish(line)
    }

    /// AI ideas for spelling a name so a voice says it right ("Lil Yachty" → "Lil Yotty")
    static func respell(_ name: String, model: String) async -> [String] {
        guard let key = Keychain.get("openrouter") else { return [] }
        let system = """
        You help a text-to-speech voice pronounce music artist names and song titles correctly. Given a name, reply \
        with 4 different respellings using ordinary English letters (no IPA, no explanations) that a voice will read \
        the way fans actually say it. Keep real words that are already said normally. One per line, nothing else.
        """
        let body: [String: Any] = [
            "model": model.isEmpty ? "openai/gpt-4o-mini" : model,
            "messages": [["role": "system", "content": system], ["role": "user", "content": name]],
            "max_tokens": 80, "temperature": 0.4,
        ]
        var r = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!, timeoutInterval: 15)
        r.httpMethod = "POST"
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        r.setValue(referer, forHTTPHeaderField: "HTTP-Referer")
        r.setValue("Player", forHTTPHeaderField: "X-Title")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let res = try? await URLSession.shared.data(for: r),
              (res.1 as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: res.0) as? [String: Any],
              let msg = ((j["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String
        else { return [] }
        return msg.split(whereSeparator: \.isNewline)
            .map { $0.replacingOccurrences(of: "^[\\s\\d.)\\-•*]+", with: "", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: " \"“”'")) }
            .filter { !$0.isEmpty && $0.count < 60 }
    }

    /// Hand-written lines, for when there's no AI: picked so they don't repeat, and ending on a falling note.
    static func template(_ c: Context, length: DJLength, listener: String?, hype: String?, stat: String? = nil) -> String {
        let dj = DJProfile.shared
        let t = c.track
        let me = dj.djName.trimmingCharacters(in: .whitespaces)
        let name = listener?.trimmingCharacters(in: .whitespaces) ?? ""
        let tod = timeOfDay()
        var v = ["s": t.title, "a": t.artist, "al": t.album, "y": t.year > 0 ? "\(t.year)" : "", "tod": tod,
                 "me": me.isEmpty ? "your DJ" : me, "n": name]
        if let p = c.prev { v["p"] = p.artist; v["pt"] = p.title }
        func pick(_ list: [String], _ key: String) -> String {
            // lines that need a name only when there is one
            let usable = name.isEmpty ? list.filter { !$0.contains("{n}") } : list
            return DJLines.fill(Fresh.pick(usable.isEmpty ? list : usable, key), v)
        }
        let close = pick(DJLines.closers(dj.vibe), "close-\(dj.vibe.rawValue)")
        var parts: [String] = []

        if c.intro {
            var hello = Fresh.pick(DJLines.hello, "hello")
            if name.isEmpty {
                hello = hello.replacingOccurrences(of: " {n}", with: "").replacingOccurrences(of: "{n}, ", with: "")
                    .replacingOccurrences(of: "{n}! ", with: "").replacingOccurrences(of: "{n}", with: "")
            }
            parts.append(DJLines.fill(hello, v))
            if let stat { parts.append(stat) } else if Fresh.maybe(0.4) { parts.append(close) }
            return tidy(parts)
        }
        if length == .quick {
            parts.append(pick(DJLines.quick, "quick"))
            if let hype { parts.insert(hype.hasSuffix(".") || hype.hasSuffix("!") ? hype : hype + ".", at: 0) }
            else if let stat { parts.append(stat) }
            else if !dj.slang.bits.isEmpty, Fresh.maybe(0.4) { parts.append(Fresh.pick(dj.slang.bits, "slang")) }
            if stat == nil || hype != nil, Fresh.maybe(dj.vibe == .hype ? 0.5 : 0.25) { parts.append(close) }
            return tidy(parts)
        }
        if Fresh.maybe(0.35) { parts.append(pick(DJLines.reactions, "react")) }
        if c.prev != nil, c.prev?.artist != t.artist, Fresh.maybe(0.4) { parts.append(pick(DJLines.after, "after")) }
        if let hype { parts.append(hype.hasSuffix(".") || hype.hasSuffix("!") ? hype : hype + ".") }
        parts.append(pick(DJLines.song, "song"))
        // one or two extras, never the same kind twice in a row
        var extras: [String] = []
        if let stat { extras.append(stat) }
        if !dj.slang.bits.isEmpty { extras.append(Fresh.pick(dj.slang.bits, "slang")) }
        if dj.timeTalk { extras.append(pick(DJLines.timeOfDay[tod] ?? [], "tod-\(tod)")) }
        if !name.isEmpty, dj.useName { extras.append(pick(DJLines.callout, "callout")) }
        if dj.facts, !t.album.isEmpty, t.album != t.title { extras.append(pick(DJLines.album, "album")) }
        if dj.facts, t.year > 0, t.year < Calendar.current.component(.year, from: Date()) - 8 { extras.append(pick(DJLines.throwback, "throwback")) }
        if dj.mixTalk, smooth(c.plan), let plan = c.plan {
            if let fit = plan.keyFit, fit >= 0.99 { extras.append(Fresh.pick(DJLines.mixKey, "key")) }
            else if let x = plan.bpmA, let y = plan.bpmB, y > x * 1.06 { extras.append(Fresh.pick(DJLines.mixUp, "up")) }
            else if let x = plan.bpmA, let y = plan.bpmB, y < x * 0.94 { extras.append(Fresh.pick(DJLines.mixDown, "down")) }
        }
        let howMany = length == .long ? 2 : (Fresh.maybe(0.6) ? 1 : 0)
        var chosen: [String] = []
        if let stat { chosen.append(stat) }
        for e in extras.shuffled() where chosen.count < max(howMany, stat == nil ? 0 : 1) && !chosen.contains(e) { chosen.append(e) }
        parts += chosen
        // a sign-off only now and then (a real DJ doesn't end every line with a catchphrase); a stat brings its own
        if stat == nil || chosen.last != stat, Fresh.maybe(dj.vibe == .hype ? 0.6 : 0.3) { parts.append(close) }
        return tidy(parts)
    }

    /// joins the parts and starts each sentence with a capital
    private static func tidy(_ parts: [String]) -> String {
        var s = parts.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: " ")
        s = s.replacingOccurrences(of: "\\s+([,.!?])", with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: ",([.!?])", with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
        var out = "", up = true
        for ch in s {
            if up, ch.isLetter { out += ch.uppercased(); up = false } else { out.append(ch) }
            if ".!?".contains(ch) { up = true }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - turning words into a voice

enum VoiceMaker {
    private static let dir: URL = {
        let d = FileManager.caches.appendingPathComponent("Player/voice", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    /// a sound file of the line in the chosen voice (cached), or nil (then the iPhone voice reads it)
    static func audio(for line: String, engine: VoiceEngine, raw: Bool = false, voiceOverride: String? = nil) async -> URL? {
        guard let keyName = engine.keyName, let key = Keychain.get(keyName) else { return nil }
        let s = Settings.shared
        let dj = DJProfile.shared
        // names said the way they sound ("Juice WRLD" → "Juice World"), reactions only for v3, an ending that lands
        let keepTags = engine == .elevenLabs && s.elevenModel == .v3
        let text = raw ? VoiceText.finish(VoiceText.display(line)) : VoiceText.forVoice(line, keepTags: keepTags)
        let voice: String
        switch engine {
        case .elevenLabs: voice = voiceOverride ?? s.elevenVoiceId
        default: voice = s.cloudVoice
        }
        let extra = engine == .elevenLabs ? "|\(s.elevenModel.rawValue)|\(dj.stability)|\(dj.style)|\(dj.speed)" : ""
        let tag = SHA256.hash(data: Data("\(engine.rawValue)|\(voice)\(extra)|\(text)|trim4".utf8)).map { String(format: "%02x", $0) }.joined()
        let ext = engine == .openRouter ? "wav" : "mp3"
        let url = dir.appendingPathComponent("\(tag).\(ext)")
        let cleaned = dir.appendingPathComponent("\(tag).caf")
        if FileManager.default.fileExists(atPath: cleaned.path) { return cleaned }
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let data: Data?
        var exact = true
        var speechEnd: Double?
        switch engine {
        case .openAI: data = await openAI(text, voice: voice, key: key)
        case .elevenLabs:
            let r = await eleven(text, voice: voice, key: key)
            data = r?.data
            exact = r?.exact ?? true
            speechEnd = r?.end
        case .openRouter: data = await openRouter(text, voice: voice, key: key)
        case .system: data = nil
        }
        guard let data, data.count > 1000 else { return nil }
        // a stand-in voice isn't kept under your voice's name, so it's made again in the right one later
        let tmp = FileManager.default.temporaryDirectory
        let rawFile = tmp.appendingPathComponent("\(tag).\(ext)")
        try? data.write(to: rawFile, options: .atomic)
        // no gasp of breath chopped off at the end, and a soft finish
        let out = exact ? cleaned : tmp.appendingPathComponent("\(tag).caf")
        if let done = VoiceTrim.clean(rawFile, to: out, speechEnd: speechEnd) {
            try? FileManager.default.removeItem(at: rawFile)
            if exact { prune() }
            return done
        }
        guard exact else { return rawFile }
        try? FileManager.default.moveItem(at: rawFile, to: url)
        prune()
        return FileManager.default.fileExists(atPath: url.path) ? url : rawFile
    }

    private static let direction = """
    Voice: a warm, charismatic radio DJ talking to one friend. Relaxed and confident, a little smile in the voice. \
    Natural pacing with tiny pauses at commas, conversational, not announcer-y, not over the top.
    """

    private static func post(_ url: String, headers: [String: String], body: [String: Any], timeout: TimeInterval = 20) -> URLRequest {
        var r = URLRequest(url: URL(string: url)!, timeoutInterval: timeout)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return r
    }

    private static func ok(_ r: URLRequest) async -> Data? {
        guard let res = try? await URLSession.shared.data(for: r), (res.1 as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return res.0
    }

    static func openAI(_ text: String, voice: String, key: String) async -> Data? {
        await ok(post("https://api.openai.com/v1/audio/speech", headers: ["Authorization": "Bearer \(key)"],
                      body: ["model": "gpt-4o-mini-tts", "voice": voice, "input": text, "instructions": direction,
                             "response_format": "mp3"]))
    }

    /// DJ-ready ElevenLabs voices (their own premade ones, which every plan can use, the free one too)
    static let elevenPicks: [VoiceOption] = [
        ("nPczCjzI2devNBz1zQrb", "Brian · deep, late-night radio"), ("iP95p4xoKVk53GoZ742B", "Chris · easy-going, casual"),
        ("cjVigY5qzO86Huf0OWal", "Eric · smooth, warm"), ("TX3LPaxmHKxFdv7VOQHJ", "Liam · young, energetic"),
        ("bIHbv24MWmeRgasZH58o", "Will · friendly, chill"), ("CwhRBWXzGAHq8TQ4Fs17", "Roger · confident"),
        ("onwK4e9ZLuTAKqWW03F9", "Daniel · British broadcaster"), ("JBFqnCBsd6RMkjVDRZzb", "George · warm British"),
        ("IKne3meq5aSn9XLyUdCD", "Charlie · Aussie, laid-back"), ("cgSgspJ2msm6clMCkdW9", "Jessica · bright, playful"),
        ("EXAVITQu4vr4xnSDxMaL", "Sarah · soft, confident"), ("FGY2WhTYpPnrIDTdsKH5", "Laura · upbeat"),
        ("XrExE9yKIg1WjnnlVkGX", "Matilda · friendly, warm"), ("pFZP5JQG7iQjIQuC4Bku", "Lily · velvety British"),
        ("XB0fDUnXU5powFXDhCwa", "Charlotte · smoky"), ("SAz9YHcvj6GT2YYXdXww", "River · relaxed, calm"),
        ("21m00Tcm4TlvDq8ikWAM", "Rachel · classic"),
    ].map { VoiceOption(id: $0.0, name: $0.1) }

    static let defaultElevenVoice = "nPczCjzI2devNBz1zQrb"
    /// names of the voices on your account (filled in by Settings), for friendlier messages
    static var elevenNames: [String: String] = [:]
    /// "ElevenLabs · Brian": what read the last line
    static var lastVoiceLabel: String?

    static func voiceName(_ id: String) -> String {
        if let n = elevenNames[id] { return n }
        if let p = elevenPicks.first(where: { $0.id == id }) { return p.name.components(separatedBy: " · ").first ?? p.name }
        return "your voice"
    }

    /// A voice ID out of whatever was pasted: the ID itself, or a link to the voice on elevenlabs.io.
    static func voiceId(from pasted: String) -> String {
        let s = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.contains("/") || s.contains("=") || s.contains(" ") else { return s }
        if let c = URLComponents(string: s), let v = c.queryItems?.first(where: { $0.name.lowercased().contains("voice") })?.value, !v.isEmpty {
            return v
        }
        // voice IDs are 20 letters and digits: take the last one in the link
        let tokens = s.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        return tokens.last(where: { $0.count == 20 && $0.contains(where: \.isNumber) && $0.contains(where: \.isLetter) }) ?? s
    }

    private struct Reply {
        var data: Data?
        var status: Int
        var code: String
        var message: String
        /// where the last word ends, in seconds (from ElevenLabs' timing of each letter)
        var speechEnd: Double?
    }

    private static func send(_ r: URLRequest) async -> Reply {
        do {
            let (d, res) = try await URLSession.shared.data(for: r)
            let status = (res as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 { return Reply(data: d, status: 200, code: "", message: "") }
            var code = "", message = String(data: d.prefix(300), encoding: .utf8) ?? ""
            if let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                if let det = j["detail"] as? [String: Any] {
                    code = det["status"] as? String ?? det["code"] as? String ?? ""
                    message = det["message"] as? String ?? message
                } else if let det = j["detail"] as? String {
                    message = det
                } else if let m = j["message"] as? String {
                    message = m
                }
            }
            return Reply(data: nil, status: status, code: code, message: message)
        } catch {
            return Reply(data: nil, status: 0, code: "network", message: error.localizedDescription)
        }
    }

    /// The line in your ElevenLabs voice. If your plan can't use that voice (Voice Library voices need a paid plan
    /// to be used from apps) or that model, it falls back to what it can, and says why in Settings.
    /// `exact` is false when a stand-in voice read it.
    /// the audio and where its last letter ends, out of a /with-timestamps answer
    /// `realCount`: how many characters of what was sent are the real line (a throwaway word after it gets cut off)
    private static func timed(_ json: Data, realCount: Int) -> (Data, Double?)? {
        guard let j = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let b64 = j["audio_base64"] as? String, let audio = Data(base64Encoded: b64), audio.count > 1000 else { return nil }
        var end: Double?
        if let a = (j["alignment"] as? [String: Any]) ?? (j["normalized_alignment"] as? [String: Any]),
           let chars = a["characters"] as? [String], let ends = a["character_end_times_seconds"] as? [Double], chars.count == ends.count {
            // the last real letter, not a full stop or a [tag]'s bracket
            var inTag = false
            // only within the real line (the alignment follows the text that was sent, letter by letter)
            let upTo = chars.count >= realCount ? realCount : chars.count
            for i in (0..<upTo).reversed() {
                let c = chars[i]
                if c == "]" || c == ">" { inTag = true; continue }
                if c == "[" || c == "<" { inTag = false; continue }
                if !inTag, c.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) { end = ends[i]; break }
            }
        }
        return (audio, end)
    }

    static func eleven(_ text: String, voice: String, key: String) async -> (data: Data, exact: Bool, end: Double?)? {
        let chosen = voice.isEmpty ? defaultElevenVoice : voiceId(from: voice)
        let s = Settings.shared
        let model = s.elevenModel
        let dj = DJProfile.shared
        let stability = min(1, max(0, dj.stability)), style = min(1, max(0, dj.style)), speed = min(1.2, max(0.7, dj.speed))
        func ask(_ model: ElevenModel, _ id: String) async -> Reply {
            var vs: [String: Any] = ["similarity_boost": 0.8, "use_speaker_boost": true, "speed": speed]
            if model == .v3 {
                // v3 only takes three stability steps: creative, natural, robust
                vs["stability"] = stability < 0.35 ? 0.0 : stability < 0.6 ? 0.5 : 1.0
            } else {
                vs["stability"] = stability
                vs["style"] = style
            }
            // [reactions] are only for v3: any other model would read them out
            let said = model == .v3 ? text : VoiceText.finish(VoiceText.display(text))
            // a short pause after the last sentence tells the voice the line is over, so it comes down at the end
            // like a person does instead of staying up (v3 doesn't take pause marks)
            let spoken = model == .v3 ? said : said + " <break time=\"0.5s\" />"
            var body: [String: Any] = ["text": spoken, "model_id": model.rawValue, "voice_settings": vs]
            // With timings, a throwaway word follows the line: voices go strange on the very last words they're given
            // (staying up, a gasp of breath), so the real line is never last, and it's cut off right where it ends.
            var timedBody = body
            timedBody["text"] = model == .v3 ? said + " Okay." : said + " <break time=\"0.6s\" /> Okay."
            // keeps the accent English on the models that can be told (short lines can drift otherwise)
            if model == .flash || model == .turbo { body["language_code"] = "en" }
            let timeout: TimeInterval = model == .v3 ? 25 : 15
            // with the timing of every letter, so the end can be cut cleanly right after the last word
            let timedURL = "https://api.elevenlabs.io/v1/text-to-speech/\(id)/with-timestamps?output_format=mp3_44100_128"
            let plainURL = "https://api.elevenlabs.io/v1/text-to-speech/\(id)?output_format=mp3_44100_128"
            var r = await send(post(timedURL, headers: ["xi-api-key": key], body: timedBody, timeout: timeout))
            if r.status == 429 && r.code != "quota_exceeded" {
                // busy (the free plan allows few at once): one more go in a moment
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                r = await send(post(timedURL, headers: ["xi-api-key": key], body: timedBody, timeout: timeout))
            }
            if let d = r.data {
                // only usable if we know where the real line ends (or the throwaway word would be heard)
                if let t = timed(d, realCount: said.count), t.1 != nil {
                    r.data = t.0
                    r.speechEnd = t.1
                    return r
                }
                r = Reply(data: nil, status: 0, code: "", message: "")
            }
            // no timings for this one (or an odd answer): the plain way
            let lower = (r.code + " " + r.message).lowercased()
            if r.status == 401 || r.status == 429 || lower.contains("quota") || lower.contains("credits") { return r }
            r = await send(post(plainURL, headers: ["xi-api-key": key], body: body, timeout: timeout))
            if r.status == 429 && r.code != "quota_exceeded" {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                r = await send(post(plainURL, headers: ["xi-api-key": key], body: body, timeout: timeout))
            }
            return r
        }
        func done(_ r: Reply, _ id: String, _ m: ElevenModel, problem: String?) async -> (data: Data, exact: Bool, end: Double?) {
            lastVoiceLabel = "ElevenLabs · \(voiceName(id))"
            await MainActor.run { VoiceStatus.shared.report(problem) }
            return (r.data ?? Data(), id == chosen, r.speechEnd)
        }

        let first = await ask(model, chosen)
        if first.data != nil { return await done(first, chosen, model, problem: nil) }
        let lower = (first.code + " " + first.message).lowercased()

        // problems no other voice or model will fix
        if lower.contains("quota") || lower.contains("credits") {
            await MainActor.run { VoiceStatus.shared.report("You're out of ElevenLabs credits for this month. The iPhone voice is filling in.") }
            return nil
        }
        if first.status == 401 && !lower.contains("library") && !lower.contains("voice") {
            let msg = lower.contains("permission")
                ? "Your ElevenLabs key isn't allowed to make speech. On elevenlabs.io › API keys, give it Text to Speech access (and Voices read)."
                : "ElevenLabs didn't accept the key. Paste it again in Settings › DJ voice."
            await MainActor.run { VoiceStatus.shared.report(msg) }
            return nil
        }
        if first.status == 0 {
            await MainActor.run { VoiceStatus.shared.report("Couldn't reach ElevenLabs (\(first.message)).") }
            return nil
        }

        // the voice itself is the problem: a Voice Library voice on the free plan, or one that's gone
        let voiceProblem = first.status == 402 || first.status == 404 || lower.contains("library") || lower.contains("voice_not_found")
            || lower.contains("upgrade") || lower.contains("subscription") || lower.contains("free users")
        if !voiceProblem, model != .multilingual {
            let r = await ask(.multilingual, chosen)
            if r.data != nil {
                return await done(r, chosen, .multilingual, problem: "Your plan can't use \(model.title) with this voice, so Multilingual is reading instead.")
            }
        }
        if chosen != defaultElevenVoice {
            let name = voiceName(chosen)
            let why: String
            if first.status == 404 || lower.contains("not_found") || lower.contains("not found") {
                why = "ElevenLabs couldn't find \(name) (check the voice ID)."
            } else if first.status == 402 || lower.contains("library") || lower.contains("free users") || lower.contains("upgrade") || lower.contains("subscription") {
                why = "\(name) is a Voice Library voice, and on the free plan ElevenLabs only lets apps use its own voices (the list above)."
            } else {
                why = "ElevenLabs wouldn't use \(name): \(first.message)"
            }
            let r = await ask(model, defaultElevenVoice)
            if r.data != nil { return await done(r, defaultElevenVoice, model, problem: why + " Brian is filling in.") }
            let r2 = model == .multilingual ? r : await ask(.multilingual, defaultElevenVoice)
            if r2.data != nil { return await done(r2, defaultElevenVoice, .multilingual, problem: why + " Brian is filling in.") }
            await MainActor.run { VoiceStatus.shared.report(why) }
            return nil
        }
        let detail = first.message.isEmpty ? "error \(first.status)" : first.message
        await MainActor.run { VoiceStatus.shared.report("ElevenLabs said: \(detail)") }
        return nil
    }

    /// characters left this month on your ElevenLabs plan (needs a key allowed to read your account)
    static func elevenCredits() async -> (used: Int, limit: Int)? {
        guard let key = Keychain.get("elevenlabs") else { return nil }
        var r = URLRequest(url: URL(string: "https://api.elevenlabs.io/v1/user/subscription")!, timeoutInterval: 15)
        r.setValue(key, forHTTPHeaderField: "xi-api-key")
        guard let d = await ok(r), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let used = j["character_count"] as? Int, let limit = j["character_limit"] as? Int else { return nil }
        return (used, limit)
    }

    /// ElevenLabs voices on your account (id, name)
    static func elevenVoices() async -> [VoiceOption] {
        guard let key = Keychain.get("elevenlabs") else { return [] }
        var r = URLRequest(url: URL(string: "https://api.elevenlabs.io/v1/voices")!, timeoutInterval: 15)
        r.setValue(key, forHTTPHeaderField: "xi-api-key")
        guard let d = await ok(r), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [] }
        let list: [VoiceOption] = (j["voices"] as? [[String: Any]] ?? []).compactMap { v in
            guard let id = v["voice_id"] as? String, let name = v["name"] as? String else { return nil }
            let cat = v["category"] as? String ?? ""
            // anything that isn't ElevenLabs' own (premade) voice needs a paid plan to be used from apps
            return VoiceOption(id: id, name: cat == "premade" || cat.isEmpty ? name : "\(name) · \(cat)")
        }
        for v in list { elevenNames[v.id] = v.name.components(separatedBy: " · ").first ?? v.name }
        return list
    }

    /// OpenRouter's audio models answer with speech (streamed 16-bit PCM, 24 kHz). Experimental:
    /// if nothing comes back the iPhone voice reads the line instead.
    static func openRouter(_ text: String, voice: String, key: String) async -> Data? {
        var r = post("https://openrouter.ai/api/v1/chat/completions",
                     headers: ["Authorization": "Bearer \(key)", "HTTP-Referer": DJWriter.referer, "X-Title": "Player"],
                     body: ["model": "openai/gpt-4o-audio-preview",
                            "modalities": ["text", "audio"],
                            "audio": ["voice": voice, "format": "pcm16"],
                            "stream": true,
                            "messages": [["role": "system", "content": direction + " Read the user's text aloud exactly as written. Say nothing else."],
                                         ["role": "user", "content": text]]],
                     timeout: 30)
        r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        guard let res = try? await URLSession.shared.bytes(for: r),
              (res.1 as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let bytes = res.0
        var pcm = Data()
        do {
            for try await line in bytes.lines {
                guard line.hasPrefix("data:") else { continue }
                let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" { break }
                guard let j = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
                      let delta = (j["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any],
                      let a = delta["audio"] as? [String: Any], let b64 = a["data"] as? String,
                      let chunk = Data(base64Encoded: b64) else { continue }
                pcm.append(chunk)
            }
        } catch { return nil }
        guard pcm.count > 4800 else { return nil }
        return wav(pcm, rate: 24000)
    }

    private static func wav(_ pcm: Data, rate: UInt32) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + pcm.count)); d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(UInt32(pcm.count)); d.append(pcm)
        return d
    }

    /// keep the voice cache small (newest 300 lines)
    private static func prune() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]),
              files.count > 300 else { return }
        let sorted = files.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        for f in sorted.dropFirst(300) { try? fm.removeItem(at: f) }
    }
}
