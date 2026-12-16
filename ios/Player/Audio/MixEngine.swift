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
    var rate: Float = 1           // tempo (beat-matching)
    var spin: Float = 1           // turntable speed: slows tempo and pitch together (vinyl brake)

    static let neutral = Knobs()
    static let kill: Float = -40
}

enum HostClock {
    static var now: Double { AVAudioTime.seconds(forHostTime: mach_absolute_time()) }
}

/// One deck: player → input gain (+ sample-rate conversion) → speed (clean resampling) → key lock
/// (only when it's switched on) → 3-band EQ + filters → echo → fader
final class Deck {
    let player = AVAudioPlayerNode()
    let input = AVAudioMixerNode()
    let varispeed = AVAudioUnitVarispeed()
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
        for n in [player, input, varispeed, timePitch, eq, delay, fader] as [AVAudioNode] { engine.attach(n) }
        engine.connect(player, to: input, format: format)
        playerFormat = format
        engine.connect(input, to: varispeed, format: format)
        engine.connect(varispeed, to: timePitch, format: format)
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
        // the time-stretcher smears the sound, so it's only in the chain when key lock is on
        timePitch.overlap = 32
        timePitch.bypass = true
        apply(.neutral)
    }

    /// keep the key when the tempo changes (time-stretching) instead of turntable-style speed
    var keyLock = false {
        didSet {
            guard keyLock != oldValue else { return }
            timePitch.rate = 1
            varispeed.rate = 1
            timePitch.bypass = !keyLock
            last = nil
        }
    }

    private var last: Knobs?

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

    /// only what changed is touched: re-setting a filter every 10 ms makes it recalculate (and click)
    func apply(_ k: Knobs) {
        let o = last
        if o?.input != k.input { input.outputVolume = k.input }
        if o?.fader != k.fader { fader.outputVolume = k.fader }
        let b = eq.bands
        if o?.low != k.low { b[0].gain = k.low }
        if o?.mid != k.mid { b[1].gain = k.mid }
        if o?.high != k.high { b[2].gain = k.high }
        if o?.hp != k.hp { b[3].frequency = clamp(k.hp, 10, 16000) }
        if o?.lp != k.lp { b[4].frequency = clamp(k.lp, 40, maxLP) }
        if o?.echoWet != k.echoWet { delay.wetDryMix = k.echoWet }
        if o?.echoFeedback != k.echoFeedback { delay.feedback = k.echoFeedback }
        if o?.rate != k.rate || o?.spin != k.spin {
            if keyLock {
                timePitch.rate = clamp(k.rate, 1 / 32, 32)
                varispeed.rate = clamp(k.spin, 0.25, 4)
            } else {
                varispeed.rate = clamp(k.rate * k.spin, 0.25, 4)
            }
        }
        last = k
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
        // nearly all music is 44.1 kHz: mixing at that rate means the songs are never resampled
        // (only the final output is, once, if the hardware runs at 48 kHz)
        try? session.setPreferredSampleRate(44100)
        format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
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
        // a gentler limiter with 1.5 dB of headroom: two songs playing at once add up, and the peaks
        // are caught without pumping or crackling
        AudioUnitSetParameter(limiter.audioUnit, AudioUnitParameterID(kLimiterParam_AttackTime), AudioUnitScope(kAudioUnitScope_Global), 0, 0.006, 0)
        AudioUnitSetParameter(limiter.audioUnit, AudioUnitParameterID(kLimiterParam_DecayTime), AudioUnitScope(kAudioUnitScope_Global), 0, 0.06, 0)
        AudioUnitSetParameter(limiter.audioUnit, AudioUnitParameterID(kLimiterParam_PreGain), AudioUnitScope(kAudioUnitScope_Global), 0, -1.5, 0)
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
        // boosting bands would push into the limiter: take the biggest boost off the whole thing
        masterEQ.globalGain = on ? -max(0, (gains.max() ?? 0) * 0.6) : 0
    }

    var keyLock: Bool = false {
        didSet { for d in decks where !d.isPlaying { d.keyLock = keyLock } }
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
