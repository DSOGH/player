import AVFoundation
import PhotosUI
import SwiftUI

// Profiles: a bio, a profile song, and posts (words, a photo, a tagged song with a sound clip)

/// Plays a post's sound clip: the tagged song from your Plex, from the chosen moment, for a few seconds.
/// The music that was on pauses and carries on after.
@MainActor
final class ClipPlayer: ObservableObject {
    static let shared = ClipPlayer()

    @Published private(set) var playingId: String?
    @Published private(set) var progress: Double = 0
    @Published private(set) var loading = false
    private var player: AVPlayer?
    private var timer: Timer?
    private var resumeMain = false
    private var length: Double = 15
    private var startedAt = Date()

    func toggle(id: String, song: SharedSong, length: Double) {
        if playingId == id { stop(); return }
        stop()
        let app = AppModel.shared
        guard let t = app.profiles.friends.match(song, in: app.library) else {
            app.showToast("“\(song.title)” isn’t in your library")
            return
        }
        guard let ep = app.endpoint else { return }
        let p = AVPlayer(url: PlexAPI.clipURL(ep, key: t.id, offset: song.at ?? 0))
        p.volume = 0
        resumeMain = app.player.isPlaying
        if resumeMain { app.player.pause() }
        p.play()
        player = p
        playingId = id
        self.length = length
        progress = 0
        loading = true
        startedAt = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard let p = player else { return }
        let pos = p.currentTime().seconds
        guard pos.isFinite, pos > 0.05 else {
            if Date().timeIntervalSince(startedAt) > 12 {
                AppModel.shared.showToast("Couldn’t load the clip")
                stop()
            }
            return
        }
        loading = false
        progress = min(1, pos / length)
        // a soft start and a fade at the end
        p.volume = Float(max(0, min(1, pos / 0.6, (length - pos) / 1.4)))
        if pos >= length { stop() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        player?.pause()
        player = nil
        loading = false
        if playingId != nil, resumeMain { AppModel.shared.player.resume() }
        resumeMain = false
        playingId = nil
        progress = 0
    }
}

extension SharedSong {
    init(track t: Track, at: Double) {
        self.init(title: t.title, artist: t.artist, album: t.album, year: t.year, duration: t.duration, at: at)
    }
}

// MARK: - a profile

struct ProfilePageView: View {
    /// "me", or a friend's id
    let who: String
    var fromChat = false
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var friends: FriendsService
    @EnvironmentObject var profiles: ProfileStore
    @State private var composing = false
    @State private var editing = false

    private var isMe: Bool { who == "me" }
    private var friend: Friend? { friends.list.first { $0.id == who } }
    private var name: String { isMe ? (friends.me?.name ?? profiles.active?.name ?? "Me") : (friend?.shownName ?? "Friend") }
    private var bio: String? { isMe ? friends.me?.bio : friend?.bio }
    private var song: SharedSong? { isMe ? friends.me?.song : friend?.song }
    private var postList: [ProfilePost] { isMe ? friends.myPosts : (friends.posts[who] ?? []) }
    private var tint: [Color] {
        if isMe { return profiles.active?.gradient ?? [Theme.accent, Theme.accent2] }
        let c = friend?.tint ?? Theme.accent
        return [c, c.opacity(0.6)]
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                header
                if let song {
                    SongClipChip(id: "psong-\(who)", song: song, length: 20, big: true)
                        .padding(.horizontal, 16)
                }
                if isMe {
                    HStack(spacing: 10) {
                        PillButton(title: "New post", icon: "plus", filled: true) { composing = true }
                        PillButton(title: "Edit profile", icon: "pencil") { editing = true }
                    }
                } else if let f = friend {
                    Button {
                        // from their chat: back to it; from anywhere else: open it
                        if fromChat { dismiss() } else { AppModel.shared.open(.chat(f.id)) }
                    } label: {
                        Label("Message", systemImage: "bubble.left.fill")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 18).padding(.vertical, 10)
                            .glassSurface(Capsule(), interactive: true)
                    }
                    .buttonStyle(.plain)
                }
                if postList.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "camera.on.rectangle").font(.system(size: 34)).foregroundStyle(Theme.text3)
                        Text(isMe ? "Post a photo with a song: friends hear the clip." : "No posts yet.")
                            .font(.subheadline).foregroundStyle(Theme.text2).multilineTextAlignment(.center)
                    }
                    .padding(.top, 30)
                    .frame(maxWidth: .infinity)
                } else {
                    LazyVStack(spacing: 16) {
                        ForEach(postList) { p in
                            PostCard(post: p, author: who)
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(alignment: .top) {
            ZStack(alignment: .top) {
                Theme.bg
                // a glow in their colors behind the picture
                LinearGradient(colors: [tint.first?.opacity(0.55) ?? .clear, (tint.last ?? .clear).opacity(0.18), .clear],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 380)
            }
            .ignoresSafeArea()
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isMe {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { composing = true } label: { Image(systemName: "plus.square") }
                }
            }
        }
        .sheet(isPresented: $composing) { PostComposer() }
        .sheet(isPresented: $editing) { ProfileEditSheet() }
        .onDisappear { ClipPlayer.shared.stop() }
    }

    private var header: some View {
        VStack(spacing: 10) {
            Group {
                if isMe, let p = profiles.active {
                    ProfileAvatar(profile: p, size: 104)
                } else if let f = friend {
                    FriendAvatar(friend: f, size: 104)
                }
            }
            .shadow(color: .black.opacity(0.5), radius: 18, y: 8)
            Text(name).font(.title2.bold())
            if let bio, !bio.isEmpty {
                Text(bio).font(.subheadline).foregroundStyle(Theme.text2).multilineTextAlignment(.center).padding(.horizontal, 30)
            } else if isMe {
                Button("Add a bio") { editing = true }.font(.subheadline)
            }
            HStack(spacing: 26) {
                stat("\(postList.count)", "posts")
                if isMe { stat("\(friends.list.count)", "friends") }
            }
            if !isMe, let f = friend, let np = f.np, let at = f.npAt, Date().timeIntervalSince1970 * 1000 - at < 30 * 60 * 1000 {
                ListeningLine(title: np.title, artist: np.artist, at: at)
            }
        }
        .padding(.top, 6)
    }

    private func stat(_ n: String, _ label: String) -> some View {
        VStack(spacing: 1) {
            Text(n).font(.headline)
            Text(label).font(.caption).foregroundStyle(Theme.text2)
        }
    }
}

// MARK: - everyone's posts

struct PostsFeedView: View {
    @EnvironmentObject var friends: FriendsService
    @State private var composing = false

    private var all: [(author: String, post: ProfilePost)] {
        var out = friends.myPosts.map { ("me", $0) }
        for (id, l) in friends.posts where friends.list.contains(where: { $0.id == id }) {
            out += l.map { (id, $0) }
        }
        return out.sorted { $0.1.at > $1.1.at }.map { (author: $0.0, post: $0.1) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 16) {
                if all.isEmpty {
                    Text("No posts yet. Yours and your friends’ show up here.")
                        .foregroundStyle(Theme.text2).padding(.top, 60)
                }
                ForEach(all, id: \.post.id) { item in
                    PostCard(post: item.post, author: item.author, showsAuthorLink: true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("Posts")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { composing = true } label: { Image(systemName: "plus.square") }
            }
        }
        .refreshable { await friends.poll() }
        .sheet(isPresented: $composing) { PostComposer() }
        .onDisappear { ClipPlayer.shared.stop() }
    }
}

// MARK: - one post

struct PostCard: View {
    let post: ProfilePost
    /// "me" or a friend's id
    let author: String
    var showsAuthorLink = false
    @EnvironmentObject var friends: FriendsService
    @EnvironmentObject var profiles: ProfileStore
    @State private var photo: UIImage?
    @State private var confirmDelete = false

    private var mine: Bool { author == "me" }
    private var friend: Friend? { friends.list.first { $0.id == author } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if showsAuthorLink {
                    NavigationLink(value: Route.profile(author)) { who }.buttonStyle(.plain)
                } else {
                    who
                }
                Spacer()
                if mine {
                    Menu {
                        Button("Delete post", role: .destructive) { confirmDelete = true }
                    } label: {
                        Image(systemName: "ellipsis").font(.headline).foregroundStyle(Theme.text2).padding(8)
                    }
                }
            }
            if post.hasPhoto { photoView }
            if let t = post.text {
                Text(t).font(.body).fixedSize(horizontal: false, vertical: true)
            }
            if let s = post.song {
                SongClipChip(id: post.id, song: s, length: post.clipLength)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(.white.opacity(0.06), lineWidth: 1))
        .task(id: post.id) {
            if post.hasPhoto { photo = await friends.postPhoto(post) }
        }
        .confirmationDialog("Delete this post?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { withAnimation { friends.deletePost(post.id) } }
        } message: {
            Text("It’s also taken off your friends’ phones.")
        }
    }

    private var who: some View {
        HStack(spacing: 10) {
            Group {
                if mine, let p = profiles.active {
                    ProfileAvatar(profile: p, size: 36)
                } else if let f = friend {
                    FriendAvatar(friend: f, size: 36)
                } else {
                    Circle().fill(Theme.card2).frame(width: 36, height: 36)
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(mine ? "You" : (friend?.shownName ?? "Friend")).font(.subheadline.weight(.semibold))
                Text(Date(timeIntervalSince1970: post.at / 1000), format: .relative(presentation: .named))
                    .font(.caption).foregroundStyle(Theme.text3)
            }
        }
    }

    private var photoView: some View {
        let ratio = min(1.9, max(0.75, post.ratio ?? 1))
        return Color.clear
            .aspectRatio(ratio, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay {
                if let photo {
                    Image(uiImage: photo).resizable().scaledToFill().transition(.opacity)
                } else if let thumb = PostPhotos.decodeThumb(post.thumb) {
                    Image(uiImage: thumb).resizable().scaledToFill().blur(radius: 14)
                        .overlay { if post.pu != nil { ProgressView().tint(.white) } }
                } else {
                    Theme.card2.overlay { ProgressView().tint(.white) }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .animation(.easeOut(duration: 0.3), value: photo != nil)
    }
}

/// The tagged song: artwork, name, and a play button for its clip (hold for the whole song)
struct SongClipChip: View {
    let id: String
    let song: SharedSong
    let length: Double
    var big = false
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var friends: FriendsService
    @ObservedObject private var clip = ClipPlayer.shared

    var body: some View {
        let t = friends.match(song, in: library)
        let on = clip.playingId == id
        Button { clip.toggle(id: id, song: song, length: length) } label: {
            HStack(spacing: 12) {
                ArtworkView(thumb: t?.thumb, size: 160, corner: 8).frame(width: big ? 54 : 46, height: big ? 54 : 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text(song.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(song.artist).font(.caption).foregroundStyle(Theme.text2).lineLimit(1)
                    if big { Text("Profile song").font(.caption2.weight(.bold)).foregroundStyle(Theme.accent) }
                }
                Spacer(minLength: 0)
                ZStack {
                    Circle().stroke(.white.opacity(0.15), lineWidth: 3)
                    Circle().trim(from: 0, to: on ? clip.progress : 0)
                        .stroke(Theme.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    if on, clip.loading {
                        ProgressView().scaleEffect(0.7)
                    } else {
                        Image(systemName: on ? "stop.fill" : (t == nil ? "music.note" : "play.fill")).font(.system(size: 13, weight: .bold))
                    }
                }
                .frame(width: 36, height: 36)
            }
            .padding(10)
            .glassSurface(RoundedRectangle(cornerRadius: 16, style: .continuous), interactive: true)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if t != nil {
                Button { AppModel.shared.openSharedSong(SharedSong(title: song.title, artist: song.artist, album: song.album, year: song.year, duration: song.duration, at: 0)) } label: {
                    Label("Play the whole song", systemImage: "play.fill")
                }
                Button { AppModel.shared.openSharedSong(song) } label: {
                    Label("Play from the clip", systemImage: "waveform")
                }
            }
        }
    }
}

// MARK: - making a post

struct PostComposer: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var friends: FriendsService
    @EnvironmentObject var player: PlayerController
    @State private var text = ""
    @State private var item: PhotosPickerItem?
    @State private var photo: UIImage?
    @State private var song: Track?
    @State private var start: Double = 0
    @State private var length: Double = 15
    @State private var picking = false
    @State private var sending = false
    @State private var problem: String?

    private var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && photo == nil && song == nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Say something…", text: $text, axis: .vertical).lineLimit(2...8)
                }
                .listRowBackground(Theme.card)
                Section {
                    if let photo {
                        Image(uiImage: photo).resizable().scaledToFit().frame(maxHeight: 260).frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(alignment: .topTrailing) {
                                Button { self.photo = nil; item = nil } label: {
                                    Image(systemName: "xmark.circle.fill").font(.title2).symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, .black.opacity(0.6)).padding(6)
                                }
                            }
                    }
                    PhotosPicker(selection: $item, matching: .images) {
                        Label(photo == nil ? "Add a photo" : "Change photo", systemImage: "photo.on.rectangle")
                    }
                }
                .listRowBackground(Theme.card)
                Section {
                    if let song {
                        ClipEditor(track: song, start: $start, length: $length)
                    }
                    if let cur = player.current, cur.id != song?.id {
                        Button {
                            song = cur
                            start = max(0, min(player.clock.position, cur.duration - length))
                        } label: {
                            Label("Tag what’s playing: \(cur.title)", systemImage: "waveform").lineLimit(1)
                        }
                    }
                    Button { picking = true } label: {
                        Label(song == nil ? "Tag a song" : "Change song", systemImage: "music.note")
                    }
                    if song != nil {
                        Button("Remove song", role: .destructive) { ClipPlayer.shared.stop(); song = nil }
                    }
                } header: {
                    Text("Song")
                } footer: {
                    Text("Friends hear the clip when they tap it, from their own Plex library.")
                }
                .listRowBackground(Theme.card)
                if let problem {
                    Text(problem).foregroundStyle(.orange).listRowBackground(Color.clear)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle("New post")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { ClipPlayer.shared.stop(); dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if sending { ProgressView() } else {
                        Button("Post") { send() }.bold().disabled(empty)
                    }
                }
            }
            .sheet(isPresented: $picking) {
                SongPickerSheet { t in
                    song = t
                    // a good guess for the catchy part: about a third of the way in
                    start = t.duration > 60 ? (t.duration * 0.33).rounded() : 0
                }
            }
            .onChange(of: item) { it in
                Task {
                    if let d = try? await it?.loadTransferable(type: Data.self), let img = UIImage(data: d) { photo = img }
                }
            }
            .interactiveDismissDisabled(sending)
        }
    }

    private func send() {
        ClipPlayer.shared.stop()
        sending = true
        problem = nil
        let shared = song.map { SharedSong(track: $0, at: start) }
        Task {
            if let why = await friends.publishPost(text: text, photo: photo, song: shared, clip: length) {
                problem = why
                sending = false
            } else {
                dismiss()
            }
        }
    }
}

/// Picks where the clip starts and how long it plays, with a preview
struct ClipEditor: View {
    let track: Track
    @Binding var start: Double
    @Binding var length: Double
    @ObservedObject private var clip = ClipPlayer.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ArtworkView(thumb: track.thumb, size: 160, corner: 8).frame(width: 46, height: 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(track.artist).font(.caption).foregroundStyle(Theme.text2).lineLimit(1)
                }
                Spacer()
                Button {
                    clip.toggle(id: "preview", song: SharedSong(track: track, at: start), length: length)
                } label: {
                    Image(systemName: clip.playingId == "preview" ? "stop.circle.fill" : "play.circle.fill").font(.title)
                }
                .buttonStyle(.borderless)
            }
            Text("Clip starts at \(Self.time(start)) · plays \(Int(length)) s").font(.caption).foregroundStyle(Theme.text2)
            Slider(value: $start, in: 0...max(1, track.duration - length), step: 1) { editing in
                if !editing, clip.playingId == "preview" {
                    clip.stop()
                    clip.toggle(id: "preview", song: SharedSong(track: track, at: start), length: length)
                }
            }
            Picker("Length", selection: $length) {
                Text("10 s").tag(10.0)
                Text("15 s").tag(15.0)
                Text("30 s").tag(30.0)
            }
            .pickerStyle(.segmented)
        }
        .padding(.vertical, 4)
    }

    static func time(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
}

/// Finds a song in your library: recent and liked first, or search
struct SongPickerSheet: View {
    var title = "Tag a song"
    let pick: (Track) -> Void
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var library: LibraryStore
    @State private var query = ""

    private var list: [Track] {
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            var seen = Set<String>()
            let recent = library.history.compactMap { library.trackById[$0] }
            return Array((recent + library.likedTracks).filter { seen.insert($0.id).inserted }.prefix(60))
        }
        return library.search(query).tracks
    }

    var body: some View {
        NavigationStack {
            List(list) { t in
                Button {
                    pick(t)
                    dismiss()
                } label: { TrackRow(track: t) }
                .buttonStyle(.plain)
                .listRowBackground(Theme.bg)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Songs in your library")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

// MARK: - bio and profile song

struct ProfileEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var friends: FriendsService
    @EnvironmentObject var library: LibraryStore
    @State private var bio = ""
    @State private var song: Track?
    @State private var start: Double = 0
    @State private var length: Double = 20
    @State private var picking = false
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("A line about you", text: $bio, axis: .vertical).lineLimit(2...4)
                        .onChange(of: bio) { b in if b.count > 160 { bio = String(b.prefix(160)) } }
                } header: { Text("Bio") } footer: { Text("\(bio.count)/160") }
                .listRowBackground(Theme.card)
                Section {
                    if let song {
                        ClipEditor(track: song, start: $start, length: $length)
                        Button("Remove profile song", role: .destructive) { ClipPlayer.shared.stop(); self.song = nil }
                    }
                    Button { picking = true } label: {
                        Label(song == nil ? "Pick a profile song" : "Change song", systemImage: "music.note")
                    }
                } header: { Text("Profile song") } footer: {
                    Text("Plays when friends open your profile and tap it.")
                }
                .listRowBackground(Theme.card)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle("Edit profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { ClipPlayer.shared.stop(); dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        ClipPlayer.shared.stop()
                        friends.setBio(bio, song: song.map { SharedSong(track: $0, at: start) })
                        dismiss()
                    }
                    .bold()
                }
            }
            .sheet(isPresented: $picking) {
                SongPickerSheet { t in
                    song = t
                    start = t.duration > 60 ? (t.duration * 0.33).rounded() : 0
                }
            }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                bio = friends.me?.bio ?? ""
                if let s = friends.me?.song {
                    song = friends.match(s, in: library)
                    start = s.at ?? 0
                }
            }
        }
    }
}
