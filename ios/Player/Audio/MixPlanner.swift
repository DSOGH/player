import Foundation

/// One transition, fully decided: when it starts (in the playing song's time), how long it is,
/// where the next song comes in and at what tempo, and which move it is.
struct MixPlan: Equatable {
    enum Style: String, Codable {
        case gapless, crossfade, blend, filter, fadeUnder, echo, cut, washout, brake
        /// your own curves (a custom transition)
        case custom
    }

    var style: Style
    var title: String
    var mixStart: Double              // playing song's position where the move starts
    var overlap: Double               // length of the move (output seconds)
    var bEntryOffset: Double = 0      // seconds after mixStart when the next song starts
    var bStart: Double                // next song's position when it starts
    var rate: Double = 1              // next song's tempo during the move (pitch kept)
    var tail: Double = 0              // the old song still rings (echo) this long after the move
    var rateReturn: Double = 0        // after the move, the next song eases back to its own tempo
    var aCut: Double?                 // a loud hit at the end of the old song: it's faded out before this
    var beat: Double = 0.5
    var beats: Int = 0
    var swapAt: Double = 0.5          // fraction of the move where the basses swap
    var midSwapAt: Double = 0.5
    var keySafe = true
    var keyFit: Double?
    var bpmA: Double?
    var bpmB: Double?
    var keyA: String?
    var keyB: String?
    var echoTime: Double = 0.375
    var exitKind = "end"
    var enterKind = "intro"
    var score: Double = 0
    var steps: [String] = []
    /// one you made for these two songs (Settings › DJ › Custom transitions)
    var userMade = false
    /// beats locked together during the move (a custom transition with the tempo matched)
    var locked = false
    /// the curves of a `.custom` move
    var curves: MixCurves?

    var mixEnd: Double { mixStart + overlap }

    /// when the player shows the next song as "now playing"
    var handoverAt: Double {
        switch style {
        case .blend, .crossfade, .filter, .fadeUnder, .custom: return overlap * 0.5
        default: return bEntryOffset + 0.01
        }
    }

    /// when the transition is completely finished
    var totalLength: Double { max(overlap + tail, overlap + rateReturn, bEntryOffset) + 0.05 }

    var beatMatched: Bool { style == .blend || locked }

    var tempoText: String? {
        guard abs(rate - 1) > 0.004 else { return nil }
        return String(format: "%@%.1f%%", rate > 1 ? "+" : "", (rate - 1) * 100)
    }

    var label: String {
        var s = title
        if let t = tempoText { s += " · " + t }
        return s
    }

    var icon: String {
        switch style {
        case .gapless: return "arrow.right.to.line"
        case .crossfade: return "arrow.left.arrow.right"
        case .blend: return "dial.medium.fill"
        case .filter: return "camera.filters"
        case .fadeUnder: return "water.waves"
        case .echo: return "dot.radiowaves.right"
        case .cut: return "scissors"
        case .washout: return "tornado"
        case .brake: return "record.circle"
        case .custom: return "slider.horizontal.3"
        }
    }
}

struct PlanOptions {
    var mode: TransitionMode
    var style: DJStyle
    var crossfade: Double
    var beatMatch: Bool
    var maxStretch: Double
    var skipSilence: Bool
    var gaplessAlbums: Bool
    var mixCount: Int
    var recent: [MixPlan.Style]
}

enum MixPlanner {
    private struct Profile {
        let beats: [Int]
        let exit: [String: Double]
        let enter: [String: Double]
        let early: Double
        let tricks: Double
    }

    private static func profile(_ s: DJStyle) -> Profile {
        switch s {
        case .auto:
            return Profile(beats: [16, 32], exit: ["end": 3, "outro": 2.6, "chorus": 0, "phrase": -9],
                           enter: ["intro": 3, "drop": 1], early: 0.8, tricks: 0)
        case .smooth:
            return Profile(beats: [32, 16], exit: ["end": 2.6, "outro": 2.8, "chorus": 0.8, "phrase": -1],
                           enter: ["intro": 3, "drop": 0.6], early: 0.72, tricks: 0)
        case .club:
            return Profile(beats: [16, 32], exit: ["end": 1.4, "outro": 2.2, "chorus": 2.4, "phrase": 0.8],
                           enter: ["intro": 2.2, "drop": 2], early: 0.6, tricks: 0.25)
        case .hype:
            return Profile(beats: [16, 8], exit: ["end": 0.4, "outro": 1.2, "chorus": 3, "phrase": 1.1],
                           enter: ["intro": 0.5, "drop": 3.4], early: 0.55, tricks: 0.5)
        }
    }

    private struct Exit { let kind: String; let start: Double?; let end: Double? }
    private struct Entry { let kind: String; let at: Double?; let land: Double? }

    static func sameAlbumNext(_ a: Track, _ b: Track) -> Bool {
        guard !a.albumKey.isEmpty, a.albumKey == b.albumKey else { return false }
        return (b.disc == a.disc && b.index == a.index + 1) || (b.disc == a.disc + 1 && b.index == 1)
    }

    /// Every sensible way to get from A to B, best first.
    static func plans(a: Track, aAn: Analysis?, durA: Double, b: Track, bAn: Analysis?, durB: Double,
                      floor: Double, o: PlanOptions) -> [MixPlan] {
        let leadB = o.skipSilence ? max(0, (bAn?.leadIn ?? 0) - 0.03) : 0
        var endA = o.skipSilence ? min(durA, aAn?.musicEnd ?? durA) : durA
        // a loud hit right at the end would jolt the next song: the mix is over before it
        let hit: Double? = o.mode == .gapless ? nil : aAn?.tailHit.flatMap { $0 > floor + 3 && $0 < endA ? $0 : nil }
        if let hit { endA = hit - 0.2 }
        var base = MixPlan(style: .gapless, title: "Gapless", mixStart: 0, overlap: 0.04, bStart: leadB)
        base.aCut = hit
        base.bpmA = aAn?.bpm
        base.bpmB = bAn?.bpm
        base.keyA = aAn?.key
        base.keyB = bAn?.key
        base.keyFit = Camelot.compat(aAn?.key, bAn?.key)

        func gapless(_ note: String? = nil) -> MixPlan {
            var p = base
            p.style = .gapless
            p.title = note ?? "Gapless"
            p.mixStart = clamp(max(floor, endA - 0.04), 0, max(0, durA - 0.04))
            p.overlap = 0.04
            p.bStart = o.skipSilence && o.mode != .gapless ? leadB : 0
            p.aCut = nil
            p.steps = ["Start “\(b.title)” the moment “\(a.title)” ends"]
            return p
        }
        func crossfade(_ len: Double) -> MixPlan? {
            let ov = clamp(len, 0.5, 15)
            let end = max(floor + ov, endA)
            guard end <= durA + 0.01 else { return nil }
            var p = base
            p.style = .crossfade
            p.title = "Crossfade · \(Int(ov.rounded()))s"
            p.mixStart = end - ov
            p.overlap = ov
            p.bStart = leadB
            p.steps = ["Fade “\(a.title)” out over \(Int(ov.rounded())) seconds", "Fade “\(b.title)” in at the same time"]
            return p
        }

        if o.mode == .gapless || durA <= 1 { return [gapless()] }
        if o.mode == .dj, o.gaplessAlbums, sameAlbumNext(a, b) { return [gapless("Gapless · same album")] }
        if o.mode == .crossfade { return [crossfade(o.crossfade) ?? gapless()] }

        // ---------- DJ mix ----------
        let P = profile(o.style)
        let gA: Analysis? = aAn?.beatMatchable == true ? aAn : nil
        let gB: Analysis? = bAn?.beatMatchable == true ? bAn : nil
        var rate: Double?
        if o.beatMatch, let ba = gA?.bpm, let bb = gB?.bpm {
            var r = ba / bb
            if r > 1.45 { r /= 2 } else if r < 0.69 { r *= 2 }
            if abs(r - 1) <= o.maxStretch { rate = r }
        }
        let kc = base.keyFit
        var rng = SeededRandom(stableHash(a.id + ">" + b.id) &+ UInt64(o.mixCount))

        // where the next song can come in
        var enters: [Entry] = []
        if let gB, let bar = gB.bar {
            var e = gB.barAt(leadB, up: true)
            if e - leadB > bar * 0.6 { e -= bar }
            if e < 0 { e += bar }
            enters.append(Entry(kind: "intro", at: e, land: nil))
        } else {
            enters.append(Entry(kind: "intro", at: leadB, land: nil))
        }
        if let d = bAn?.drop, d < durB * 0.5 {
            enters.append(Entry(kind: "drop", at: nil, land: gB?.barAt(d, up: false) ?? d))
        }

        // where this song can be left
        var exits: [Exit] = [Exit(kind: "end", start: nil, end: gA?.barAt(endA, up: false) ?? endA)]
        if let gA, let bar = gA.bar, let down = gA.downbeat {
            if let os = gA.outroStart { exits.append(Exit(kind: "outro", start: gA.barAt(os, up: false), end: nil)) }
            for d in gA.energyDrops where d >= durA * P.early && d < endA - bar * 2 {
                exits.append(Exit(kind: "chorus", start: nil, end: d))
            }
            let phrase = bar * 8
            var t = down + ceil((durA * P.early - down) / phrase) * phrase
            while t < endA - bar * 4 {
                exits.append(Exit(kind: "phrase", start: nil, end: t))
                t += phrase
            }
        }

        var cands: [MixPlan] = []
        func tryOne(_ style: MixPlan.Style, _ ex: Exit, _ en: Entry, beats: Int, len: Double, bonus: Double = 0) {
            let landType: Bool = [.echo, .cut, .washout, .brake].contains(style)
            let r = style == .blend ? (rate ?? 1) : 1
            var mixStart: Double, mixEnd: Double
            if let s = ex.start {
                mixStart = s
                mixEnd = s + len
            } else {
                mixEnd = ex.end ?? endA
                mixStart = mixEnd - len
            }
            guard mixEnd <= endA + 0.5, mixEnd <= durA - 0.15, mixStart >= floor, mixStart >= 8 else { return }
            var bStart: Double, land: Double
            if landType {
                land = en.land ?? en.at ?? leadB
                bStart = land
            } else if let l = en.land {
                land = l
                bStart = l - len * r
            } else {
                bStart = en.at ?? leadB
                land = bStart + len * r
            }
            if bStart < 0 {
                if style == .filter || style == .fadeUnder { bStart = 0 } else { return }
            }
            guard land <= durB * 0.55 else { return }

            var s = (P.exit[ex.kind] ?? 0) + (P.enter[en.kind] ?? 0)
            let frac = mixEnd / durA
            if frac < P.early { s -= (P.early - frac) * 12 }
            if o.style == .auto || o.style == .smooth { s += frac * 1.5 }
            // the energy should carry on from one song to the next
            if let eb = aAn?.meanEnergy(mixStart - 12, mixStart), let el = bAn?.meanEnergy(land, land + 12) {
                let d = el - eb
                if o.style == .club || o.style == .hype {
                    s -= max(0, -d - 4) / 3
                    s -= max(0, d - 20) / 8
                } else {
                    s -= abs(d) / 5
                }
            }
            if style == .blend {
                // a blend needs music under it, and keys matter more the longer it is
                if let eIn = bAn?.meanEnergy(max(0, bStart), land), eIn < (bAn?.songEnergy ?? -20) - 18 { s -= 2 }
                if let kc { s += (kc - 0.62) * 2.4 * Double(beats) / 16 }
                s -= abs(r - 1) * 14
                if beats == P.beats[0] { s += 0.6 }
            }
            s += bonus
            if style != .blend, o.recent.suffix(3).contains(style) { s -= 1.5 }
            if o.style != .auto { s += rng.next() * 0.7 }

            var p = base
            p.style = style
            p.mixStart = mixStart
            p.overlap = len
            p.bStart = bStart
            p.rate = r
            p.beats = beats
            p.exitKind = ex.kind
            p.enterKind = en.kind
            p.score = s
            p.beat = gA?.beat ?? 0.5
            switch style {
            case .blend:
                let bars = max(1, beats / 4)
                p.swapAt = Double(max(1, Int((Double(bars) / 2).rounded()))) / Double(bars)
                p.midSwapAt = p.swapAt
                p.keySafe = (kc ?? 1) >= 0.6
                p.rateReturn = abs(r - 1) > 0.002 ? p.beat * 16 : 0
            case .echo:
                p.echoTime = min(1.5, p.beat * 0.75)
                p.tail = p.beat * 6
                p.bEntryOffset = len
            case .washout:
                p.echoTime = min(1.5, p.beat * 0.75)
                p.tail = p.beat * 8
                p.bEntryOffset = len
            case .brake, .cut:
                p.tail = 0.05
                p.bEntryOffset = len
            default:
                break
            }
            p.title = title(p)
            p.steps = steps(p, a: a, b: b)
            cands.append(p)
        }

        if rate != nil, let gA, let beat = gA.beat {
            for ex in exits {
                for en in enters {
                    for beats in P.beats { tryOne(.blend, ex, en, beats: beats, len: Double(beats) * beat) }
                }
            }
            // Club / Hype: now and then a trick instead of a blend (never early in a set)
            if P.tricks > 0, o.mixCount >= 2, rng.next() < P.tricks {
                for ex in exits where ex.kind != "outro" {
                    for en in enters {
                        tryOne(.echo, ex, en, beats: 2, len: beat * 2, bonus: 4.7)
                        tryOne(.washout, ex, en, beats: 8, len: beat * 8, bonus: 4.5)
                        if o.style == .hype {
                            tryOne(.brake, ex, en, beats: 2, len: beat * 2, bonus: 4.3)
                            tryOne(.cut, ex, en, beats: 0, len: 0.03, bonus: en.kind == "drop" ? 5 : 4)
                        }
                    }
                }
            }
        } else {
            // tempos too far apart (or no steady beat): fade under a natural fade-out,
            // filter fade, or echo out of a hard ending
            if let fs = aAn?.fadeStart, fs >= floor, let intro = enters.first {
                let len = clamp(endA - fs, 3, 14)
                tryOne(.fadeUnder, Exit(kind: "end", start: nil, end: endA), intro, beats: 0, len: len, bonus: 2.5)
            }
            let beat = gA?.beat ?? 0.5
            for ex in exits {
                for en in enters {
                    tryOne(.filter, ex, en, beats: 16, len: clamp(16 * beat, 6, 12))
                    if gA != nil, aAn?.fadeStart == nil, ex.kind == "end" {
                        tryOne(.echo, ex, en, beats: 2, len: beat * 2, bonus: 0.8)
                    }
                }
            }
        }

        if cands.isEmpty {
            // nothing musical fits (unknown songs, or you jumped close to the end)
            let ov = clamp(min(8, (durA - max(floor, 1)) * 0.6), 0.5, 8)
            if var c = crossfade(ov) {
                c.title = "Crossfade"
                return [c]
            }
            return [gapless()]
        }
        cands.sort { $0.score > $1.score }
        var out: [MixPlan] = []
        for c in cands where !out.contains(where: {
            $0.style == c.style && $0.exitKind == c.exitKind && $0.enterKind == c.enterKind && $0.beats == c.beats
        }) {
            out.append(c)
            if out.count >= 6 { break }
        }
        return out
    }

    /// A quick move right now (skip button, "Mix now"): echo out on the next beat, or a short crossfade.
    static func quick(a: Track, aAn: Analysis?, pos: Double, durA: Double, b: Track, bAn: Analysis?, skipSilence: Bool) -> MixPlan {
        let leadB = skipSilence ? max(0, (bAn?.leadIn ?? 0) - 0.03) : 0
        var p = MixPlan(style: .crossfade, title: "Quick crossfade", mixStart: pos + 0.25, overlap: 1.6, bStart: leadB)
        p.aCut = aAn?.tailHit.flatMap { $0 > pos + 1 ? $0 : nil }
        p.bpmA = aAn?.bpm
        p.bpmB = bAn?.bpm
        p.keyA = aAn?.key
        p.keyB = bAn?.key
        if let g = aAn, g.beatMatchable, let beat = g.beat {
            let at = g.beatAt(pos + 0.3, up: true)
            if at + beat * 0.5 < durA - 0.1 {
                p.style = .echo
                p.title = "Echo out"
                p.mixStart = at
                p.overlap = beat * 0.5
                p.bEntryOffset = p.overlap
                p.tail = beat * 5
                p.echoTime = min(1.5, beat * 0.75)
                p.beat = beat
                if let gB = bAn, gB.beatMatchable {
                    var e = gB.barAt(leadB, up: true)
                    if let bar = gB.bar, e - leadB > bar * 0.6 { e -= bar }
                    p.bStart = max(0, e)
                }
            }
        }
        if p.mixStart + p.overlap > durA - 0.05 {
            p.style = .crossfade
            p.title = "Quick crossfade"
            p.mixStart = pos + 0.1
            p.overlap = max(0.05, min(1.2, durA - pos - 0.15))
            p.bEntryOffset = 0
            p.tail = 0
        }
        p.steps = steps(p, a: a, b: b)
        return p
    }

    /// "Mix now": let the playing song run on for a few more seconds, then do a short proper mix that
    /// starts on a bar line — beat-matched when both songs allow it.
    static func soon(a: Track, aAn: Analysis?, pos: Double, durA: Double, b: Track, bAn: Analysis?,
                     skipSilence: Bool, beatMatch: Bool, maxStretch: Double, lead: Double = 6) -> MixPlan {
        let leadB = skipSilence ? max(0, (bAn?.leadIn ?? 0) - 0.03) : 0
        var p = MixPlan(style: .crossfade, title: "Crossfade", mixStart: pos + lead * 0.6, overlap: 4, bStart: leadB)
        p.bpmA = aAn?.bpm
        p.bpmB = bAn?.bpm
        p.keyA = aAn?.key
        p.keyB = bAn?.key
        p.keyFit = Camelot.compat(aAn?.key, bAn?.key)
        let hit = aAn?.tailHit.flatMap { $0 > pos + 2 ? $0 : nil }
        p.aCut = hit
        let room = min(durA - 0.3, (hit ?? durA) - 0.2)
        let gA: Analysis? = aAn?.beatMatchable == true ? aAn : nil
        let gB: Analysis? = bAn?.beatMatchable == true ? bAn : nil

        // where B comes in: its first bar of music
        var entry = leadB
        if let gB, let bar = gB.bar {
            var e = gB.barAt(leadB, up: true)
            if e - leadB > bar * 0.6 { e -= bar }
            if e < 0 { e += bar }
            entry = e
        }

        var rate: Double?
        if beatMatch, let ba = gA?.bpm, let bb = gB?.bpm {
            var r = ba / bb
            if r > 1.45 { r /= 2 } else if r < 0.69 { r *= 2 }
            if abs(r - 1) <= maxStretch { rate = r }
        }

        if let gA, let beat = gA.beat, let bar = gA.bar {
            // the first bar line at least `lead` seconds away; a 4-bar phrase line if one is close
            var start = gA.barAt(pos + lead, up: true)
            if let d = gA.downbeat {
                let phrase = bar * 4
                let ph = d + ceil((pos + lead - d) / phrase) * phrase
                if ph - start <= bar * 1.01 { start = ph }
            }
            if let rate, gB != nil {
                for beats in (beat * 16 <= 9 ? [16, 8] : [8]) {
                    let len = Double(beats) * beat
                    guard start + len <= room else { continue }
                    p.style = .blend
                    p.mixStart = start
                    p.overlap = len
                    p.bStart = entry
                    p.rate = rate
                    p.beats = beats
                    p.beat = beat
                    let bars = max(1, beats / 4)
                    p.swapAt = Double(max(1, Int((Double(bars) / 2).rounded()))) / Double(bars)
                    p.midSwapAt = p.swapAt
                    p.keySafe = (p.keyFit ?? 1) >= 0.6
                    p.rateReturn = abs(rate - 1) > 0.002 ? beat * 16 : 0
                    p.exitKind = "phrase"
                    p.title = title(p)
                    p.steps = steps(p, a: a, b: b)
                    return p
                }
            }
            // no beat-match: echo out on the bar line, the next song lands on its first beat
            var at = start
            if at + beat * 2 > room { at = gA.beatAt(pos + min(lead, 2), up: true) }
            if at + beat * 2 <= room {
                p.style = .echo
                p.mixStart = at
                p.overlap = beat * 2
                p.bEntryOffset = p.overlap
                p.tail = beat * 6
                p.echoTime = min(1.5, beat * 0.75)
                p.beat = beat
                p.bStart = entry
                p.title = "Echo out"
                p.steps = steps(p, a: a, b: b)
                return p
            }
        }
        if p.mixStart + p.overlap > room {
            p.mixStart = pos + 0.1
            p.overlap = max(0.05, min(1.5, durA - pos - 0.15))
        }
        p.title = "Crossfade · \(Int(p.overlap.rounded()))s"
        p.steps = steps(p, a: a, b: b)
        return p
    }

    static func title(_ p: MixPlan) -> String {
        var s: String
        switch p.style {
        case .blend: s = (p.beats >= 32 ? "Long blend" : "Blend") + " · \(p.beats) beats"
        case .filter: s = "Filter fade"
        case .fadeUnder: s = "Fade under"
        case .echo: s = "Echo out"
        case .cut: s = "Cut on the 1"
        case .washout: s = "Filter washout"
        case .brake: s = "Vinyl brake"
        case .crossfade: s = "Crossfade"
        case .gapless: s = "Gapless"
        case .custom: s = "Custom curves"
        }
        if p.enterKind == "drop", p.style != .gapless, p.style != .crossfade { s += " → drop" }
        return s
    }

    static func steps(_ p: MixPlan, a: Track, b: Track) -> [String] {
        let A = "“\(a.title)”", B = "“\(b.title)”"
        let bars = max(1, p.beats / 4)
        switch p.style {
        case .blend:
            var s = ["Start \(B) under \(A) with its bass cut and its highs soft"]
            if let t = p.tempoText, let bpm = p.bpmA {
                s.append("Lock \(B) to \(Int(bpm.rounded())) BPM (\(t), pitch kept)")
            } else if let bpm = p.bpmA {
                s.append("Both songs are at \(Int(bpm.rounded())) BPM, beats locked")
            }
            s.append("Swap the basses on bar \(max(1, Int((Double(bars) * p.swapAt).rounded())) + 1) of \(bars)")
            if !p.keySafe { s.append("Keys clash, so hold back \(B)’s mids until the swap") }
            s.append("Fade \(A) out with a rising high-pass")
            if p.rateReturn > 0 { s.append("Ease \(B) back to its own tempo over 16 beats") }
            return s
        case .filter:
            return ["Close a low-pass filter on \(A)", "Open \(B) up from a high-pass", "Tempos are too far apart to beat-match, so the filters hide the change"]
        case .fadeUnder:
            return ["\(A) fades out on its own", "Slide \(B) in underneath it"]
        case .echo:
            return ["Feed \(A) into a tempo-synced echo", "Cut \(A) on the beat and let the echo ring out", "Drop \(B) in on the 1"]
        case .washout:
            return ["Sweep a high-pass up through \(A) for \(max(1, p.beats / 4)) bars", "Wash it out into the echo", "Drop \(B) in on the 1"]
        case .brake:
            return ["Stop \(A) like a turntable losing power", "Drop \(B) in on the 1"]
        case .cut:
            return ["Hard cut from \(A) to \(B) right on the downbeat"]
        case .crossfade:
            return ["Fade \(A) out", "Fade \(B) in at the same time"]
        case .gapless:
            return ["Start \(B) the moment \(A) ends"]
        case .custom:
            return customSteps(p, a: a, b: b)
        }
    }
}

/// The knob positions of both decks at time `t` (seconds since the move started).
enum MixPerformer {
    static func seg(_ t: Double, _ s: Double, _ d: Double) -> Float {
        if d <= 0 { return t >= s ? 1 : 0 }
        return Float(clamp((t - s) / d, 0, 1))
    }
    static func lerp(_ a: Float, _ b: Float, _ x: Float) -> Float { a + (b - a) * x }
    static func fadeIn(_ x: Float) -> Float { sinf(x * .pi / 2) }
    static func fadeOut(_ x: Float) -> Float { cosf(x * .pi / 2) }
    static func sweep(_ from: Float, _ to: Float, _ x: Float) -> Float { from * powf(to / from, x) }
    static func smooth(_ x: Float) -> Float { x * x * (3 - 2 * x) }

    static func knobs(_ p: MixPlan, t: Double) -> (a: Knobs, b: Knobs) {
        if p.style == .custom { return customKnobs(p, t: t) }
        var A = Knobs(), B = Knobs()
        let D = max(0.03, p.overlap)
        let beat = p.beat
        let r = Float(p.rate)
        B.rate = r
        switch p.style {
        case .gapless:
            A.fader = fadeOut(seg(t, 0, D))
        case .crossfade:
            let x = seg(t, 0, D)
            A.fader = fadeOut(x)
            B.fader = fadeIn(x)
        case .blend:
            let sw = D * p.swapAt, mid = D * p.midSwapAt
            // while both play, each sits ~2 dB down so the sum doesn't hit the limiter
            A.fader = t < D * 0.5 ? lerp(1, 0.8, seg(t, D * 0.1, D * 0.3)) : 0.8 * fadeOut(seg(t, D * 0.55, D * 0.45))
            A.low = lerp(0, Knobs.kill, seg(t, sw, 0.12))
            A.mid = lerp(0, -5, seg(t, mid, beat))
            A.high = lerp(0, -8, seg(t, D * 0.65, D * 0.35))
            A.hp = sweep(10, 180, seg(t, D * 0.6, D * 0.4))
            B.fader = t < D * 0.7 ? 0.8 * fadeIn(seg(t, 0, D * 0.3)) : lerp(0.8, 1, seg(t, D * 0.7, D * 0.3))
            B.low = lerp(Knobs.kill, 0, seg(t, sw, 0.12))
            B.high = lerp(-9, 0, seg(t, D * 0.1, D * 0.4))
            B.mid = p.keySafe ? 0 : lerp(-7, 0, seg(t, mid, beat))
            if p.rateReturn > 0 { B.rate = lerp(r, 1, smooth(seg(t, D, p.rateReturn))) }
        case .filter:
            A.lp = sweep(20000, 250, seg(t, 0, D))
            A.fader = fadeOut(seg(t, D * 0.55, D * 0.45))
            B.hp = sweep(1500, 10, seg(t, D * 0.15, D * 0.85))
            B.fader = fadeIn(seg(t, 0, D * 0.5))
        case .fadeUnder:
            A.fader = fadeOut(seg(t, D * 0.6, D * 0.4))
            B.fader = fadeIn(seg(t, 0, D * 0.7))
            B.low = lerp(-20, 0, seg(t, D * 0.3, D * 0.4))
        case .echo:
            if t < D {
                A.echoWet = lerp(0, 30, seg(t, 0, D))
                A.echoFeedback = 35
            } else {
                A.input = 0
                A.echoWet = 100
                A.echoFeedback = 55
                A.fader = fadeOut(seg(t, D, max(0.1, p.tail)))
            }
            // the next song lands with its bass rolling in over a beat, under the echo (instead of all at once)
            B.hp = sweep(160, 10, seg(t, D, max(0.2, beat)))
        case .washout:
            A.hp = sweep(10, 2500, seg(t, 0, D))
            A.echoWet = lerp(0, 35, seg(t, 0, D))
            A.echoFeedback = 45
            if t >= D {
                A.input = 0
                A.echoWet = 100
                A.echoFeedback = 50
                A.fader = fadeOut(seg(t, D, max(0.1, p.tail)))
            }
            B.hp = sweep(160, 10, seg(t, D, max(0.2, beat)))
        case .brake:
            let x = seg(t, 0, D)
            A.spin = lerp(1, 0.25, powf(x, 0.8))
            A.fader = fadeOut(seg(t, D * 0.5, D * 0.5))
        case .cut:
            A.fader = fadeOut(seg(t, 0, D))
        case .custom:
            break
        }
        // whatever the move, the old song is silent before a loud hit at its very end
        if let cut = p.aCut {
            let posA = p.mixStart + t * (p.style == .brake ? 0.6 : 1)
            A.fader *= fadeOut(seg(posA, cut - 0.8, 0.65))
        }
        return (A, B)
    }
}

/// A transition in progress, shared between the player (main thread) and the automation thread.
final class ActiveMix {
    let plan: MixPlan
    let a: Deck
    let b: Deck
    let hostStart: Double          // host-clock seconds when the playing song reaches plan.mixStart
    var handedOver = false
    var aStopped = false
    var drift: Double = 0          // beat-lock error, smoothed
    /// the incoming song's position a moment ago (to notice it isn't actually playing)
    var bProbe: (pos: Double, at: Double)?
    var rescued = false
    var nudge: Double = 1          // beat-lock tempo correction, eased

    init(plan: MixPlan, a: Deck, b: Deck, hostStart: Double) {
        self.plan = plan
        self.a = a
        self.b = b
        self.hostStart = hostStart
    }

    var elapsed: Double { HostClock.now - hostStart }
}

/// Moves the knobs 100 times a second on its own thread, and keeps the two songs' beats locked.
final class Automator {
    private let queue = DispatchQueue(label: "player.automation", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private let lock = NSLock()
    private var mix: ActiveMix?
    private var lastLock: Double = 0

    func run(_ m: ActiveMix) {
        lock.lock()
        mix = m
        lock.unlock()
        if timer == nil {
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(2))
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
        }
    }

    func stop() {
        lock.lock()
        mix = nil
        lock.unlock()
        timer?.cancel()
        timer = nil
    }

    private func tick() {
        lock.lock()
        let m = mix
        lock.unlock()
        guard let m else { return }
        let p = m.plan
        let t = m.elapsed
        var (ka, kb) = MixPerformer.knobs(p, t: t)
        if !m.aStopped { m.a.apply(ka) }
        // beat lock: nudge the next song's tempo so its beats stay on the playing song's beats
        if p.beatMatched, t > p.bEntryOffset + 0.5, t < p.overlap - 0.05, m.b.isPlaying {
            let now = HostClock.now
            // positions are only known to a render buffer or so, so the error is averaged over a couple
            // of seconds and only a real drift is corrected, slowly (a wobbling tempo sounds awful)
            if now - lastLock > 0.1 {
                lastLock = now
                let expected = p.bStart + (m.a.position - (p.mixStart + p.bEntryOffset)) * p.rate
                let err = m.b.position - expected
                if abs(err) < 0.2 { m.drift = m.drift * 0.95 + err * 0.05 }
            }
            if abs(m.drift) > 0.012 {
                let want = 1 - clamp((abs(m.drift) - 0.008) * (m.drift > 0 ? 0.4 : -0.4), -0.004, 0.004)
                m.nudge = m.nudge * 0.97 + want * 0.03
            } else {
                m.nudge = m.nudge * 0.97 + 0.03
            }
            kb.rate *= Float(m.nudge)
        }
        _ = ka
        m.b.apply(kb)
    }
}
