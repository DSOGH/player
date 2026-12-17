import AVKit
import SafariServices
import SwiftUI

/// Album art from Plex (cached), with a placeholder.
struct ArtworkView: View {
    let thumb: String?
    var size: Int = 400
    var corner: CGFloat = 8
    @State private var image: UIImage?

    var body: some View {
        // a square that takes its size from its frame; the picture fills it without ever making it bigger
        Rectangle()
            .fill(LinearGradient(colors: [Theme.card2, Theme.card], startPoint: .topLeading, endPoint: .bottomTrailing))
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "music.note").font(.system(size: 28, weight: .semibold)).foregroundStyle(Theme.text3)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .task(id: thumb) { await load() }
    }

    private func load() async {
        guard let thumb else {
            image = nil
            return
        }
        if let m = ImageCache.shared.memory(thumb, size: size) {
            image = m
            return
        }
        guard let ep = AppModel.shared.endpoint else { return }
        let img = await ImageCache.shared.image(thumb, size: size, ep: ep)
        if !Task.isCancelled { withAnimation(.easeOut(duration: 0.2)) { image = img } }
    }
}

/// Loads the average color of an artwork (for tinted backgrounds)
struct ArtworkTint {
    static func color(of image: UIImage) -> Color {
        guard let cg = image.cgImage else { return Theme.card }
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let ctx else { return Theme.card }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let data = ctx.data else { return Theme.card }
        let p = data.bindMemory(to: UInt8.self, capacity: 4)
        return Color(red: Double(p[0]) / 255, green: Double(p[1]) / 255, blue: Double(p[2]) / 255)
    }
}

struct TrackRow: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    let track: Track
    var showArt = true
    var number: Int?
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var library: LibraryStore
    @ObservedObject private var downloads = DownloadStore.shared

    var body: some View {
        HStack(spacing: 12) {
            if let number {
                Text("\(number)").font(.subheadline.monospacedDigit()).foregroundStyle(Theme.text3).frame(width: 24)
            } else if showArt {
                ArtworkView(thumb: track.thumb, size: 120, corner: 5).frame(width: 46, height: 46)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.body)
                    .foregroundStyle(player.current?.id == track.id ? Theme.accent : .white)
                    .lineLimit(1)
                Text(number == nil ? "\(track.artist) · \(track.album)" : track.artist)
                    .font(.subheadline).foregroundStyle(Theme.text2).lineLimit(1)
            }
            Spacer(minLength: 4)
            DownloadMark(track: track)
            if library.isLiked(track) {
                Image(systemName: "heart.fill").font(.caption).foregroundStyle(Theme.accent)
            }
            Text(formatTime(track.duration)).font(.caption.monospacedDigit()).foregroundStyle(Theme.text3)
        }
        .contentShape(Rectangle())
        // offline, songs that aren't downloaded can't play
        .opacity(downloads.offline && !downloads.has(track) ? 0.35 : 1)
        .contextMenu { TrackMenu(track: track) }
    }
}

/// Swipes on a song in a list (iOS's own, in Liquid Glass): swipe right to add it to the queue,
/// swipe left to like it (or, in your own playlists, to take it out)
struct TrackSwipes: ViewModifier {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    let track: Track
    var like = true
    /// in your own playlists the left swipe removes the song instead
    var remove: (() -> Void)?
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var library: LibraryStore

    func body(content: Content) -> some View {
        let liked = library.isLiked(track)
        let queued = content.swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                player.addToQueue([track])
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                AppModel.shared.showToast("Added to queue", undo: { [player, track] in player.removeQueued(track) })
            } label: {
                Label("Queue", systemImage: "text.append")
            }
            .tint(Color(hex: "#1fbf5f"))
        }
        if let remove {
            queued.swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button(role: .destructive) { remove() } label: { Label("Remove", systemImage: "trash") }
            }
        } else if like {
            queued.swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button {
                    library.toggleLike(track)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    AppModel.shared.showToast(liked ? "Removed from Liked Songs" : "Added to Liked Songs")
                } label: {
                    Label(liked ? "Unlike" : "Like", systemImage: liked ? "heart.slash.fill" : "heart.fill")
                }
                .tint(Theme.accent)
            }
        } else {
            queued
        }
    }
}

extension View {
    func trackSwipes(_ t: Track, like: Bool = true, remove: (() -> Void)? = nil) -> some View {
        modifier(TrackSwipes(track: t, like: like, remove: remove))
    }
}

struct TrackMenu: View {
    let track: Track
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var library: LibraryStore

    var body: some View {
        Button { player.playNext([track]) } label: { Label("Play Next", systemImage: "text.insert") }
        Button { player.addToQueue([track]) } label: { Label("Add to Queue", systemImage: "text.append") }
        Button { player.startRadio(track) } label: { Label("Start DJ Radio", systemImage: "dot.radiowaves.left.and.right") }
        Button { library.toggleLike(track) } label: {
            library.isLiked(track) ? Label("Remove from Liked Songs", systemImage: "heart.slash") : Label("Add to Liked Songs", systemImage: "heart")
        }
        Button { AppModel.shared.addToPlaylist = TrackList([track]) } label: { Label("Add to playlist", systemImage: "text.badge.plus") }
        Button { AppModel.shared.sendSong = track } label: { Label("Send to a friend", systemImage: "paperplane") }
        Button { AppModel.shared.open(.album(library.album(of: track))) } label: { Label("Go to album", systemImage: "opticaldisc") }
        Button { AppModel.shared.open(.artist(library.artist(of: track))) } label: { Label("Go to artist", systemImage: "music.mic") }
        Button { AppModel.shared.songInfo = track } label: { Label("Song details", systemImage: "info.circle") }
        if DownloadStore.shared.has(track) || DownloadStore.shared.isWaiting(track) {
            Button(role: .destructive) { DownloadStore.shared.remove(track) } label: { Label("Remove download", systemImage: "arrow.down.circle.dotted") }
        } else {
            Button {
                DownloadStore.shared.download([track])
                AppModel.shared.showToast("Downloading")
            } label: { Label("Download", systemImage: "arrow.down.circle") }
        }
        Button {
            let was = library.isHidden(track)
            library.toggleHidden(track)
            AppModel.shared.showToast(was ? "Back in the DJ and radio" : "The DJ won’t pick this one")
        } label: {
            library.isHidden(track) ? Label("Let the DJ play this", systemImage: "eye") : Label("Hide from DJ & radio", systemImage: "eye.slash")
        }
    }
}

/// songs waiting for "Add to playlist"
struct TrackList: Identifiable {
    let id = UUID()
    let tracks: [Track]
    init(_ t: [Track]) { tracks = t }
}

/// The active profile's avatar: switch profile, edit it, settings
struct ProfileButton: View {
    @EnvironmentObject var profiles: ProfileStore
    @EnvironmentObject var app: AppModel
    @State private var editing = false

    var body: some View {
        Menu {
            if let p = profiles.active {
                Section(p.name) {
                    Button { editing = true } label: { Label("Edit profile", systemImage: "person.crop.circle") }
                    Button { profiles.switchProfile() } label: { Label("Switch profile", systemImage: "person.2.circle") }
                }
            }
            Button { app.carMode = true } label: { Label("Car mode", systemImage: "car.fill") }
            Button { app.showSettings = true } label: { Label("Settings", systemImage: "gearshape") }
        } label: {
            if let p = profiles.active {
                ProfileAvatar(profile: p, size: 32)
            } else {
                Image(systemName: "person.crop.circle.fill").font(.title2)
            }
        }
        .sheet(isPresented: $editing) {
            if let p = profiles.active { ProfileEditor(profile: p, suggestedName: "") }
        }
    }
}

struct AlbumCard: View {
    let album: Album
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ArtworkView(thumb: album.thumb, size: 360)
            Text(album.title).font(.subheadline.weight(.medium)).lineLimit(1).foregroundStyle(.white)
            Text(album.artist).font(.caption).foregroundStyle(Theme.text2).lineLimit(1)
        }
    }
}

struct SectionHeader: View {
    let title: String
    var body: some View {
        Text(title).font(.title2.bold()).padding(.horizontal)
    }
}

struct PillButton: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    let title: String
    let icon: String
    var filled = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(filled ? Theme.accent : Theme.card2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .foregroundStyle(filled ? .white : Theme.accent)
        }
        .buttonStyle(PressableStyle())
    }
}

/// Buttons that sink a little under your finger and spring back
struct PressableStyle: ButtonStyle {
    var scale: CGFloat = 0.95
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

struct SafariView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let vc = SFSafariViewController(url: url)
        vc.preferredControlTintColor = UIColor(Theme.accent)
        return vc
    }
    func updateUIViewController(_ vc: SFSafariViewController, context: Context) {}
}

struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = UIColor.white.withAlphaComponent(0.75)
        v.activeTintColor = UIColor(Theme.accent)
        v.prioritizesVideoDevices = false
        return v
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

/// The small player above the tab bar
struct MiniPlayer: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    @EnvironmentObject var player: PlayerController
    @State private var drag: CGFloat = 0

    var body: some View {
        if let t = player.current {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    ArtworkView(thumb: t.thumb, size: 120, corner: 6).frame(width: 44, height: 44)
                        .scaleEffect(player.isPlaying ? 1 : 0.9)
                        .id(t.id)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(t.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            .id("t" + t.id)
                            .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
                        if let m = player.mixing {
                            Label(m.title, systemImage: m.icon).font(.caption).foregroundStyle(Theme.accent).lineLimit(1)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        } else {
                            Text(t.artist).font(.caption).foregroundStyle(Theme.text2).lineLimit(1)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                    .clipped()
                    Spacer()
                    if Settings.shared.miniPrev {
                        Button { player.previous() } label: {
                            Image(systemName: "backward.fill").font(.title3).frame(width: 32, height: 36)
                        }
                        .buttonStyle(PressableStyle(scale: 0.8))
                    }
                    if player.isLoading {
                        ProgressView().frame(width: 36)
                    } else {
                        Button { player.togglePlay() } label: {
                            PlayPauseIcon(playing: player.isPlaying, size: 22).frame(width: 36, height: 36)
                        }
                        .buttonStyle(PressableStyle(scale: 0.8))
                    }
                    Button { player.next() } label: {
                        Image(systemName: "forward.fill").font(.title3).frame(width: 36, height: 36)
                    }
                    .buttonStyle(PressableStyle(scale: 0.8))
                }
                .animation(.spring(response: 0.45, dampingFraction: 0.82), value: t.id)
                .animation(.spring(response: 0.4, dampingFraction: 0.8), value: player.mixing?.title)
                .animation(.spring(response: 0.35, dampingFraction: 0.7), value: player.isPlaying)
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                MiniProgress(duration: player.duration)
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .glassSurface(RoundedRectangle(cornerRadius: 18, style: .continuous), tint: Theme.accent)
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
            .offset(x: drag)
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { player.showNowPlaying = true } }
            .gesture(
                DragGesture(minimumDistance: 20)
                    .onChanged { v in if abs(v.translation.width) > abs(v.translation.height) { drag = v.translation.width * 0.5 } }
                    .onEnded { v in
                        if v.translation.width < -80 { player.next() } else if v.translation.width > 80 { player.previous() }
                        withAnimation(.spring()) { drag = 0 }
                    }
            )
        }
    }
}

struct MiniProgress: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    let duration: Double
    @EnvironmentObject var clock: PlaybackClock
    var body: some View {
        GeometryReader { g in
            Capsule().fill(LinearGradient(colors: [Theme.accent, Theme.accent2], startPoint: .leading, endPoint: .trailing))
                .frame(width: g.size.width * CGFloat(duration > 0 ? min(1, clock.position / duration) : 0), height: 2)
                .animation(.linear(duration: 0.1), value: clock.position)
        }
        .frame(height: 2)
    }
}

private struct MiniShownKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// true inside the tabs when the small player sits at the bottom (not in the side-by-side layout)
    var showsMiniPlayer: Bool {
        get { self[MiniShownKey.self] }
        set { self[MiniShownKey.self] = newValue }
    }
}

/// Every page puts the small player in its own bottom inset, so anything the page pins to its bottom
/// (like the chat's message box) sits above the player instead of under it.
struct MiniBar: ViewModifier {
    @Environment(\.showsMiniPlayer) private var on
    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if on { MiniPlayer() }
        }
    }
}

extension View {
    func miniBar() -> some View { modifier(MiniBar()) }
}
