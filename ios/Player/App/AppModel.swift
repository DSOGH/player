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
    @Published var carMode = false
    /// a friend code that arrived as a link (player://friend/… or a scanned QR)
    @Published var incomingFriendCode: String?

    let library = LibraryStore()
    let player: PlayerController
    let profiles = ProfileStore()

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
        Task { @MainActor in AppModel.shared.profiles.start() }
        if account?.server != nil {
            Task { await connect(sync: true) }
        } else if account != nil {
            Task { await loadServers() }
        }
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
                errorText = error.localizedDescription
            }
        }
        account = a
        save()
        status = nil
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
