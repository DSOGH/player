import AVFoundation

/// Every knob on one deck. The mixer sets these many times a second during a transition.
struct Knobs: Equatable {
    var input: Float = 1          // before the echo (cut this and the echo rings on)
    var fader: Float = 1          // channel fader
    var low: Float = 0            // dB
    var mid: Float = 0            // dB
    var high: Float = 0           // dB
    var hp: Float = 10            // high-pass Hz (10 = off)
    var lp: Float = 20000         // low-pass Hz (20000 = off)
    var echoWet: Float = 0        // 0…100
    var echoFeedback: Float = 0   // 0…100
    var rate: Float = 1           // tempo (pitch kept)
    var pitch: Float = 0          // cents

    static let neutral = Knobs()
    static let kill: Float = -40
}

enum HostClock {
    static var now: Double { AVAudioTime.seconds(forHostTime: mach_absolute_time()) }
}

/// One deck: player → input gain (+ sample-rate conversion) → tempo → 3-band EQ + filters → echo → fader
final class Deck {
    let player = AVAudioPlayerNode()
    let input = AVAudioMixerNode()
    let timePitch = AVAudioUnitTimePitch()
    let eq = AVAudioUnitEQ(numberOfBands: 5)
    let delay = AVAudioUnitDelay()
    let fader = AVAudioMixerNode()
    let name: String

    private(set) var file: AVAudioFile?
    private(set) var track: Track?
    private(set) var url: URL?
    private(set) var segmentStart: Double = 0
    private var pausedAt: Double?
    private var token = 0
    private var playerFormat: AVAudioFormat?
    private let maxLP: Float
    var analysis: Analysis?
    var onEnd: ((Deck) -> Void)?

    init(name: String, engine: AVAudioEngine, format: AVAudioFormat) {
        self.name = name
        maxLP = Float(min(20000, format.sampleRate / 2 - 500))
        for n in [player, input, timePitch, eq, delay, fader] as [AVAudioNode] { engine.attach(n) }
        engine.connect(player, to: input, format: format)
        playerFormat = format
        engine.connect(input, to: timePitch, format: format)
        engine.connect(timePitch, to: eq, format: format)
        engine.connect(eq, to: delay, format: format)
        engine.connect(delay, to: fader, format: format)

        let b = eq.bands
        b[0].filterType = .lowShelf; b[0].frequency = 180; b[0].gain = 0
        b[1].filterType = .parametric; b[1].frequency = 1000; b[1].bandwidth = 2.0; b[1].gain = 0
        b[2].filterType = .highShelf; b[2].frequency = 4500; b[2].gain = 0
        b[3].filterType = .highPass; b[3].frequency = 10; b[3].bandwidth = 0.5
        b[4].filterType = .lowPass; b[4].frequency = maxLP; b[4].bandwidth = 0.5
        for band in b { band.bypass = false }
        delay.delayTime = 0.375
        delay.feedback = 0
        delay.lowPassCutoff = 9000
        delay.wetDryMix = 0
        timePitch.overlap = 12
        apply(.neutral)
    }

    var duration: Double {
        guard let f = file else { return track?.duration ?? 0 }
        return Double(f.length) / f.processingFormat.sampleRate
    }

    var isLoaded: Bool { file != nil }

    /// where the deck is in its song (seconds)
    var position: Double {
        if let p = pausedAt { return p }
        guard player.isPlaying, let nt = player.lastRenderTime, let pt = player.playerTime(forNodeTime: nt) else {
            return segmentStart
        }
        return segmentStart + max(0, Double(pt.sampleTime) / pt.sampleRate)
    }

    func load(url: URL, track: Track, engine: AVAudioEngine) throws {
        stop()
        let f = try AVAudioFile(forReading: url)
        if playerFormat != f.processingFormat {
            engine.disconnectNodeOutput(player)
            engine.connect(player, to: input, format: f.processingFormat)
            playerFormat = f.processingFormat
        }
        file = f
        self.track = track
        self.url = url
        segmentStart = 0
        pausedAt = 0
    }

    func unload() {
        stop()
        file = nil
        track = nil
        url = nil
        analysis = nil
    }

    /// queue the song from `seconds` (doesn't start playing)
    func schedule(from seconds: Double) {
        guard let f = file else { return }
        token += 1
        let t = token
        player.stop()
        let sr = f.processingFormat.sampleRate
        let start = AVAudioFramePosition(clamp(seconds, 0, max(0, duration - 0.05)) * sr)
        let count = AVAudioFrameCount(max(1, f.length - start))
        segmentStart = Double(start) / sr
        pausedAt = segmentStart
        player.scheduleSegment(f, startingFrame: start, frameCount: count, at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.token == t else { return }
                self.onEnd?(self)
            }
        }
    }

    func play(at host: Double? = nil) {
        pausedAt = nil
        if let host {
            player.play(at: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: host)))
        } else {
            player.play()
        }
    }

    func pause() {
        let p = position
        player.pause()
        pausedAt = p
    }

    func stop() {
        token += 1
        player.stop()
        pausedAt = segmentStart
    }

    var isPlaying: Bool { player.isPlaying && pausedAt == nil }

    func apply(_ k: Knobs) {
        input.outputVolume = k.input
        fader.outputVolume = k.fader
        let b = eq.bands
        b[0].gain = k.low
        b[1].gain = k.mid
        b[2].gain = k.high
        b[3].frequency = clamp(k.hp, 10, 16000)
        b[4].frequency = clamp(k.lp, 40, maxLP)
        delay.wetDryMix = k.echoWet
        delay.feedback = k.echoFeedback
        if timePitch.rate != k.rate { timePitch.rate = clamp(k.rate, 1 / 32, 32) }
        if timePitch.pitch != k.pitch { timePitch.pitch = k.pitch }
    }

    func setLevel(_ db: Float) { eq.globalGain = clamp(db, -24, 12) }
}

/// Two decks into a master bus: master → 10-band EQ → limiter → output.
final class MixEngine {
    let engine = AVAudioEngine()
    let master = AVAudioMixerNode()
    let masterEQ = AVAudioUnitEQ(numberOfBands: 10)
    let limiter: AVAudioUnitEffect
    let format: AVAudioFormat
    private(set) var decks: [Deck] = []

    init() {
        let session = AVAudioSession.sharedInstance()
        // (activated only when playback starts, so opening the app doesn't stop other apps' audio)
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
        var sr = session.sampleRate
        if sr < 8000 { sr = 44100 }
        format = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2)!
        let desc = AudioComponentDescription(componentType: kAudioUnitType_Effect,
                                             componentSubType: kAudioUnitSubType_PeakLimiter,
                                             componentManufacturer: kAudioUnitManufacturer_Apple,
                                             componentFlags: 0, componentFlagsMask: 0)
        limiter = AVAudioUnitEffect(audioComponentDescription: desc)

        engine.attach(master)
        engine.attach(masterEQ)
        engine.attach(limiter)
        decks = [Deck(name: "A", engine: engine, format: format), Deck(name: "B", engine: engine, format: format)]
        for d in decks {
            engine.connect(d.fader, to: master, fromBus: 0, toBus: master.nextAvailableInputBus, format: format)
        }
        engine.connect(master, to: masterEQ, format: format)
        engine.connect(masterEQ, to: limiter, format: format)
        engine.connect(limiter, to: engine.mainMixerNode, format: format)
        for (i, band) in masterEQ.bands.enumerated() {
            band.filterType = .parametric
            band.frequency = EQPreset.bands[i]
            band.bandwidth = 1.0
            band.gain = 0
            band.bypass = false
        }
        masterEQ.bypass = true
        engine.prepare()
    }

    func start() throws {
        if !engine.isRunning {
            try AVAudioSession.sharedInstance().setActive(true)
            try engine.start()
        }
    }

    func setEQ(on: Bool, gains: [Float]) {
        masterEQ.bypass = !on
        for (i, band) in masterEQ.bands.enumerated() where i < gains.count { band.gain = gains[i] }
    }

    /// ducking for the DJ voice
    var duck: Float {
        get { master.outputVolume }
        set { master.outputVolume = newValue }
    }

    /// soft pause / fade-on-skip
    var volume: Float {
        get { engine.mainMixerNode.outputVolume }
        set { engine.mainMixerNode.outputVolume = newValue }
    }
}

/// Smooth value changes driven by a display-rate timer (used for ducking and soft pause).
final class Glide {
    private var timer: Timer?
    func run(from: Float, to: Float, duration: Double, set: @escaping (Float) -> Void, done: (() -> Void)? = nil) {
        timer?.invalidate()
        let start = Date()
        if duration <= 0 {
            set(to)
            done?()
            return
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1 / 60, repeats: true) { [weak self] t in
            let x = Float(min(1, Date().timeIntervalSince(start) / duration))
            let eased = x * x * (3 - 2 * x)
            set(from + (to - from) * eased)
            if x >= 1 {
                t.invalidate()
                self?.timer = nil
                done?()
            }
        }
    }
    func cancel() {
        timer?.invalidate()
        timer = nil
    }
}
