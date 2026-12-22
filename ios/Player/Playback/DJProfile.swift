import Foundation

/// The DJ's personality: how it talks, what it talks about
enum DJVibe: String, CaseIterable, Identifiable {
    case friend, hype, chill, funny, smooth, radio
    var id: String { rawValue }
    var title: String {
        switch self {
        case .friend: return "Your friend"
        case .hype: return "Hype man"
        case .chill: return "Chill"
        case .funny: return "Funny"
        case .smooth: return "Smooth late night"
        case .radio: return "Classic radio"
        }
    }
    var blurb: String {
        switch self {
        case .friend: return "Talks like a friend on aux: easy, real, a little excited about the next one."
        case .hype: return "Big energy. Gets you hyped for every song."
        case .chill: return "Relaxed and low-key. Says a little, lets the music talk."
        case .funny: return "Jokes around, a little playful roasting."
        case .smooth: return "Warm, slow and smooth, like a late-night show."
        case .radio: return "A polished radio host, like the ones on the big stations."
        }
    }
    /// how the AI should act
    var prompt: String {
        switch self {
        case .friend: return "You're like the listener's friend who's on aux: easy-going, genuine, a little excited about what's next. Talk the way friends talk, not like an announcer."
        case .hype: return "You're a hype man: big energy, excited, you get the listener pumped for every song. Short punchy sentences, exclamation marks are fine."
        case .chill: return "You're chill and low-key: relaxed, warm, few words, you let the music do the talking."
        case .funny: return "You're funny: playful, quick jokes, a little light teasing of the listener, never mean."
        case .smooth: return "You're a smooth late-night host: warm, unhurried, a little intimate, like you're talking to one person at 1 a.m."
        case .radio: return "You're a polished, confident radio host from a big station, upbeat and slick but still natural."
        }
    }
    /// what an ElevenLabs voice does with it: stability, style, speed
    var knobs: (Double, Double, Double) {
        switch self {
        // a lot of "acting" makes ElevenLabs rush and wobble at the ends of lines: kept moderate
        case .friend: return (0.5, 0.2, 0.98)
        case .hype: return (0.35, 0.45, 1.04)
        case .chill: return (0.55, 0.12, 0.95)
        case .funny: return (0.42, 0.35, 1.0)
        case .smooth: return (0.6, 0.15, 0.93)
        case .radio: return (0.5, 0.25, 1.0)
        }
    }
}

enum DJSlang: String, CaseIterable, Identifiable {
    case none, some, lots
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return "None"
        case .some: return "A little"
        case .lots: return "Lots"
        }
    }
    var prompt: String {
        switch self {
        case .none: return "Talk normally, no slang."
        case .some: return "Use a little casual slang where it fits naturally (like: this one slaps, goes hard, lit, fire)."
        case .lots: return "Talk with lots of current slang and energy (lit, goes hard, fire, slaps, no cap, a vibe, bussin), but stay easy to understand."
        }
    }
    /// little hype bits for the hand-written lines
    var bits: [String] {
        switch self {
        case .none: return []
        case .some: return ["This one slaps.", "This one goes hard.", "Certified banger.", "Such a vibe.", "Turn it up for this one."]
        case .lots: return ["This one goes crazy, no cap.", "Straight fire.", "This one's lit.", "Bro, this one slaps.", "Certified banger, turn it up.", "This one's bussin, for real."]
        }
    }
}

enum DJLength: String, CaseIterable, Identifiable {
    case auto, quick, normal, long
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return "Auto"
        case .quick: return "Quick"
        case .normal: return "Normal"
        case .long: return "Long"
        }
    }
}

/// Everything about how the DJ talks, kept on this iPhone.
final class DJProfile: ObservableObject {
    static let shared = DJProfile()
    private let d = UserDefaults.standard

    /// what the DJ calls itself ("" = it doesn't say a name)
    @Published var djName: String { didSet { d.set(djName, forKey: "dj.name") } }
    /// what the DJ calls you ("" = your profile's first name)
    @Published var nickname: String { didSet { d.set(nickname, forKey: "dj.nickname") } }
    @Published var vibe: DJVibe { didSet { d.set(vibe.rawValue, forKey: "dj.vibe") } }
    @Published var slang: DJSlang { didSet { d.set(slang.rawValue, forKey: "dj.slang") } }
    @Published var length: DJLength { didSet { d.set(length.rawValue, forKey: "dj.length") } }
    /// your own lines the DJ works in now and then ("This next one is pretty lit")
    @Published var hypePhrases: [String] { didSet { d.set(hypePhrases, forKey: "dj.hype") } }
    /// how often one of them comes up, 0…1
    @Published var hypeChance: Double { didSet { d.set(hypeChance, forKey: "dj.hypeChance") } }
    @Published var facts: Bool { didSet { d.set(facts, forKey: "dj.facts") } }
    @Published var mixTalk: Bool { didSet { d.set(mixTalk, forKey: "dj.mixTalk") } }
    @Published var timeTalk: Bool { didSet { d.set(timeTalk, forKey: "dj.timeTalk") } }
    @Published var useName: Bool { didSet { d.set(useName, forKey: "dj.useName") } }
    @Published var clean: Bool { didSet { d.set(clean, forKey: "dj.clean") } }
    /// anything else, in your own words ("call me bro", "roast my music taste")
    @Published var extra: String { didSet { d.set(extra, forKey: "dj.extra") } }
    /// mention your listening stats now and then
    @Published var stats: Bool { didSet { d.set(stats, forKey: "dj.stats") } }
    @Published var statsChance: Double { didSet { d.set(statsChance, forKey: "dj.statsChance") } }
    /// ElevenLabs v3: laughs, excitement and other reactions in the voice
    @Published var reactions: Bool { didSet { d.set(reactions, forKey: "dj.reactions") } }

    // the voice itself (ElevenLabs)
    /// low = more emotion and range, high = steadier and flatter
    @Published var stability: Double { didSet { d.set(stability, forKey: "dj.stability") } }
    /// how strongly the voice acts it out
    @Published var style: Double { didSet { d.set(style, forKey: "dj.style") } }
    @Published var speed: Double { didSet { d.set(speed, forKey: "dj.speed") } }

    private init() {
        d.register(defaults: [
            "dj.vibe": DJVibe.friend.rawValue, "dj.slang": DJSlang.some.rawValue, "dj.length": DJLength.auto.rawValue,
            "dj.hype": ["This next one is pretty lit", "Turn this one up"], "dj.hypeChance": 0.35,
            "dj.facts": true, "dj.mixTalk": true, "dj.timeTalk": true, "dj.useName": true, "dj.clean": true,
            "dj.reactions": false, "dj.stats": true, "dj.statsChance": 0.3, "dj.stability": 0.5, "dj.style": 0.2, "dj.speed": 0.98,
        ])
        djName = d.string(forKey: "dj.name") ?? ""
        nickname = d.string(forKey: "dj.nickname") ?? ""
        vibe = DJVibe(rawValue: d.string(forKey: "dj.vibe") ?? "") ?? .friend
        slang = DJSlang(rawValue: d.string(forKey: "dj.slang") ?? "") ?? .some
        length = DJLength(rawValue: d.string(forKey: "dj.length") ?? "") ?? .auto
        hypePhrases = d.stringArray(forKey: "dj.hype") ?? []
        hypeChance = d.double(forKey: "dj.hypeChance")
        facts = d.bool(forKey: "dj.facts")
        mixTalk = d.bool(forKey: "dj.mixTalk")
        timeTalk = d.bool(forKey: "dj.timeTalk")
        useName = d.bool(forKey: "dj.useName")
        clean = d.bool(forKey: "dj.clean")
        extra = d.string(forKey: "dj.extra") ?? ""
        reactions = d.bool(forKey: "dj.reactions")
        stats = d.bool(forKey: "dj.stats")
        statsChance = d.double(forKey: "dj.statsChance")
        stability = d.double(forKey: "dj.stability")
        style = d.double(forKey: "dj.style")
        speed = d.double(forKey: "dj.speed")
        // the first settings were too acted-out (they made lines rush and wobble at the end): move anyone still on them
        if !d.bool(forKey: "dj.tuned2") {
            d.set(true, forKey: "dj.tuned2")
            if abs(style - 0.45) < 0.01 || style > 0.6 {
                (stability, style, speed) = vibe.knobs
                // (didSet doesn't run inside init)
                d.set(stability, forKey: "dj.stability"); d.set(style, forKey: "dj.style"); d.set(speed, forKey: "dj.speed")
            }
        }
    }

    /// one tap: the settings that sound most like a real DJ
    /// already on the real DJ sound?
    func isRealDJ(_ settings: Settings) -> Bool {
        let voiceOK = settings.voiceEngine != .elevenLabs
            || (settings.elevenModel == .multilingual && !reactions
                && abs(stability - 0.5) < 0.02 && abs(style - 0.2) < 0.02 && abs(speed - 0.98) < 0.02)
        return voiceOK && vibe != .hype && vibe != .funny && length == .auto
    }

    func realDJ(_ settings: Settings) {
        settings.elevenModel = .multilingual
        reactions = false
        if vibe == .hype || vibe == .funny { vibe = .friend }
        (stability, style, speed) = (0.5, 0.2, 0.98)
        length = .auto
    }

    /// pick a vibe and set the voice to match it
    func apply(_ v: DJVibe) {
        vibe = v
        (stability, style, speed) = v.knobs
    }

    /// what the DJ calls you, if anything
    func name(listener: String?) -> String? {
        guard useName else { return nil }
        let n = nickname.trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? listener : n
    }

    /// one of your phrases, this time? (nil most of the time)
    func maybeHype() -> String? {
        let list = hypePhrases.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !list.isEmpty, Double.random(in: 0..<1) < hypeChance else { return nil }
        return list.randomElement()
    }
}

/// Getting a line ready for a voice: names said right, reactions only where the voice can do them,
/// and an ending that lands (a line that stops on a name or a dash makes voices go up, like there's more coming).
enum VoiceText {
    static let tagPattern = "\\[[^\\]]{1,30}\\]"

    /// what's shown on screen: no [reaction] tags
    static func display(_ s: String) -> String {
        tidy(s.replacingOccurrences(of: tagPattern, with: "", options: .regularExpression))
    }

    /// what the voice is given
    static func forVoice(_ line: String, keepTags: Bool, fixNames: Bool = true) -> String {
        var s = keepTags ? line : line.replacingOccurrences(of: tagPattern, with: "", options: .regularExpression)
        s = softenTitles(s)
        if fixNames { s = Pronounce.spoken(s) }
        return finish(s)
    }

    // MARK: song titles said like normal words

    private static let lock = NSLock()
    nonisolated(unsafe) private static var titles: [String] = []

    /// a song title the DJ is about to say ("Out Your Way")
    static func remember(_ title: String) {
        let t = title.trimmingCharacters(in: .whitespaces)
        guard t.split(separator: " ").count >= 2 else { return }
        lock.lock(); defer { lock.unlock() }
        titles.removeAll { $0 == t }
        titles.append(t)
        if titles.count > 30 { titles.removeFirst(titles.count - 30) }
    }

    /// "Here's Migos with Out Your Way" → "…with Out your way": a Title In Capitals gets read as one big name with
    /// every word stressed, and at the end of a line the voice stays up. In normal sentence case it says it the way a
    /// person does, and comes down at the end. (Only the text sent to the voice; the screen shows the real title.)
    static func softenTitles(_ text: String) -> String {
        lock.lock(); let list = titles.sorted { $0.count > $1.count }; lock.unlock()
        var s = text
        for title in list {
            let words = title.split(separator: " ").map(String.init)
            // only Title Case ones: leave ALL CAPS, lowercase and stylized ones to the name fixes
            guard words.filter({ $0.first?.isUppercase == true }).count >= 2, title != title.uppercased() else { continue }
            let softened = words.enumerated().map { i, w -> String in
                if i == 0 || w == "I" || w.hasPrefix("I'") { return w }
                // keep names and stylized words (McCartney, DJ, iPhone): only plain capitalized words go lower
                let rest = w.dropFirst()
                return rest == rest.lowercased() ? w.lowercased() : w
            }.joined(separator: " ")
            guard softened != title, let re = try? NSRegularExpression(pattern: NSRegularExpression.escapedPattern(for: title)) else { continue }
            s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: NSRegularExpression.escapedTemplate(for: softened))
        }
        return s
    }

    private static func tidy(_ s: String) -> String {
        s.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// dashes become commas (a breath, not a cliffhanger) and the line ends on a full stop
    static func finish(_ line: String) -> String {
        var s = line
        s = s.replacingOccurrences(of: "\\s*[—–]\\s*", with: ", ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\s+-\\s+", with: ", ", options: .regularExpression)
        s = s.replacingOccurrences(of: ",\\s*([.!?])", with: "$1", options: .regularExpression)
        s = tidy(s)
        // drop whatever trails off at the end
        while let last = s.last, ",;:-…".contains(last) || last == "." && s.hasSuffix("..") {
            s.removeLast()
            s = s.trimmingCharacters(in: .whitespaces)
        }
        // a [tag] at the very end doesn't count as an ending
        var tail = ""
        if let r = s.range(of: "\\s*" + tagPattern + "$", options: .regularExpression) {
            tail = String(s[r])
            s.removeSubrange(r)
        }
        if let last = s.last, !".!?".contains(last) { s += "." }
        return s + tail
    }
}
