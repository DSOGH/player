import SwiftUI

@main
struct PlayerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var app = AppModel.shared
    /// the highlight color, which can move (RGB / Album)
    @StateObject private var accentLive = AccentLive.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .id(app.themeStamp)
                .environmentObject(app)
                .environmentObject(app.player)
                .environmentObject(app.player.clock)
                .environmentObject(app.library)
                .environmentObject(app.profiles)
                .environmentObject(app.profiles.friends)
                .environmentObject(Settings.shared)
                .preferredColorScheme(.dark)
                .tint(accentLive.color)
                .onOpenURL { url in
                    // dsoghplayer://friend/<code>, or a website friend link
                    let s = url.absoluteString
                    if URLActions.handle(url) {
                        // a widget button or a Shortcut: done in the background of the app
                    } else if url.scheme == "dsoghplayer", url.host == "nowplaying" {
                        // tapped the Now Playing widget
                        if app.player.current != nil { app.player.showNowPlaying = true }
                    } else if url.scheme == "dsoghplayer", url.host == "replay" {
                        app.open(.replay)
                    } else if url.scheme == "dsoghplayer", url.host == "chat" {
                        // tapped a ntfy alert: open that chat
                        Notifier.openChat(url.lastPathComponent)
                    } else if let w = PlaylistLink.parse(url) {
                        app.open(.shared(w))
                    } else if let song = SongLink.parse(url) {
                        app.openSharedSong(song)
                    } else if FriendsService.parseCode(s) != nil {
                        app.incomingFriendCode = s
                    }
                }
                .onChange(of: app.carMode) { _ in AppDelegate.refreshOrientation() }
        }
        .onChange(of: phase) { p in
            switch p {
            case .background:
                app.profiles.pushNow()
                Notifier.scheduleRefresh()
                // put away with nothing playing counts as closed: clear played songs
                // (the songs loaded on the decks stay playable, they're already open)
                if Settings.shared.cleanOnClose, !app.player.isPlaying {
                    TrackCache.wipeStreamed()
                }
            case .active:
                Task { await app.profiles.pull() }
                // the live line to the relay may have died while the app was asleep
                app.profiles.friends.startStream(force: true)
                app.player.checkCar()
            default:
                break
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Notifier.register()
        Notifier.shared.start()
        AccentLive.shared.apply(Settings.shared.accent)
        IntentLog.add("app launched (\(application.applicationState == .background ? "in the background" : "opened"))")
        URLActions.watchVisits()
        RemoteControl.shared.start()
        LocalServer.shared.start()
        WidgetBridge.shared.start()
        WidgetRemote.shared.start()
        // tell iOS about the Siri phrases and playlists every launch (some installs only pick them up then)
        PlayerShortcuts.updateAppShortcutParameters()
        // iOS often closes the app without telling it: clear what the last run played
        if Settings.shared.cleanOnClose { TrackCache.wipeStreamed(before: Date()) }
        return true
    }

    /// the phone's window gets a delegate that hears Home Screen quick actions; CarPlay keeps its own
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        guard connectingSceneSession.role == .windowApplication else { return connectingSceneSession.configuration }
        let c = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        c.delegateClass = QuickActionSceneDelegate.self
        return c
    }

    func applicationWillTerminate(_ application: UIApplication) {
        if Settings.shared.cleanOnClose { TrackCache.wipeStreamed() }
    }

    /// a normal phone stays upright (except in Car mode); an unfolded / big screen turns any way
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        if UIDevice.current.userInterfaceIdiom == .pad { return .all }
        let b = window?.windowScene?.screen.bounds ?? window?.bounds ?? .zero
        if min(b.width, b.height) >= 560 { return .allButUpsideDown }
        return AppModel.shared.carMode ? .allButUpsideDown : .portrait
    }

    static func refreshOrientation() {
        for scene in UIApplication.shared.connectedScenes {
            guard let ws = scene as? UIWindowScene else { continue }
            for w in ws.windows { w.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations() }
            if !AppModel.shared.carMode, min(ws.screen.bounds.width, ws.screen.bounds.height) < 560 {
                ws.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
            }
        }
    }
}

enum Theme {
    /// the highlight color you picked (Settings › Appearance)
    static var accent: Color { AccentStore.color }
    static let accent2 = Color(red: 140 / 255, green: 70 / 255, blue: 255 / 255)
    static let bg = Color(red: 14 / 255, green: 14 / 255, blue: 18 / 255)
    static let card = Color(red: 28 / 255, green: 28 / 255, blue: 35 / 255)
    static let card2 = Color(red: 38 / 255, green: 38 / 255, blue: 46 / 255)
    static let text2 = Color.white.opacity(0.62)
    static let text3 = Color.white.opacity(0.38)
    static let green = Color(red: 31 / 255, green: 191 / 255, blue: 95 / 255)
}

extension FileManager {
    static var appSupport: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Player", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    static var caches: URL {
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Player", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

func clamp<T: Comparable>(_ v: T, _ lo: T, _ hi: T) -> T { min(hi, max(lo, v)) }

func formatTime(_ s: Double) -> String {
    guard s.isFinite, s >= 0 else { return "0:00" }
    let t = Int(s.rounded(.down))
    if t >= 3600 { return String(format: "%d:%02d:%02d", t / 3600, (t / 60) % 60, t % 60) }
    return String(format: "%d:%02d", t / 60, t % 60)
}

/// Stable string hash (Swift's own hashValue changes every launch)
func stableHash(_ s: String) -> UInt64 {
    var h: UInt64 = 5381
    for b in s.utf8 { h = (h &* 33) &+ UInt64(b) }
    return h
}

/// Tiny seeded random generator so a mix decision stays the same for the same pair of songs
struct SeededRandom {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }
    mutating func next() -> Double {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return Double(state % 1_000_000) / 1_000_000
    }
}
