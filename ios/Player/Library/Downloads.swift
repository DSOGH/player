import Combine
import Foundation
import Network
import SwiftUI
import UIKit

/// A page saved for offline (an album, a playlist, Liked Songs). Songs added to it later download too.
struct SavedList: Codable, Identifiable, Hashable {
    var id: String          // "album:<key>", "plex:<id>", "user:<id>", "liked:<profile>"
    var title: String
    var thumb: String?
    var trackIds: [String]
    var skip: [String] = [] // songs you removed from the download by hand
    var added: Double
}

private struct DownloadManifest: Codable {
    var tracks: [Track] = []        // downloaded, newest first
    var singles: [String] = []      // songs downloaded on their own
    var lists: [SavedList] = []
    var waiting: [Track] = []
}

/// Songs kept on the phone to play without a connection.
@MainActor
final class DownloadStore: ObservableObject {
    static let shared = DownloadStore()

    @Published private(set) var done: [String: Track] = [:]
    @Published private(set) var order: [String] = []
    @Published private(set) var waiting: [Track] = []
    /// downloading right now: 0…1 (0 while the size isn't known yet)
    @Published private(set) var progress: [String: Double] = [:]
    @Published private(set) var failed: Set<String> = []
    @Published private(set) var lists: [SavedList] = []
    @Published private(set) var singles: Set<String> = []
    @Published private(set) var online = true
    @Published private(set) var expensive = false
    @Published private(set) var bytes: Int64 = 0

    /// play only what's downloaded, even with a connection (saves data)
    @Published var offlineMode: Bool {
        didSet {
            UserDefaults.standard.set(offlineMode, forKey: "offlineMode")
            availabilityChanged()
            pump()
        }
    }
    /// download the original files (lossless where the library has it) or 320 kbps MP3s
    @Published var original: Bool { didSet { UserDefaults.standard.set(original, forKey: "downloadOriginal") } }
    @Published var cellular: Bool {
        didSet {
            UserDefaults.standard.set(cellular, forKey: "downloadCellular")
            pump()
        }
    }

    var offline: Bool { offlineMode || !online }
    func has(_ t: Track) -> Bool { done[t.id] != nil }
    func isWaiting(_ t: Track) -> Bool { waitingIds.contains(t.id) }
    var tracks: [Track] { order.compactMap { done[$0] } }
    var busy: Bool { !progress.isEmpty }
    var paused: Bool { !waiting.isEmpty && (offline || (expensive && !cellular)) }

    private var waitingIds: Set<String> = []
    private var wanted: Set<String> = []
    private var running: [String: Task<Void, Never>] = [:]
    private let monitor = NWPathMonitor()
    private let file = FileManager.appSupport.appendingPathComponent("downloads.json")
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    private var saveTask: Task<Void, Never>?
    private var watching: AnyCancellable?
    private var wasOffline = false
    private let parallel = 2

    private init() {
        let d = UserDefaults.standard
        d.register(defaults: ["downloadOriginal": true, "downloadCellular": true, "offlineMode": false])
        offlineMode = d.bool(forKey: "offlineMode")
        original = d.bool(forKey: "downloadOriginal")
        cellular = d.bool(forKey: "downloadCellular")
        load()
        monitor.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied, exp = path.isExpensive
            Task { @MainActor in self?.network(up: up, expensive: exp) }
        }
        monitor.start(queue: DispatchQueue(label: "player.network"))
    }

    // MARK: saved lists

    func isSaved(_ listId: String) -> Bool { lists.contains { $0.id == listId } }

    /// (downloaded, total) for a page
    func state(_ listId: String) -> (done: Int, total: Int)? {
        guard let l = lists.first(where: { $0.id == listId }) else { return nil }
        let ids = l.trackIds.filter { !l.skip.contains($0) }
        return (ids.filter { done[$0] != nil }.count, ids.count)
    }

    /// the downloaded songs of a saved page, in its order (for playlists that can't be loaded offline)
    func savedTracks(_ listId: String) -> [Track] {
        guard let l = lists.first(where: { $0.id == listId }) else { return [] }
        return l.trackIds.compactMap { done[$0] }
    }

    func save(listId: String, title: String, thumb: String?, tracks: [Track]) {
        if let i = lists.firstIndex(where: { $0.id == listId }) {
            lists[i].trackIds = tracks.map(\.id)
            lists[i].title = title
        } else {
            lists.insert(SavedList(id: listId, title: title, thumb: thumb, trackIds: tracks.map(\.id),
                                   added: Date().timeIntervalSince1970), at: 0)
        }
        rebuildWanted()
        enqueue(tracks)
        tidy()
    }

    func unsave(_ listId: String) {
        lists.removeAll { $0.id == listId }
        rebuildWanted()
        tidy()
    }

    /// a saved page changed (songs added or removed): follow it
    func refresh(listId: String, tracks: [Track]) {
        guard let i = lists.firstIndex(where: { $0.id == listId }) else { return }
        let ids = tracks.map(\.id)
        guard ids != lists[i].trackIds else { return }
        lists[i].trackIds = ids
        rebuildWanted()
        enqueue(tracks.filter { !lists[i].skip.contains($0.id) })
        tidy()
    }

    /// Liked Songs and your own playlists follow their changes by themselves
    func watch(_ library: LibraryStore) {
        watching = library.$user.map { _ in () }.merge(with: library.$tracks.map { _ in () })
            .debounce(for: .seconds(2), scheduler: RunLoop.main)
            .sink { [weak self, weak library] in
                guard let self, let library, !library.tracks.isEmpty, let pid = library.profileId else { return }
                if self.isSaved("liked:\(pid)") { self.refresh(listId: "liked:\(pid)", tracks: library.likedTracks) }
                for l in self.lists where l.id.hasPrefix("user:") {
                    if let p = library.userPlaylist(String(l.id.dropFirst(5))) {
                        self.refresh(listId: l.id, tracks: library.tracks(in: p))
                    }
                }
            }
    }

    // MARK: single songs

    func download(_ tracks: [Track]) {
        for t in tracks {
            singles.insert(t.id)
            for i in lists.indices { lists[i].skip.removeAll { $0 == t.id } }
        }
        rebuildWanted()
        enqueue(tracks)
        save()
    }

    func remove(_ t: Track) {
        singles.remove(t.id)
        for i in lists.indices where lists[i].trackIds.contains(t.id) && !lists[i].skip.contains(t.id) {
            lists[i].skip.append(t.id)
        }
        rebuildWanted()
        tidy()
    }

    func removeAll() {
        for (_, task) in running { task.cancel() }
        running = [:]
        progress = [:]
        lists = []
        singles = []
        waiting = []
        waitingIds = []
        failed = []
        done = [:]
        order = []
        wanted = []
        Task {
            await TrackCache.shared.removeAllDownloads()
            await measure()
        }
        save()
        availabilityChanged()
    }

    func retryFailed() {
        failed = []
        pump()
    }

    func measure() async {
        bytes = await TrackCache.shared.downloadsSize()
    }

    // MARK: the queue

    private func rebuildWanted() {
        var w = singles
        for l in lists {
            let skip = Set(l.skip)
            for id in l.trackIds where !skip.contains(id) { w.insert(id) }
        }
        wanted = w
    }

    private func enqueue(_ tracks: [Track]) {
        for t in tracks where wanted.contains(t.id) && done[t.id] == nil && !waitingIds.contains(t.id) {
            waiting.append(t)
            waitingIds.insert(t.id)
        }
        save()
        pump()
    }

    /// songs nothing wants any more are deleted (and stop downloading)
    private func tidy() {
        for t in waiting where !wanted.contains(t.id) {
            running[t.id]?.cancel()
            running[t.id] = nil
            progress[t.id] = nil
        }
        waiting.removeAll { !wanted.contains($0.id) }
        waitingIds = Set(waiting.map(\.id))
        let gone = done.values.filter { !wanted.contains($0.id) }
        if !gone.isEmpty {
            for t in gone { done[t.id] = nil }
            order.removeAll { done[$0] == nil }
            Task {
                for t in gone { await TrackCache.shared.removeDownload(t) }
                await measure()
            }
            availabilityChanged()
        }
        save()
        pump()
    }

    private func pump() {
        guard online, !offlineMode, !(expensive && !cellular), let ep = AppModel.shared.endpoint else {
            endBackground()
            return
        }
        while running.count < parallel, let t = waiting.first(where: { running[$0.id] == nil && !failed.contains($0.id) }) {
            start(t, ep: ep)
        }
        if running.isEmpty { endBackground() } else { beginBackground() }
    }

    private func start(_ t: Track, ep: PlexEndpoint) {
        progress[t.id] = 0
        let orig = original
        running[t.id] = Task { [weak self] in
            do {
                let url = try await TrackCache.shared.download(t, ep: ep, original: orig) { p in
                    Task { @MainActor in self?.moved(t.id, p) }
                }
                try Task.checkCancellation()
                // its artwork and its measurements too, so it looks right and mixes well offline
                if let th = t.thumb {
                    for size in [120, 600, 900] { _ = await ImageCache.shared.image(th, size: size, ep: ep) }
                }
                _ = await AnalysisStore.shared.analyze(t, url: url)
                self?.finished(t, ok: true)
            } catch {
                if Task.isCancelled { return }
                self?.finished(t, ok: false)
            }
        }
    }

    private func moved(_ id: String, _ p: Double) {
        guard progress[id] != nil else { return }
        progress[id] = min(0.99, p)
    }

    private func finished(_ t: Track, ok: Bool) {
        running[t.id] = nil
        progress[t.id] = nil
        if ok {
            if wanted.contains(t.id) {
                done[t.id] = t
                order.removeAll { $0 == t.id }
                order.insert(t.id, at: 0)
                waiting.removeAll { $0.id == t.id }
                waitingIds.remove(t.id)
                failed.remove(t.id)
                availabilityChanged()
            } else {
                Task { await TrackCache.shared.removeDownload(t) }
            }
            Task { await measure() }
        } else {
            failed.insert(t.id)
        }
        save()
        pump()
    }

    private func network(up: Bool, expensive exp: Bool) {
        let was = offline
        online = up
        expensive = exp
        if was != offline { availabilityChanged() }
        if up {
            if wasOffline {
                failed = []
                AppModel.shared.backOnline()
            }
            wasOffline = false
        } else {
            wasOffline = true
        }
        pump()
    }

    /// what can play changed: the player looks again at what comes next
    private func availabilityChanged() {
        AppModel.shared.player.availabilityChanged()
    }

    private func beginBackground() {
        guard bgTask == .invalid else { return }
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "downloads") { [weak self] in
            Task { @MainActor in self?.endBackground() }
        }
    }

    private func endBackground() {
        guard bgTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(bgTask)
        bgTask = .invalid
    }

    // MARK: saving

    private func load() {
        guard let d = try? Data(contentsOf: file), let m = try? JSONDecoder().decode(DownloadManifest.self, from: d) else { return }
        done = Dictionary(m.tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        order = m.tracks.map(\.id)
        singles = Set(m.singles)
        lists = m.lists
        waiting = m.waiting
        waitingIds = Set(m.waiting.map(\.id))
        rebuildWanted()
        Task { await measure() }
    }

    private func save() {
        saveTask?.cancel()
        let m = DownloadManifest(tracks: tracks, singles: Array(singles), lists: lists, waiting: waiting)
        let url = file
        saveTask = Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, let d = try? JSONEncoder().encode(m) else { return }
            try? d.write(to: url, options: .atomic)
        }
    }
}

// MARK: - views

/// The download switch on an album / playlist page: arrow, progress ring, or a green tick
struct DownloadToggle: View {
    let listId: String
    let title: String
    let thumb: String?
    let tracks: [Track]
    @ObservedObject private var downloads = DownloadStore.shared
    @State private var confirm = false

    var body: some View {
        let saved = downloads.isSaved(listId)
        let st = downloads.state(listId)
        let complete = st.map { $0.total > 0 && $0.done >= $0.total } ?? false
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if saved {
                confirm = true
            } else {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) {
                    downloads.save(listId: listId, title: title, thumb: thumb, tracks: tracks)
                }
            }
        } label: {
            HStack(spacing: 8) {
                ZStack {
                    if saved, !complete, let st, st.total > 0 {
                        Circle().stroke(.white.opacity(0.2), lineWidth: 2.5)
                        Circle().trim(from: 0, to: CGFloat(st.done) / CGFloat(st.total))
                            .stroke(Theme.green, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(.easeOut(duration: 0.4), value: st.done)
                        Image(systemName: "arrow.down").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.green)
                    } else {
                        Image(systemName: saved ? "arrow.down.circle.fill" : "arrow.down.circle")
                            .font(.system(size: 26, weight: .regular))
                            .foregroundStyle(saved ? Theme.green : Theme.text2)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .frame(width: 26, height: 26)
                Text(label(saved: saved, st: st, complete: complete))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(saved ? Theme.green : Theme.text2)
                    .contentTransitionNumeric()
            }
        }
        .buttonStyle(.plain)
        .disabled(tracks.isEmpty && !saved)
        .confirmationDialog("Remove “\(title)” from your downloads?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Remove download", role: .destructive) {
                withAnimation { downloads.unsave(listId) }
            }
        } message: {
            Text("You won’t be able to play it offline.")
        }
    }

    private func label(saved: Bool, st: (done: Int, total: Int)?, complete: Bool) -> String {
        guard saved, let st else { return "Download" }
        if complete { return "Downloaded" }
        if downloads.offline { return "Waiting for a connection · \(st.done) of \(st.total)" }
        if downloads.expensive && !downloads.cellular { return "Waiting for Wi-Fi · \(st.done) of \(st.total)" }
        return "Downloading \(st.done) of \(st.total)"
    }
}

/// a small mark on a song row: downloaded, downloading, or waiting
struct DownloadMark: View {
    let track: Track
    @ObservedObject private var downloads = DownloadStore.shared

    var body: some View {
        Group {
            if downloads.has(track) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.green)
            } else if let p = downloads.progress[track.id] {
                ZStack {
                    Circle().stroke(.white.opacity(0.2), lineWidth: 2)
                    Circle().trim(from: 0, to: max(0.04, p)).stroke(Theme.green, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.25), value: p)
                }
                .frame(width: 12, height: 12)
            } else if downloads.isWaiting(track) {
                Image(systemName: "arrow.down.circle").foregroundStyle(Theme.text3)
            }
        }
        .font(.caption)
        .transition(.scale.combined(with: .opacity))
    }
}

/// Everything saved for offline
struct DownloadsView: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    @ObservedObject private var downloads = DownloadStore.shared
    @EnvironmentObject var player: PlayerController
    @State private var query = ""
    @State private var confirmAll = false

    var body: some View {
        let all = downloads.tracks
        let list = query.isEmpty ? all : all.filter { $0.title.localizedCaseInsensitiveContains(query) || $0.artist.localizedCaseInsensitiveContains(query) }
        List {
            VStack(alignment: .leading, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(LinearGradient(colors: [Theme.green, Color(hex: "#0d5c3a")], startPoint: .topLeading, endPoint: .bottomTrailing))
                    Image(systemName: "arrow.down.circle.fill").font(.system(size: 70)).foregroundStyle(.white)
                }
                .frame(width: 170, height: 170)
                .frame(maxWidth: .infinity)
                .shadow(color: Theme.green.opacity(0.45), radius: 28, y: 12)
                Text("Downloads").font(.system(size: 30, weight: .heavy))
                Text("\(all.count) songs · \(ByteCountFormatter.string(fromByteCount: downloads.bytes, countStyle: .file))")
                    .font(.subheadline).foregroundStyle(Theme.text2)
                Toggle(isOn: $downloads.offlineMode) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Offline mode").font(.subheadline.weight(.semibold))
                        Text(downloads.online ? "Only play downloads, even with a connection" : "You’re offline: only downloads play")
                            .font(.caption).foregroundStyle(Theme.text2)
                    }
                }
                .tint(Theme.green)
                HStack(spacing: 10) {
                    PillButton(title: "Play", icon: "play.fill", filled: true) { player.play(list, from: "Downloads") }
                    PillButton(title: "Shuffle", icon: "shuffle") { player.play(list, from: "Downloads", shuffle: true) }
                    PillButton(title: "DJ Set", icon: "dial.medium.fill") { player.playDJSet(list, from: "Downloads · DJ set") }
                }
                .disabled(list.isEmpty)
            }
            .padding(.vertical, 8)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            if !downloads.waiting.isEmpty {
                Section {
                    ForEach(downloads.waiting.prefix(50)) { t in
                        HStack(spacing: 12) {
                            ArtworkView(thumb: t.thumb, size: 120, corner: 5).frame(width: 40, height: 40)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(t.title).font(.subheadline).lineLimit(1)
                                if let p = downloads.progress[t.id] {
                                    ProgressView(value: p).tint(Theme.green)
                                } else if downloads.failed.contains(t.id) {
                                    Text("Couldn’t download").font(.caption).foregroundStyle(.orange)
                                } else {
                                    Text(t.artist).font(.caption).foregroundStyle(Theme.text2).lineLimit(1)
                                }
                            }
                        }
                        .listRowBackground(Color.clear)
                    }
                } header: {
                    HStack {
                        Text(downloads.paused ? (downloads.offline ? "Waiting for a connection" : "Waiting for Wi-Fi") : "Downloading · \(downloads.waiting.count) left")
                        Spacer()
                        if !downloads.failed.isEmpty { Button("Retry") { downloads.retryFailed() }.font(.caption.weight(.semibold)) }
                    }
                }
            }

            if !downloads.lists.isEmpty {
                Section("Saved") {
                    ForEach(downloads.lists) { l in
                        HStack(spacing: 12) {
                            Group {
                                if l.id.hasPrefix("liked:") { LikedArt(size: 40) } else { ArtworkView(thumb: l.thumb, size: 120, corner: 5).frame(width: 40, height: 40) }
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(l.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                if let st = downloads.state(l.id) {
                                    Text("\(st.done) of \(st.total) songs").font(.caption).foregroundStyle(Theme.text2)
                                }
                            }
                            Spacer()
                            Button { player.play(downloads.savedTracks(l.id), from: l.title) } label: {
                                Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(Theme.accent)
                            }
                            .buttonStyle(.plain)
                        }
                        .listRowBackground(Color.clear)
                        .swipeActions {
                            Button("Remove", role: .destructive) { withAnimation { downloads.unsave(l.id) } }
                        }
                    }
                }
            }

            Section(all.isEmpty ? "" : "Songs") {
                if all.isEmpty {
                    Text("Tap the download arrow on an album or playlist, or “Download” on any song, to keep it on this phone.")
                        .foregroundStyle(Theme.text2).listRowBackground(Color.clear)
                }
                ForEach(Array(list.enumerated()), id: \.element.id) { i, t in
                    Button { player.play(list, start: i, from: "Downloads") } label: { TrackRow(track: t) }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                        .swipeActions {
                            Button("Remove", role: .destructive) { withAnimation { downloads.remove(t) } }
                        }
                }
            }

            if !all.isEmpty || !downloads.lists.isEmpty {
                Button(role: .destructive) { confirmAll = true } label: {
                    Label("Remove all downloads", systemImage: "trash")
                }
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(LinearGradient(colors: [Theme.green.opacity(0.35), Theme.bg], startPoint: .top, endPoint: .center).ignoresSafeArea())
        .searchable(text: $query, prompt: "Find in Downloads")
        .navigationBarTitleDisplayMode(.inline)
        .task { await downloads.measure() }
        .confirmationDialog("Remove every download?", isPresented: $confirmAll, titleVisibility: .visible) {
            Button("Remove all", role: .destructive) { downloads.removeAll() }
        }
    }
}

/// "You're offline" strip for the top of Home and Library
struct OfflineBanner: View {
    @ObservedObject private var downloads = DownloadStore.shared

    var body: some View {
        if downloads.offline {
            NavigationLink(value: Route.downloads) {
                HStack(spacing: 10) {
                    Image(systemName: downloads.online ? "airplane" : "wifi.slash").font(.subheadline.weight(.bold))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(downloads.online ? "Offline mode is on" : "You’re offline").font(.subheadline.weight(.bold))
                        Text("Playing your \(downloads.done.count) downloaded songs").font(.caption).foregroundStyle(.white.opacity(0.8))
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.weight(.bold))
                }
                .padding(12)
                .background(LinearGradient(colors: [Theme.green.opacity(0.85), Color(hex: "#0d5c3a")], startPoint: .leading, endPoint: .trailing),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

extension View {
    /// numbers that roll when they change (iOS 17+)
    @ViewBuilder func contentTransitionNumeric() -> some View {
        if #available(iOS 17.0, *) { self.contentTransition(.numericText()) } else { self }
    }
}
