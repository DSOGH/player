import CoreImage
import SwiftUI

struct NowPlayingView: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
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
            let w = geo.size.width, fullH = geo.size.height
            // room for a clock pill the screen draws over the top corner (fold cover screen / opened sideways)
            let room = statusPillRoom(top: geo.safeAreaInsets.top, height: fullH)
            let h = fullH - room
            let wide = w > h * 1.15 && h < 560      // a phone on its side: artwork left, controls right
            // what's left for the artwork once everything else has its space (so nothing gets pushed off the screen)
            let others: CGFloat = (classic ? (settings.showNextMix ? 400 : 355) : (settings.showNextMix ? 410 : 362)) + (embedded ? 0 : 13)
            let artSide = max(110, min(w - 48, h - others, 420))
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
                        } else if classic {
                            Spacer(minLength: 10)
                            artwork(width: artSide)
                            Spacer(minLength: 16)
                            classicTitleRow
                            Scrubber().padding(.top, 16)
                            classicControls.padding(.top, 4)
                            Spacer(minLength: 10)
                        } else {
                            Spacer(minLength: 10)
                            artwork(width: artSide)
                            Spacer(minLength: 16)
                            titleRow
                            Scrubber().padding(.top, 14)
                            controls.padding(.top, 6)
                            if settings.showNextMix { MixChip { booth = true }.padding(.top, 14) }
                            Spacer(minLength: 12)
                        }
                        if classic {
                            classicBottom.padding(.bottom, embedded ? 14 : 10)
                        } else {
                            bottomBar.padding(.bottom, embedded ? 14 : 10)
                        }
                    }
                }
            }
            .padding(.horizontal, 24)
            // the content is exactly the screen's size: nothing (like the blurred artwork) can widen it
            .frame(width: w, height: h)
            .padding(.top, room)
            .background { background }
            .offset(y: dragY)
            .gesture(
                DragGesture(minimumDistance: 16)
                    .onChanged { v in
                        guard !embedded, panel == nil else { return }
                        if v.translation.height > 0, abs(v.translation.height) > abs(v.translation.width) { dragY = v.translation.height }
                    }
                    .onEnded { v in
                        guard !embedded, panel == nil else { return }
                        if v.translation.height > 140 { dismiss() } else { withAnimation(.spring()) { dragY = 0 } }
                    },
                // next to the library there's nothing to swipe away: leave every touch to the buttons
                including: embedded ? .subviews : .all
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
            guard let img = await ImageCache.shared.image(thumb, size: 600, ep: ep) else { return }
            // blurred once, small: moving it around then costs next to nothing
            let soft = await Task.detached(priority: .userInitiated) { DriftingArt.soften(img) }.value
            withAnimation(.easeInOut(duration: 0.8)) { bgImage = soft ?? img }
        }
    }

    private var classic: Bool { settings.playerStyle == .classic }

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
                    DriftingArt(image: bgImage, moving: settings.animatedBackground && player.isPlaying)
                        .opacity(0.8)
                        .transition(.opacity)
                }
            }
            .overlay(LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.65)], startPoint: .top, endPoint: .bottom))
            .clipped()
            .ignoresSafeArea()
    }

    private var topBar: some View {
        HStack {
            if embedded {
                moreMenu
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
            if embedded {
                Color.clear.frame(width: 44, height: 44)
            } else {
                moreMenu
            }
        }
        .foregroundStyle(.white)
    }

    private var moreMenu: some View {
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
                Image(systemName: "ellipsis").font(.title3.weight(.semibold)).frame(width: 44, height: 44).contentShape(Rectangle())
            }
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
                .scaleEffect((player.isPlaying || !settings.shrinkArtOnPause ? 1 : 0.86) * pulse())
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
        if settings.haptics { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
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
                if settings.haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            } label: {
                Image(systemName: library.isLiked(t) ? "heart.fill" : "heart")
                    .foregroundStyle(library.isLiked(t) ? Theme.accent : .white)
                    .scaleEffect(library.isLiked(t) ? 1.1 : 1)
            }
        }
    }

    // MARK: classic (the website's look)

    private var classicTitleRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Button { openAlbum() } label: {
                    Text(player.current?.title ?? "Not playing")
                        .font(.system(size: 27, weight: .heavy)).lineLimit(1).minimumScaleFactor(0.7)
                }
                .buttonStyle(.plain)
                .id(player.current?.id)
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
                HStack(spacing: 0) {
                    Button { openArtist() } label: { Text(player.current?.artist ?? "") }.buttonStyle(.plain)
                    if let t = player.current, !t.album.isEmpty {
                        Text(" — ")
                        Button { openAlbum() } label: { Text(t.album) }.buttonStyle(.plain)
                    }
                }
                .font(.title3).foregroundStyle(Theme.text2).lineLimit(1)
            }
            .animation(.spring(response: 0.45, dampingFraction: 0.85), value: player.current?.id)
            Spacer(minLength: 6)
            likeButton.font(.title2)
                .frame(width: 54, height: 54)
                .background(.white.opacity(0.14), in: Circle())
        }
        .foregroundStyle(.white)
    }

    private var classicControls: some View {
        HStack {
            Button {
                player.shuffleUpNext()
                if settings.haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
                app.showToast("Shuffled what’s next")
            } label: { Image(systemName: "shuffle").font(.title3.weight(.semibold)).foregroundStyle(Theme.text2) }
            Spacer()
            Button { player.previous() } label: { Image(systemName: "backward.fill").font(.system(size: 34)) }
            Spacer()
            Button { player.togglePlay() } label: {
                PlayPauseIcon(playing: player.isPlaying, size: 52)
                    .frame(width: 84, height: 84)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.85))
            Spacer()
            Button { player.next() } label: { Image(systemName: "forward.fill").font(.system(size: 34)) }
            Spacer()
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                    player.repeatMode = player.repeatMode == .off ? .all : player.repeatMode == .all ? .one : .off
                }
            } label: {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(player.repeatMode == .off ? Theme.text2 : Theme.accent)
            }
        }
        .foregroundStyle(.white)
        .buttonStyle(PressableStyle(scale: 0.85))
    }

    private var classicBottom: some View {
        VStack(spacing: 12) {
            HStack {
                panelButton(.lyrics, "text.bubble")
                Spacer()
                Button { booth = true } label: { Image(systemName: "waveform.path.ecg").font(.title3).frame(width: 48, height: 44).contentShape(Rectangle()) }
                Spacer()
                ModePill()
                Spacer()
                panelButton(.queue, "list.bullet")
            }
            .foregroundStyle(.white.opacity(0.8))
            .padding(.horizontal, 8)
            if settings.showNextMix {
                NextHint { booth = true }
            }
        }
    }

    private var controls: some View { controlRow(compact: false) }

    private func controlRow(compact: Bool) -> some View {
        HStack {
            Button { player.previous() } label: { Image(systemName: "backward.fill").font(.system(size: compact ? 24 : 30)) }
            Spacer()
            Button { player.togglePlay() } label: {
                PlayPauseIcon(playing: player.isPlaying, size: compact ? 36 : 48)
                    .frame(width: compact ? 60 : 80, height: compact ? 60 : 80)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.85))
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
            Button { booth = true } label: { Image(systemName: "waveform").font(.title3).frame(width: 48, height: 44).contentShape(Rectangle()) }
            Spacer()
            AirPlayButton().frame(width: 44, height: 44)
            Spacer()
            panelButton(.queue, "list.bullet")
        }
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .glassSurface(Capsule())
    }

    private func panelButton(_ p: Panel, _ icon: String) -> some View {
        Button { toggle(p) } label: {
            Image(systemName: panel == p ? icon.replacingOccurrences(of: "bubble", with: "bubble.fill") : icon)
                .font(.title3)
                .frame(width: 48, height: 40)
                .background(panel == p ? Color.white.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 10))
                .frame(height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.85))
    }
}

/// Some screens (a foldable's cover screen, or one opened sideways) draw the clock and battery as a floating pill
/// over the top corner without keeping room for it. How much to move down so buttons don't end up under it.
func statusPillRoom(top: CGFloat, height: CGFloat) -> CGFloat {
    guard UIDevice.current.userInterfaceIdiom == .phone, height >= 480, top < 44 else { return 0 }
    return 44 - top
}

/// Seek bar with the mix marked on it
struct Scrubber: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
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
                HStack(spacing: 6) {
                    if Settings.shared.showFormatBadge, let badge = player.current?.formatBadge {
                        Label(badge, systemImage: "waveform").font(.caption2.weight(.bold)).padding(.horizontal, 7).padding(.vertical, 3)
                            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                    }
                    if Settings.shared.showBpm, let bpm = player.analysisNow?.bpm {
                        Text("\(Int(bpm.rounded())) BPM" + (player.analysisNow?.key.map { " · \($0)" } ?? ""))
                            .font(.caption2.weight(.bold)).padding(.horizontal, 7).padding(.vertical, 3)
                            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                    }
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
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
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
                    .background(Theme.accent.opacity(0.85), in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.25), lineWidth: 0.8))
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
                .glassSurface(Capsule(), interactive: true)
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


/// Play / pause that morphs instead of swapping
struct PlayPauseIcon: View {
    let playing: Bool
    let size: CGFloat
    var body: some View {
        ZStack {
            Image(systemName: "pause.fill").opacity(playing ? 1 : 0).scaleEffect(playing ? 1 : 0.4).rotationEffect(.degrees(playing ? 0 : -90))
            Image(systemName: "play.fill").opacity(playing ? 0 : 1).scaleEffect(playing ? 0.4 : 1).rotationEffect(.degrees(playing ? 90 : 0))
        }
        .font(.system(size: size))
        .animation(.spring(response: 0.32, dampingFraction: 0.62), value: playing)
    }
}

/// The artwork, blurred and slowly drifting behind the player (like the website)
struct DriftingArt: View {
    let image: UIImage
    var moving: Bool
    @State private var phase = false

    var body: some View {
        GeometryReader { g in
            Image(uiImage: image).resizable().scaledToFill()
                .frame(width: g.size.width, height: g.size.height)
                .scaleEffect(phase ? 1.55 : 1.3)
                .rotationEffect(.degrees(phase ? 8 : -6))
                .offset(x: phase ? g.size.width * 0.06 : -g.size.width * 0.05, y: phase ? -g.size.height * 0.03 : g.size.height * 0.04)
        }
        .onAppear { start() }
        .onChange(of: moving) { _ in start() }
    }

    private func start() {
        if moving {
            withAnimation(.easeInOut(duration: 16).repeatForever(autoreverses: true)) { phase.toggle() }
        } else {
            withAnimation(.easeInOut(duration: 1.2)) { phase = false }
        }
    }

    /// a small, heavily blurred copy (made once per song)
    static func soften(_ img: UIImage) -> UIImage? {
        guard let cg = img.cgImage else { return nil }
        let ci = CIImage(cgImage: cg)
        let k = 160 / max(1, CGFloat(cg.width))
        let small = ci.transformed(by: CGAffineTransform(scaleX: k, y: k))
        let blurred = small.clampedToExtent().applyingGaussianBlur(sigma: 9).cropped(to: small.extent)
        let ctx = CIContext(options: [.useSoftwareRenderer: false])
        guard let out = ctx.createCGImage(blurred, from: small.extent) else { return nil }
        return UIImage(cgImage: out)
    }
}

/// "✦ DJ Mix" — tap to switch how songs change, hold for the list
struct ModePill: View {
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var player: PlayerController
    @State private var shine = false

    var body: some View {
        let m = settings.transition
        Button {
            if settings.haptics { UISelectionFeedbackGenerator().selectionChanged() }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) { settings.transition = m.next }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: m == .dj ? "sparkles" : m.icon)
                    .symbolPulse(player.mixing != nil)
                Text(m.title).id(m)
                    .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .move(edge: .top).combined(with: .opacity)))
            }
            .font(.subheadline.weight(.bold))
            .padding(.horizontal, 18).padding(.vertical, 10)
            .background(.white.opacity(m == .dj ? 0.2 : 0.12), in: Capsule())
            .overlay {
                // a soft light runs across while a mix is playing
                if player.mixing != nil {
                    GeometryReader { g in
                        LinearGradient(colors: [.clear, .white.opacity(0.35), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: g.size.width * 0.5)
                            .offset(x: shine ? g.size.width : -g.size.width * 0.5)
                    }
                    .clipShape(Capsule())
                    .allowsHitTesting(false)
                    .onAppear {
                        shine = false
                        withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) { shine = true }
                    }
                }
            }
            .foregroundStyle(.white)
            .clipped()
        }
        .buttonStyle(PressableStyle())
        .contextMenu {
            ForEach(TransitionMode.allCases) { t in
                Button { settings.transition = t } label: { Label(t.title, systemImage: t.icon) }
            }
        }
    }
}

/// "Next: the ends · Crossfade  in 0:12  [Hear it]" — slides in under the player
struct NextHint: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var clock: PlaybackClock
    let open: () -> Void

    var body: some View {
        Group {
            if let m = player.mixing {
                HStack(spacing: 6) {
                    Image(systemName: m.icon)
                    if let wait = player.mixStartsIn {
                        (Text("Mixing in ") + Text("\(Int(wait.rounded(.up)))s").bold()).monospacedDigit()
                        Text("· \(m.title)").lineLimit(1)
                    } else {
                        Text("Mixing · \(m.title)").lineLimit(1)
                        if let p = player.mixProgress {
                            Text("\(Int(p * 100))%").bold().monospacedDigit().foregroundStyle(Theme.accent)
                        }
                    }
                }
                .id("mixing")
            } else if let p = player.plan, let n = player.nextTrack {
                HStack(spacing: 6) {
                    Image(systemName: p.style == .gapless ? "arrow.right.to.line" : p.style == .crossfade ? "arrow.left.arrow.right" : "sparkles")
                    (Text("Next: ") + Text(n.title).bold().foregroundColor(.white.opacity(0.9)) + Text(" · \(p.title)"))
                        .lineLimit(1)
                    let left = p.mixStart - clock.position
                    if left > 0, left < 60 {
                        Text("in \(formatTime(left))").monospacedDigit()
                    }
                    if p.style != .gapless {
                        Button { player.hearMix() } label: {
                            Text("Hear it").font(.footnote.weight(.bold))
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .glassSurface(Capsule(), tint: Theme.accent, interactive: true)
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(PressableStyle())
                    }
                }
                .id("next-\(n.id)")
            } else if player.nextTrack != nil {
                HStack(spacing: 6) { ProgressView().scaleEffect(0.7); Text("Getting the next song ready…") }
                    .id("loading")
            }
        }
        .font(.footnote)
        .foregroundStyle(.white.opacity(0.6))
        .frame(height: 30)
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: player.mixing?.title)
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: player.plan?.title)
    }
}

extension View {
    /// a gentle pulse on a symbol (iOS 17+)
    @ViewBuilder func symbolPulse(_ on: Bool) -> some View {
        if #available(iOS 17.0, *) { self.symbolEffect(.pulse, isActive: on) } else { self }
    }
}
