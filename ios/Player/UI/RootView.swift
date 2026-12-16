import SwiftUI

struct RootView: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            if !app.signedIn {
                SignInView()
            } else if !app.hasServer {
                ServerPickerView()
            } else {
                MainView()
            }
        }
        .animation(.easeInOut(duration: 0.25), value: app.signedIn)
        .animation(.easeInOut(duration: 0.25), value: app.hasServer)
    }
}

struct SignInView: View {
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
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var app: AppModel

    var body: some View {
        TabView {
            NavigationStack { HomeView() }
                .miniPlayerInset()
                .tabItem { Label("Home", systemImage: "house.fill") }
            NavigationStack { LibraryView() }
                .miniPlayerInset()
                .tabItem { Label("Library", systemImage: "square.stack.fill") }
            NavigationStack { SearchView() }
                .miniPlayerInset()
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
        }
        .fullScreenCover(isPresented: $player.showNowPlaying) { NowPlayingView() }
        .sheet(isPresented: $app.showSettings) { NavigationStack { SettingsView() } }
        .alert("Couldn’t play", isPresented: Binding(get: { player.errorText != nil }, set: { if !$0 { player.errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(player.errorText ?? "")
        }
    }
}
