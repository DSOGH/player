import AVFoundation
import SwiftUI

/// Make your own transition from one song into another: drag both songs' waveforms to where they meet,
/// pick how long and which move, or draw your own curves for volume, bass, highs, filter and echo.
struct TransitionEditor: View {
    let a: Track
    let b: Track
    /// what Player had planned for these two (it starts from that)
    var startPlan: MixPlan? = nil

    enum Snap: String, CaseIterable, Identifiable {
        case bar, beat, off
        var id: String { rawValue }
        var title: String {
            switch self {
            case .bar: return "Bars"
            case .beat: return "Beats"
            case .off: return "Off"
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var settings: Settings
    @ObservedObject private var store = CustomMixes.shared
    @ObservedObject private var preview = MixPreview.shared

    @State private var mix: CustomMix?
    @State private var aURL: URL?
    @State private var bURL: URL?
    @State private var aAn: Analysis?
    @State private var bAn: Analysis?
    @State private var aPeaks: [Float] = []
    @State private var bPeaks: [Float] = []
    @State private var durA: Double = 0
    @State private var durB: Double = 0
    @State private var failed: String?
    @State private var lane: MixLane = .volume
    @State private var editNext = false
    @State private var snap: Snap = .beat
    @State private var confirmDelete = false

    private var pairId: String { CustomMixes.key(a.id, b.id) }
    private var existing: CustomMix? { store.get(a.id, b.id) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let failed {
                        Label(failed, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.text2)
                    } else if let m = mix {
                        editor(Binding(get: { mix ?? m }, set: { mix = $0 }))
                    } else {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Loading both songs…").foregroundStyle(Theme.text2)
                        }
                        .frame(maxWidth: .infinity, minHeight: 200)
                    }
                }
                .padding()
            }
            .background(Theme.bg)
            .navigationTitle(existing == nil ? "New transition" : "Your transition")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { preview.stop(); dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.bold().disabled(mix == nil)
                }
            }
            .task { await load() }
            .onDisappear { preview.stop() }
            .confirmationDialog("Delete this transition?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    preview.stop()
                    store.remove(pairId)
                    replanIfPlaying()
                    dismiss()
                }
            } message: {
                Text("Player goes back to picking its own transition for these two songs.")
            }
        }
    }

    // MARK: the editor

    @ViewBuilder private func editor(_ m: Binding<CustomMix>) -> some View {
        let plan = makePlan(m.wrappedValue)
        songRow(a, an: aAn, label: "FROM", time: "Starts at \(clock(m.wrappedValue.exitAt))") { step in
            m.wrappedValue.exitAt = clamp(m.wrappedValue.exitAt + step * nudge(aAn), 0, max(0, durA - 0.5))
        }

        TimelineView(.animation(minimumInterval: 1 / 30, paused: !(preview.playing && preview.playingId == pairId))) { _ in
            MixTimeline(mix: m, plan: plan, aAn: aAn, bAn: bAn, aPeaks: aPeaks, bPeaks: bPeaks, durA: durA, durB: durB,
                        snap: snap, playhead: preview.playingId == pairId ? preview.elapsed : nil)
        }
        .frame(height: 230)

        HStack(spacing: 10) {
            Button { togglePreview(m.wrappedValue) } label: {
                Image(systemName: preview.playing && preview.playingId == pairId ? "stop.fill" : "play.fill")
                    .font(.title3)
                    .frame(width: 52, height: 44)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(.white)
            }
            lengthMenu(m)
            Menu {
                Picker("Snap to", selection: $snap) {
                    ForEach(Snap.allCases) { Text($0.title).tag($0) }
                }
            } label: {
                chip("Snap: \(snap.title)", icon: "magnet")
            }
            .disabled(aAn?.beat == nil && bAn?.beat == nil)
            Spacer(minLength: 0)
        }
        .buttonStyle(PressableStyle())

        songRow(b, an: bAn, label: "INTO", time: "Comes in at \(clock(m.wrappedValue.entryAt))") { step in
            m.wrappedValue.entryAt = clamp(m.wrappedValue.entryAt + step * nudge(bAn), 0, max(0, durB - 1))
        }

        Text("Drag either song left or right to change where they meet. Play hears it from a few seconds before.")
            .font(.caption).foregroundStyle(Theme.text3)

        // the move
        VStack(alignment: .leading, spacing: 8) {
            Text("MOVE").font(.caption2.weight(.bold)).foregroundStyle(Theme.text2)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(CustomMix.styles, id: \.self) { s in
                        Button { pick(s, m) } label: {
                            Text(CustomMix.title(s))
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14).padding(.vertical, 9)
                                .background(m.wrappedValue.style == s ? Color.white : Theme.card2, in: Capsule())
                                .foregroundStyle(m.wrappedValue.style == s ? Color.black : Color.white)
                        }
                        .buttonStyle(PressableStyle())
                    }
                }
            }
            Text(blurb(m.wrappedValue.style)).font(.caption).foregroundStyle(Theme.text2)
        }

        if m.wrappedValue.style == .custom {
            curvesSection(m, plan: plan)
        } else if let plan {
            Button {
                var c = m.wrappedValue
                c.curves = MixCurves.from(plan)
                // the next song comes in at the start of the transition with curves (silent until its curve says)
                if c.lands { c.entryAt = max(0, c.entryAt - plan.overlap * plan.rate) }
                c.style = .custom
                m.wrappedValue = c
            } label: {
                Label("Change the curves of this move", systemImage: "slider.horizontal.3")
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                    .background(Theme.card2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(PressableStyle())
        }

        // options
        VStack(alignment: .leading, spacing: 10) {
            if let r = CustomMix.rate(aAn, bAn), let bpm = aAn?.bpm {
                Toggle(isOn: m.matchTempo) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Match the tempo")
                        Text(m.wrappedValue.lands
                             ? "Not used by this move: the next song starts after the first one stops."
                             : "“\(b.title)” plays at \(Int(bpm.rounded())) BPM (\(String(format: "%+.1f%%", (r - 1) * 100))) so the beats line up, then eases back to its own tempo.")
                            .font(.caption).foregroundStyle(Theme.text2)
                    }
                }
            } else {
                Text(aAn?.bpm == nil || bAn?.bpm == nil
                     ? "No steady beat found in one of these songs, so the tempo stays as it is."
                     : "The tempos are too far apart to match, so each song keeps its own.")
                    .font(.caption).foregroundStyle(Theme.text2)
            }
            if let ka = aAn?.key, let kb = bAn?.key {
                let fit = Camelot.compat(ka, kb) ?? 0
                Text("Keys \(ka) → \(kb): " + (fit >= 0.85 ? "they fit well together." : fit >= 0.6 ? "close enough." : "they clash a little, so a short transition or cutting the bass helps."))
                    .font(.caption).foregroundStyle(Theme.text2)
            }
        }
        .padding()
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

        if existing != nil {
            Button(role: .destructive) { confirmDelete = true } label: {
                Label("Delete this transition", systemImage: "trash")
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        if !settings.customTransitions {
            Text("Custom transitions are turned off in Settings › DJ, so this one is saved but won’t play until you turn them on.")
                .font(.caption).foregroundStyle(.orange)
        }
    }

    @ViewBuilder private func curvesSection(_ m: Binding<CustomMix>, plan: MixPlan?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Knob", selection: $lane) {
                ForEach(MixLane.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if lane.bothSongs {
                Picker("Song", selection: $editNext) {
                    Text(a.title).tag(false)
                    Text(b.title).tag(true)
                }
                .pickerStyle(.segmented)
            }
            let curves = Binding<MixCurves>(get: { m.wrappedValue.curves ?? MixCurves() }, set: { m.wrappedValue.curves = $0 })
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !(preview.playing && preview.playingId == pairId))) { _ in
                CurveEditor(curves: curves, lane: lane, editNext: lane.bothSongs && editNext,
                            bars: m.wrappedValue.beats.map { max(1, $0 / 4) },
                            playhead: playheadFraction(plan))
            }
            .frame(height: 190)
            Text(lane.hint + " Drag a point to move it, tap the line to add one, tap a point to remove it.")
                .font(.caption).foregroundStyle(Theme.text2)
            HStack(spacing: 10) {
                Button {
                    var c = curves.wrappedValue
                    let rest = lane.rest
                    let def: [MixPt]
                    switch lane {
                    case .volume: def = editNext ? [MixPt(x: 0, y: 0), MixPt(x: 1, y: 1)] : [MixPt(x: 0, y: 1), MixPt(x: 1, y: 0)]
                    default: def = [MixPt(x: 0, y: rest), MixPt(x: 1, y: rest)]
                    }
                    c.set(lane, next: lane.bothSongs && editNext, def)
                    curves.wrappedValue = c
                } label: { chip("Reset this curve", icon: "arrow.counterclockwise") }
                Menu {
                    ForEach(CustomMix.styles.filter { $0 != .custom }, id: \.self) { s in
                        Button(CustomMix.title(s)) {
                            var c = m.wrappedValue
                            c.style = s
                            if let p = makePlan(c) {
                                c.curves = MixCurves.from(p)
                                if c.lands { c.entryAt = max(0, c.entryAt - p.overlap * p.rate) }
                            }
                            c.style = .custom
                            m.wrappedValue = c
                        }
                    }
                } label: { chip("Start from a move", icon: "wand.and.stars") }
            }
            .buttonStyle(PressableStyle())
        }
        .padding()
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func songRow(_ t: Track, an: Analysis?, label: String, time: String, nudge: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 12) {
            ArtworkView(thumb: t.thumb, size: 200, corner: 6).frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.caption2.weight(.bold)).foregroundStyle(Theme.text3)
                Text(t.title).font(.headline).lineLimit(1)
                Text(t.artist).font(.caption).foregroundStyle(Theme.text2).lineLimit(1)
                Text(time).font(.caption.monospacedDigit()).foregroundStyle(Theme.text2)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 6) {
                HStack(spacing: 6) {
                    if let bpm = an?.bpm { Text("\(Int(bpm.rounded())) BPM").font(.caption.weight(.semibold)) }
                    if let k = an?.key {
                        Text(k).font(.caption.weight(.bold)).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Theme.accent2.opacity(0.35), in: RoundedRectangle(cornerRadius: 5))
                    }
                }
                HStack(spacing: 6) {
                    Button { nudge(-1) } label: { Image(systemName: "chevron.left").frame(width: 30, height: 26) }
                    Button { nudge(1) } label: { Image(systemName: "chevron.right").frame(width: 30, height: 26) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private func lengthMenu(_ m: Binding<CustomMix>) -> some View {
        let grid = aAn?.beat != nil
        let label: String = {
            if grid, let beats = m.wrappedValue.beats {
                return beats < 4 ? "\(beats) beats" : "\(beats / 4) bar" + (beats / 4 == 1 ? "" : "s")
            }
            return "\(Int(m.wrappedValue.length(aAn).rounded())) s"
        }()
        return Menu {
            if grid {
                ForEach([2, 4, 8, 16, 32, 64, 128], id: \.self) { n in
                    Button(n < 4 ? "\(n) beats" : "\(n / 4) bar" + (n == 4 ? "" : "s")) {
                        m.wrappedValue.beats = n
                        m.wrappedValue.seconds = Double(n) * (aAn?.beat ?? 0.5)
                    }
                }
            }
            ForEach([1, 2, 4, 6, 8, 10, 12, 16, 20, 30], id: \.self) { s in
                Button("\(s) seconds") {
                    m.wrappedValue.beats = nil
                    m.wrappedValue.seconds = Double(s)
                }
            }
        } label: {
            chip(label, icon: "arrow.left.and.right")
        }
    }

    private func chip(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12).frame(height: 44)
            .background(Theme.card2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func blurb(_ s: MixPlan.Style) -> String {
        switch s {
        case .blend: return "Both songs play together in time; the basses swap halfway and the first song fades out."
        case .crossfade: return "One fades out while the other fades in."
        case .filter: return "The first song gets muffled while the next one opens up out of a thin high-pass."
        case .fadeUnder: return "The next song slides in quietly under the first one’s fade."
        case .echo: return "The first song is cut into an echo in time with the beat; the next drops in when the transition ends."
        case .washout: return "A rising filter and echo wash the first song away; the next drops in when the transition ends."
        case .cut: return "A hard cut from one song to the other at the end of the transition."
        case .brake: return "The first song stops like a turntable losing power, then the next drops in."
        case .gapless: return "The next song starts the moment the first ends."
        case .custom: return "Your own curves: pick a knob and drag the lines."
        }
    }

    // MARK: actions

    private func pick(_ s: MixPlan.Style, _ m: Binding<CustomMix>) {
        var c = m.wrappedValue
        if s == .custom, c.style != .custom {
            if let p = makePlan(c) {
                c.curves = MixCurves.from(p)
                if c.lands { c.entryAt = max(0, c.entryAt - p.overlap * p.rate) }
            }
        } else if c.style == .custom, [.echo, .washout, .cut, .brake].contains(s), let p = makePlan(c) {
            // the next song starts at the end with these: keep it landing on the same spot
            c.entryAt = min(max(0, durB - 1), c.entryAt + p.overlap * p.rate)
        }
        c.style = s
        if s == .echo, c.beats == nil || (c.beats ?? 0) > 8, aAn?.beat != nil { c.beats = 2 }
        m.wrappedValue = c
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func togglePreview(_ m: CustomMix) {
        if preview.playing && preview.playingId == pairId {
            preview.stop()
            return
        }
        guard let aURL, let bURL, let p = makePlan(m) else { return }
        if player.isPlaying { player.pause() }
        preview.play(p, id: pairId, a: a, aURL: aURL, aAn: aAn, b: b, bURL: bURL, bAn: bAn)
    }

    private func save() {
        guard let m = mix else { return }
        preview.stop()
        store.save(m)
        replanIfPlaying()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        dismiss()
    }

    private func replanIfPlaying() {
        if player.current?.id == a.id, player.nextTrack?.id == b.id { player.replan() }
    }

    private func makePlan(_ m: CustomMix) -> MixPlan? {
        guard durA > 0, durB > 0 else { return nil }
        return MixPlanner.custom(m, a: a, aAn: aAn, durA: durA, b: b, bAn: bAn, durB: durB, floor: 0)
    }

    private func playheadFraction(_ p: MixPlan?) -> Double? {
        guard let p, preview.playingId == pairId, let e = preview.elapsed, e >= 0, e <= p.overlap else { return nil }
        return e / max(0.05, p.overlap)
    }

    private func nudge(_ an: Analysis?) -> Double { an?.beat ?? 0.25 }

    private func clock(_ s: Double) -> String {
        String(format: "%d:%04.1f", Int(max(0, s)) / 60, max(0, s).truncatingRemainder(dividingBy: 60))
    }

    // MARK: loading

    private func load() async {
        guard mix == nil else { return }
        guard let ep = AppModel.shared.endpoint else {
            failed = "Connect to your Plex server to edit transitions."
            return
        }
        do {
            let u1 = try await TrackCache.shared.fetch(a, ep: ep)
            let u2 = try await TrackCache.shared.fetch(b, ep: ep)
            aURL = u1
            bURL = u2
            durA = Self.duration(u1) ?? a.duration
            durB = Self.duration(u2) ?? b.duration
            aAn = await AnalysisStore.shared.analyze(a, url: u1)
            bAn = await AnalysisStore.shared.analyze(b, url: u2)
            aPeaks = await Waveform.peaks(id: a.id, url: u1)
            bPeaks = await Waveform.peaks(id: b.id, url: u2)
            if aAn?.beat == nil, bAn?.beat == nil { snap = .off }
            if let e = existing {
                mix = e
            } else if let p = startPlan, !p.userMade {
                mix = CustomMix(plan: p, a: a, b: b)
            } else {
                let o = PlanOptions(mode: .dj, style: settings.djStyle, crossfade: settings.crossfadeSeconds,
                                    beatMatch: true, maxStretch: max(0.06, settings.maxTempoChange / 100),
                                    skipSilence: settings.skipSilence, gaplessAlbums: false, mixCount: 0, recent: [])
                if let p = MixPlanner.plans(a: a, aAn: aAn, durA: durA, b: b, bAn: bAn, durB: durB, floor: 0, o: o).first {
                    mix = CustomMix(plan: p, a: a, b: b)
                } else {
                    var p = MixPlan(style: .crossfade, title: "", mixStart: max(0, durA - 8), overlap: 6, bStart: 0)
                    p.beat = aAn?.beat ?? 0.5
                    mix = CustomMix(plan: p, a: a, b: b)
                }
            }
        } catch {
            failed = "Couldn’t load the songs (\(error.localizedDescription))."
        }
    }

    private static func duration(_ u: URL) -> Double? {
        guard let f = try? AVAudioFile(forReading: u) else { return nil }
        return Double(f.length) / f.processingFormat.sampleRate
    }
}

// MARK: - the two waveforms

/// Both songs' waveforms on one timeline, with the transition boxed in the middle (like a DJ app):
/// drag the top one to change where the first song is left, the bottom one to change where the next comes in.
struct MixTimeline: View {
    @Binding var mix: CustomMix
    let plan: MixPlan?
    let aAn: Analysis?
    let bAn: Analysis?
    let aPeaks: [Float]
    let bPeaks: [Float]
    let durA: Double
    let durB: Double
    let snap: TransitionEditor.Snap
    let playhead: Double?

    @State private var dragA: Double?
    @State private var dragB: Double?

    private var D: Double { max(0.05, plan?.overlap ?? mix.length(aAn)) }
    private var rate: Double { plan?.rate ?? 1 }
    private var bOffset: Double { plan?.bEntryOffset ?? 0 }
    private var window: (Double, Double) {
        let pad = max(5, D * 0.45)
        return (-pad, D + max(pad, plan?.tail ?? 0))
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let (t0, t1) = window
            let spp = (t1 - t0) / Double(w)
            let laneH = (geo.size.height - 12) / 2
            ZStack(alignment: .topLeading) {
                VStack(spacing: 12) {
                    lane(next: false, t0: t0, spp: spp)
                        .frame(height: laneH)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 1)
                            .onChanged { g in
                                if dragA == nil { dragA = mix.exitAt }
                                mix.exitAt = clamp((dragA ?? 0) - Double(g.translation.width) * spp, 0, max(0, durA - 0.5))
                            }
                            .onEnded { _ in
                                mix.exitAt = clamp(snapped(mix.exitAt, aAn), 0, max(0, durA - 0.5))
                                dragA = nil
                                UISelectionFeedbackGenerator().selectionChanged()
                            })
                    lane(next: true, t0: t0, spp: spp)
                        .frame(height: laneH)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 1)
                            .onChanged { g in
                                if dragB == nil { dragB = mix.entryAt }
                                mix.entryAt = clamp((dragB ?? 0) - Double(g.translation.width) * spp * rate, 0, max(0, durB - 1))
                            }
                            .onEnded { _ in
                                mix.entryAt = clamp(snapped(mix.entryAt, bAn), 0, max(0, durB - 1))
                                dragB = nil
                                UISelectionFeedbackGenerator().selectionChanged()
                            })
                }
                // the transition
                let x0 = CGFloat((0 - t0) / spp), x1 = CGFloat((D - t0) / spp)
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Theme.accent2, lineWidth: 2)
                    .frame(width: max(2, x1 - x0), height: geo.size.height)
                    .offset(x: x0)
                    .allowsHitTesting(false)
                if let ph = playhead {
                    let x = CGFloat((ph - t0) / spp)
                    if x >= 0, x <= w {
                        Rectangle().fill(Color.green).frame(width: 3, height: geo.size.height).offset(x: x - 1.5)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func lane(next: Bool, t0: Double, spp: Double) -> some View {
        Canvas { ctx, size in
            let mid = size.height / 2
            let peaks = next ? bPeaks : aPeaks
            let an = next ? bAn : aAn
            let tint = next ? Theme.accent2 : Theme.accent
            // beat grid (bars brighter)
            if let beat = an?.beat, let down = an?.downbeat, beat > 0.15 {
                let tA = t0, tB = t0 + spp * Double(size.width)
                var k = floor(((pos(tA, next: next) ?? 0) - down) / beat) - 1
                while true {
                    let p = down + k * beat
                    guard let t = time(ofPos: p, next: next) else { break }
                    if t > tB { break }
                    if t >= tA {
                        let x = CGFloat((t - t0) / spp)
                        let isBar = Int(k.rounded()) % 4 == 0
                        ctx.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)),
                                 with: .color(.white.opacity(isBar ? 0.16 : 0.05)))
                    }
                    k += 1
                    if k > 100_000 { break }
                }
            }
            // the waveform: dim where the song isn't heard, bright as loud as it plays
            var x: CGFloat = 0
            while x < size.width {
                let t = t0 + Double(x) * spp
                if let p = pos(t, next: next), p >= 0 {
                    let i = Int(p * Waveform.perSecond)
                    if i >= 0, i < peaks.count {
                        let v = CGFloat(peaks[i]) * (mid - 3)
                        ctx.fill(Path(CGRect(x: x, y: mid - v, width: 1.6, height: max(1, v * 2))), with: .color(tint.opacity(0.22)))
                        let g = CGFloat(gain(t, next: next))
                        if g > 0.01 {
                            ctx.fill(Path(CGRect(x: x, y: mid - v * g, width: 1.6, height: max(1, v * g * 2))), with: .color(tint))
                        }
                    }
                }
                x += 2
            }
            // the volume line through the transition
            var line = Path()
            var started = false
            var lx: CGFloat = max(0, CGFloat((0 - t0) / spp))
            let end = min(size.width, CGFloat((D - t0) / spp))
            while lx <= end {
                let t = t0 + Double(lx) * spp
                let y = size.height - 4 - CGFloat(gain(t, next: next)) * (size.height - 8)
                if started { line.addLine(to: CGPoint(x: lx, y: y)) } else { line.move(to: CGPoint(x: lx, y: y)); started = true }
                lx += 3
            }
            ctx.stroke(line, with: .color(.yellow), lineWidth: 2)
            // which song
            let label = Text(next ? "NEXT" : "NOW").font(.caption2.weight(.heavy)).foregroundColor(.white.opacity(0.7))
            ctx.draw(label, at: CGPoint(x: 8, y: 8), anchor: .topLeading)
        }
    }

    /// the song's own position at timeline time `t` (seconds from the transition's start)
    private func pos(_ t: Double, next: Bool) -> Double? {
        if !next { return mix.exitAt + t }
        let rel = t - bOffset
        return mix.entryAt + (rel >= 0 ? rel * rate : rel)
    }

    private func time(ofPos p: Double, next: Bool) -> Double? {
        if !next { return p - mix.exitAt }
        let rel = p - mix.entryAt
        return bOffset + (rel >= 0 ? rel / max(0.5, rate) : rel)
    }

    /// how loud the song plays at timeline time `t`
    private func gain(_ t: Double, next: Bool) -> Double {
        guard let plan else { return next ? (t >= D ? 1 : 0) : (t <= 0 ? 1 : 0) }
        if !next {
            if t < 0 { return 1 }
            if t > D + plan.tail { return 0 }
            let k = MixPerformer.knobs(plan, t: t).a
            return Double(k.fader * k.input)
        }
        if t < bOffset { return 0 }
        if t > D + 1 { return 1 }
        return Double(MixPerformer.knobs(plan, t: t).b.fader)
    }

    private func snapped(_ t: Double, _ an: Analysis?) -> Double {
        guard snap != .off, let an, let beat = an.beat, beat > 0.15 else { return t }
        let d = an.downbeat ?? 0
        let g = snap == .bar ? beat * 4 : beat
        var s = d + ((t - d) / g).rounded() * g
        if s < 0 { s += g }
        return s
    }
}

// MARK: - drawing a curve

struct CurveEditor: View {
    @Binding var curves: MixCurves
    let lane: MixLane
    let editNext: Bool
    let bars: Int?
    let playhead: Double?

    @State private var dragging: Int?
    private let pad: CGFloat = 12

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            Canvas { ctx, size in
                let r = CGRect(x: pad, y: pad, width: size.width - pad * 2, height: size.height - pad * 2)
                // grid: bars (or quarters)
                let n = max(1, min(32, bars ?? 4))
                for i in 0...n {
                    let x = r.minX + r.width * CGFloat(i) / CGFloat(n)
                    ctx.fill(Path(CGRect(x: x, y: r.minY, width: 1, height: r.height)), with: .color(.white.opacity(i == 0 || i == n ? 0.25 : 0.08)))
                }
                for y in [0.0, 0.5, 1.0] {
                    let yy = r.minY + r.height * CGFloat(1 - y)
                    ctx.fill(Path(CGRect(x: r.minX, y: yy, width: r.width, height: 1)), with: .color(.white.opacity(lane == .filter && y == 0.5 ? 0.3 : 0.1)))
                }
                ctx.draw(Text(lane.top).font(.caption2).foregroundColor(.white.opacity(0.5)), at: CGPoint(x: r.maxX - 2, y: r.minY + 2), anchor: .topTrailing)
                ctx.draw(Text(lane.bottom).font(.caption2).foregroundColor(.white.opacity(0.5)), at: CGPoint(x: r.maxX - 2, y: r.maxY - 2), anchor: .bottomTrailing)
                if lane == .filter {
                    ctx.draw(Text("Off").font(.caption2).foregroundColor(.white.opacity(0.5)), at: CGPoint(x: r.maxX - 2, y: r.midY - 2), anchor: .bottomTrailing)
                }
                // the other song's curve, faint
                if lane.bothSongs {
                    ctx.stroke(path(curves.points(lane, next: !editNext), in: r), with: .color((editNext ? Theme.accent : Theme.accent2).opacity(0.4)),
                               style: StrokeStyle(lineWidth: 2, dash: [4, 4]))
                }
                let pts = curves.points(lane, next: editNext)
                let tint = editNext ? Theme.accent2 : Theme.accent
                ctx.stroke(path(pts, in: r), with: .color(tint), lineWidth: 3)
                for (i, p) in pts.enumerated() {
                    let c = point(p, in: r)
                    let s: CGFloat = dragging == i ? 18 : 13
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - s / 2, y: c.y - s / 2, width: s, height: s)), with: .color(.white))
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - s / 2 + 3, y: c.y - s / 2 + 3, width: s - 6, height: s - 6)), with: .color(tint))
                }
                if let ph = playhead {
                    let x = r.minX + r.width * CGFloat(ph)
                    ctx.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(.green))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 3)
                .onChanged { g in
                    let r = CGRect(x: pad, y: pad, width: size.width - pad * 2, height: size.height - pad * 2)
                    var pts = curves.points(lane, next: editNext)
                    if dragging == nil {
                        if let i = nearest(g.startLocation, pts, in: r) {
                            dragging = i
                        } else {
                            let v = value(g.startLocation, in: r)
                            pts.append(MixPt(x: clamp(v.x, 0.01, 0.99), y: v.y))
                            pts.sort { $0.x < $1.x }
                            dragging = pts.firstIndex { abs($0.x - clamp(v.x, 0.01, 0.99)) < 1e-9 }
                        }
                    }
                    guard let i = dragging, i < pts.count else { return }
                    var v = value(g.location, in: r)
                    // the first and last points stay at the start and end
                    if i == 0 { v.x = 0 } else if i == pts.count - 1 { v.x = 1 } else {
                        v.x = clamp(v.x, pts[i - 1].x + 0.01, pts[i + 1].x - 0.01)
                    }
                    // catch the edges (and the middle of the filter)
                    if v.y < 0.03 { v.y = 0 } else if v.y > 0.97 { v.y = 1 }
                    if lane == .filter, abs(v.y - 0.5) < 0.03 { v.y = 0.5 }
                    pts[i] = MixPt(x: v.x, y: v.y)
                    var c = curves
                    c.set(lane, next: editNext, pts)
                    curves = c
                }
                .onEnded { _ in
                    dragging = nil
                    UISelectionFeedbackGenerator().selectionChanged()
                })
            .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                let r = CGRect(x: pad, y: pad, width: size.width - pad * 2, height: size.height - pad * 2)
                var pts = curves.points(lane, next: editNext)
                if let i = nearest(tap.location, pts, in: r) {
                    guard i != 0, i != pts.count - 1 else { return }
                    pts.remove(at: i)
                } else {
                    let v = value(tap.location, in: r)
                    pts.append(MixPt(x: clamp(v.x, 0.01, 0.99), y: v.y))
                }
                var c = curves
                c.set(lane, next: editNext, pts)
                curves = c
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            })
        }
        .background(Theme.bg.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func point(_ p: MixPt, in r: CGRect) -> CGPoint {
        CGPoint(x: r.minX + r.width * CGFloat(p.x), y: r.minY + r.height * CGFloat(1 - p.y))
    }

    private func value(_ c: CGPoint, in r: CGRect) -> (x: Double, y: Double) {
        (clamp(Double((c.x - r.minX) / max(1, r.width)), 0, 1), clamp(Double(1 - (c.y - r.minY) / max(1, r.height)), 0, 1))
    }

    private func nearest(_ c: CGPoint, _ pts: [MixPt], in r: CGRect) -> Int? {
        var best: (Int, CGFloat)?
        for (i, p) in pts.enumerated() {
            let q = point(p, in: r)
            let d = hypot(q.x - c.x, q.y - c.y)
            if d < 26, d < (best?.1 ?? .infinity) { best = (i, d) }
        }
        return best?.0
    }

    private func path(_ pts: [MixPt], in r: CGRect) -> Path {
        var p = Path()
        guard let f = pts.first else { return p }
        p.move(to: CGPoint(x: r.minX, y: point(f, in: r).y))
        for q in pts { p.addLine(to: point(q, in: r)) }
        if let l = pts.last { p.addLine(to: CGPoint(x: r.maxX, y: point(l, in: r).y)) }
        return p
    }
}

// MARK: - your transitions (Settings › DJ)

struct CustomTransitionsPage: View {
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var player: PlayerController
    @ObservedObject private var store = CustomMixes.shared

    struct Pair: Identifiable {
        let a: Track
        let b: Track
        var id: String { CustomMixes.key(a.id, b.id) }
    }

    @State private var editing: Pair?
    @State private var pickingFirst = false
    @State private var pickingSecond = false
    @State private var first: Track?

    var body: some View {
        Form {
            Section {
                Toggle("Use my transitions", isOn: $settings.customTransitions)
            } footer: {
                Text("When a song you made a transition for is followed by its partner, the DJ plays your transition instead of picking its own. Works in the queue, playlists, radio and DJ sets.")
            }
            .listRowBackground(Theme.card)

            if let cur = player.current, let next = player.nextTrack {
                Section {
                    Button {
                        editing = Pair(a: cur, b: next)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(store.get(cur.id, next.id) == nil ? "Make one for what’s playing" : "Edit the one for what’s playing", systemImage: "waveform")
                            Text("\(cur.title) → \(next.title)").font(.caption).foregroundStyle(Theme.text2).lineLimit(1)
                        }
                    }
                }
                .listRowBackground(Theme.card)
            }

            Section {
                Button {
                    first = nil
                    pickingFirst = true
                } label: { Label("New transition", systemImage: "plus") }
                ForEach(store.sorted) { m in
                    Button {
                        if let a = library.trackById[m.fromId], let b = library.trackById[m.toId] { editing = Pair(a: a, b: b) }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: m.style == .custom ? "slider.horizontal.3" : "arrow.right")
                                .foregroundStyle(Theme.accent).frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.fromTitle).lineLimit(1)
                                Text("→ \(m.toTitle)").lineLimit(1)
                                Text("\(m.styleTitle) · \(m.fromArtist) → \(m.toArtist)").font(.caption).foregroundStyle(Theme.text2).lineLimit(1)
                            }
                            Spacer()
                            if library.trackById[m.fromId] == nil || library.trackById[m.toId] == nil {
                                Text("Not in library").font(.caption2).foregroundStyle(Theme.text3)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { idx in
                    let list = store.sorted
                    for i in idx where i < list.count { store.remove(list[i].id) }
                    player.replan()
                }
            } header: {
                Text("Your transitions (\(store.all.count))")
            } footer: {
                Text("Swipe left to delete one. You can also make one from the DJ Booth for the song that’s playing and the next.")
            }
            .listRowBackground(Theme.card)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("Custom transitions")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $pickingFirst, onDismiss: {
            if first != nil { pickingSecond = true }
        }) {
            SongPickerSheet(title: "From this song…") { t in first = t }
        }
        .sheet(isPresented: $pickingSecond) {
            SongPickerSheet(title: "…into this song") { t in
                if let f = first {
                    first = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { editing = Pair(a: f, b: t) }
                }
            }
        }
        .sheet(item: $editing) { p in
            TransitionEditor(a: p.a, b: p.b)
        }
    }
}
