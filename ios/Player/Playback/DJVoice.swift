import AVFoundation

/// An optional radio-style DJ who talks over the intro of the next song (the music ducks under it).
final class DJVoice: NSObject, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var count = 0
    private var spokeIntro = false
    /// true while talking (the player ducks the music)
    var onTalking: ((Bool) -> Void)?

    override init() {
        super.init()
        synth.delegate = self
    }

    private lazy var voice: AVSpeechSynthesisVoice? = {
        let english = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") }
        let ranked = english.sorted { v1, v2 in
            func score(_ v: AVSpeechSynthesisVoice) -> Int {
                var s = v.quality.rawValue * 10
                if v.language == "en-US" { s += 3 }
                if v.language == "en-GB" { s += 2 }
                return s
            }
            return score(v1) > score(v2)
        }
        return ranked.first ?? AVSpeechSynthesisVoice(language: "en-US")
    }()

    var isTalking: Bool { synth.isSpeaking }

    func stop() {
        if synth.isSpeaking { synth.stopSpeaking(at: .word) }
    }

    func reset() {
        count = 0
        spokeIntro = false
    }

    private func say(_ text: String) {
        let u = AVSpeechUtterance(string: text)
        u.voice = voice
        u.rate = 0.5
        u.pitchMultiplier = 1.02
        u.preUtteranceDelay = 0.15
        u.postUtteranceDelay = 0.1
        onTalking?(true)
        synth.speak(u)
    }

    /// First song of a session
    func intro(_ t: Track, mode: VoiceMode) {
        guard mode != .off, !spokeIntro else { return }
        spokeIntro = true
        let lines = [
            "Hey, it's your DJ. I'll keep the music going. Starting with \(t.artist).",
            "Alright, I've got the decks. Let's kick things off with \(t.title), by \(t.artist).",
            "Welcome back. Settle in, here's \(t.artist).",
            "Your DJ here. No skips needed, I've got this. Here's \(t.title).",
        ]
        say(lines.randomElement()!)
    }

    /// After a transition, over the new song's intro
    func afterMix(from prev: Track?, to t: Track, plan: MixPlan?, analysis: Analysis?, mode: VoiceMode) {
        guard mode != .off else { return }
        count += 1
        if mode == .short {
            guard count % 4 == 0 else { return }
            let lines = [
                "\(t.title), \(t.artist).",
                "This is \(t.artist).",
                "Here's \(t.title).",
                "\(t.artist), keeping it going.",
            ]
            say(lines.randomElement()!)
            return
        }
        guard count % 2 == 0 else { return }
        var parts: [String] = []
        if let prev, prev.artist != t.artist, Bool.random() {
            parts.append(["That was \(prev.artist).", "That was \(prev.title).", "Coming out of \(prev.artist)."].randomElement()!)
        }
        parts.append([
            "Now, \(t.artist) with \(t.title).",
            "Here's \(t.title), by \(t.artist).",
            "Next up, \(t.artist).",
            "Let's go to \(t.artist).",
        ].randomElement()!)
        if let plan {
            if plan.style == .blend, let bpm = plan.bpmA, Bool.random() {
                parts.append("Keeping it locked at \(Int(bpm.rounded())) beats per minute.")
            } else if let fit = plan.keyFit, fit >= 0.99, Bool.random() {
                parts.append("Same key. Smooth.")
            } else if let bpmA = plan.bpmA, let bpmB = plan.bpmB, bpmB > bpmA * 1.06 {
                parts.append("Picking up the pace a little.")
            } else if let bpmA = plan.bpmA, let bpmB = plan.bpmB, bpmB < bpmA * 0.94 {
                parts.append("Bringing it down a notch.")
            }
        }
        if t.year > 0, t.year < 2005, Int.random(in: 0..<4) == 0 {
            parts.append("A throwback from \(t.year).")
        }
        say(parts.joined(separator: " "))
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in self?.onTalking?(false) }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in self?.onTalking?(false) }
    }
}
