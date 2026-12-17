import AVFoundation
import SwiftUI

/// Car mode: huge buttons, big text, nothing fiddly. Opens by itself when the phone connects to a car
/// (CarPlay or car Bluetooth) if that's switched on in Settings. The screen stays on while it's open.
struct CarModeView: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var clock: PlaybackClock
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var settings: Settings
    @Environment(\.dismiss) private var dismiss
    @State private var bg: UIImage?
    @State private var now = Date()
    private let tick = Timer.publish(every: 10, on: .main, in: .common).autoconnect()

    var body: some View {
        GeometryReader { g in
            let landscape = g.size.width > g.size.height
            ZStack {
                Color.black
                    .overlay {
                        if let bg {
                            Image(uiImage: bg).resizable().scaledToFill().blur(radius: 60).opacity(0.45)
                        }
                    }
                    .clipped()
                    .ignoresSafeArea()
                VStack(spacing: landscape ? 10 : 22) {
                    HStack {
                        Button { dismiss() } label: {
                            Label("Exit", systemImage: "xmark").font(.title3.weight(.semibold))
                                .padding(.horizontal, 18).padding(.vertical, 12).background(.white.opacity(0.14), in: Capsule())
                        }
                        Spacer()
                        Text(now, style: .time).font(.title2.weight(.semibold).monospacedDigit())
                        Spacer()
                        AirPlayButton().frame(width: 44, height: 44)
                    }
                    if landscape {
                        HStack(spacing: 24) {
                            ArtworkView(thumb: player.current?.thumb, size: 600, corner: 18)
                                .frame(width: min(g.size.height * 0.55, 300))
                            info
                        }
                    } else {
                        ArtworkView(thumb: player.current?.thumb, size: 600, corner: 18)
                            .frame(width: min(g.size.width - 60, g.size.height * 0.32))
                        info
                    }
                    progress
                    HStack(spacing: 0) {
                        bigButton("backward.fill", 44) { player.previous() }
                        bigButton(player.isPlaying ? "pause.fill" : "play.fill", 64, filled: true) { player.togglePlay() }
                        bigButton("forward.fill", 44) { player.next() }
                    }
                    .frame(height: landscape ? 110 : 140)
                    HStack(spacing: 14) {
                        if let t = player.current {
                            wideButton(library.isLiked(t) ? "Liked" : "Like", library.isLiked(t) ? "heart.fill" : "heart",
                                       tint: library.isLiked(t) ? Theme.accent : .white) { library.toggleLike(t) }
                        }
                        if settings.transition == .dj {
                            let waiting = player.mixStartsIn != nil
                            wideButton(player.mixNowWaiting ? "Getting ready…" : player.mixing == nil ? "Mix now" : waiting ? "Go now" : "Mixing…",
                                       waiting ? "bolt.fill" : "dial.medium.fill", tint: .white) { player.mixNow() }
                                .disabled((player.mixing != nil && !waiting) || !player.isPlaying)
                        }
                    }
                    .frame(height: landscape ? 64 : 76)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .foregroundStyle(.white)
            }
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .onReceive(tick) { now = $0 }
        .task(id: player.current?.thumb) {
            guard let thumb = player.current?.thumb, let ep = AppModel.shared.endpoint else { return }
            bg = await ImageCache.shared.image(thumb, size: 300, ep: ep)
        }
        .statusBarHidden()
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(player.current?.title ?? "Nothing playing").font(.system(size: 34, weight: .heavy)).lineLimit(2).minimumScaleFactor(0.6)
            Text(player.current?.artist ?? "").font(.system(size: 24, weight: .semibold)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            if let m = player.mixing {
                Label(m.title, systemImage: m.icon).font(.headline).foregroundStyle(Theme.accent)
            } else if let n = player.nextTrack {
                Text("Next: \(n.title)").font(.headline).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var progress: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.2))
                Capsule().fill(.white).frame(width: g.size.width * CGFloat(player.duration > 0 ? min(1, clock.position / player.duration) : 0))
            }
        }
        .frame(height: 8)
    }

    private func bigButton(_ icon: String, _ size: CGFloat, filled: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            action()
        } label: {
            Image(systemName: icon).font(.system(size: size, weight: .bold))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(filled ? Theme.accent : Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .padding(6)
        }
        .buttonStyle(.plain)
    }

    private func wideButton(_ title: String, _ icon: String, tint: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.title2.weight(.bold)).foregroundStyle(tint)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
