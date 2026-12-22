import AVFoundation

/// Voice services sometimes leave the start of a breath at the very end of a line, cut off mid-sound,
/// which sounds like a sharp little gasp. This takes it off, trims the silence and fades the end out softly.
enum VoiceTrim {
    /// Writes a cleaned copy of `src` to `out` (a .caf). `speechEnd`: where the last word ends, in seconds, when the
    /// voice service said so. nil if the file couldn't be read or written.
    static func clean(_ src: URL, to out: URL, speechEnd: Double? = nil) -> URL? {
        guard let file = try? AVAudioFile(forReading: src) else { return nil }
        let format = file.processingFormat
        let total = AVAudioFrameCount(file.length)
        guard total > 0, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: total) else { return nil }
        do { try file.read(into: buf) } catch { return nil }
        guard let ch = buf.floatChannelData else { return nil }
        let n = Int(buf.frameLength), chans = Int(format.channelCount)
        let win = max(1, Int(format.sampleRate * 0.01))   // 10 ms
        let count = n / win
        guard count > 30, chans > 0 else { return nil }

        var rms = [Float](repeating: 0, count: count)
        for w in 0..<count {
            var sum: Float = 0
            for c in 0..<chans {
                let p = ch[c]
                for i in (w * win)..<((w + 1) * win) { sum += p[i] * p[i] }
            }
            rms[w] = (sum / Float(win * chans)).squareRoot()
        }
        let peak = rms.max() ?? 0
        guard peak > 0.002 else { return nil }

        var end = count
        let fadeMs: Int
        if let speechEnd, speechEnd > 0.2, Int(speechEnd * 100) < count {
            // we know where the last word ends: let its sound die away naturally (up to a quarter second), and stop at the
            // first real quiet after it, so a breath or a half-started sound after it never gets in
            var w = Int(speechEnd * 100)
            let limit = min(count, w + 25)
            while w < limit, rms[w] > peak * 0.035 { w += 1 }
            end = min(count, w + 4)
            fadeMs = 90
        } else {
            // no timings: only trailing quiet comes off, plus a breath that's clearly a breath
            while end > 1, rms[end - 1] < peak * 0.02 { end -= 1 }
            let quiet = peak * 0.06
            let tail = rms[max(0, end - 2)..<end].max() ?? 0
            let after: Float = end < count ? rms[end] : 0
            let chopped = tail > peak * 0.12 && after < peak * 0.01
            var i = end - 1
            while i > 0, rms[i] < quiet { i -= 1 }
            while i > 0, rms[i] >= quiet { i -= 1 }
            let gapEnd = i + 1
            var gapStart = i
            while gapStart > 0, rms[gapStart - 1] < quiet { gapStart -= 1 }
            let gap = gapEnd - gapStart, seg = end - gapEnd
            let segMax = seg > 0 ? (rms[gapEnd..<end].max() ?? 0) : 0
            // longer than the last bit of a word like "it" or "up" (those are short), and either cut off or breath-quiet
            if gapStart > count / 3, seg >= 10, seg <= 40, (chopped && gap >= 3) || segMax < peak * 0.08 {
                end = min(count, gapStart + 3)
            }
            fadeMs = chopped ? 120 : 80
        }

        let keep = min(n, end * win)
        let fade = min(keep, Int(format.sampleRate) * fadeMs / 1000)
        let pad = Int(format.sampleRate * 0.15)
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(keep + pad)),
              let oc = outBuf.floatChannelData else { return nil }
        outBuf.frameLength = AVAudioFrameCount(keep + pad)
        for c in 0..<chans {
            let src = ch[c], dst = oc[c]
            for k in 0..<keep { dst[k] = src[k] }
            for k in 0..<fade {
                // a smooth (cosine) fade over the last moment
                let x = Float(k) / Float(max(1, fade))
                dst[keep - fade + k] *= 0.5 * (1 + cos(.pi * x))
            }
            for k in keep..<(keep + pad) { dst[k] = 0 }
        }
        try? FileManager.default.removeItem(at: out)
        guard let w = try? AVAudioFile(forWriting: out, settings: format.settings, commonFormat: format.commonFormat,
                                       interleaved: format.isInterleaved) else { return nil }
        do { try w.write(from: outBuf) } catch { return nil }
        return out
    }
}
