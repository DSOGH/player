import SwiftUI

enum TransitionMode: String, CaseIterable, Identifiable {
    case dj, crossfade, gapless
    var id: String { rawValue }
    var title: String {
        switch self {
        case .dj: return "DJ Mix"
        case .crossfade: return "Crossfade"
        case .gapless: return "Gapless"
        }
    }
    var icon: String {
        switch self {
        case .dj: return "dial.medium.fill"
        case .crossfade: return "arrow.left.arrow.right"
        case .gapless: return "arrow.right.to.line"
        }
    }
    var next: TransitionMode {
        let all = TransitionMode.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}

enum DJStyle: String, CaseIterable, Identifiable {
    case auto, smooth, club, hype
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return "Auto"
        case .smooth: return "Smooth"
        case .club: return "Club"
        case .hype: return "Hype"
        }
    }
    var blurb: String {
        switch self {
        case .auto: return "Long beat-matched blends, picks the right move for each pair of songs."
        case .smooth: return "Extra-long blends that let songs play out. Radio-friendly."
        case .club: return "Leaves earlier, lands on the chorus. Echo-outs now and then."
        case .hype: return "Short and punchy: drops, cuts, washouts and vinyl brakes."
        }
    }
}

enum VoiceMode: String, CaseIterable, Identifiable {
    case off, short, chatty
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: return "Off (transitions only)"
        case .short: return "Now and then"
        case .chatty: return "Chatty"
        }
    }
}

enum RepeatMode: String { case off, all, one }

/// how the full-screen player looks
enum PlayerStyle: String, CaseIterable, Identifiable {
    case modern, classic
    var id: String { rawValue }
    var title: String { self == .modern ? "New" : "Classic (website)" }
}

/// the app's highlight color
enum AccentChoice: String, CaseIterable, Identifiable {
    case red, pink, purple, blue, teal, green, orange, gold
    /// a slow rainbow, like RGB lighting
    case rgb
    /// follows the artwork of the song that's playing
    case album
    var id: String { rawValue }
    var title: String {
        switch self {
        case .rgb: return "RGB"
        case .album: return "Album"
        default: return rawValue.capitalized
        }
    }
    /// the color's red / green / blue (nil for the ones that move)
    var fixed: (r: Double, g: Double, b: Double)? {
        switch self {
        case .red: return (250 / 255, 45 / 255, 72 / 255)
        case .pink: return (255 / 255, 64 / 255, 150 / 255)
        case .purple: return (150 / 255, 90 / 255, 255 / 255)
        case .blue: return (40 / 255, 140 / 255, 255 / 255)
        case .teal: return (20 / 255, 200 / 255, 190 / 255)
        case .green: return (31 / 255, 191 / 255, 95 / 255)
        case .orange: return (255 / 255, 140 / 255, 30 / 255)
        case .gold: return (235 / 255, 190 / 255, 60 / 255)
        case .rgb, .album: return nil
        }
    }
    var color: Color { fixed.map { Color(red: $0.r, green: $0.g, blue: $0.b) } ?? AccentStore.color }
    var moves: Bool { fixed == nil }
    static var current: AccentChoice { AccentChoice(rawValue: UserDefaults.standard.string(forKey: "accent") ?? "") ?? .red }
}

/// When songs fetched for playing (not downloads) are deleted from the phone
enum SongCleanup: String, CaseIterable, Identifiable {
    case eachSong, everyTwo, keepRecent
    var id: String { rawValue }
    var title: String {
        switch self {
        case .eachSong: return "Right after each song"
        case .everyTwo: return "Every 2 songs"
        case .keepRecent: return "Keep recent ones"
        }
    }
    /// clean up after this many songs (0: only when over the size limit)
    var every: Int {
        switch self {
        case .eachSong: return 1
        case .everyTwo: return 2
        case .keepRecent: return 0
        }
    }
}

/// ElevenLabs: which of their speech models reads the DJ's lines
enum ElevenModel: String, CaseIterable, Identifiable {
    case multilingual = "eleven_multilingual_v2", flash = "eleven_flash_v2_5", turbo = "eleven_turbo_v2_5", v3 = "eleven_v3"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .multilingual: return "Multilingual v2 · most natural"
        case .flash: return "Flash v2.5 · half the credits"
        case .turbo: return "Turbo v2.5 · fast, half the credits"
        case .v3: return "v3 · most expressive"
        }
    }
}

/// ElevenLabs: how the DJ delivers a line
enum VoiceDelivery: String, CaseIterable, Identifiable {
    case chill, radio, hype, late
    var id: String { rawValue }
    var title: String {
        switch self {
        case .chill: return "Laid back"
        case .radio: return "Radio host"
        case .hype: return "Hype"
        case .late: return "Late night"
        }
    }
    /// stability, style, speed
    var knobs: (Double, Double, Double) {
        switch self {
        case .chill: return (0.55, 0.2, 0.97)
        case .radio: return (0.38, 0.45, 1.03)
        case .hype: return (0.25, 0.75, 1.1)
        case .late: return (0.6, 0.3, 0.9)
        }
    }
}

struct EQPreset: Identifiable, Hashable {
    let name: String
    let gains: [Float]
    var id: String { name }
    static let bands: [Float] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let all: [EQPreset] = [
        EQPreset(name: "Flat", gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        EQPreset(name: "Bass Boost", gains: [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]),
        EQPreset(name: "Club", gains: [5, 4, 2, 0, -1, -1, 0, 2, 3, 3]),
        EQPreset(name: "Vocal", gains: [-2, -2, -1, 1, 3, 4, 3, 1, 0, -1]),
        EQPreset(name: "Treble Boost", gains: [0, 0, 0, 0, 0, 1, 2, 4, 5, 6]),
        EQPreset(name: "Loudness", gains: [5, 4, 2, 0, -1, 0, 0, 2, 4, 4]),
        EQPreset(name: "Late Night", gains: [-3, -2, -1, 0, 1, 1, 1, 0, -2, -3]),
    ]
}

/// Every setting, saved in UserDefaults.
final class Settings: ObservableObject {
    static let shared = Settings()
    private let d = UserDefaults.standard

    @Published var transition: TransitionMode { didSet { d.set(transition.rawValue, forKey: "transition"); changed() } }
    @Published var djStyle: DJStyle { didSet { d.set(djStyle.rawValue, forKey: "djStyle"); changed() } }
    @Published var crossfadeSeconds: Double { didSet { d.set(crossfadeSeconds, forKey: "crossfadeSeconds"); changed() } }
    @Published var beatMatch: Bool { didSet { d.set(beatMatch, forKey: "beatMatch"); changed() } }
    @Published var maxTempoChange: Double { didSet { d.set(maxTempoChange, forKey: "maxTempoChange"); changed() } }
    /// play the transitions you made for particular pairs of songs
    @Published var customTransitions: Bool { didSet { d.set(customTransitions, forKey: "customTransitions"); changed() } }
    @Published var skipSilence: Bool { didSet { d.set(skipSilence, forKey: "skipSilence"); changed() } }
    @Published var gaplessAlbums: Bool { didSet { d.set(gaplessAlbums, forKey: "gaplessAlbums"); changed() } }
    @Published var voice: VoiceMode { didSet { d.set(voice.rawValue, forKey: "voice") } }
    @Published var voiceDuck: Double { didSet { d.set(voiceDuck, forKey: "voiceDuck") } }
    @Published var leveling: Bool { didSet { d.set(leveling, forKey: "leveling"); onSound?() } }
    @Published var eqOn: Bool { didSet { d.set(eqOn, forKey: "eqOn"); onSound?() } }
    @Published var eqGains: [Float] { didSet { d.set(eqGains.map { Double($0) }, forKey: "eqGains"); onSound?() } }
    @Published var autoplay: Bool { didSet { d.set(autoplay, forKey: "autoplay") } }
    @Published var reportPlays: Bool { didSet { d.set(reportPlays, forKey: "reportPlays") } }
    @Published var cacheLimitGB: Double { didSet { d.set(cacheLimitGB, forKey: "cacheLimitGB") } }
    @Published var songCleanup: SongCleanup { didSet { d.set(songCleanup.rawValue, forKey: "songCleanup") } }
    /// delete played songs when the app is closed (or put away while nothing's playing)
    @Published var cleanOnClose: Bool { didSet { d.set(cleanOnClose, forKey: "cleanOnClose") } }
    /// alerts while Player is closed come from the ntfy app (so Player doesn't buzz a second time in the background)
    @Published var ntfyAlerts: Bool { didSet { d.set(ntfyAlerts, forKey: "ntfyAlerts") } }
    @Published var beatPulse: Bool { didSet { d.set(beatPulse, forKey: "beatPulse") } }
    /// time-stretch instead of turntable-style speed when beat-matching (keeps the key, costs some quality)
    @Published var keyLock: Bool { didSet { d.set(keyLock, forKey: "keyLock"); onSound?() } }
    /// foldables / big screens: library and player side by side
    @Published var splitLayout: Bool { didSet { d.set(splitLayout, forKey: "splitLayout") } }
    @Published var splitSwap: Bool { didSet { d.set(splitSwap, forKey: "splitSwap") } }
    @Published var splitGap: Double { didSet { d.set(splitGap, forKey: "splitGap") } }
    @Published var carModeAuto: Bool { didSet { d.set(carModeAuto, forKey: "carModeAuto") } }
    @Published var shareNowPlaying: Bool { didSet { d.set(shareNowPlaying, forKey: "shareNowPlaying") } }
    @Published var rememberSearches: Bool { didSet { d.set(rememberSearches, forKey: "rememberSearches") } }
    @Published var widgetLook: String { didSet { d.set(widgetLook, forKey: "widgetLook"); Task { @MainActor in WidgetBridge.shared.schedule(force: true) } } }
    @Published var widgetButtons: Bool { didSet { d.set(widgetButtons, forKey: "widgetButtons"); Task { @MainActor in WidgetBridge.shared.schedule(force: true) } } }
    @Published var widgetNext: Bool { didSet { d.set(widgetNext, forKey: "widgetNext"); Task { @MainActor in WidgetBridge.shared.schedule(force: true) } } }
    /// widget buttons work without opening Player (only if iOS runs the widget's button code, which it doesn't for every sideloaded install)
    /// after a widget button or a Siri shortcut opens Player and does its thing, go straight back to the Home Screen
    @Published var returnAfterLinks: Bool { didSet { d.set(returnAfterLinks, forKey: "returnAfterLinks") } }
    /// the DJ voice says what a Siri request found ("Here's Lucid Dreams by Juice WRLD")
    @Published var announceRequests: Bool { didSet { d.set(announceRequests, forKey: "announceRequests") } }
    @Published var widgetKeepAwake: Bool { didSet { d.set(widgetKeepAwake, forKey: "widgetInPlace"); Task { @MainActor in WidgetBridge.shared.schedule(force: true) } } }
    @Published var widgetQuick: [String] { didSet { d.set(widgetQuick, forKey: "widgetQuick"); Task { @MainActor in WidgetBridge.shared.schedule(force: true) } } }
    @Published var friendRelay: String { didSet { d.set(friendRelay, forKey: "friendRelay") } }
    @Published var cloudSync: Bool { didSet { d.set(cloudSync, forKey: "cloudSync") } }
    /// the DJ's voice: the iPhone's own, or a realistic one from a service you have a key for
    @Published var voiceEngine: VoiceEngine { didSet { d.set(voiceEngine.rawValue, forKey: "voiceEngine") } }
    /// an AI (OpenRouter) writes what the DJ says
    @Published var aiWriter: Bool { didSet { d.set(aiWriter, forKey: "aiWriter") } }
    @Published var writerModel: String { didSet { d.set(writerModel, forKey: "writerModel") } }
    @Published var systemVoiceId: String? { didSet { d.set(systemVoiceId, forKey: "systemVoiceId") } }
    @Published var cloudVoice: String { didSet { d.set(cloudVoice, forKey: "cloudVoice") } }
    @Published var elevenVoiceId: String { didSet { d.set(elevenVoiceId, forKey: "elevenVoiceId") } }
    @Published var elevenModel: ElevenModel { didSet { d.set(elevenModel.rawValue, forKey: "elevenModel") } }
    @Published var voiceDelivery: VoiceDelivery { didSet { d.set(voiceDelivery.rawValue, forKey: "voiceDelivery") } }

    // looks
    @Published var playerStyle: PlayerStyle { didSet { d.set(playerStyle.rawValue, forKey: "playerStyle") } }
    @Published var accent: AccentChoice { didSet { d.set(accent.rawValue, forKey: "accent") } }
    @Published var animatedBackground: Bool { didSet { d.set(animatedBackground, forKey: "animatedBackground") } }
    @Published var shrinkArtOnPause: Bool { didSet { d.set(shrinkArtOnPause, forKey: "shrinkArtOnPause") } }
    @Published var showNextMix: Bool { didSet { d.set(showNextMix, forKey: "showNextMix") } }
    @Published var showFormatBadge: Bool { didSet { d.set(showFormatBadge, forKey: "showFormatBadge") } }
    @Published var showBpm: Bool { didSet { d.set(showBpm, forKey: "showBpm") } }
    @Published var haptics: Bool { didSet { d.set(haptics, forKey: "haptics") } }
    @Published var miniPrev: Bool { didSet { d.set(miniPrev, forKey: "miniPrev") } }

    // the DJ
    /// seconds of the current song "Mix now" keeps before it starts mixing
    @Published var mixNowLead: Double { didSet { d.set(mixNowLead, forKey: "mixNowLead") } }
    /// radio and autoplay stay close to the genre of what's playing
    @Published var genreLock: Bool { didSet { d.set(genreLock, forKey: "genreLock") } }
    /// songs you skip early stay away for the rest of the session
    @Published var learnSkips: Bool { didSet { d.set(learnSkips, forKey: "learnSkips") } }

    // notifications
    @Published var notifyMessages: Bool { didSet { d.set(notifyMessages, forKey: "notifyMessages") } }
    @Published var notifyFriends: Bool { didSet { d.set(notifyFriends, forKey: "notifyFriends") } }
    @Published var notifyPreview: Bool { didSet { d.set(notifyPreview, forKey: "notifyPreview") } }

    /// called when anything that affects the next mix changes (the player re-plans)
    var onMixSettings: (() -> Void)?
    /// called when leveling / EQ change
    var onSound: (() -> Void)?

    private func changed() { onMixSettings?() }

    private init() {
        d.register(defaults: [
            "transition": "dj", "djStyle": "auto", "crossfadeSeconds": 6.0, "beatMatch": true,
            "maxTempoChange": 6.0, "customTransitions": true, "skipSilence": true, "gaplessAlbums": true, "voice": "off",
            "voiceDuck": 0.3, "leveling": true, "eqOn": false, "autoplay": true, "reportPlays": true,
            "cacheLimitGB": 2.0, "songCleanup": "everyTwo", "cleanOnClose": true, "ntfyAlerts": false, "beatPulse": true, "keyLock": false, "splitLayout": true, "splitSwap": false,
            "splitGap": 0.0, "carModeAuto": true, "shareNowPlaying": false, "rememberSearches": true, "widgetLook": "artwork", "widgetButtons": true, "widgetNext": true, "widgetInPlace": false, "returnAfterLinks": true, "announceRequests": true, "widgetQuick": ["dj", "liked", "playlist:", "shuffle"], "friendRelay": "https://ntfy.sh",
            "cloudSync": true, "voiceEngine": "system", "aiWriter": true, "writerModel": "openai/gpt-4o-mini",
            "cloudVoice": "ash", "elevenVoiceId": "21m00Tcm4TlvDq8ikWAM",
            "elevenModel": "eleven_multilingual_v2", "voiceDelivery": "radio",
            "playerStyle": "modern", "accent": "red", "animatedBackground": true, "shrinkArtOnPause": true,
            "showNextMix": true, "showFormatBadge": true, "showBpm": false, "haptics": true, "miniPrev": false,
            "mixNowLead": 6.0, "genreLock": true, "learnSkips": true,
            "notifyMessages": true, "notifyFriends": false, "notifyPreview": true,
        ])
        transition = TransitionMode(rawValue: d.string(forKey: "transition") ?? "") ?? .dj
        djStyle = DJStyle(rawValue: d.string(forKey: "djStyle") ?? "") ?? .auto
        crossfadeSeconds = d.double(forKey: "crossfadeSeconds")
        beatMatch = d.bool(forKey: "beatMatch")
        maxTempoChange = d.double(forKey: "maxTempoChange")
        customTransitions = d.bool(forKey: "customTransitions")
        skipSilence = d.bool(forKey: "skipSilence")
        gaplessAlbums = d.bool(forKey: "gaplessAlbums")
        voice = VoiceMode(rawValue: d.string(forKey: "voice") ?? "") ?? .off
        voiceDuck = d.double(forKey: "voiceDuck")
        leveling = d.bool(forKey: "leveling")
        eqOn = d.bool(forKey: "eqOn")
        let g = (d.array(forKey: "eqGains") as? [Double])?.map { Float($0) } ?? []
        eqGains = g.count == 10 ? g : Array(repeating: 0, count: 10)
        autoplay = d.bool(forKey: "autoplay")
        reportPlays = d.bool(forKey: "reportPlays")
        cacheLimitGB = d.double(forKey: "cacheLimitGB")
        songCleanup = SongCleanup(rawValue: d.string(forKey: "songCleanup") ?? "") ?? .everyTwo
        cleanOnClose = d.bool(forKey: "cleanOnClose")
        ntfyAlerts = d.bool(forKey: "ntfyAlerts")
        beatPulse = d.bool(forKey: "beatPulse")
        keyLock = d.bool(forKey: "keyLock")
        splitLayout = d.bool(forKey: "splitLayout")
        splitSwap = d.bool(forKey: "splitSwap")
        splitGap = d.double(forKey: "splitGap")
        carModeAuto = d.bool(forKey: "carModeAuto")
        shareNowPlaying = d.bool(forKey: "shareNowPlaying")
        rememberSearches = d.bool(forKey: "rememberSearches")
        widgetLook = d.string(forKey: "widgetLook") ?? "artwork"
        widgetButtons = d.bool(forKey: "widgetButtons")
        widgetNext = d.bool(forKey: "widgetNext")
        widgetKeepAwake = d.bool(forKey: "widgetInPlace")
        returnAfterLinks = d.bool(forKey: "returnAfterLinks")
        announceRequests = d.bool(forKey: "announceRequests")
        widgetQuick = d.stringArray(forKey: "widgetQuick") ?? ["dj", "liked", "playlist:", "shuffle"]
        friendRelay = d.string(forKey: "friendRelay") ?? "https://ntfy.sh"
        cloudSync = d.bool(forKey: "cloudSync")
        voiceEngine = VoiceEngine(rawValue: d.string(forKey: "voiceEngine") ?? "") ?? .system
        aiWriter = d.bool(forKey: "aiWriter")
        writerModel = d.string(forKey: "writerModel") ?? "openai/gpt-4o-mini"
        systemVoiceId = d.string(forKey: "systemVoiceId")
        cloudVoice = d.string(forKey: "cloudVoice") ?? "ash"
        elevenVoiceId = d.string(forKey: "elevenVoiceId") ?? "21m00Tcm4TlvDq8ikWAM"
        elevenModel = ElevenModel(rawValue: d.string(forKey: "elevenModel") ?? "") ?? .multilingual
        voiceDelivery = VoiceDelivery(rawValue: d.string(forKey: "voiceDelivery") ?? "") ?? .radio
        playerStyle = PlayerStyle(rawValue: d.string(forKey: "playerStyle") ?? "") ?? .modern
        accent = AccentChoice(rawValue: d.string(forKey: "accent") ?? "") ?? .red
        animatedBackground = d.bool(forKey: "animatedBackground")
        shrinkArtOnPause = d.bool(forKey: "shrinkArtOnPause")
        showNextMix = d.bool(forKey: "showNextMix")
        showFormatBadge = d.bool(forKey: "showFormatBadge")
        showBpm = d.bool(forKey: "showBpm")
        haptics = d.bool(forKey: "haptics")
        miniPrev = d.bool(forKey: "miniPrev")
        mixNowLead = d.double(forKey: "mixNowLead")
        genreLock = d.bool(forKey: "genreLock")
        learnSkips = d.bool(forKey: "learnSkips")
        notifyMessages = d.bool(forKey: "notifyMessages")
        notifyFriends = d.bool(forKey: "notifyFriends")
        notifyPreview = d.bool(forKey: "notifyPreview")
    }

    var relayBase: String {
        let r = friendRelay.trimmingCharacters(in: .whitespacesAndNewlines)
        return (r.isEmpty ? "https://ntfy.sh" : r).replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
    }
}
