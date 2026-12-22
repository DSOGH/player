import AVFoundation

/// Voice services sometimes leave the start of a breath at the very end of a line, cut off mid-sound,
/// which sounds like a sharp little gasp. This takes it off, trims the silence and fades the end out softly.
enum VoiceTrim {
    /// Writes a cleaned copy of `src` to `out` (a .caf). nil if the file couldn't be read or written.
    static func clean(_ src: URL, to out: URL) -> URL? {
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
        let quiet = peak * 0.06

        // where the sound really ends
        var end = count
        while end > 1, rms[end - 1] < peak * 0.02 { end -= 1 }
        // stopped dead in the middle of a sound? (speech fades away; a chopped breath doesn't)
        let tail = rms[max(0, end - 2)..<end].max() ?? 0
        let after: Float = end < count ? rms[end] : 0
        let chopped = tail > peak * 0.12 && after < peak * 0.01

        // the last little sound after the last pause
        var i = end - 1
        while i > 0, rms[i] < quiet { i -= 1 }
        while i > 0, rms[i] >= quiet { i -= 1 }
        let gapEnd = i + 1
        var gapStart = i
        while gapStart > 0, rms[gapStart - 1] < quiet { gapStart -= 1 }
        let gap = gapEnd - gapStart, seg = end - gapEnd
        let segMax = seg > 0 ? (rms[gapEnd..<end].max() ?? 0) : 0
        var fadeMs = 60
        if gapStart > count / 3, seg > 0, seg <= 40 {
            // a breath: cut off at the end, or quiet and breathy (a word ending in "t" or "d" is short and comes
            // right after a tiny gap, so it stays)
            if (chopped && gap >= 2) || (gap >= 5 && seg >= 10 && segMax < peak * 0.3) || (seg >= 8 && segMax < peak * 0.08) {
                end = min(count, gapStart + 2)
                fadeMs = 40
            }
        } else if chopped {
            fadeMs = 120   // nothing to cut cleanly: at least don't stop dead
        }

        let keep = min(n, end * win)
        let fade = min(keep, Int(format.sampleRate) * fadeMs / 1000)
        let pad = Int(format.sampleRate * 0.12)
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
