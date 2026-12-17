import BackgroundTasks
import Foundation
import SwiftUI
import UIKit
import UserNotifications

/// Notifications for chats and friends. There's no push server: the app checks the relay itself —
/// every few seconds while open, every 30 s while music plays in the background, and whenever iOS
/// gives it a background refresh (roughly every 15 minutes to a few hours, iOS decides).
@MainActor
final class Notifier: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    static let refreshId = "com.dsogh.player.refresh"

    /// messages older than this were already there before notifications started: no buzz for them
    private var since: Double = {
        let d = UserDefaults.standard
        if d.double(forKey: "notifySince") == 0 { d.set(Date().timeIntervalSince1970, forKey: "notifySince") }
        return d.double(forKey: "notifySince")
    }()
    private var npNotified: [String: Date] = [:]

    @Published private(set) var allowed: Bool?

    func start() {
        UNUserNotificationCenter.current().delegate = self
        Task { await refreshStatus() }
    }

    func refreshStatus() async {
        let s = await UNUserNotificationCenter.current().notificationSettings()
        switch s.authorizationStatus {
        case .authorized, .provisional, .ephemeral: allowed = true
        case .denied: allowed = false
        default: allowed = nil
        }
    }

    /// asks once (when you add your first friend or switch notifications on)
    func ask() {
        Task {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            await refreshStatus()
        }
    }

    // MARK: things worth a notification

    func message(from f: Friend, _ m: ChatMessage, viewing: Bool) {
        let s = Settings.shared
        guard s.notifyMessages, m.at / 1000 >= since - 1 else { return }
        // the ntfy app already buzzed for this one
        if s.ntfyAlerts, UIApplication.shared.applicationState != .active { return }
        // in the chat already, with the app open: nothing to tell
        if viewing, UIApplication.shared.applicationState == .active { return }
        let body: String
        if !s.notifyPreview {
            body = "New message"
        } else if let song = m.song {
            let at = (song.at ?? 0) >= 1 ? " (from \(formatTime(song.at ?? 0)))" : ""
            body = "♫ \(song.title) · \(song.artist)\(at)" + ((m.note?.isEmpty == false) ? "\n\(m.note!)" : "")
        } else {
            body = m.text ?? "New message"
        }
        post(id: "msg-\(m.mid)", title: f.shownName, body: body, thread: f.id, info: ["friend": f.id])
    }

    func friendAdded(_ name: String, id: String) {
        guard Settings.shared.notifyMessages else { return }
        if Settings.shared.ntfyAlerts, UIApplication.shared.applicationState != .active { return }
        post(id: "hello-\(id)", title: "New friend", body: "\(name) added you on Player", thread: id, info: ["friend": id])
    }

    func nowPlaying(_ f: Friend, title: String, artist: String) {
        guard Settings.shared.notifyFriends, !title.isEmpty, UIApplication.shared.applicationState != .active else { return }
        // at most one every half hour per friend
        if let last = npNotified[f.id], Date().timeIntervalSince(last) < 1800 { return }
        npNotified[f.id] = Date()
        post(id: "np-\(f.id)", title: "\(f.shownName) is listening", body: "\(title) · \(artist)", thread: "np", info: ["friend": f.id])
    }

    /// a friend posted (only while Player isn't open)
    func newPost(_ f: Friend, _ p: ProfilePost) {
        guard Settings.shared.notifyFriends, UIApplication.shared.applicationState != .active else { return }
        var body = p.text ?? (p.hasPhoto ? "Posted a photo" : "New post")
        if let s = p.song { body += " ♫ \(s.title) · \(s.artist)" }
        post(id: "post-\(p.id)", title: "\(f.shownName) posted", body: body, thread: "posts", info: ["friend": f.id, "post": p.id])
    }

    func setBadge(_ n: Int) {
        if #available(iOS 17.0, *) {
            UNUserNotificationCenter.current().setBadgeCount(n)
        } else {
            UIApplication.shared.applicationIconBadgeNumber = n
        }
    }

    private func post(id: String, title: String, body: String, thread: String, info: [String: String]) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        c.threadIdentifier = thread
        c.userInfo = info
        c.badge = NSNumber(value: AppModel.shared.profiles.friends.unread)
        if #available(iOS 15.0, *) { c.interruptionLevel = .active }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }

    // MARK: delegate

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let friend = notification.request.content.userInfo["friend"] as? String
        Task { @MainActor in
            // the chat is already on screen: no banner
            if let friend, AppModel.shared.profiles.friends.viewing == friend {
                completionHandler([])
            } else {
                completionHandler([.banner, .sound, .list])
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let friend = response.notification.request.content.userInfo["friend"] as? String
        Task { @MainActor in
            if let friend { Notifier.openChat(friend) }
            completionHandler()
        }
    }

    /// the chat with this friend, on top of the Friends tab (from a notification or a ntfy alert)
    static func openChat(_ friend: String) {
        let app = AppModel.shared
        guard app.profiles.friends.list.contains(where: { $0.id == friend }) else {
            app.tab = 3
            return
        }
        app.player.showNowPlaying = false
        app.tab = 3
        app.paths[3] = NavigationPath()
        app.paths[3].append(Route.chat(friend))
    }

    // MARK: background refresh

    nonisolated static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshId, using: nil) { task in
            Task { @MainActor in
                scheduleRefresh()
                let work = Task { @MainActor in
                    await AppModel.shared.profiles.friends.poll()
                }
                task.expirationHandler = { work.cancel() }
                await work.value
                task.setTaskCompleted(success: true)
            }
        }
    }

    nonisolated static func scheduleRefresh() {
        let r = BGAppRefreshTaskRequest(identifier: refreshId)
        r.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }
}
