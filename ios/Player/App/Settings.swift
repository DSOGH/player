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
    @Published var beatPulse: Bool { didSet { d.set(beatPulse, forKey: "beatPulse") } }

    /// called when anything that affects the next mix changes (the player re-plans)
    var onMixSettings: (() -> Void)?
    /// called when leveling / EQ change
    var onSound: (() -> Void)?

    private func changed() { onMixSettings?() }

    private init() {
        d.register(defaults: [
            "transition": "dj", "djStyle": "auto", "crossfadeSeconds": 6.0, "beatMatch": true,
            "maxTempoChange": 8.0, "skipSilence": true, "gaplessAlbums": true, "voice": "off",
            "voiceDuck": 0.3, "leveling": true, "eqOn": false, "autoplay": true, "reportPlays": true,
            "cacheLimitGB": 2.0, "beatPulse": true,
        ])
        transition = TransitionMode(rawValue: d.string(forKey: "transition") ?? "") ?? .dj
        djStyle = DJStyle(rawValue: d.string(forKey: "djStyle") ?? "") ?? .auto
        crossfadeSeconds = d.double(forKey: "crossfadeSeconds")
        beatMatch = d.bool(forKey: "beatMatch")
        maxTempoChange = d.double(forKey: "maxTempoChange")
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
        beatPulse = d.bool(forKey: "beatPulse")
    }
}
