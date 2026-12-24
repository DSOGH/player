import AVFoundation
import Foundation

// MARK: - your own transitions between two particular songs

/// One point on a curve: `x` is how far through the transition (0…1), `y` the knob (0…1)
struct MixPt: Codable, Hashable {
    var x: Double
    var y: Double
}

/// The knobs you can draw a curve for, per song
enum MixLane: String, Codable, CaseIterable, Identifiable {
    case volume, bass, highs, filter, echo
    var id: String { rawValue }

    var title: String {
        switch self {
        case .volume: return "Volume"
        case .bass: return "Bass"
        case .highs: return "Highs"
        case .filter: return "Filter"
        case .echo: return "Echo"
        }
    }

    /// labels for the top and bottom of the curve
    var top: String {
        switch self {
        case .volume: return "100%"
        case .bass, .highs: return "Full"
        case .filter: return "High-pass"
        case .echo: return "Lots"
        }
    }
    var bottom: String {
        switch self {
        case .volume: return "Silent"
        case .bass, .highs: return "Cut"
        case .filter: return "Low-pass"
        case .echo: return "None"
        }
    }

    var hint: String {
        switch self {
        case .volume: return "How loud each song is through the transition."
        case .bass: return "Cut one song’s bass while the other’s comes in, so two basslines never pile up. DJs swap them on a bar line."
        case .highs: return "Soften the hi-hats and cymbals of the song that’s coming in or going out."
        case .filter: return "The middle line is off. Drag down to muffle a song (low-pass), up to thin it out (high-pass)."
        case .echo: return "Feed the song that’s ending into an echo in time with the beat. Leave it up at the end and the echo rings out after the song stops."
        }
    }

    /// the knob when nothing is drawn
    var rest: Double {
        switch self {
        case .filter: return 0.5
        case .echo: return 0
        default: return 1
        }
    }

    /// the echo is only on the song that's ending
    var bothSongs: Bool { self != .echo }
}

/// Curves for every knob of both songs
struct MixCurves: Codable, Hashable {
    var a: [String: [MixPt]] = [:]
    var b: [String: [MixPt]] = [:]

    func points(_ lane: MixLane, next: Bool) -> [MixPt] {
        let list = (next ? b : a)[lane.rawValue] ?? []
        return list.isEmpty ? [MixPt(x: 0, y: lane.rest), MixPt(x: 1, y: lane.rest)] : list
    }

    mutating func set(_ lane: MixLane, next: Bool, _ pts: [MixPt]) {
        let sorted = pts.sorted { $0.x < $1.x }
        if next { b[lane.rawValue] = sorted } else { a[lane.rawValue] = sorted }
    }

    func value(_ lane: MixLane, next: Bool, at x: Double) -> Double {
        let p = points(lane, next: next)
        guard let first = p.first, let last = p.last else { return lane.rest }
        if x <= first.x { return first.y }
        if x >= last.x { return last.y }
        for i in 1..<p.count where x <= p[i].x {
            let a = p[i - 1], b = p[i]
            let f = b.x - a.x > 1e-6 ? (x - a.x) / (b.x - a.x) : 1
            return a.y + (b.y - a.y) * f
        }
        return last.y
    }

    /// the knobs of one song `x` of the way through
    func knobs(next: Bool, at x: Double) -> Knobs {
        var k = Knobs()
        k.fader = Float(clamp(value(.volume, next: next, at: x), 0, 1))
        k.low = Knobs.kill * Float(1 - clamp(value(.bass, next: next, at: x), 0, 1))
        k.high = Knobs.kill * Float(1 - clamp(value(.highs, next: next, at: x), 0, 1))
        let f = clamp(value(.filter, next: next, at: x), 0, 1)
        if f < 0.48 {
            k.lp = Float(250 * pow(20000.0 / 250, f / 0.5))
        } else if f > 0.52 {
            k.hp = Float(10 * pow(2500.0 / 10, (f - 0.5) / 0.5))
        }
        if !next {
            let e = clamp(value(.echo, next: false, at: x), 0, 1)
            if e > 0.01 {
                k.echoWet = Float(e * 60)
                k.echoFeedback = 45
            }
        }
        return k
    }

    /// the echo is still up when the transition ends: it rings out after the old song stops
    var ringsOut: Bool { value(.echo, next: false, at: 1) > 0.25 }

    // MARK: from a ready-made move

    /// Draws a ready-made move (a blend, a filter fade…) as curves, so you can change any part of it.
    static func from(_ p: MixPlan) -> MixCurves {
        var c = MixCurves()
        let D = max(0.05, p.overlap)
        let n = 48
        var a: [MixLane: [MixPt]] = [:], b: [MixLane: [MixPt]] = [:]
        // a move whose next song lands at the end comes in at the start here (and is silent until then)
        let land = p.bEntryOffset > 0.01
        for i in 0...n {
            let x = Double(i) / Double(n)
            let k = MixPerformer.knobs(p, t: x * D)
            let echo = Double(k.a.echoWet / 60)
            for lane in MixLane.allCases {
                a[lane, default: []].append(MixPt(x: x, y: y(lane, k.a, echo: echo)))
                if lane.bothSongs {
                    var yb = y(lane, k.b, echo: 0)
                    if land, lane == .volume { yb = x >= 0.999 ? 1 : 0 }
                    b[lane, default: []].append(MixPt(x: x, y: yb))
                }
            }
        }
        // the echo ringing out after the move
        if p.tail > 0.3, p.style == .echo || p.style == .washout {
            a[.echo] = (a[.echo] ?? []).map { MixPt(x: $0.x, y: max($0.y, $0.x >= 0.999 ? 0.6 : $0.y)) }
        }
        for (lane, pts) in a { c.set(lane, next: false, simplify(pts)) }
        for (lane, pts) in b { c.set(lane, next: true, simplify(pts)) }
        return c
    }

    private static func y(_ lane: MixLane, _ k: Knobs, echo: Double) -> Double {
        switch lane {
        case .volume: return clamp(Double(k.fader * k.input), 0, 1)
        case .bass: return clamp(1 - Double(k.low / Knobs.kill), 0, 1)
        case .highs: return clamp(1 - Double(k.high / Knobs.kill), 0, 1)
        case .filter:
            if k.lp < 19500 { return clamp(0.5 * log(Double(k.lp) / 250) / log(80), 0, 0.5) }
            if k.hp > 11 { return clamp(0.5 + 0.5 * log(Double(k.hp) / 10) / log(250), 0.5, 1) }
            return 0.5
        case .echo: return clamp(echo, 0, 1)
        }
    }

    /// only the points that matter (Douglas–Peucker), so there are a few to drag instead of fifty
    static func simplify(_ pts: [MixPt], tolerance: Double = 0.025) -> [MixPt] {
        guard pts.count > 2 else { return pts }
        var keep = [Bool](repeating: false, count: pts.count)
        keep[0] = true
        keep[pts.count - 1] = true
        func run(_ i: Int, _ j: Int) {
            guard j > i + 1 else { return }
            let a = pts[i], b = pts[j]
            var worst = -1.0, at = -1
            for k in (i + 1)..<j {
                let f = (pts[k].x - a.x) / max(1e-9, b.x - a.x)
                let d = abs(pts[k].y - (a.y + (b.y - a.y) * f))
                if d > worst { worst = d; at = k }
            }
            if worst > tolerance, at > 0 {
                keep[at] = true
                run(i, at)
                run(at, j)
            }
        }
        run(0, pts.count - 1)
        return pts.indices.filter { keep[$0] }.map { pts[$0] }
    }
}

/// A transition you made for one song going into another
struct CustomMix: Codable, Identifiable, Hashable {
    var fromId: String
    var toId: String
    var fromTitle: String
    var fromArtist: String
    var toTitle: String
    var toArtist: String
    /// where in the first song the transition starts
    var exitAt: Double
    /// where in the second song it comes in
    var entryAt: Double
    /// length in beats of the first song (when it has a steady beat); otherwise `seconds`
    var beats: Int?
    var seconds: Double
    var style: MixPlan.Style
    /// your own curves (style `.custom`)
    var curves: MixCurves?
    /// play the second song at the first one's tempo during the transition
    var matchTempo: Bool
    var updated: Double = Date().timeIntervalSince1970

    var id: String { CustomMixes.key(fromId, toId) }

    func length(_ aAn: Analysis?) -> Double {
        if let beats, let beat = aAn?.beat, beat > 0 { return Double(beats) * beat }
        return seconds
    }

    /// the next song starts when the move ends (echo out, cut, brake…) instead of underneath it
    var lands: Bool { [.echo, .washout, .cut, .brake].contains(style) }

    var styleTitle: String { CustomMix.title(style) }

    static func title(_ s: MixPlan.Style) -> String {
        switch s {
        case .blend: return "Blend"
        case .crossfade: return "Crossfade"
        case .filter: return "Filter fade"
        case .fadeUnder: return "Fade under"
        case .echo: return "Echo out"
        case .washout: return "Wash out"
        case .cut: return "Cut"
        case .brake: return "Vinyl brake"
        case .gapless: return "Gapless"
        case .custom: return "Custom"
        }
    }

    /// the moves you can pick in the editor
    static let styles: [MixPlan.Style] = [.blend, .crossfade, .filter, .fadeUnder, .echo, .washout, .cut, .brake, .custom]

    /// the second song's tempo change during the transition (1 = its own)
    static func rate(_ aAn: Analysis?, _ bAn: Analysis?) -> Double? {
        guard let ba = aAn?.bpm, let bb = bAn?.bpm, ba > 0, bb > 0 else { return nil }
        var r = ba / bb
        if r > 1.45 { r /= 2 } else if r < 0.69 { r *= 2 }
        return abs(r - 1) <= 0.16 ? r : nil
    }

    /// starts from a transition Player planned
    init(plan p: MixPlan, a: Track, b: Track) {
        fromId = a.id
        toId = b.id
        fromTitle = a.title
        fromArtist = a.artist
        toTitle = b.title
        toArtist = b.artist
        exitAt = p.mixStart
        entryAt = p.bStart
        seconds = max(1, p.overlap)
        beats = p.beats > 0 ? p.beats : nil
        matchTempo = p.style == .blend || abs(p.rate - 1) > 0.0005
        switch p.style {
        case .gapless:
            // gapless has no transition to edit: start from a short crossfade at the end
            style = .crossfade
            seconds = 4
            beats = p.beat > 0.05 ? max(4, Int((4 / p.beat).rounded() / 4) * 4) : nil
            exitAt = max(0, p.mixStart - 4)
        default:
            style = p.style
        }
        curves = p.style == .custom ? p.curves : nil
    }
}

/// Every transition you've made, saved on this phone
@MainActor
final class CustomMixes: ObservableObject {
    static let shared = CustomMixes()
    @Published private(set) var all: [String: CustomMix] = [:]

    private let url: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("custom-transitions.json")
    }()

    nonisolated static func key(_ from: String, _ to: String) -> String { from + ">" + to }

    init() {
        if let d = try? Data(contentsOf: url), let list = try? JSONDecoder().decode([CustomMix].self, from: d) {
            all = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.updated > b.updated ? a : b })
        }
    }

    var sorted: [CustomMix] { all.values.sorted { $0.updated > $1.updated } }

    func get(_ from: String, _ to: String) -> CustomMix? { all[Self.key(from, to)] }

    /// is there one going out of this song (to anything)
    func from(_ id: String) -> [CustomMix] { all.values.filter { $0.fromId == id } }

    func save(_ m: CustomMix) {
        var m = m
        m.updated = Date().timeIntervalSince1970
        all[m.id] = m
        write()
    }

    func remove(_ id: String) {
        all[id] = nil
        write()
    }

    private func write() {
        let list = Array(all.values)
        let u = url
        Task.detached(priority: .utility) {
            if let d = try? JSONEncoder().encode(list) { try? d.write(to: u, options: .atomic) }
        }
    }
}

// MARK: - turning one into a plan the mixer plays

extension MixPlanner {
    /// Your transition as a plan, or nil when it can't be played from here (you're already past its start)
    static func custom(_ c: CustomMix, a: Track, aAn: Analysis?, durA: Double, b: Track, bAn: Analysis?, durB: Double,
                       floor: Double) -> MixPlan? {
        let len = max(0.03, c.length(aAn))
        guard c.exitAt >= floor - 0.01, c.exitAt < durA - 0.5 else { return nil }
        let beat = aAn?.beat ?? 0.5
        var p = MixPlan(style: c.style, title: "", mixStart: c.exitAt, overlap: min(len, max(0.03, durA - c.exitAt)),
                        bStart: clamp(c.entryAt, 0, max(0, durB - 1)))
        p.bpmA = aAn?.bpm
        p.bpmB = bAn?.bpm
        p.keyA = aAn?.key
        p.keyB = bAn?.key
        p.keyFit = Camelot.compat(aAn?.key, bAn?.key)
        p.beat = beat
        p.beats = c.beats ?? 0
        p.exitKind = "custom"
        p.enterKind = "custom"
        p.score = 100
        p.userMade = true
        let overlapping = !c.lands
        if c.matchTempo, overlapping, let r = CustomMix.rate(aAn, bAn) {
            p.rate = r
            p.locked = true
            if abs(r - 1) > 0.002 { p.rateReturn = beat * 16 }
        }
        switch c.style {
        case .blend:
            let bars = max(1, p.beats / 4)
            p.swapAt = Double(max(1, Int((Double(bars) / 2).rounded()))) / Double(bars)
            p.midSwapAt = p.swapAt
            p.keySafe = (p.keyFit ?? 1) >= 0.6
        case .echo:
            p.echoTime = min(1.5, beat * 0.75)
            p.tail = beat * 6
            p.bEntryOffset = p.overlap
        case .washout:
            p.echoTime = min(1.5, beat * 0.75)
            p.tail = beat * 8
            p.bEntryOffset = p.overlap
        case .brake, .cut:
            p.tail = 0.05
            p.bEntryOffset = p.overlap
        case .custom:
            let cv = c.curves ?? MixCurves()
            p.curves = cv
            p.echoTime = min(1.5, beat * 0.75)
            if cv.ringsOut { p.tail = max(1.5, beat * 6) }
            // the next song's knobs ease back to normal after the move (no jump)
            p.rateReturn = max(p.rateReturn, 0.8)
        default:
            break
        }
        let move = title(p)
        p.title = "Your transition · " + move
        p.steps = c.style == .custom ? customSteps(p, a: a, b: b) : steps(p, a: a, b: b)
        p.steps.insert("You made this one: starts at \(formatClock(c.exitAt)) in “\(a.title)”, “\(b.title)” comes in from \(formatClock(c.entryAt))", at: 0)
        return p
    }

    static func customSteps(_ p: MixPlan, a: Track, b: Track) -> [String] {
        let A = "“\(a.title)”", B = "“\(b.title)”"
        var s = ["Play your own curves for volume, bass, highs, filter and echo"]
        if let t = p.tempoText, let bpm = p.bpmA { s.append("Lock \(B) to \(Int(bpm.rounded())) BPM (\(t))") }
        if p.tail > 0 { s.append("Let \(A)’s echo ring out") }
        return s
    }

    static func formatClock(_ s: Double) -> String { String(format: "%d:%02d", Int(max(0, s)) / 60, Int(max(0, s)) % 60) }
}

extension MixPerformer {
    /// knobs for your own curves
    static func customKnobs(_ p: MixPlan, t: Double) -> (a: Knobs, b: Knobs) {
        let c = p.curves ?? MixCurves()
        let D = max(0.03, p.overlap)
        let x = clamp(t / D, 0, 1)
        var A = c.knobs(next: false, at: x)
        var B = c.knobs(next: true, at: x)
        let r = Float(p.rate)
        B.rate = r
        if t >= D {
            if p.tail > 0 {
                // the old song stops into its echo, which rings out
                A.input = 0
                A.echoWet = 100
                A.echoFeedback = 50
                A.fader = 0.8 * fadeOut(seg(t, D, max(0.1, p.tail)))
            } else {
                A.fader *= fadeOut(seg(t, D, 0.08))
            }
            // the next song's knobs go back to normal gently
            let e = smooth(seg(t, D, 0.8))
            B = blend(B, .neutral, e)
            B.rate = abs(r - 1) > 0.002 ? lerp(r, 1, smooth(seg(t, D, max(0.1, p.rateReturn)))) : r
        }
        return (A, B)
    }

    /// in between two sets of knobs (filters move on a log scale)
    static func blend(_ a: Knobs, _ b: Knobs, _ x: Float) -> Knobs {
        var k = Knobs()
        k.input = lerp(a.input, b.input, x)
        k.fader = lerp(a.fader, b.fader, x)
        k.low = lerp(a.low, b.low, x)
        k.mid = lerp(a.mid, b.mid, x)
        k.high = lerp(a.high, b.high, x)
        k.hp = sweep(max(1, a.hp), max(1, b.hp), x)
        k.lp = sweep(max(1, a.lp), max(1, b.lp), x)
        k.echoWet = lerp(a.echoWet, b.echoWet, x)
        k.echoFeedback = lerp(a.echoFeedback, b.echoFeedback, x)
        k.rate = lerp(a.rate, b.rate, x)
        k.spin = lerp(a.spin, b.spin, x)
        return k
    }
}

// MARK: - a waveform to drag around

enum Waveform {
    static let perSecond = 25.0
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: [Float]] = [:]

    /// loudness peaks of the whole song, 25 a second, 0…1
    static func peaks(id: String, url: URL) async -> [Float] {
        lock.lock()
        if let c = cache[id] { lock.unlock(); return c }
        lock.unlock()
        let out: [Float] = await Task.detached(priority: .userInitiated) {
            guard let f = try? AVAudioFile(forReading: url) else { return [] }
            let fmt = f.processingFormat
            let sr = fmt.sampleRate
            let hop = max(1, Int(sr / Waveform.perSecond))
            guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(hop * 64)) else { return [] }
            var peaks: [Float] = []
            peaks.reserveCapacity(Int(Double(f.length) / Double(hop)) + 1)
            var cur: Float = 0, n = 0
            while f.framePosition < f.length {
                do { try f.read(into: buf) } catch { break }
                let frames = Int(buf.frameLength)
                if frames == 0 { break }
                guard let ch = buf.floatChannelData else { break }
                let chans = Int(fmt.channelCount)
                for i in 0..<frames {
                    var v: Float = 0
                    for c in 0..<chans { v = max(v, abs(ch[c][i])) }
                    cur = max(cur, v)
                    n += 1
                    if n >= hop {
                        peaks.append(cur)
                        cur = 0
                        n = 0
                    }
                }
            }
            let top = max(0.05, peaks.max() ?? 1)
            // a gentle curve so quiet parts still show
            return peaks.map { powf(min(1, $0 / top), 0.7) }
        }.value
        lock.lock()
        cache[id] = out
        if cache.count > 12 { cache.removeValue(forKey: cache.keys.first { $0 != id } ?? "") }
        lock.unlock()
        return out
    }
}

// MARK: - hearing a transition while you edit it

/// Plays a transition on its own little mixer (the player is paused meanwhile), a few seconds before to a few after.
@MainActor
final class MixPreview: ObservableObject {
    static let shared = MixPreview()
    @Published private(set) var playing = false
    /// what's playing (to show the playhead only in that editor)
    @Published private(set) var playingId: String?
    private var engine: MixEngine?
    private let automator = Automator()
    private var mix: ActiveMix?
    private var stopTask: Task<Void, Never>?

    /// seconds since the transition started (negative: before it)
    var elapsed: Double? { playing ? mix?.elapsed : nil }

    func play(_ p: MixPlan, id: String, a: Track, aURL: URL, aAn: Analysis?, b: Track, bURL: URL, bAn: Analysis?, lead: Double = 6) {
        stop()
        let settings = Settings.shared
        let e = engine ?? MixEngine()
        engine = e
        do {
            try e.start()
            let A = e.decks[0], B = e.decks[1]
            try A.load(url: aURL, track: a, engine: e.engine)
            try B.load(url: bURL, track: b, engine: e.engine)
            A.analysis = aAn
            B.analysis = bAn
            for d in [A, B] {
                d.keyLock = settings.keyLock
                d.setLevel(settings.leveling ? Float(d.analysis?.gainDB ?? -3) : 0)
            }
            let start = max(0, p.mixStart - lead)
            let k = MixPerformer.knobs(p, t: -0.001)
            A.apply(k.a)
            B.apply(k.b)
            if p.style == .echo || p.style == .washout || p.style == .custom { A.delay.delayTime = p.echoTime }
            A.schedule(from: start)
            B.schedule(from: p.bStart)
            let host = HostClock.now + 0.25
            A.play(at: host)
            let hostStart = host + (p.mixStart - start)
            B.play(at: hostStart + p.bEntryOffset)
            let m = ActiveMix(plan: p, a: A, b: B, hostStart: hostStart)
            mix = m
            automator.run(m)
            playing = true
            playingId = id
            let total = (p.mixStart - start) + p.totalLength + max(5, lead)
            stopTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(total * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.stop()
            }
        } catch {
            stop()
        }
    }

    func stop() {
        stopTask?.cancel()
        stopTask = nil
        automator.stop()
        if let e = engine {
            for d in e.decks {
                d.stop()
                d.apply(.neutral)
            }
        }
        mix = nil
        playing = false
        playingId = nil
    }
}
