import SwiftUI

struct PlexAccount: Codable {
    var token: String
    var username: String
    var thumb: String?
    var server: PlexServer?
    var base: String?
}

/// Sign-in, the chosen Plex server and how to reach it.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published private(set) var account: PlexAccount?
    @Published private(set) var servers: [PlexServer] = []
    @Published private(set) var status: String?
    @Published var errorText: String?
    @Published var showSettings = false
    @Published var addToPlaylist: TrackList?
    @Published var sendSong: Track?
    /// "Song details" for this song
    @Published var songInfo: Track?
    @Published var carMode = false
    /// bumped when the highlight color changes, so every screen redraws in it
    @Published var themeStamp = 0
    /// a friend code that arrived as a link (player://friend/… or a scanned QR)
    @Published var incomingFriendCode: String?
    /// the tab on screen, and each tab's pages (so the player can open an artist or album page)
    @Published var tab = 0
    @Published var paths: [NavigationPath] = [NavigationPath(), NavigationPath(), NavigationPath(), NavigationPath()]
    /// a short note at the top of the screen ("Added to queue")
    @Published private(set) var toast: String?
    private var toastTask: Task<Void, Never>?

    let library = LibraryStore()
    let player: PlayerController
    let profiles = ProfileStore()

    /// the server couldn't be reached because there was no network: try again when it's back
    private var reconnect = false

    func backOnline() {
        guard reconnect, hasServer else { return }
        reconnect = false
        Task { await connect(sync: true) }
    }

    private let accountURL = FileManager.appSupport.appendingPathComponent("account.json")

    var signedIn: Bool { account != nil }
    var hasServer: Bool { account?.server != nil }
    var endpoint: PlexEndpoint? {
        guard let a = account, let base = a.base, let s = a.server else { return nil }
        return PlexEndpoint(base: base, token: s.token)
    }

    private init() {
        if let d = try? Data(contentsOf: accountURL), let a = try? JSONDecoder().decode(PlexAccount.self, from: d) {
            account = a
        } else if let s = Keychain.get("plexAccount"), let a = try? JSONDecoder().decode(PlexAccount.self, from: Data(s.utf8)) {
            // the app was reinstalled (sideloaded update): the Keychain kept the sign-in
            account = a
        }
        player = PlayerController()
        library.serverId = account?.server?.id ?? ""
        library.load()
        library.loadUser(UserDefaults.standard.string(forKey: "activeProfile") ?? "default")
        // (after init: the profile store reaches back into AppModel.shared)
        Task { @MainActor in
            AppModel.shared.profiles.start()
            DownloadStore.shared.watch(AppModel.shared.library)
        }
        if account?.server != nil {
            Task { await connect(sync: true) }
        } else if account != nil {
            Task { await loadServers() }
        }
    }

    /// open a page in the current tab, closing the full-screen player first
    func open(_ r: Route) {
        let wait = player.showNowPlaying
        player.showNowPlaying = false
        carMode = false
        Task { @MainActor in
            if wait { try? await Task.sleep(nanoseconds: 450_000_000) }
            let t = min(max(self.tab, 0), self.paths.count - 1)
            self.paths[t].append(r)
        }
    }

    /// a song link someone shared (dsoghplayer://song?…): play it, at its moment
    func openSharedSong(_ s: SharedSong) {
        guard let t = profiles.friends.match(s, in: library) else {
            showToast("“\(s.title)” isn’t in your library")
            return
        }
        player.play([t], from: "Shared with you", at: s.at ?? 0)
        player.showNowPlaying = true
    }

    /// what the toast's Undo button does (nil: no button)
    private(set) var toastUndo: (() -> Void)?

    func showToast(_ text: String, undo: (() -> Void)? = nil) {
        toastTask?.cancel()
        toastUndo = undo
        toast = text
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: undo == nil ? 1_600_000_000 : 3_200_000_000)
            guard !Task.isCancelled else { return }
            self?.toast = nil
            self?.toastUndo = nil
        }
    }

    func undoToast() {
        let u = toastUndo
        toastUndo = nil
        toastTask?.cancel()
        toast = nil
        u?()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func save() {
        guard let a = account else {
            try? FileManager.default.removeItem(at: accountURL)
            Keychain.set("plexAccount", nil)
            return
        }
        if let d = try? JSONEncoder().encode(a) {
            try? d.write(to: accountURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            // also in the Keychain, which survives the app being deleted and installed again
            Keychain.set("plexAccount", String(data: d, encoding: .utf8))
        }
    }

    // MARK: sign-in

    func signIn(token: String) async {
        do {
            let u = try await PlexAPI.user(token: token)
            account = PlexAccount(token: token, username: u.name, thumb: u.thumb, server: nil, base: nil)
            save()
            await loadServers()
        } catch {
            errorText = error.localizedDescription
        }
    }

    func loadServers() async {
        guard let a = account else { return }
        status = "Finding your servers…"
        defer { status = nil }
        do {
            servers = try await PlexAPI.servers(token: a.token)
            if servers.count == 1, account?.server == nil { await choose(servers[0]) }
        } catch PlexError.http(401) {
            signOut()
            errorText = PlexError.http(401).localizedDescription
        } catch {
            errorText = error.localizedDescription
        }
    }

    func choose(_ server: PlexServer) async {
        guard var a = account else { return }
        if a.server?.id != server.id { library.clear() }
        library.serverId = server.id
        a.server = server
        a.base = nil
        account = a
        save()
        await connect(sync: true)
    }

    /// Find a working address for the server, then refresh the library.
    func connect(sync: Bool) async {
        guard var a = account, var s = a.server else { return }
        status = "Connecting to \(s.name)…"
        errorText = nil
        var ok = false
        if let base = a.base { ok = await PlexAPI.ping(base, token: s.token) }
        if !ok {
            if let fresh = try? await PlexAPI.servers(token: a.token).first(where: { $0.id == s.id }) { s = fresh }
            a.server = s
            do {
                a.base = try await PlexAPI.pickConnection(s)
                ok = true
            } catch {
                // no connection: downloads still play, and it connects by itself when the network is back
                if DownloadStore.shared.online { errorText = error.localizedDescription } else { reconnect = true }
            }
        }
        account = a
        save()
        status = nil
        // connected: on "Who's listening?", look for profiles saved on the server now that it can be reached
        if ok, profiles.active == nil { Task { await profiles.refreshRemote() } }
        if ok, sync, let ep = endpoint {
            await library.sync(ep)
            library.seedLikesFromPlex()
            await profiles.sync()
        }
    }

    func refresh() async {
        if let ep = endpoint, await PlexAPI.ping(ep.base, token: ep.token) {
            await library.sync(ep)
            library.seedLikesFromPlex()
            await profiles.sync()
        } else {
            await connect(sync: true)
        }
    }

    func changeServer() {
        player.stopAll()
        guard var a = account else { return }
        a.server = nil
        a.base = nil
        account = a
        save()
        Task { await loadServers() }
    }

    func signOut() {
        player.stopAll()
        account = nil
        servers = []
        save()
        library.clear()
        Task {
            await TrackCache.shared.clear()
            await AnalysisStore.shared.clear()
        }
    }
}
