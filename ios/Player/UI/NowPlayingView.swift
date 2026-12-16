import SwiftUI

struct NowPlayingView: View {
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var settings: Settings
    @Environment(\.dismiss) private var dismiss
    @State private var sheet: Sheet?
    @State private var dragY: CGFloat = 0
    @State private var swipeX: CGFloat = 0
    @State private var bgImage: UIImage?

    enum Sheet: String, Identifiable {
        case booth, queue, lyrics
        var id: String { rawValue }
    }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                    Capsule().fill(.white.opacity(0.35)).frame(width: 40, height: 5).padding(.top, 8)
                    topBar
                    Spacer(minLength: 10)
                    artwork(width: min(geo.size.width - 48, 380))
                    Spacer(minLength: 16)
                    titleRow
                    Scrubber()
                        .padding(.top, 14)
                    controls
                        .padding(.top, 6)
                    MixChip { sheet = .booth }
                        .padding(.top, 14)
                    Spacer(minLength: 12)
                    bottomBar
                        .padding(.bottom, 8)
            }
            .padding(.horizontal, 24)
            // the content is exactly the screen's size: nothing (like the blurred artwork) can widen it
            .frame(width: geo.size.width, height: geo.size.height)
            .background { background }
            .offset(y: dragY)
            .gesture(
                DragGesture()
                    .onChanged { v in if v.translation.height > 0, abs(v.translation.height) > abs(v.translation.width) { dragY = v.translation.height } }
                    .onEnded { v in
                        if v.translation.height > 140 { dismiss() } else { withAnimation(.spring()) { dragY = 0 } }
                    }
            )
        }
        .sheet(item: $sheet) { s in
            switch s {
            case .booth: DJBoothView().presentationDetents([.large])
            case .queue: QueueView().presentationDetents([.medium, .large])
            case .lyrics: LyricsView().presentationDetents([.large])
            }
        }
        .task(id: player.current?.thumb) {
            guard let thumb = player.current?.thumb, let ep = AppModel.shared.endpoint else { return }
            let img = await ImageCache.shared.image(thumb, size: 600, ep: ep)
            withAnimation(.easeInOut(duration: 0.6)) { bgImage = img }
        }
    }

    private var background: some View {
        // overlays never change the size of what they sit on, so the oversized blur can't push the layout
        Theme.bg
            .overlay {
                if let bgImage {
                    Image(uiImage: bgImage).resizable().scaledToFill()
                        .blur(radius: 70).scaleEffect(1.4)
                        .opacity(0.75)
                }
            }
            .overlay(LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.65)], startPoint: .top, endPoint: .bottom))
            .clipped()
            .ignoresSafeArea()
    }

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down").font(.title3.weight(.semibold)).frame(width: 40, height: 40)
            }
            Spacer()
            VStack(spacing: 1) {
                Text("PLAYING FROM").font(.caption2.weight(.semibold)).foregroundStyle(Theme.text2)
                Text(player.playingFrom.isEmpty ? "Your library" : player.playingFrom).font(.footnote.weight(.semibold)).lineLimit(1)
            }
            Spacer()
            Menu {
                if let t = player.current {
                    Button { player.startRadio(t) } label: { Label("Start DJ Radio", systemImage: "dot.radiowaves.left.and.right") }
                }
                Menu {
                    Button("15 minutes") { player.setSleep(minutes: 15) }
                    Button("30 minutes") { player.setSleep(minutes: 30) }
                    Button("1 hour") { player.setSleep(minutes: 60) }
                    Button("End of this song") { player.setSleepAfterSong() }
                    if player.sleepAt != nil || player.sleepAfterSong { Button("Turn off", role: .destructive) { player.setSleep(minutes: nil) } }
                } label: { Label(sleepLabel, systemImage: "moon.zzz") }
                Picker("Repeat", selection: $player.repeatMode) {
                    Text("Repeat off").tag(RepeatMode.off)
                    Text("Repeat all").tag(RepeatMode.all)
                    Text("Repeat one").tag(RepeatMode.one)
                }
            } label: {
                Image(systemName: "ellipsis").font(.title3.weight(.semibold)).frame(width: 40, height: 40)
            }
        }
        .foregroundStyle(.white)
    }

    private var sleepLabel: String {
        if let s = player.sleepAt { return "Sleep timer · \(formatTime(s.timeIntervalSinceNow))" }
        if player.sleepAfterSong { return "Sleep timer · end of song" }
        return "Sleep timer"
    }

    private func artwork(width: CGFloat) -> some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !(player.isPlaying && settings.beatPulse))) { _ in
            ArtworkView(thumb: player.current?.thumb, size: 900, corner: 14)
                .frame(width: width, height: width)
                .shadow(color: .black.opacity(0.5), radius: 30, y: 14)
                .scaleEffect((player.isPlaying ? 1 : 0.86) * pulse())
                .animation(.spring(response: 0.45, dampingFraction: 0.75), value: player.isPlaying)
                .offset(x: swipeX)
                .overlay(alignment: .bottom) {
                    if player.isLoading {
                        ProgressView().padding(10).background(.ultraThinMaterial, in: Capsule()).padding(12)
                    }
                }
        }
        .gesture(
            DragGesture(minimumDistance: 20)
                .onChanged { v in if abs(v.translation.width) > abs(v.translation.height) { swipeX = v.translation.width * 0.6 } }
                .onEnded { v in
                    if v.translation.width < -90 { player.next() } else if v.translation.width > 90 { player.previous() }
                    withAnimation(.spring()) { swipeX = 0 }
                }
        )
    }

    /// the artwork thumps gently with the beat
    private func pulse() -> CGFloat {
        guard settings.beatPulse, player.isPlaying, let a = player.analysisNow, a.beatMatchable,
              let beat = a.beat, let down = a.downbeat else { return 1 }
        let pos = player.engine.decks.first(where: { $0.track?.id == player.current?.id })?.position ?? player.position
        var ph = (pos - down).truncatingRemainder(dividingBy: beat) / beat
        if ph < 0 { ph += 1 }
        return 1 + 0.018 * CGFloat(exp(-ph * 7))
    }

    private var titleRow: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text(player.current?.title ?? "Not playing").font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.8)
                Text(player.current?.artist ?? "").font(.title3).foregroundStyle(Theme.text2).lineLimit(1)
            }
            Spacer()
            if let t = player.current {
                Button { library.toggleLike(t, ep: AppModel.shared.endpoint) } label: {
                    Image(systemName: library.isLiked(t) ? "heart.fill" : "heart")
                        .font(.title2)
                        .foregroundStyle(library.isLiked(t) ? Theme.accent : .white)
                }
            }
        }
        .foregroundStyle(.white)
    }

    private var controls: some View {
        HStack {
            Button { player.previous() } label: { Image(systemName: "backward.fill").font(.system(size: 30)) }
            Spacer()
            Button { player.togglePlay() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 48))
                    .frame(width: 80, height: 80)
                    .contentShape(Rectangle())
            }
            Spacer()
            Button { player.next() } label: { Image(systemName: "forward.fill").font(.system(size: 30)) }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 30)
    }

    private var bottomBar: some View {
        HStack {
            Button { sheet = .lyrics } label: { Image(systemName: "quote.bubble").font(.title3) }
            Spacer()
            Button { sheet = .booth } label: { Image(systemName: "waveform").font(.title3) }
            Spacer()
            AirPlayButton().frame(width: 34, height: 34)
            Spacer()
            Button { sheet = .queue } label: { Image(systemName: "list.bullet").font(.title3) }
        }
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 20)
    }
}

/// Seek bar with the mix marked on it
struct Scrubber: View {
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var clock: PlaybackClock
    @State private var dragging: Double?

    var body: some View {
        let dur = max(1, player.duration)
        let pos = dragging ?? clock.position
        VStack(spacing: 6) {
            GeometryReader { g in
                let w = g.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.2)).frame(height: dragging == nil ? 5 : 9)
                    if let p = player.plan, player.mixing == nil {
                        let x0 = CGFloat(p.mixStart / dur) * w
                        let x1 = CGFloat(min(dur, p.mixEnd + p.tail) / dur) * w
                        Capsule().fill(Theme.accent.opacity(0.55)).frame(width: max(4, x1 - x0), height: dragging == nil ? 5 : 9).offset(x: x0)
                    }
                    Capsule().fill(.white).frame(width: max(0, min(w, CGFloat(pos / dur) * w)), height: dragging == nil ? 5 : 9)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in dragging = Double(clamp(v.location.x / w, 0, 1)) * dur }
                        .onEnded { v in
                            let t = Double(clamp(v.location.x / w, 0, 1)) * dur
                            player.seek(to: t)
                            dragging = nil
                        }
                )
                .animation(.easeOut(duration: 0.15), value: dragging == nil)
            }
            .frame(height: 22)
            HStack {
                Text(formatTime(pos))
                Spacer()
                if let badge = player.current?.formatBadge {
                    Text(badge).font(.caption2.weight(.bold)).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                }
                Spacer()
                Text("-" + formatTime(max(0, dur - pos)))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(Theme.text2)
        }
    }
}

/// "Next: Blend · 32 beats · 124 BPM in 0:12" — tap to open the DJ Booth, hold for the transition mode
struct MixChip: View {
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var clock: PlaybackClock
    @EnvironmentObject var settings: Settings
    let open: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(TransitionMode.allCases) { m in
                    Button { settings.transition = m } label: {
                        if settings.transition == m { Label(m.title, systemImage: "checkmark") } else { Text(m.title) }
                    }
                }
            } label: {
                Label(settings.transition.title, systemImage: settings.transition.icon)
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Theme.accent.opacity(0.9), in: Capsule())
                    .foregroundStyle(.white)
            }
            Button(action: open) {
                HStack(spacing: 6) {
                    if let m = player.mixing {
                        Image(systemName: m.icon)
                        if let wait = player.mixStartsIn, clock.position >= 0 {
                            Text("\(m.title) in \(Int(wait.rounded(.up)))s").lineLimit(1)
                        } else {
                            Text("Mixing · \(m.title)").lineLimit(1)
                        }
                    } else if let p = player.plan, let next = player.nextTrack {
                        Image(systemName: p.icon)
                        Text(nextText(p, next)).lineLimit(1)
                    } else if player.nextTrack != nil {
                        ProgressView().scaleEffect(0.7)
                        Text("Getting the next song ready…").lineLimit(1)
                    } else {
                        Text("End of queue").lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(.white.opacity(0.1), in: Capsule())
            }
        }
    }

    private func nextText(_ p: MixPlan, _ next: Track) -> String {
        var s = "Next: \(p.title)"
        if p.style == .blend, let bpm = p.bpmA { s += " · \(Int(bpm.rounded())) BPM" }
        if let p2 = player.plan, player.mixing == nil, case let c = max(0, p2.mixStart - clock.position), c < 600 { s += " in \(formatTime(c))" }
        return s
    }
}
