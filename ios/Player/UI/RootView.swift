import SwiftUI

struct RootView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var profiles: ProfileStore

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            if !app.signedIn {
                SignInView()
            } else if !app.hasServer {
                ServerPickerView()
            } else if profiles.active == nil {
                ProfilePickerView()
                    .transition(.opacity.combined(with: .scale(scale: 1.04)))
            } else {
                MainView()
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: app.signedIn)
        .animation(.easeInOut(duration: 0.25), value: app.hasServer)
        .animation(.easeInOut(duration: 0.3), value: profiles.activeId)
    }
}

struct SignInView: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    @EnvironmentObject var app: AppModel
    @State private var pin: (id: Int, code: String)?
    @State private var authURL: URL?
    @State private var showSafari = false
    @State private var working = false
    @State private var error: String?
    @State private var pollTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 28) {
            Spacer()
            ZStack {
                Circle().fill(LinearGradient(colors: [Theme.accent, Theme.accent2], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 120, height: 120)
                    .shadow(color: Theme.accent.opacity(0.5), radius: 30)
                Image(systemName: "dial.medium.fill").font(.system(size: 54, weight: .bold)).foregroundStyle(.white)
            }
            VStack(spacing: 8) {
                Text("Player").font(.system(size: 40, weight: .heavy))
                Text("Your Plex music, mixed like a DJ.\nBeat-matched blends, smooth transitions.")
                    .multilineTextAlignment(.center).foregroundStyle(Theme.text2)
            }
            Spacer()
            if let pin {
                VStack(spacing: 10) {
                    Text("Approve the sign-in in the Plex window, or go to")
                        .font(.footnote).foregroundStyle(Theme.text2)
                    Text("plex.tv/link").font(.headline)
                    Text(pin.code).font(.system(size: 38, weight: .bold, design: .monospaced)).kerning(6)
                    ProgressView().padding(.top, 4)
                    Button("Open the Plex window again") { showSafari = true }.font(.footnote)
                }
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center) }
            if let e = app.errorText, error == nil { Text(e).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center) }
            Button {
                Task { await start() }
            } label: {
                HStack {
                    if working { ProgressView().tint(.black) }
                    Text(pin == nil ? "Sign in with Plex" : "Start over").font(.headline)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 16)
                .background(Color(red: 0.9, green: 0.63, blue: 0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .foregroundStyle(.black)
            }
            .disabled(working)
            .padding(.horizontal, 24)
            .padding(.bottom, 30)
        }
        .padding()
        .sheet(isPresented: $showSafari) {
            if let authURL { SafariView(url: authURL).ignoresSafeArea() }
        }
        .onDisappear { pollTask?.cancel() }
    }

    private func start() async {
        pollTask?.cancel()
        error = nil
        app.errorText = nil
        working = true
        defer { working = false }
        do {
            let p = try await PlexAPI.createPin()
            pin = p
            authURL = PlexAPI.authURL(code: p.code)
            showSafari = true
            pollTask = Task { await poll(p.id) }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func poll(_ id: Int) async {
        let deadline = Date().addingTimeInterval(15 * 60)
        while !Task.isCancelled, Date() < deadline {
            do {
                if let token = try await PlexAPI.checkPin(id) {
                    showSafari = false
                    await app.signIn(token: token)
                    return
                }
            } catch PlexError.expired {
                error = PlexError.expired.localizedDescription
                pin = nil
                return
            } catch {}
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }
}

struct ServerPickerView: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    @EnvironmentObject var app: AppModel

    var body: some View {
        NavigationStack {
            List {
                if let s = app.status {
                    HStack { ProgressView(); Text(s).foregroundStyle(Theme.text2) }
                }
                if let e = app.errorText { Text(e).foregroundStyle(.red) }
                Section("Choose a server") {
                    ForEach(app.servers) { s in
                        Button {
                            Task { await app.choose(s) }
                        } label: {
                            HStack {
                                Image(systemName: "server.rack").foregroundStyle(Theme.accent)
                                VStack(alignment: .leading) {
                                    Text(s.name).foregroundStyle(.white)
                                    Text(s.owned ? "Your server" : "Shared with you").font(.caption).foregroundStyle(Theme.text2)
                                }
                            }
                        }
                    }
                    if app.servers.isEmpty, app.status == nil {
                        Text("No Plex servers found on this account.").foregroundStyle(Theme.text2)
                    }
                }
                Section {
                    Button("Look again") { Task { await app.loadServers() } }
                    Button("Sign out", role: .destructive) { app.signOut() }
                }
            }
            .navigationTitle("Plex servers")
        }
    }
}

struct MainView: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var friends: FriendsService
    @State private var friendNotice: String?

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            // foldables open (and iPads): the library and the player side by side, or player on top when tall
            let split = settings.splitLayout && min(size.width, size.height) >= 560 && max(size.width, size.height) >= 680
            Group {
                if split {
                    splitView(size)
                } else {
                    tabs(mini: true)
                        .fullScreenCover(isPresented: $player.showNowPlaying) { NowPlayingView() }
                }
            }
            // keep the top bars clear of a clock pill drawn over the corner (fold cover screen, opened sideways)
            .safeAreaInset(edge: .top, spacing: 0) {
                Color.clear.frame(height: statusPillRoom(top: geo.safeAreaInsets.top, height: size.height))
            }
            // opened up, buttons sit low on a wide screen: lift them clear of the home bar, and let a tap
            // there reach the button first (a swipe up still goes home, it just takes a second swipe)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear.frame(height: split ? max(0, 26 - geo.safeAreaInsets.bottom) : 0)
            }
            .defersSystemGestures(on: split ? .bottom : [])
        }
        .ignoresSafeArea(.keyboard)
        .overlay(alignment: .top) {
            if let t = app.toast { ToastView(text: t, undo: app.toastUndo == nil ? nil : { app.undoToast() }) }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: app.toast)
        .sheet(isPresented: $app.showSettings) { NavigationStack { SettingsView() } }
        .sheet(item: Binding(get: { player.showNowPlaying ? nil : app.addToPlaylist }, set: { app.addToPlaylist = $0 })) { l in
            AddToPlaylistSheet(tracks: l.tracks)
        }
        .sheet(item: Binding(get: { player.showNowPlaying ? nil : app.sendSong }, set: { app.sendSong = $0 })) { t in
            SendToFriendSheet(track: t)
        }
        .sheet(item: Binding(get: { player.showNowPlaying ? nil : app.songInfo }, set: { app.songInfo = $0 })) { t in
            SongInfoSheet(track: t).presentationDetents([.medium, .large])
        }
        .fullScreenCover(isPresented: $app.carMode) { CarModeView() }
        .alert("Couldn’t play", isPresented: Binding(get: { player.errorText != nil }, set: { if !$0 { player.errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(player.errorText ?? "")
        }
        .alert(friendNotice ?? "", isPresented: Binding(get: { friendNotice != nil }, set: { if !$0 { friendNotice = nil } })) {
            Button("OK", role: .cancel) {}
        }
        .onChange(of: app.incomingFriendCode) { code in
            guard let code else { return }
            app.incomingFriendCode = nil
            Task {
                if !friends.ready { friends.setup(name: AppModel.shared.profiles.active?.name ?? "Me") }
                do {
                    let f = try await friends.acceptInvite(code)
                    friendNotice = "You and \(f.shownName) are friends now."
                } catch {
                    friendNotice = error.localizedDescription
                }
            }
        }
    }

    private func tabs(mini: Bool) -> some View {
        TabView(selection: $app.tab) {
            NavigationStack(path: $app.paths[0]) { HomeView().miniBar() }
                .environment(\.showsMiniPlayer, mini)
                .tabItem { Label("Home", systemImage: "house.fill") }
                .tag(0)
            NavigationStack(path: $app.paths[1]) { SearchView().miniBar() }
                .environment(\.showsMiniPlayer, mini)
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
                .tag(1)
            NavigationStack(path: $app.paths[2]) { LibraryView().miniBar() }
                .environment(\.showsMiniPlayer, mini)
                .tabItem { Label("Your Library", systemImage: "square.stack.fill") }
                .tag(2)
            NavigationStack(path: $app.paths[3]) { FriendsView().miniBar().libraryDestinations() }
                .environment(\.showsMiniPlayer, mini)
                .tabItem { Label("Friends", systemImage: "person.2.fill") }
                .badge(friends.unread)
                .tag(3)
        }
    }

    @ViewBuilder
    private func splitView(_ size: CGSize) -> some View {
        let gap = CGFloat(settings.splitGap)
        if size.width >= size.height {
            HStack(spacing: gap) {
                if settings.splitSwap { playerPane } else { tabs(mini: false) }
                if settings.splitSwap { tabs(mini: false) } else { playerPane }
            }
        } else {
            VStack(spacing: gap) {
                if settings.splitSwap { tabs(mini: false) } else { playerPane.frame(height: size.height * 0.5) }
                if settings.splitSwap { playerPane.frame(height: size.height * 0.5) } else { tabs(mini: false) }
            }
        }
    }

    @ViewBuilder
    private var playerPane: some View {
        if player.current != nil {
            NowPlayingView(embedded: true)
        } else {
            VStack(spacing: 14) {
                Image(systemName: "dial.medium.fill").font(.system(size: 54)).foregroundStyle(Theme.accent)
                Text("Pick something to play").font(.headline)
                Text("Or start the DJ from Home.").font(.subheadline).foregroundStyle(Theme.text2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.card)
        }
    }
}

/// "Added to queue" and friends: a small pill that drops in at the top for a moment
struct ToastView: View {
    let text: String
    var undo: (() -> Void)? = nil
    var body: some View {
        HStack(spacing: 12) {
            Text(text)
            if let undo {
                Button(action: undo) {
                    Text("Undo").foregroundStyle(Theme.accent)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(.white.opacity(0.12), in: Capsule())
                }
                .buttonStyle(PressableStyle(scale: 0.9))
            }
        }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.1)))
            .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
            .padding(.top, 6)
            .transition(.move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.85, anchor: .top)))
            .allowsHitTesting(undo != nil)
    }
}
