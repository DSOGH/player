import Foundation

/// What the DJ knows about a song: tempo and beat grid, key, loudness, and how its energy moves.
struct Analysis: Codable, Hashable {
    static let currentVersion = 2
    static let hop = 0.5               // seconds per `energy` value

    var version: Int = Analysis.currentVersion
    var duration: Double
    var bpm: Double?
    var beat: Double?                  // seconds per beat
    var downbeat: Double?              // time of a bar's first beat (0 ..< one bar)
    var confidence: Double = 0         // how well a steady beat grid fits the whole song
    var key: String?                   // Camelot, e.g. "8A"
    var keyName: String?               // e.g. "Am"
    var leadIn: Double = 0             // silence before the music
    var musicEnd: Double               // where the music ends (trailing silence trimmed)
    var loudness: Double = -14         // dBFS, gated
    var energy: [Float] = []           // dB per 0.5 s
    var fadeStart: Double?             // the song fades out on its own from here
    var outroStart: Double?            // the energy falls away for good here
    var drop: Double?                  // a big energy rise early in the song
    var energyDrops: [Double] = []     // ends of big sections (where a DJ would leave)
    var full: Bool = true              // analysed from the original file (not a small preview copy)

    var beatMatchable: Bool { bpm != nil && beat != nil && downbeat != nil && confidence >= 1.25 }
    var bar: Double? { beat.map { $0 * 4 } }

    func barAt(_ t: Double, up: Bool) -> Double {
        guard let bar, let d = downbeat else { return t }
        let k = (t - d) / bar
        return d + (up ? ceil(k - 1e-6) : floor(k + 1e-6)) * bar
    }

    func beatAt(_ t: Double, up: Bool) -> Double {
        guard let beat, let d = downbeat else { return t }
        let k = (t - d) / beat
        return d + (up ? ceil(k - 1e-6) : floor(k + 1e-6)) * beat
    }

    func meanEnergy(_ a: Double, _ b: Double) -> Double? {
        guard !energy.isEmpty else { return nil }
        let i0 = max(0, Int(a / Self.hop)), i1 = min(energy.count, Int(ceil(b / Self.hop)))
        guard i1 > i0 else { return nil }
        var s = 0.0
        for i in i0..<i1 { s += Double(energy[i]) }
        return s / Double(i1 - i0)
    }

    var songEnergy: Double { meanEnergy(leadIn, musicEnd) ?? -20 }

    /// A loud hit in the last seconds (a crash, a boom, a big stab after a quiet ending): somewhere the
    /// old song has to be gone by, or it jolts the next one. nil when the ending has none.
    var tailHit: Double? {
        let n = 8                                   // 4 s of what came before
        guard energy.count > n * 2, musicEnd > 30 else { return nil }
        var from = musicEnd - 15
        if let f = fadeStart, f < from { from = max(f, musicEnd - 30) }
        let i0 = max(n, Int(from / Self.hop)), i1 = min(energy.count, Int(musicEnd / Self.hop) + 1)
        guard i1 > i0 else { return nil }
        let song = songEnergy
        for i in i0..<i1 {
            var s: Float = 0
            for j in (i - n)..<i { s += energy[j] }
            let before = Double(s) / Double(n), now = Double(energy[i])
            // much louder than the last few seconds, and loud for this song
            if now - before >= 7, now >= song - 4 { return max(0, Double(i) * Self.hop - 0.15) }
        }
        return nil
    }

    /// volume leveling, aiming every song at the same loudness
    /// (a touch under streaming loudness, and never boosted much: boosting quiet songs into the limiter
    /// is what makes a mix sound crunchy)
    var gainDB: Double { clamp(-14 - loudness, -12, 5) }

    var bpmText: String? { bpm.map { String(format: "%.0f BPM", $0) } }
}

enum Camelot {
    /// 0…1: how well two keys mix (1 = same key)
    static func compat(_ a: String?, _ b: String?) -> Double? {
        guard let a, let b, let pa = parse(a), let pb = parse(b) else { return nil }
        let (na, la) = pa, (nb, lb) = pb
        let d = min((na - nb + 12) % 12, (nb - na + 12) % 12)
        if d == 0 && la == lb { return 1 }
        if d == 0 { return 0.85 }          // relative major / minor
        if d == 1 && la == lb { return 0.9 } // one step around the wheel
        if d == 2 && la == lb { return 0.6 } // energy boost
        if d == 1 { return 0.5 }
        return 0.25
    }

    static func parse(_ s: String) -> (Int, Character)? {
        guard let l = s.last, l == "A" || l == "B", let n = Int(s.dropLast()) else { return nil }
        return (n, l)
    }

    /// pitch class 0 = C; minor keys are "A", major "B"
    static func code(pc: Int, minor: Bool) -> String {
        let p = minor ? (pc + 3) % 12 : pc
        let n = ((p * 7) % 12 + 7) % 12 + 1
        return "\(n)\(minor ? "A" : "B")"
    }

    static let names = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
}

/// Analyses are remembered on disk, one small JSON file per song.
actor AnalysisStore {
    static let shared = AnalysisStore()
    private var mem: [String: Analysis] = [:]
    private var running: [String: Task<Analysis?, Never>] = [:]
    private let dir: URL = {
        let d = FileManager.appSupport.appendingPathComponent("analysis", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private func file(_ id: String) -> URL {
        dir.appendingPathComponent(id.components(separatedBy: CharacterSet.alphanumerics.inverted).joined() + ".json")
    }

    func cached(_ id: String) -> Analysis? {
        if let a = mem[id] { return a }
        guard let d = try? Data(contentsOf: file(id)), let a = try? JSONDecoder().decode(Analysis.self, from: d),
              a.version == Analysis.currentVersion else { return nil }
        mem[id] = a
        return a
    }

    /// analyse a downloaded file (skips the work if it's already known)
    func analyze(_ t: Track, url: URL, full: Bool = true) async -> Analysis? {
        if let a = cached(t.id), a.full || !full { return a }
        if let r = running[t.id] { return await r.value }
        // measured while the song before plays: high enough that it's ready with the screen off too
        let task = Task.detached(priority: .userInitiated) { () -> Analysis? in
            try? Analyzer.analyze(url: url, full: full)
        }
        running[t.id] = task
        let a = await task.value
        running[t.id] = nil
        if let a {
            mem[t.id] = a
            if let d = try? JSONEncoder().encode(a) { try? d.write(to: file(t.id), options: .atomic) }
        }
        return a
    }

    /// make sure a song is analysed, downloading a small preview copy if the song isn't cached
    func ensure(_ t: Track, ep: PlexEndpoint) async -> Analysis? {
        if let a = cached(t.id) { return a }
        if let u = await TrackCache.shared.cached(t) { return await analyze(t, url: u, full: true) }
        guard let u = try? await TrackCache.shared.fetchLite(t, ep: ep) else { return nil }
        let a = await analyze(t, url: u, full: false)
        try? FileManager.default.removeItem(at: u)
        return a
    }

    func clear() {
        mem = [:]
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for f in files { try? FileManager.default.removeItem(at: f) }
    }
}
