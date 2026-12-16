import Accelerate
import AVFoundation

enum AnalyzerError: Error { case empty }

/// Real FFT (vDSP) returning the power spectrum.
final class FFT {
    let n: Int
    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private var window: [Float]
    private var windowed: [Float]
    private var re: [Float]
    private var im: [Float]
    private(set) var power: [Float]

    init(n: Int) {
        self.n = n
        log2n = vDSP_Length(log2(Double(n)).rounded())
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        var w = [Float](repeating: 0, count: n)
        vDSP_hann_window(&w, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        window = w
        windowed = [Float](repeating: 0, count: n)
        re = [Float](repeating: 0, count: n / 2)
        im = [Float](repeating: 0, count: n / 2)
        power = [Float](repeating: 0, count: n / 2)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    func run(_ input: UnsafePointer<Float>) {
        let half = n / 2
        vDSP_vmul(input, 1, window, 1, &windowed, 1, vDSP_Length(n))
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBytes { raw in
                    let cp = raw.bindMemory(to: DSPComplex.self)
                    vDSP_ctoz(cp.baseAddress!, 2, &split, 1, vDSP_Length(half))
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                power.withUnsafeMutableBufferPointer { pp in
                    vDSP_zvmags(&split, 1, pp.baseAddress!, 1, vDSP_Length(half))
                }
            }
        }
    }
}

/// Measures a song: tempo and a beat grid (with bar lines), musical key, loudness, silence at
/// both ends, fade-outs, outros and drops. Runs on a background thread, about a second a song.
enum Analyzer {
    static func analyze(url: URL, full: Bool) throws -> Analysis {
        let file = try AVAudioFile(forReading: url)
        let fmt = file.processingFormat
        let sr = fmt.sampleRate
        let chs = Int(fmt.channelCount)
        let total = file.length
        guard total > 0, chs > 0, sr > 0,
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 65536) else { throw AnalyzerError.empty }
        // mono, roughly 11 kHz (plenty for beats and keys)
        let factor = max(1, Int((sr / 11025).rounded()))
        let dsr = sr / Double(factor)
        var mono = [Float]()
        mono.reserveCapacity(Int(total) / factor + 16)
        var acc: Float = 0
        var cnt = 0
        let inv = 1 / Float(chs * factor)
        while file.framePosition < total {
            try file.read(into: buf)
            let n = Int(buf.frameLength)
            if n == 0 { break }
            guard let ch = buf.floatChannelData else { break }
            for i in 0..<n {
                var s: Float = 0
                for c in 0..<chs { s += ch[c][i] }
                acc += s
                cnt += 1
                if cnt == factor {
                    mono.append(acc * inv)
                    acc = 0
                    cnt = 0
                }
            }
        }
        return analyzeMono(mono, sr: dsr, duration: Double(total) / sr, full: full)
    }

    private static func interp(_ arr: [Float], _ t: Double) -> Float {
        let i = Int(t)
        guard i >= 0, i + 1 < arr.count else { return 0 }
        let f = Float(t - Double(i))
        return arr[i] * (1 - f) + arr[i + 1] * f
    }

    static func analyzeMono(_ x: [Float], sr: Double, duration: Double, full: Bool) -> Analysis {
        let N = x.count
        var a = Analysis(duration: duration, musicEnd: duration)
        a.full = full
        guard N > Int(sr * 4) else { return a }

        // ---- energy (dB per 0.5 s) ----
        let win = max(1, Int(sr * Analysis.hop))
        var energy = [Float]()
        energy.reserveCapacity(N / win + 1)
        var blocks = [Float]()
        let blk = max(1, Int(sr * 0.01))
        x.withUnsafeBufferPointer { p in
            let base = p.baseAddress!
            var i = 0
            while i < N {
                let len = min(win, N - i)
                var ms: Float = 0
                vDSP_measqv(base + i, 1, &ms, vDSP_Length(len))
                energy.append(10 * log10f(ms + 1e-10))
                i += len
            }
            i = 0
            while i + blk <= N {
                var ms: Float = 0
                vDSP_measqv(base + i, 1, &ms, vDSP_Length(blk))
                blocks.append(ms)
                i += blk
            }
        }
        a.energy = energy

        // ---- silence at both ends ----
        let maxB = blocks.max() ?? 0
        let thr = max(maxB * powf(10, -48 / 10), 1e-8)
        if let first = blocks.firstIndex(where: { $0 > thr }) { a.leadIn = max(0, Double(first) * 0.01 - 0.02) }
        if let last = blocks.lastIndex(where: { $0 > thr }) { a.musicEnd = min(duration, Double(last + 1) * 0.01 + 0.05) }

        // ---- loudness (gated, so quiet intros don't count) ----
        let maxE = energy.max() ?? -60
        var sum = 0.0
        var c = 0
        for e in energy where e > maxE - 25 {
            sum += pow(10, Double(e) / 10)
            c += 1
        }
        a.loudness = c > 0 ? 10 * log10(sum / Double(c)) : Double(maxE)

        // ---- onsets (spectral flux, with the low end counted twice for the kick) ----
        let n = 1024, hop = 128
        let frames = N >= n ? (N - n) / hop + 1 : 0
        let fps = sr / Double(hop)
        let centre = Double(n) / 2 / sr
        var flux = [Float](repeating: 0, count: frames)
        var low = [Float](repeating: 0, count: frames)
        let binHz = sr / Double(n)
        let maxBin = min(n / 2 - 1, Int(5000 / binHz))
        let lowBin = max(2, Int(160 / binHz))
        let fft = FFT(n: n)
        var prev = [Float](repeating: 0, count: n / 2)
        var cur = [Float](repeating: 0, count: n / 2)
        let scale = 1000 / Float(n)
        x.withUnsafeBufferPointer { p in
            let base = p.baseAddress!
            for f in 0..<frames {
                fft.run(base + f * hop)
                var s: Float = 0, sl: Float = 0
                fft.power.withUnsafeBufferPointer { pw in
                    for k in 1...maxBin {
                        let v = logf(1 + scale * sqrtf(pw[k]))
                        cur[k] = v
                        let d = v - prev[k]
                        if d > 0 {
                            s += d
                            if k <= lowBin { sl += d }
                        }
                    }
                }
                swap(&prev, &cur)
                flux[f] = s
                low[f] = sl
            }
        }
        // remove the local average → onset strength
        var o = [Float](repeating: 0, count: frames)
        if frames > 0 {
            let w = max(1, Int(fps * 0.15))
            var ps = [Double](repeating: 0, count: frames + 1)
            for i in 0..<frames { ps[i + 1] = ps[i] + Double(flux[i] + low[i]) }
            for i in 0..<frames {
                let lo = max(0, i - w), hi = min(frames, i + w + 1)
                let mean = (ps[hi] - ps[lo]) / Double(hi - lo)
                o[i] = max(0, Float(Double(flux[i] + low[i]) - mean))
            }
        }

        // ---- tempo ----
        let minLag = Int(fps * 60 / 200)
        let maxLag = Int(fps * 60 / 55) + 2
        if frames > maxLag * 6 {
            var acf = [Float](repeating: 0, count: 2 * maxLag + 2)
            o.withUnsafeBufferPointer { p in
                let base = p.baseAddress!
                for L in max(1, minLag)..<acf.count where L < frames {
                    var d: Float = 0
                    vDSP_dotpr(base, 1, base + L, 1, &d, vDSP_Length(frames - L))
                    acf[L] = d / Float(frames - L)
                }
            }
            var bestB = 120.0
            var bestS: Float = -1
            for bpm in stride(from: 60.0, through: 200.0, by: 0.25) {
                let lag = fps * 60 / bpm
                var v = interp(acf, lag) + 0.5 * interp(acf, lag * 2)
                v *= Float(exp(-0.5 * pow(log2(bpm / 118) / 0.65, 2)))
                if v > bestS {
                    bestS = v
                    bestB = bpm
                }
            }
            // fit one steady grid to the whole song: exact tempo and where the beats fall
            func comb(_ period: Double, _ phase: Double) -> Float {
                var s: Float = 0
                var t = phase
                var k = 0
                let end = Double(frames - 1)
                while t < end {
                    s += interp(o, t)
                    t += period
                    k += 1
                }
                return k > 0 ? s / Float(k) : 0
            }
            var best: (s: Float, bpm: Double, ph: Double) = (-1, bestB, 0)
            for bpm in stride(from: bestB * 0.97, through: bestB * 1.03, by: 0.05) {
                let period = fps * 60 / bpm
                var ph = 0.0
                while ph < period {
                    let cs = comb(period, ph)
                    if cs > best.s { best = (cs, bpm, ph) }
                    ph += 0.5
                }
            }
            let coarse = best
            for bpm in stride(from: coarse.bpm - 0.06, through: coarse.bpm + 0.06, by: 0.005) {
                let period = fps * 60 / bpm
                for dph in stride(from: -1.0, through: 1.0, by: 0.1) {
                    let ph = coarse.ph + dph
                    guard ph >= 0 else { continue }
                    let cs = comb(period, ph)
                    if cs > best.s { best = (cs, bpm, ph) }
                }
            }
            let period = fps * 60 / best.bpm
            var meanC: Float = 0
            var nC = 0
            var ph = 0.0
            while ph < period {
                meanC += comb(period, ph)
                nC += 1
                ph += 0.5
            }
            meanC /= Float(max(1, nC))
            a.confidence = meanC > 0 ? Double(best.s / meanC) : 0

            // the grid above can lock onto the off-beats (hi-hats); the kick decides where the beat is
            var ol = [Float](repeating: 0, count: frames)
            do {
                let w = max(1, Int(fps * 0.15))
                var ps = [Double](repeating: 0, count: frames + 1)
                for i in 0..<frames { ps[i + 1] = ps[i] + Double(low[i]) }
                for i in 0..<frames {
                    let lo = max(0, i - w), hi = min(frames, i + w + 1)
                    ol[i] = max(0, Float(Double(low[i]) - (ps[hi] - ps[lo]) / Double(hi - lo)))
                }
            }
            func combLow(_ ph: Double) -> Float {
                var s: Float = 0
                var t = ph
                var k = 0
                while t < Double(frames - 1) {
                    s += interp(ol, t)
                    t += period
                    k += 1
                }
                return k > 0 ? s / Float(k) : 0
            }
            var phase = best.ph
            var phaseScore: Float = -1
            for base in [best.ph, (best.ph + period / 2).truncatingRemainder(dividingBy: period)] {
                for dph in stride(from: -3.0, through: 3.0, by: 0.25) {
                    var ph = base + dph
                    if ph < 0 { ph += period }
                    let cs = combLow(ph)
                    if cs > phaseScore {
                        phaseScore = cs
                        phase = ph
                    }
                }
            }

            let beat = 60 / best.bpm
            // (+30 ms: measured offset between the onset peak and the start of the kick)
            let firstBeat = phase / fps + centre + 0.03
            // bar lines: the beat of the four with the strongest low end
            var bestJ = 0
            var bestLow: Float = -1
            for j in 0..<4 {
                var s: Float = 0
                var t = phase + Double(j) * period
                while t < Double(frames - 1) {
                    s += interp(low, t)
                    t += period * 4
                }
                if s > bestLow {
                    bestLow = s
                    bestJ = j
                }
            }
            let bar = beat * 4
            var down = (firstBeat + Double(bestJ) * beat).truncatingRemainder(dividingBy: bar)
            if down < 0 { down += bar }
            a.bpm = best.bpm
            a.beat = beat
            a.downbeat = down
        }

        // ---- key (chroma + Krumhansl profiles) ----
        let kn = 8192
        if N > kn * 6 {
            let kfft = FFT(n: kn)
            let kBinHz = sr / Double(kn)
            var pcOfBin = [Int](repeating: -1, count: kn / 2)
            for k in 1..<(kn / 2) {
                let f = Double(k) * kBinHz
                if f >= 60, f <= 2100 {
                    pcOfBin[k] = ((Int((12 * log2(f / 261.6256)).rounded()) % 12) + 12) % 12
                }
            }
            var chroma = [Double](repeating: 0, count: 12)
            x.withUnsafeBufferPointer { p in
                let base = p.baseAddress!
                var i = 0
                while i + kn <= N {
                    kfft.run(base + i)
                    kfft.power.withUnsafeBufferPointer { pw in
                        for k in 1..<(kn / 2) {
                            let pc = pcOfBin[k]
                            if pc >= 0 { chroma[pc] += Double(sqrtf(pw[k])) }
                        }
                    }
                    i += kn
                }
            }
            if chroma.reduce(0, +) > 0 {
                let major: [Double] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
                let minor: [Double] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]
                func corr(_ u: [Double], _ v: [Double]) -> Double {
                    let mu = u.reduce(0, +) / 12, mv = v.reduce(0, +) / 12
                    var num = 0.0, du = 0.0, dv = 0.0
                    for i in 0..<12 {
                        num += (u[i] - mu) * (v[i] - mv)
                        du += (u[i] - mu) * (u[i] - mu)
                        dv += (v[i] - mv) * (v[i] - mv)
                    }
                    let den = sqrt(du * dv)
                    return den > 0 ? num / den : 0
                }
                var bestK: (r: Double, pc: Int, minor: Bool) = (-2, 0, false)
                for pc in 0..<12 {
                    for isMinor in [false, true] {
                        let prof = isMinor ? minor : major
                        let rotated = (0..<12).map { prof[($0 - pc + 12) % 12] }
                        let r = corr(chroma, rotated)
                        if r > bestK.r { bestK = (r, pc, isMinor) }
                    }
                }
                a.key = Camelot.code(pc: bestK.pc, minor: bestK.minor)
                a.keyName = Camelot.names[bestK.pc] + (bestK.minor ? "m" : "")
            }
        }

        findSections(&a)
        return a
    }

    /// Where the energy jumps and falls: outros, drops, fade-outs.
    static func findSections(_ a: inout Analysis) {
        let unit = a.bar ?? 2.0
        var be: [Double] = []
        var times: [Double] = []
        var t = a.downbeat ?? 0
        while t + unit <= a.musicEnd {
            be.append(a.meanEnergy(t, t + unit) ?? -60)
            times.append(t)
            t += unit
        }
        let song = a.songEnergy
        if be.count > 14 {
            var deltas = [Double](repeating: 0, count: be.count)
            for k in 4..<(be.count - 3) {
                let after = (be[k] + be[k + 1] + be[k + 2] + be[k + 3]) / 4
                let before = (be[k - 4] + be[k - 3] + be[k - 2] + be[k - 1]) / 4
                deltas[k] = after - before
            }
            var drops: [Double] = []
            var rises: [Double] = []
            for k in 4..<(be.count - 3) {
                let d = deltas[k]
                let lo = max(4, k - 3), hi = min(be.count - 4, k + 3)
                guard lo <= hi else { continue }
                if d <= -4.5, (lo...hi).allSatisfy({ deltas[$0] >= d }) { drops.append(times[k]) }
                if d >= 4.5, (lo...hi).allSatisfy({ deltas[$0] <= d }) { rises.append(times[k]) }
            }
            a.energyDrops = drops
            a.drop = rises.first { $0 >= max(8, a.leadIn + 4) && $0 <= a.duration * 0.45 }
            a.outroStart = drops.last { $0 > a.duration * 0.6 && (a.meanEnergy($0, a.musicEnd) ?? 0) < song - 3 }
        }
        // fade-out: walk back from the end while the level is clearly under the song's own level
        let e = a.energy
        if e.count > 40 {
            func smooth(_ i: Int) -> Double {
                let lo = max(0, i - 2), hi = min(e.count - 1, i + 2)
                var s = 0.0
                for j in lo...hi { s += Double(e[j]) }
                return s / Double(hi - lo + 1)
            }
            let endIdx = min(e.count - 1, Int(a.musicEnd / Analysis.hop))
            var i = endIdx
            while i > 0, smooth(i) < song - 4 { i -= 1 }
            let start = Double(i) * Analysis.hop
            let len = a.musicEnd - start
            let tail = a.meanEnergy(a.musicEnd - 3, a.musicEnd) ?? 0
            if len >= 4, len <= 30, tail < song - 14 { a.fadeStart = start }
        }
    }
}
