import AVFoundation
import QuartzCore
import MediaPlayer
import SwiftUI

/// The player: a queue, two decks and a DJ that mixes from one song into the next.
@MainActor
final class PlayerController: ObservableObject {
    @Published private(set) var queue: [Track] = []
    @Published private(set) var index = 0 {
        // moving on past your queued songs (or wrapping round) ends "Next in queue"
        didSet { if index + 1 >= queuedEnd || index < oldValue - 1 { queuedEnd = 0 } }
    }
    /// Songs you add play before the rest, in the order you added them (like Spotify's "Next in queue"):
    /// they sit right after the current song, up to here (not included)
    @Published private(set) var queuedEnd = 0
    @Published private(set) var playingFrom = ""
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    /// the playback position lives in its own object, so only the views that show it redraw 10× a second
    let clock = PlaybackClock()
    private(set) var position: Double {
        get { clock.position }
        set { clock.position = newValue }
    }
    @Published private(set) var duration: Double = 0
    @Published private(set) var plans: [MixPlan] = []
    @Published private(set) var planIndex = 0
    @Published private(set) var mixing: MixPlan?
    @Published private(set) var analysisNow: Analysis?
    @Published private(set) var analysisNext: Analysis?
    @Published private(set) var djOrdering: String?
    @Published private(set) var sleepAt: Date?
    @Published private(set) var sleepAfterSong = false
    @Published private(set) var voiceTalking = false
    @Published var repeatMode: RepeatMode = .off { didSet { queueChanged() } }
    @Published var showNowPlaying = false
    @Published var errorText: String?
    /// "Mix now" was pressed before the next song was ready: it mixes as soon as it is
    @Published private(set) var mixNowWaiting = false
    private var mixNowAskedAt: Double = 0
    private var preparing = false
    private var preparingId: String?

    var plan: MixPlan? { plans.indices.contains(planIndex) ? plans[planIndex] : nil }
    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }
    var upNext: [Track] { index + 1 < queue.count ? Array(queue[(index + 1)...]) : [] }
    /// how many of `upNext` are songs you queued
    var queuedCount: Int { max(0, min(queuedEnd, queue.count) - (index + 1)) }
    var nextIndex: Int? { upcoming(repeatOne: true) }
    /// the song after this one (offline: the next one that's downloaded)
    private func upcoming(repeatOne: Bool) -> Int? {
        guard !queue.isEmpty else { return nil }
        if repeatOne, repeatMode == .one { return index }
        let n = queue.count, offline = downloads.offline
        var i = index + 1
        for _ in 0..<n {
            if i >= n {
                guard repeatMode != .off else { return nil }
                i = 0
            }
            if !offline || downloads.has(queue[i]) { return i }
            i += 1
        }
        return nil
    }
    var nextTrack: Track? { nextIndex.map { queue[$0] } }
    /// a mix that's been started ("Mix now") but is still waiting for its bar line: seconds to go
    var mixStartsIn: Double? {
        guard let m = activeMix else { return nil }
        let e = m.elapsed
        return e < 0 ? -e : nil
    }
    /// how far through the mix that's playing (0…1)
    var mixProgress: Double? {
        guard let m = activeMix else { return nil }
        let e = m.elapsed
        return e < 0 ? nil : min(1, e / max(0.1, m.plan.totalLength))
    }
    /// seconds until the next transition starts
    var mixCountdown: Double? {
        guard let p = plan, mixing == nil else { return nil }
        return max(0, p.mixStart - position)
    }

    let engine = MixEngine()
    private let settings = Settings.shared
    private let automator = Automator()
    let voice = DJVoice()
    private let duckGlide = Glide()
    private let volGlide = Glide()
    private var active = 0
    private var deck: Deck { engine.decks[active] }
    private var other: Deck { engine.decks[1 - active] }
    private var activeMix: ActiveMix?
    private var loadToken = 0
    private var prepToken = 0
    private var preparedFor: String?
    private var prepFailures = 0
    private var lastEndRescue: Double = 0
    private var endProbe: (pos: Double, at: Double) = (-1, 0)
    private var lastPrepKick: Double = 0
    /// where the playing song really was, and when (a stopped engine reports where the song's segment began)
    private var livePos: (pos: Double, at: Double)?
    private var ticker: Timer?
    private var mixCount = 0
    private var recentStyles: [MixPlan.Style] = []
    private var lastTimeline: Double = 0
    private var lastSave: Double = 0
    private var playedSeconds: Double = 0
    /// the song the listening time is being counted for, and how much of it is saved already
    private var listenId: String?
    private var savedListen: Double = 0
    private var lastListenTick: CFTimeInterval = 0
    private var scrobbled = false
    private var previousTrack: Track?
    private var interrupted = false
    private var artwork: (id: String, image: UIImage)?
    private var npTold: (pos: Double, dur: Double, at: Double)?
    private let queueURL = FileManager.appSupport.appendingPathComponent("queue.json")

    private var library: LibraryStore { AppModel.shared.library }
    private var downloads: DownloadStore { DownloadStore.shared }
    private var ep: PlexEndpoint? { AppModel.shared.endpoint }

    init() {
        for d in engine.decks {
            d.onEnd = { [weak self] d in self?.deckEnded(d) }
        }
        voice.onTalking = { [weak self] talking in self?.setDuck(talking) }
        settings.onMixSettings = { [weak self] in Task { @MainActor in self?.replan() } }
        settings.onSound = { [weak self] in Task { @MainActor in self?.applySound() } }
        applySound()
        setupRemote()
        observeSession()
        restoreQueue()
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.onTick() }
        }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    // MARK: - starting music

    func play(_ tracks: [Track], start: Int = 0, from: String = "", shuffle: Bool = false, at: Double = 0) {
        guard !tracks.isEmpty else { return }
        var list = tracks
        var s = clamp(start, 0, tracks.count - 1)
        if downloads.offline {
            // offline: only what's downloaded can play
            guard let picked = tracks[s...].first(where: { downloads.has($0) }) ?? tracks.first(where: { downloads.has($0) }) else {
                AppModel.shared.showToast("You’re offline and these aren’t downloaded")
                return
            }
            list = tracks.filter { downloads.has($0) }
            s = list.firstIndex { $0.id == picked.id } ?? 0
        }
        if shuffle {
            list.shuffle()
            s = 0
        }
        queue = list
        queuedEnd = 0
        index = s
        playingFrom = from
        mixCount = 0
        recentStyles = []
        voice.reset()
        startCurrent(at: at, autoplay: true)
        saveQueue()
    }

    /// The DJ start screen: play this set (or, keeping the song that's on, make it what comes next)
    /// and let the DJ put it in a mixable order
    func startDJ(_ tracks: [Track], from: String, keepCurrent: Bool = false) {
        var seen = Set<String>()
        let list = tracks.filter { !library.isHidden($0) && seen.insert($0.id).inserted }
        guard !list.isEmpty else {
            AppModel.shared.showToast("Nothing to play there")
            return
        }
        if keepCurrent, let cur = current, activeMix == nil {
            queue = Array(queue.prefix(index + 1 + queuedCount)) + list.filter { $0.id != cur.id && (!downloads.offline || downloads.has($0)) }
            playingFrom = from
            // no intro to talk over: the DJ says hi on the first mix
            voice.startSession(onNextMix: true)
            queueChanged()
        } else {
            play(list, from: from)
        }
        Task { await djOrderQueue() }
    }

    /// Shuffle the songs, then let the DJ put them in a mixable order (tempo, key, energy)
    func playDJSet(_ tracks: [Track], from: String) {
        // songs you hid from the DJ (or skipped this session) stay out
        let (avoid, _) = sessionAvoid
        let allowed = tracks.filter { !library.isHidden($0) && !avoid.contains($0.id) }
        play(Array((allowed.isEmpty ? tracks : allowed).shuffled().prefix(300)), from: from)
        Task { await djOrderQueue() }
    }

    /// straight after this song, ahead of everything else
    func playNext(_ tracks: [Track]) {
        guard !queue.isEmpty else { play(tracks); return }
        let end = max(min(queuedEnd, queue.count), index + 1)
        queue.insert(contentsOf: tracks, at: index + 1)
        queuedEnd = end + tracks.count
        queueChanged()
    }

    /// after the songs you've already queued, before the rest of the album / playlist / DJ set
    func addToQueue(_ tracks: [Track]) {
        guard !queue.isEmpty else { play(tracks); return }
        let at = max(min(queuedEnd, queue.count), index + 1)
        queue.insert(contentsOf: tracks, at: at)
        queuedEnd = at + tracks.count
        queueChanged()
    }

    func startRadio(_ seed: Track) {
        let (avoid, avoidArtists) = sessionAvoid
        let more = library.radio(seed: seed, exclude: [seed.id], count: 40, avoid: avoid, avoidArtists: avoidArtists)
        play([seed] + more, from: "Radio · \(seed.title)")
        Task { await djOrderQueue() }
    }

    func jump(toUpNext i: Int) {
        let target = index + 1 + i
        guard queue.indices.contains(target) else { return }
        index = target
        startCurrent(at: 0, autoplay: true)
    }

    /// take back a song you just queued (the toast's Undo)
    func removeQueued(_ t: Track) {
        guard activeMix == nil else { return }
        let end = min(queuedEnd, queue.count)
        guard end > index + 1, let i = queue[(index + 1)..<end].lastIndex(where: { $0.id == t.id }) else { return }
        queue.remove(at: i)
        queuedEnd -= 1
        queueChanged()
    }

    func removeUpNext(at offsets: IndexSet) {
        guard activeMix == nil else { return }
        let absolute = IndexSet(offsets.map { $0 + index + 1 })
        for i in absolute.sorted(by: >) where queue.indices.contains(i) {
            queue.remove(at: i)
            if i < queuedEnd { queuedEnd -= 1 }
        }
        queueChanged()
    }

    func moveUpNext(from: IndexSet, to: Int) {
        guard activeMix == nil else { return }
        var up = upNext
        up.move(fromOffsets: from, toOffset: to)
        queue = Array(queue.prefix(index + 1)) + up
        queueChanged()
    }

    func shuffleUpNext() {
        guard activeMix == nil else { return }
        // your queued songs stay first, in order
        let q = queuedCount
        queue = Array(queue.prefix(index + 1 + q)) + upNext.dropFirst(q).shuffled()
        queueChanged()
    }

    func clearUpNext() {
        guard activeMix == nil else { return }
        queue = Array(queue.prefix(index + 1))
        queuedEnd = 0
        queueChanged()
    }

    /// drop just the songs you queued
    func clearQueued() {
        guard activeMix == nil, queuedCount > 0 else { return }
        queue.removeSubrange((index + 1)..<(index + 1 + queuedCount))
        queuedEnd = 0
        queueChanged()
    }

    /// offline / online, or a download finished: what plays next may change
    func availabilityChanged() {
        guard activeMix == nil, current != nil, !isLoading else { return }
        let n = nextTrack?.id
        if n != preparedFor, !(preparing && preparingId == n) { prepareNext() }
    }

    private func queueChanged() {
        saveQueue()
        guard activeMix == nil, current != nil else { return }
        if nextTrack?.id != preparedFor { prepareNext() } else { makePlans() }
    }

    func stopAll() {
        cancelMix()
        for d in engine.decks { d.unload() }
        queue = []
        index = 0
        isPlaying = false
        position = 0
        duration = 0
        plans = []
        preparedFor = nil
        engine.engine.stop()
        updateNowPlaying()
        try? FileManager.default.removeItem(at: queueURL)
    }

    // MARK: - loading

    /// `quick`: the last song ran out before this one was ready, so play as soon as it's downloaded
    /// and measure it afterwards (instead of more silence while it's analysed)
    private func startCurrent(at pos: Double, autoplay: Bool, quick: Bool = false) {
        cancelMix()
        mixNowWaiting = false
        loadToken += 1
        let token = loadToken
        prepToken += 1
        preparedFor = nil
        plans = []
        analysisNext = nil
        for d in engine.decks { d.unload() }
        guard let t = current, let ep else {
            isPlaying = false
            return
        }
        isLoading = true
        isPlaying = false
        duration = t.duration
        position = pos
        analysisNow = nil
        scrobbled = false
        endListen()
        updateNowPlaying()
        if autoplay, mixCount == 0 { voice.prepareIntro(t, mode: settings.voice) }
        Task {
            do {
                let url = try await TrackCache.shared.fetch(t, ep: ep)
                guard token == loadToken else { return }
                var an = await AnalysisStore.shared.cached(t.id)
                if an == nil, !quick { an = await AnalysisStore.shared.analyze(t, url: url) }
                guard token == loadToken else { return }
                let d = deck
                try d.load(url: url, track: t, engine: engine.engine)
                d.analysis = an
                d.keyLock = settings.keyLock
                d.apply(.neutral)
                level(d)
                analysisNow = an
                duration = d.duration
                var from = pos
                if from == 0, settings.transition != .gapless, settings.skipSilence, let lead = an?.leadIn, lead > 0.3 {
                    from = lead - 0.05
                }
                d.schedule(from: from)
                position = from
                isLoading = false
                if autoplay {
                    try engine.start()
                    volGlide.cancel()
                    engine.volume = 1
                    d.play()
                    isPlaying = true
                    library.addHistory(t); listenId = t.id; AppModel.shared.profiles.friends.shareNowPlaying(t); songStarted()
                    if mixCount == 0 { voice.intro(t, mode: settings.voice) }
                }
                updateNowPlaying()
                prepareNext()
            } catch {
                guard token == loadToken else { return }
                isLoading = false
                let offline = downloads.offline
                if !offline { errorText = "Couldn’t play “\(t.title)”. \(error.localizedDescription)" }
                if autoplay, let ni = upcoming(repeatOne: false), ni != index {
                    // offline, a song that isn't downloaded is just passed over
                    if !offline { try? await Task.sleep(nanoseconds: 1_500_000_000) }
                    guard token == loadToken else { return }
                    index = ni
                    startCurrent(at: 0, autoplay: true)
                }
            }
        }
    }

    /// Download and analyse the next song, load it on the free deck, and plan the mix.
    private func prepareNext() {
        prepToken += 1
        let token = prepToken
        plans = []
        planIndex = 0
        analysisNext = nil
        preparedFor = nil
        if nextIndex == nil, settings.autoplay, let cur = current { appendRadio(seed: cur) }
        preparing = false
        guard let next = nextTrack, let cur = current, let ep, activeMix == nil else { return }
        other.unload()
        preparing = true
        preparingId = next.id
        Task {
            defer { if token == prepToken { preparing = false } }
            do {
                let url = try await TrackCache.shared.fetch(next, ep: ep)
                guard token == prepToken else { return }
                let an = await AnalysisStore.shared.analyze(next, url: url)
                if deck.analysis == nil, deck.track?.id == cur.id, let u = deck.url {
                    deck.analysis = await AnalysisStore.shared.analyze(cur, url: u)
                    // (the volume isn't re-levelled while it plays: a jump would be worse than being a bit off)
                    if current?.id == cur.id { analysisNow = deck.analysis; if !isPlaying { level(deck) } }
                }
                guard token == prepToken, current?.id == cur.id, nextTrack?.id == next.id, activeMix == nil else { return }
                let o = other
                try o.load(url: url, track: next, engine: engine.engine)
                o.analysis = an
                o.keyLock = settings.keyLock
                o.apply(.neutral)
                level(o)
                analysisNext = an
                preparedFor = next.id
                prepFailures = 0
                makePlans()
                if mixNowWaiting {
                    mixNowWaiting = false
                    mixNow()
                }
            } catch {
                guard token == prepToken else { return }
                if mixNowWaiting {
                    mixNowWaiting = false
                    self.next(userSkip: false)
                    return
                }
                // a dropped connection shouldn't mean silence at the end of this song: try again shortly
                prepFailures += 1
                guard prepFailures <= 5 else { return }
                let wait = UInt64(min(20, 2 + prepFailures * 3)) * 1_000_000_000
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: wait)
                    guard let self, token == self.prepToken, self.preparedFor == nil, self.activeMix == nil else { return }
                    self.prepareNext()
                }
            }
        }
    }

    private func appendRadio(seed: Track) {
        let exclude = Set(queue.map(\.id) + library.history.prefix(60))
        let (avoid, avoidArtists) = sessionAvoid
        let recent = Array(queue[max(0, index - 5)...min(index, queue.count - 1)])
        let more = downloads.offline
            ? Array(library.radio(seed: seed, exclude: exclude, count: 400, avoid: avoid, avoidArtists: avoidArtists, context: recent)
                .filter { downloads.has($0) }.prefix(25))
            : library.radio(seed: seed, exclude: exclude, count: 25, avoid: avoid, avoidArtists: avoidArtists, context: recent)
        guard !more.isEmpty else { return }
        queue.append(contentsOf: more)
        saveQueue()
    }

    private func makePlans() {
        guard let cur = current, let next = nextTrack, preparedFor == next.id, activeMix == nil, deck.isLoaded else { return }
        let o = PlanOptions(mode: settings.transition, style: settings.djStyle, crossfade: settings.crossfadeSeconds,
                            beatMatch: settings.beatMatch, maxStretch: settings.maxTempoChange / 100,
                            skipSilence: settings.skipSilence, gaplessAlbums: settings.gaplessAlbums,
                            mixCount: mixCount, recent: recentStyles)
        plans = MixPlanner.plans(a: cur, aAn: deck.analysis, durA: deck.duration, b: next, bAn: other.analysis,
                                 durB: other.duration, floor: deck.position + 2.5, o: o)
        // a transition you made for these two songs goes first (the DJ's own ideas stay as alternatives)
        if settings.customTransitions, let c = CustomMixes.shared.get(cur.id, next.id),
           let mine = MixPlanner.custom(c, a: cur, aAn: deck.analysis, durA: deck.duration, b: next, bAn: other.analysis,
                                        durB: other.duration, floor: deck.position + 2.5) {
            plans.insert(mine, at: 0)
        }
        planIndex = 0
        // the DJ writes and records what to say over the next song while this one plays
        voice.prepare(from: cur, to: next, plan: plan, analysis: other.analysis, mode: settings.voice)
    }

    func replan() {
        if mixStartsIn != nil { dropPendingMix() }
        if activeMix == nil { makePlans() }
    }

    /// DJ Booth: use the next-best idea for this transition
    func tryAnotherMix() {
        if mixStartsIn != nil { dropPendingMix() }
        guard activeMix == nil, plans.count > 1 else { return }
        planIndex = (planIndex + 1) % plans.count
    }

    // MARK: - skips

    /// Songs skipped early in this listening session stay away for the rest of it (not for ever),
    /// and an artist skipped twice sits out too.
    private var skipped: Set<String> = []
    private var skippedArtists: [String: Int] = [:]
    private var lastSkip = Date.distantPast

    var sessionAvoid: (Set<String>, Set<String>) {
        guard settings.learnSkips, Date().timeIntervalSince(lastSkip) < 3 * 3600 else { return ([], []) }
        return (skipped, Set(skippedArtists.filter { $0.value >= 2 }.keys))
    }

    private func noteSkip() {
        guard settings.learnSkips, isPlaying, let t = current, activeMix == nil else { return }
        let p = position
        guard p > 2, p < min(45, max(10, duration * 0.5)) else { return }
        if Date().timeIntervalSince(lastSkip) > 3 * 3600 {
            skipped = []
            skippedArtists = [:]
        }
        lastSkip = Date()
        skipped.insert(t.id)
        let n = skippedArtists[t.artistKey, default: 0] + 1
        skippedArtists[t.artistKey] = n
        // on the radio / a DJ set, the DJ also drops what's coming up by an artist you keep skipping
        let auto = playingFrom.hasPrefix("Radio") || playingFrom.contains("DJ")
        guard auto, n >= 2 else { return }
        let from = index + 1 + queuedCount + 1      // leave the song that's already loaded alone
        guard from < queue.count else { return }
        let keep = queue[from...].filter { $0.artistKey != t.artistKey && !skipped.contains($0.id) }
        if keep.count != queue.count - from {
            queue = Array(queue.prefix(from)) + keep
            saveQueue()
        }
    }

    /// "Hear it": jump to a few seconds before the next mix, keeping the same move
    func hearMix() {
        guard let p = plan, mixing == nil else { return }
        let keep = p
        seek(to: max(0, p.mixStart - 6))
        if let i = plans.firstIndex(of: keep) {
            planIndex = i
        } else if mixing == nil, keep.mixStart > position + 0.5 {
            plans.insert(keep, at: 0)
            planIndex = 0
        }
    }

    // MARK: - the mix

    private func onTick() {
        guard deck.isLoaded else { return }
        let pos = deck.position
        if !isLoading, abs(pos - position) > 0.04 { position = pos }
        if deck.isPlaying { livePos = (pos, CACurrentMediaTime()) }
        // nearly at the end and the next song isn't on its way (a failed download, a changed queue): get it now
        if isPlaying, activeMix == nil, preparedFor == nil, !preparing, nextTrack != nil, !isLoading,
           duration - pos < 40, CACurrentMediaTime() - lastPrepKick > 8 {
            lastPrepKick = CACurrentMediaTime()
            prepareNext()
        }
        // real time since the last tick (the timer can run late when the phone is locked)
        let nowT = CACurrentMediaTime()
        let step = lastListenTick > 0 ? min(1.0, max(0, nowT - lastListenTick)) : 0.1
        lastListenTick = nowT
        if isPlaying {
            playedSeconds += step
            // saved as it goes, so a listen still counts if the app is closed mid-song
            if playedSeconds - savedListen >= 20 { saveListen() }
        }

        if mixNowWaiting, CACurrentMediaTime() - mixNowAskedAt > 25 {
            // the next song never got ready: just go
            mixNowWaiting = false
            next(userSkip: false)
        }
        if let m = activeMix {
            let t = m.elapsed
            watchIncoming(m, t)
            if !m.handedOver, t >= m.plan.handoverAt { handover(m) }
            if !m.aStopped, t >= m.plan.overlap + m.plan.tail {
                m.aStopped = true
                m.a.stop()
                m.a.apply(.neutral)
            }
            if t >= m.plan.totalLength { finishMix(m) }
        } else if isPlaying, let p = plan, let pid = preparedFor, pid == nextTrack?.id {
            // The mix is handed to the audio clock a few seconds early and starts there to the sample.
            // (With the screen off iOS can run this timer late, so waiting for the last moment missed mixes.)
            if pos >= p.mixStart - 4 {
                if pos <= p.mixStart - 0.06 {
                    beginMix(p)
                } else if p.style != .gapless {
                    makePlans()     // we're past it (after a seek): find another way
                }
            }
        }

        // the song ran out but iOS never said so (it can drop that in the background): move on now
        // (either the clock runs on past the end, or it stands still right at the end)
        if isPlaying, activeMix == nil, !isLoading, deck.duration > 1, pos >= deck.duration - 1 {
            if abs(pos - endProbe.pos) > 0.05 { endProbe = (pos, CACurrentMediaTime()) }
            let stuck = CACurrentMediaTime() - endProbe.at > 2.5
            if (pos > deck.duration + 0.6 || stuck), CACurrentMediaTime() - lastEndRescue > 3 {
                lastEndRescue = CACurrentMediaTime()
                endProbe = (-1, CACurrentMediaTime())
                deckEnded(deck)
            }
        }

        // the lock screen counts on by itself from what it was last told: correct it when it's off
        // (tempo changes during a mix, seeks, a song that started late)
        if isPlaying, let told = npTold {
            let expected = told.pos + (CACurrentMediaTime() - told.at)
            if abs(expected - position) > 1.0 || abs(duration - told.dur) > 0.5 { updateNowPlaying() }
        }

        if let s = sleepAt {
            let left = s.timeIntervalSinceNow
            if left <= 0 {
                sleepAt = nil
                pause()
            } else if left < 30, isPlaying {
                // drift off gently instead of stopping dead
                engine.volume = Float(max(0.02, left / 30))
            }
        }
        let now = Date().timeIntervalSince1970
        if settings.reportPlays, let ep, let t = current {
            if isPlaying, now - lastTimeline > 10 {
                lastTimeline = now
                let p = position
                Task { await PlexAPI.timeline(ep, track: t, state: "playing", time: p) }
            }
            if !scrobbled, playedSeconds > min(240, max(30, duration * 0.5)) {
                scrobbled = true
                Task { await PlexAPI.scrobble(ep, key: t.id) }
            }
        }
        if isPlaying, now - lastSave > 15 {
            lastSave = now
            saveQueue()
        }
    }

    /// During a mix: if the incoming song should be playing but isn't moving (it didn't start on the audio
    /// clock, or iOS stopped it), start it right where it should be, so the mix never turns into silence.
    private func watchIncoming(_ m: ActiveMix, _ t: Double) {
        guard !m.rescued, t > m.plan.bEntryOffset + 0.6 else { return }
        let now = CACurrentMediaTime()
        let bp = m.b.position
        guard let probe = m.bProbe else { m.bProbe = (bp, now); return }
        guard now - probe.at > 0.9 else { return }
        if m.b.player.isPlaying, bp - probe.pos > 0.25 {
            m.bProbe = (bp, now)
            return
        }
        m.rescued = true
        let expected = m.plan.bStart + (t - m.plan.bEntryOffset) * m.plan.rate
        if !engine.engine.isRunning { try? engine.start() }
        m.b.schedule(from: min(expected, max(0, m.b.duration - 1)))
        m.b.play()
    }

    private func beginMix(_ p: MixPlan) {
        let a = deck, b = other
        guard b.isLoaded, activeMix == nil,
              let nt = a.player.lastRenderTime, nt.isHostTimeValid,
              let pt = a.player.playerTime(forNodeTime: nt) else { return }
        // when (on the audio clock) the playing song reaches the mix point
        let posAt = a.segmentStart + Double(pt.sampleTime) / pt.sampleRate
        let hostAt = AVAudioTime.seconds(forHostTime: nt.hostTime)
        let hostStart = hostAt + (p.mixStart - posAt)
        b.stop()
        b.apply(MixPerformer.knobs(p, t: -0.001).b)
        if p.style == .echo || p.style == .washout || p.style == .custom { a.delay.delayTime = p.echoTime }
        b.schedule(from: p.bStart)
        b.play(at: hostStart + p.bEntryOffset)
        let m = ActiveMix(plan: p, a: a, b: b, hostStart: hostStart)
        activeMix = m
        mixing = p
        automator.run(m)
    }

    /// the next song becomes "now playing"
    // MARK: - deleting played songs

    private var songsSinceCleanup = 0
    private var cleanupTask: Task<Void, Never>?

    /// a new song is playing: every song (or every 2, per Settings › Storage) delete the ones already played
    /// the real listening time of the song that was on goes on its play, then the count starts over
    private func endListen() {
        saveListen()
        playedSeconds = 0
        savedListen = 0
        listenId = nil
    }

    private func saveListen() {
        guard let id = listenId, playedSeconds >= 1 else { return }
        savedListen = playedSeconds
        library.setListened(id, seconds: playedSeconds)
    }

    private func songStarted() {
        let every = settings.songCleanup.every
        guard every > 0 else { return }
        songsSinceCleanup += 1
        guard songsSinceCleanup >= every else { return }
        songsSinceCleanup = 0
        cleanupTask?.cancel()
        // give the song going out a moment to finish fading
        cleanupTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 25_000_000_000)
            guard !Task.isCancelled else { return }
            self?.deletePlayedSongs()
        }
    }

    /// Delete played songs from the phone, keeping the one on, the next one and anything mid-mix.
    func deletePlayedSongs() {
        var keep = Set<String>()
        if let c = current { keep.insert(c.id) }
        if let n = nextTrack { keep.insert(n.id) }
        if let p = preparedFor { keep.insert(p) }
        for d in engine.decks where d.isPlaying { if let id = d.track?.id { keep.insert(id) } }
        Task { await TrackCache.shared.keepOnly(keep) }
    }

    private func handover(_ m: ActiveMix) {
        m.handedOver = true
        previousTrack = current
        if let i = engine.decks.firstIndex(where: { $0 === m.b }) { active = i }
        // the song on the incoming deck (songs may have been queued in front of it since the mix was planned)
        let id = m.b.track?.id
        if let ni = nextIndex, queue[ni].id == id {
            index = ni
        } else if let id, let i = (queue.indices.filter { $0 > index } + queue.indices.filter { $0 <= index }).first(where: { queue[$0].id == id }) {
            index = i
        } else if let ni = nextIndex {
            index = ni
        }
        duration = deck.duration
        // the new song's own position (not where the old one was), or the lock screen shows it near its end
        position = m.b.isPlaying ? m.b.position : m.plan.bStart
        analysisNow = deck.analysis
        analysisNext = nil
        plans = []
        preparedFor = nil
        scrobbled = false
        endListen()
        if let t = current { library.addHistory(t); listenId = t.id; AppModel.shared.profiles.friends.shareNowPlaying(t); songStarted() }
        updateNowPlaying()
        saveQueue()
        if sleepAfterSong {
            sleepAfterSong = false
            pause()
        }
    }

    private func finishMix(_ m: ActiveMix) {
        automator.stop()
        if !m.handedOver { handover(m) }
        m.a.unload()
        m.a.apply(.neutral)
        m.b.apply(.neutral)
        activeMix = nil
        mixing = nil
        mixCount += 1
        recentStyles.append(m.plan.style)
        if recentStyles.count > 6 { recentStyles.removeFirst() }
        if let t = current, isPlaying {
            voice.afterMix(from: previousTrack, to: t, plan: m.plan, analysis: deck.analysis, mode: settings.voice)
        }
        prepareNext()
    }

    /// finish a transition right now (skip, pause, seek)
    private func forceFinishMix() {
        guard let m = activeMix else { return }
        automator.stop()
        let startedB = m.elapsed >= m.plan.bEntryOffset
        m.a.unload()
        m.a.apply(.neutral)
        if !startedB {
            m.b.schedule(from: m.plan.bStart)
            if isPlaying { m.b.play() }
        }
        m.b.apply(.neutral)
        if !m.handedOver { handover(m) }
        activeMix = nil
        mixing = nil
        mixCount += 1
        prepareNext()
    }

    private func cancelMix() {
        automator.stop()
        activeMix = nil
        mixing = nil
        for d in engine.decks { d.apply(.neutral) }
    }

    /// A "Mix now" that's still waiting for its bar line is called off (nothing has been heard yet),
    /// and the next song stays loaded for the normal mix. Returns false when there was none.
    @discardableResult private func dropPendingMix() -> Bool {
        guard let m = activeMix, m.elapsed < -0.05 else { return false }
        automator.stop()
        m.b.stop()
        m.a.apply(.neutral)
        m.b.apply(.neutral)
        activeMix = nil
        mixing = nil
        return true
    }

    /// DJ Booth: call off a "Mix now" that hasn't started yet
    func cancelMixNow() {
        mixNowWaiting = false
        if dropPendingMix() { makePlans() }
    }

    /// a deck ran out of music without a planned mix
    private func deckEnded(_ d: Deck) {
        guard d === deck, activeMix == nil, !isLoading else { return }
        guard let ni = nextIndex else {
            // end of the queue
            isPlaying = false
            deck.schedule(from: 0)
            position = 0
            updateNowPlaying()
            return
        }
        if preparedFor == queue[ni].id, other.isLoaded {
            let b = other
            b.apply(.neutral)
            b.schedule(from: settings.skipSilence ? max(0, (b.analysis?.leadIn ?? 0) - 0.03) : 0)
            b.play()
            previousTrack = current
            deck.unload()
            active = 1 - active
            index = ni
            duration = deck.duration
            position = deck.position
            analysisNow = deck.analysis
            analysisNext = nil
            preparedFor = nil
            plans = []
            scrobbled = false
            endListen()
            mixCount += 1
            if let t = current {
                library.addHistory(t); listenId = t.id; AppModel.shared.profiles.friends.shareNowPlaying(t); songStarted()
                voice.afterMix(from: previousTrack, to: t, plan: nil, analysis: deck.analysis, mode: settings.voice)
            }
            updateNowPlaying()
            saveQueue()
            if sleepAfterSong {
                sleepAfterSong = false
                pause()
            }
            prepareNext()
        } else {
            index = ni
            startCurrent(at: 0, autoplay: true, quick: true)
        }
    }

    // MARK: - controls

    func togglePlay() { isPlaying ? pause() : resume() }

    func pause() {
        guard isPlaying else { return }
        mixNowWaiting = false
        if !dropPendingMix() { forceFinishMix() }
        isPlaying = false
        voice.stop()
        let d = deck
        volGlide.run(from: engine.volume, to: 0, duration: 0.2, set: { [weak self] v in self?.engine.volume = v }) { [weak self] in
            guard let self, !self.isPlaying else { return }
            d.pause()
            if self.settings.widgetKeepAwake {
                // the engine keeps running silently for a while: iOS keeps Player awake, so the widget's
                // buttons (and Siri) work without opening it
                self.awakeUntil = Date().addingTimeInterval(Self.awakeAfterPause)
                self.sleepTask?.cancel()
                self.sleepTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(Self.awakeAfterPause * 1e9))
                    guard let self, !Task.isCancelled, !self.isPlaying else { return }
                    self.engine.engine.pause()
                    self.awakeUntil = nil
                    WidgetBridge.shared.schedule(force: true)
                }
            } else {
                self.engine.engine.pause()
                self.awakeUntil = nil
            }
            self.updateNowPlaying()
            WidgetBridge.shared.schedule(force: true)
        }
        if let ep, let t = current, settings.reportPlays {
            let p = position
            Task { await PlexAPI.timeline(ep, track: t, state: "paused", time: p) }
        }
        updateNowPlaying()
        saveQueue()
    }

    /// how long Player stays awake after a pause (for the widget's buttons)
    static let awakeAfterPause: TimeInterval = 30 * 60
    /// until when Player is awake while paused (nil: playing, or asleep)
    private(set) var awakeUntil: Date?
    private var sleepTask: Task<Void, Never>?

    func resume() {
        sleepTask?.cancel()
        awakeUntil = nil
        guard current != nil, !isPlaying, !isLoading else { return }
        guard deck.isLoaded else {
            startCurrent(at: position, autoplay: true)
            return
        }
        do { try engine.start() } catch {
            errorText = "Couldn’t start audio. \(error.localizedDescription)"
            return
        }
        volGlide.cancel()
        engine.volume = 0
        deck.play()
        isPlaying = true
        volGlide.run(from: 0, to: 1, duration: 0.18, set: { [weak self] v in self?.engine.volume = v })
        updateNowPlaying()
        if preparedFor == nil { prepareNext() } else { makePlans() }
    }

    func next(userSkip: Bool = true) {
        if userSkip { noteSkip() }
        mixNowWaiting = false
        // a Mix now still waiting for its bar line: skip the wait and go now (quick move below)
        dropPendingMix()
        if activeMix != nil {
            forceFinishMix()
            return
        }
        guard let ni = upcoming(repeatOne: false) else {
            if settings.autoplay, let cur = current {
                appendRadio(seed: cur)
                if index + 1 < queue.count {
                    index += 1
                    startCurrent(at: 0, autoplay: true)
                }
            }
            return
        }
        if isPlaying, preparedFor == queue[ni].id, nextIndex == ni, other.isLoaded,
           settings.transition != .gapless, let cur = current {
            let p = MixPlanner.quick(a: cur, aAn: deck.analysis, pos: deck.position, durA: deck.duration,
                                     b: queue[ni], bAn: other.analysis, skipSilence: settings.skipSilence)
            beginMix(p)
            if activeMix != nil { return }
        }
        index = ni
        startCurrent(at: 0, autoplay: true)
    }

    /// "Mix now": let this song play a few more seconds, then mix on a bar line.
    /// Pressed again while it waits, it goes right away. If the next song is still loading it mixes
    /// as soon as that's ready (instead of cutting).
    func mixNow() {
        guard isPlaying, current != nil else { return }
        if activeMix != nil {
            if mixStartsIn != nil { next(userSkip: false) }
            return
        }
        guard settings.transition != .gapless, let ni = nextIndex, ni != index, let cur = current else {
            next(userSkip: false)
            return
        }
        guard preparedFor == queue[ni].id, other.isLoaded else {
            mixNowWaiting = true
            mixNowAskedAt = CACurrentMediaTime()
            if !preparing { prepareNext() }
            return
        }
        let p = MixPlanner.soon(a: cur, aAn: deck.analysis, pos: deck.position, durA: deck.duration,
                                b: queue[ni], bAn: other.analysis, skipSilence: settings.skipSilence,
                                beatMatch: settings.beatMatch, maxStretch: settings.maxTempoChange / 100,
                                lead: settings.mixNowLead)
        beginMix(p)
        if activeMix == nil { next(userSkip: false) }
    }

    func previous() {
        if position > 4 || index == 0 {
            seek(to: settings.skipSilence ? max(0, (analysisNow?.leadIn ?? 0) - 0.05) : 0)
            return
        }
        index -= 1
        startCurrent(at: 0, autoplay: true)
    }

    func seek(to s: Double) {
        mixNowWaiting = false
        if activeMix != nil, !dropPendingMix() { forceFinishMix() }
        position = s
        guard deck.isLoaded else { return }
        deck.schedule(from: s)
        if isPlaying { deck.play() }
        makePlans()
        updateNowPlaying()
    }

    func setSleep(minutes: Int?) {
        sleepAfterSong = false
        if sleepAt != nil, isPlaying { engine.volume = 1 }    // in case it was already fading out
        sleepAt = minutes.map { Date().addingTimeInterval(Double($0) * 60) }
    }

    func setSleepAfterSong() {
        sleepAt = nil
        sleepAfterSong = true
    }

    // MARK: - DJ order

    /// Measure the upcoming songs and reorder them into a smooth DJ set.
    func djOrderQueue() async {
        guard let ep, djOrdering == nil else { return }
        let start = index
        let upcoming = Array(queue.dropFirst(index + 1 + queuedCount).prefix(40))
        guard upcoming.count > 1 else { return }
        djOrdering = "Listening to the songs…"
        var analyses: [String: Analysis] = [:]
        var done = 0
        await withTaskGroup(of: (String, Analysis?).self) { group in
            var it = upcoming.makeIterator()
            for _ in 0..<3 {
                if let t = it.next() { group.addTask { (t.id, await AnalysisStore.shared.ensure(t, ep: ep)) } }
            }
            while let r = await group.next() {
                done += 1
                if let a = r.1 { analyses[r.0] = a }
                let text = "Listening to the songs… \(done) of \(upcoming.count)"
                await MainActor.run { self.djOrdering = text }
                if let t = it.next() { group.addTask { (t.id, await AnalysisStore.shared.ensure(t, ep: ep)) } }
            }
        }
        djOrdering = nil
        // the queue may have moved on while we listened
        let base = index
        guard base == start || base == start + 1 else { return }
        let ids = Set(upcoming.map(\.id))
        // the next song is already downloaded (or on its way) for the mix: leave it where it is,
        // or swapping it now can leave a gap of silence at the end of this song
        let n = nextTrack?.id
        let pinNext = queuedCount == 0 && n != nil && (preparedFor == n || (preparing && preparingId == n) || activeMix != nil)
        let keep = base + 1 + queuedCount + (pinNext ? 1 : 0)
        let rest = queue.dropFirst(keep).filter { ids.contains($0.id) }
        guard rest.count >= 2, activeMix == nil else { return }
        let others = queue.dropFirst(keep).filter { !ids.contains($0.id) }
        let ordered = DJSet.order(Array(rest), analyses: analyses, after: queue.prefix(keep).last.flatMap { analyses[$0.id] } ?? deck.analysis,
                                  afterTrack: queue.prefix(keep).last)
        queue = Array(queue.prefix(keep)) + ordered + others
        queueChanged()
    }

    // MARK: - sound

    private func level(_ d: Deck) {
        d.setLevel(settings.leveling ? Float(d.analysis?.gainDB ?? -3) : 0)
    }

    private func applySound() {
        engine.setEQ(on: settings.eqOn, gains: settings.eqGains)
        engine.keyLock = settings.keyLock
        for d in engine.decks { level(d) }
    }

    private func setDuck(_ talking: Bool) {
        voiceTalking = talking
        let target: Float = talking ? Float(settings.voiceDuck) : 1
        if talking {
            duckGlide.run(from: engine.duck, to: target, duration: 0.45, set: { [weak self] v in self?.engine.duck = v })
        } else {
            // like a real DJ: a beat after the last word, then the music swells back up slowly (not a sudden jump)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, !self.voiceTalking else { return }
                self.duckGlide.run(from: self.engine.duck, to: 1, duration: 1.8, set: { [weak self] v in self?.engine.duck = v })
            }
        }
    }

    // MARK: - lock screen, headphones, interruptions

    private func setupRemote() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        c.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlay() }
            return .success
        }
        c.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        c.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let t = e.positionTime
            Task { @MainActor in self?.seek(to: t) }
            return .success
        }
    }

    private func observeSession() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let type = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let opts = n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor in self?.interruption(type: type, options: opts) }
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            let reason = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor in
                if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { self?.pause() }
                if reason == AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue { self?.checkCar() }
            }
        }
        nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine.engine, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.engineReset() }
        }
        nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.saveQueue() }
        }
    }

    /// connected to a car (CarPlay or the car's Bluetooth): open Car mode if that's switched on
    func checkCar() {
        guard settings.carModeAuto else { return }
        let car = AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .carAudio }
        if car, !AppModel.shared.carMode { AppModel.shared.carMode = true }
    }

    private func interruption(type: UInt?, options: UInt?) {
        guard let type, let t = AVAudioSession.InterruptionType(rawValue: type) else { return }
        if t == .began {
            if isPlaying {
                interrupted = true
                if !dropPendingMix() { forceFinishMix() }
                deck.pause()
                isPlaying = false
                updateNowPlaying()
            }
        } else {
            let resume = options.map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) } ?? false
            if interrupted, resume {
                interrupted = false
                self.resume()
            }
        }
    }

    /// iOS stopped the audio engine (headphones / Bluetooth / car switching, another app's sound):
    /// start it again from where the music really was. A mix in progress lands on the next song,
    /// at the point it had reached.
    private func engineReset() {
        let wasPlaying = isPlaying
        var pos = position
        if let lp = livePos, CACurrentMediaTime() - lp.at < 2 {
            pos = lp.pos + (CACurrentMediaTime() - lp.at)
        }
        var mixed = false
        if let m = activeMix {
            let t = m.elapsed
            if t < -0.05 || t < m.plan.bEntryOffset {
                // the next song hadn't come in yet: stay on this one and plan again
                automator.stop()
                m.b.stop()
                m.a.apply(.neutral)
                m.b.apply(.neutral)
                activeMix = nil
                mixing = nil
                if t >= 0 { pos = m.plan.mixStart + t }
            } else {
                let bPos = m.plan.bStart + (t - m.plan.bEntryOffset) * m.plan.rate
                automator.stop()
                m.a.unload()
                m.a.apply(.neutral)
                m.b.apply(.neutral)
                if !m.handedOver { handover(m) }
                activeMix = nil
                mixing = nil
                mixCount += 1
                pos = bPos
                mixed = true
            }
        }
        guard deck.isLoaded else { return }
        deck.schedule(from: min(pos, max(0, deck.duration - 0.5)))
        position = deck.position
        if wasPlaying {
            do {
                try engine.start()
                deck.play()
                isPlaying = true
            } catch {
                isPlaying = false
            }
        }
        updateNowPlaying()
        if mixed { prepareNext() } else { makePlans() }
    }

    private nonisolated static func artwork(_ img: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: img.size) { _ in img }
    }

    private func updateNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        guard let t = current else {
            center.nowPlayingInfo = nil
            npTold = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.title,
            MPMediaItemPropertyArtist: t.artist,
            MPMediaItemPropertyAlbumTitle: t.album,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let a = artwork, a.id == t.id { info[MPMediaItemPropertyArtwork] = Self.artwork(a.image) }
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
        npTold = isPlaying ? (position, duration, CACurrentMediaTime()) : nil
        if artwork?.id != t.id, let thumb = t.thumb, let ep {
            let id = t.id
            Task {
                if let img = await ImageCache.shared.image(thumb, size: 600, ep: ep), self.current?.id == id {
                    self.artwork = (id, img)
                    self.updateNowPlaying()
                    AccentLive.shared.albumArt(img, id: id)
                }
            }
        }
    }

    // MARK: - remember the queue

    private struct SavedQueue: Codable {
        var queue: [Track]
        var index: Int
        var position: Double
        var from: String
        var queued: Int?
    }

    private func saveQueue() {
        guard !queue.isEmpty else { return }
        let s = SavedQueue(queue: Array(queue.prefix(1000)), index: min(index, 999), position: position, from: playingFrom,
                           queued: queuedEnd)
        let url = queueURL
        Task.detached(priority: .utility) {
            if let d = try? JSONEncoder().encode(s) { try? d.write(to: url, options: .atomic) }
        }
    }

    private func restoreQueue() {
        guard let d = try? Data(contentsOf: queueURL), let s = try? JSONDecoder().decode(SavedQueue.self, from: d),
              s.queue.indices.contains(s.index) else { return }
        queue = s.queue
        queuedEnd = 0
        index = s.index
        queuedEnd = min(s.queued ?? 0, s.queue.count)
        position = s.position
        duration = s.queue[s.index].duration
        playingFrom = s.from
    }
}

final class PlaybackClock: ObservableObject {
    @Published var position: Double = 0
}

/// Puts songs in an order a DJ would play them: small tempo steps, compatible keys, rising energy.
enum DJSet {
    static func cost(_ a: Analysis, _ b: Analysis) -> Double {
        var c = 0.0
        if let x = a.bpm, let y = b.bpm {
            var r = y / x
            if r > 1.45 { r /= 2 } else if r < 0.69 { r *= 2 }
            c += abs(log(r)) * 100 * 0.5
        } else {
            c += 4
        }
        if let k = Camelot.compat(a.key, b.key) { c += (1 - k) * 5 } else { c += 2 }
        let d = b.songEnergy - a.songEnergy
        c += max(0, -d - 2) * 0.4 + max(0, d - 4) * 0.2
        return c
    }

    /// songs from different worlds (rap → post-grunge) cost a lot more than a tempo jump
    static func genreCost(_ a: Track?, _ b: Track) -> Double {
        guard let a else { return 0 }
        let fa = GenreFamily.of(a.genre), fb = GenreFamily.of(b.genre)
        if fa.isEmpty || fb.isEmpty { return a.artistKey == b.artistKey ? -1 : 2 }
        if fa.isDisjoint(with: fb) { return GenreFamily.neighbours(fa).isDisjoint(with: fb) ? 18 : 7 }
        return -2 * GenreFamily.overlap(a.genre, b.genre)
    }

    static func order(_ tracks: [Track], analyses: [String: Analysis], after: Analysis?, afterTrack: Track? = nil) -> [Track] {
        var known = tracks.filter { analyses[$0.id] != nil }
        let unknown = tracks.filter { analyses[$0.id] == nil }
        var out: [Track] = []
        var cur = after
        var curT = afterTrack
        if cur == nil, let first = known.min(by: { (analyses[$0.id]?.bpm ?? 999) < (analyses[$1.id]?.bpm ?? 999) }) {
            out.append(first)
            known.removeAll { $0.id == first.id }
            cur = analyses[first.id]
            curT = first
        }
        while !known.isEmpty, let c = cur {
            var bi = 0
            var bc = Double.infinity
            for (i, t) in known.enumerated() {
                guard let an = analyses[t.id] else { continue }
                let v = cost(c, an) + genreCost(curT, t)
                if v < bc {
                    bc = v
                    bi = i
                }
            }
            let t = known.remove(at: bi)
            out.append(t)
            cur = analyses[t.id]
            curT = t
        }
        return out + known + unknown
    }
}
