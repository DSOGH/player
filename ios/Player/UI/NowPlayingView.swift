import SwiftUI

struct NowPlayingView: View {
    /// true when it's a pane next to the library (unfolded / big screens): no dismissing
    var embedded = false
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var booth = false
    @State private var panel: Panel?
    @State private var dragY: CGFloat = 0
    @State private var swipeX: CGFloat = 0
    @State private var bgImage: UIImage?
    @State private var burst = false
    @Namespace private var ns

    /// lyrics and the queue open inside the player (the artwork shrinks to a header)
    enum Panel { case lyrics, queue }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let wide = w > h * 1.15 && h < 560      // a phone on its side: artwork left, controls right
            Group {
                if wide && panel == nil {
                    HStack(spacing: 28) {
                        artwork(width: min(h - 40, w * 0.42))
                        VStack(spacing: 0) {
                            topBar
                            Spacer(minLength: 6)
                            titleRow
                            Scrubber().padding(.top, 10)
                            controls
                            MixChip { booth = true }.padding(.top, 8)
                            Spacer(minLength: 6)
                            bottomBar.padding(.bottom, 6)
                        }
                    }
                } else {
                    VStack(spacing: 0) {
                        if !embedded {
                            Capsule().fill(.white.opacity(0.35)).frame(width: 40, height: 5).padding(.top, 8)
                        }
                        topBar
                        if let panel {
                            compactHeader.padding(.top, 6)
                            Group {
                                switch panel {
                                case .lyrics: LyricsPanel()
                                case .queue: QueuePanel()
                                }
                            }
                            .frame(maxHeight: .infinity)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                            Scrubber().padding(.top, 6)
                            controlRow(compact: true)
                        } else {
                            Spacer(minLength: 10)
                            artwork(width: max(120, min(w - 48, h * 0.46, 420)))
                            Spacer(minLength: 16)
                            titleRow
                            Scrubber().padding(.top, 14)
                            controls.padding(.top, 6)
                            MixChip { booth = true }.padding(.top, 14)
                            Spacer(minLength: 12)
                        }
                        bottomBar.padding(.bottom, 8)
                    }
                }
            }
            .padding(.horizontal, 24)
            // the content is exactly the screen's size: nothing (like the blurred artwork) can widen it
            .frame(width: w, height: h)
            .background { background }
            .offset(y: dragY)
            .gesture(
                DragGesture()
                    .onChanged { v in
                        guard !embedded, panel == nil else { return }
                        if v.translation.height > 0, abs(v.translation.height) > abs(v.translation.width) { dragY = v.translation.height }
                    }
                    .onEnded { v in
                        guard !embedded, panel == nil else { return }
                        if v.translation.height > 140 { dismiss() } else { withAnimation(.spring()) { dragY = 0 } }
                    }
            )
        }
        .sheet(isPresented: $booth) { DJBoothView().presentationDetents([.large]) }
        .sheet(item: Binding(get: { embedded ? nil : app.addToPlaylist }, set: { app.addToPlaylist = $0 })) { l in
            AddToPlaylistSheet(tracks: l.tracks)
        }
        .sheet(item: Binding(get: { embedded ? nil : app.sendSong }, set: { app.sendSong = $0 })) { t in
            SendToFriendSheet(track: t)
        }
        .sheet(item: Binding(get: { embedded ? nil : app.songInfo }, set: { app.songInfo = $0 })) { t in
            SongInfoSheet(track: t).presentationDetents([.medium, .large])
        }
        .task(id: player.current?.thumb) {
            guard let thumb = player.current?.thumb, let ep = AppModel.shared.endpoint else { return }
            let img = await ImageCache.shared.image(thumb, size: 600, ep: ep)
            withAnimation(.easeInOut(duration: 0.6)) { bgImage = img }
        }
    }

    private func toggle(_ p: Panel) {
        withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { panel = panel == p ? nil : p }
    }

    /// small artwork + title, when lyrics or the queue are open
    private var compactHeader: some View {
        HStack(spacing: 12) {
            ArtworkView(thumb: player.current?.thumb, size: 300, corner: 8)
                .matchedGeometryEffect(id: "art", in: ns)
                .frame(width: 56, height: 56)
                .onTapGesture { withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { panel = nil } }
            VStack(alignment: .leading, spacing: 2) {
                Text(player.current?.title ?? "").font(.headline).lineLimit(1)
                Button { openArtist() } label: {
                    Text(player.current?.artist ?? "").font(.subheadline).foregroundStyle(Theme.text2).lineLimit(1)
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 4)
            likeButton.font(.title3)
        }
        .foregroundStyle(.white)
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
            if embedded {
                Color.clear.frame(width: 40, height: 40)
            } else {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.down").font(.title3.weight(.semibold)).frame(width: 40, height: 40)
                }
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
                    Button { app.addToPlaylist = TrackList([t]) } label: { Label("Add to playlist", systemImage: "text.badge.plus") }
                    Button { app.sendSong = t } label: { Label("Send to a friend", systemImage: "paperplane") }
                    Button { openAlbum() } label: { Label("Go to album", systemImage: "opticaldisc") }
                    Button { openArtist() } label: { Label("Go to artist", systemImage: "music.mic") }
                    Button { app.songInfo = t } label: { Label("Song details", systemImage: "info.circle") }
                }
                Button { booth = true } label: { Label("DJ Booth", systemImage: "slider.vertical.3") }
                Button { app.carMode = true } label: { Label("Car mode", systemImage: "car.fill") }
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
                .matchedGeometryEffect(id: "art", in: ns)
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
                .overlay {
                    Image(systemName: "heart.fill")
                        .font(.system(size: width * 0.3))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.45), radius: 16)
                        .scaleEffect(burst ? 1 : 0.3)
                        .opacity(burst ? 0.95 : 0)
                        .allowsHitTesting(false)
                }
        }
        .onTapGesture(count: 2) { doubleTapLike() }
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
                Button { openAlbum() } label: {
                    Text(player.current?.title ?? "Not playing").font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.8)
                }
                .buttonStyle(.plain)
                Button { openArtist() } label: {
                    Text(player.current?.artist ?? "").font(.title3).foregroundStyle(Theme.text2).lineLimit(1)
                }
                .buttonStyle(.plain)
                if let t = player.current, !t.album.isEmpty {
                    Button { openAlbum() } label: {
                        Label(t.album + (t.year > 0 ? " · \(t.year)" : ""), systemImage: "opticaldisc")
                            .font(.footnote.weight(.medium)).foregroundStyle(Theme.text3).lineLimit(1)
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer()
            likeButton.font(.title2)
        }
        .foregroundStyle(.white)
    }

    /// double-tap the artwork: like it, with a heart
    private func doubleTapLike() {
        guard let t = player.current else { return }
        if !library.isLiked(t) { library.toggleLike(t) }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.55)) { burst = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) {
            withAnimation(.easeOut(duration: 0.3)) { burst = false }
        }
    }

    private func openArtist() {
        guard let t = player.current else { return }
        app.open(.artist(library.artist(of: t)))
    }

    private func openAlbum() {
        guard let t = player.current, !t.albumKey.isEmpty else { return }
        app.open(.album(library.album(of: t)))
    }

    @ViewBuilder
    private var likeButton: some View {
        if let t = player.current {
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.5)) { library.toggleLike(t) }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } label: {
                Image(systemName: library.isLiked(t) ? "heart.fill" : "heart")
                    .foregroundStyle(library.isLiked(t) ? Theme.accent : .white)
                    .scaleEffect(library.isLiked(t) ? 1.1 : 1)
            }
        }
    }

    private var controls: some View { controlRow(compact: false) }

    private func controlRow(compact: Bool) -> some View {
        HStack {
            Button { player.previous() } label: { Image(systemName: "backward.fill").font(.system(size: compact ? 24 : 30)) }
            Spacer()
            Button { player.togglePlay() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: compact ? 36 : 48))
                    .frame(width: compact ? 60 : 80, height: compact ? 60 : 80)
                    .contentShape(Rectangle())
            }
            Spacer()
            Button { player.next() } label: { Image(systemName: "forward.fill").font(.system(size: compact ? 24 : 30)) }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 30)
    }

    private var bottomBar: some View {
        HStack {
            panelButton(.lyrics, "quote.bubble")
            Spacer()
            Button { booth = true } label: { Image(systemName: "waveform").font(.title3).frame(width: 40, height: 34) }
            Spacer()
            AirPlayButton().frame(width: 34, height: 34)
            Spacer()
            panelButton(.queue, "list.bullet")
        }
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 20)
    }

    private func panelButton(_ p: Panel, _ icon: String) -> some View {
        Button { toggle(p) } label: {
            Image(systemName: panel == p ? icon.replacingOccurrences(of: "bubble", with: "bubble.fill") : icon)
                .font(.title3)
                .frame(width: 40, height: 34)
                .background(panel == p ? Color.white.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 8))
        }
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
