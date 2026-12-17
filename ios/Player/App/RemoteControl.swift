import UIKit

/// Requests that come over the internet instead of a link, so Player never has to open: the "DJ request" shortcut
/// sends what you said to a private topic on the ntfy relay ("Get Contents of URL", which runs with the phone locked
/// and in CarPlay), and Player, playing in the background, hears it and does it.
/// It works while Player is open or playing; once iOS has put a paused Player to sleep, nothing is listening.
@MainActor
final class RemoteControl {
    static let shared = RemoteControl()

    static let relay = "https://ntfy.sh"

    /// the private topic's code (its own, not the shortcut-signing one)
    let code: String = {
        if let c = UserDefaults.standard.string(forKey: "remoteCode") { return c }
        let chars = Array("abcdefghijkmnpqrstuvwxyz23456789")
        let c = String((0..<16).map { _ in chars.randomElement()! })
        UserDefaults.standard.set(c, forKey: "remoteCode")
        return c
    }()

    var topic: String { "plyr_dj_\(code)" }

    /// what goes in the shortcut's URL action, with the spoken words after it
    var publishURL: String { "\(Self.relay)/\(topic)/publish?message=" }

    private var task: Task<Void, Never>?
    private var seen: [String] = []

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in await self?.listen() }
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.restart() }
        }
    }

    /// back from sleep: the old connection is probably dead
    func restart() {
        task?.cancel()
        task = Task { [weak self] in await self?.listen() }
    }

    private func listen() async {
        var wait: UInt64 = 2
        while !Task.isCancelled {
            guard let url = URL(string: "\(Self.relay)/\(topic)/json") else { return }
            var req = URLRequest(url: url)
            req.timeoutInterval = 120        // the relay sends a keepalive every 45 s
            do {
                let (bytes, response) = try await URLSession.shared.bytes(for: req)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                wait = 2
                for try await line in bytes.lines {
                    if Task.isCancelled { return }
                    handle(line)
                }
            } catch {
                if Task.isCancelled { return }
            }
            try? await Task.sleep(nanoseconds: wait * 1_000_000_000)
            wait = min(wait * 2, 60)
        }
    }

    private func handle(_ line: String) {
        guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              (o["event"] as? String) == "message",
              let id = o["id"] as? String, !seen.contains(id),
              let text = (o["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
        else { return }
        // old news (sent while Player slept) is skipped: "skip" an hour later would be a surprise
        if let t = o["time"] as? Double, Date().timeIntervalSince1970 - t > 90 { return }
        seen.append(id)
        if seen.count > 50 { seen.removeFirst() }
        IntentLog.add("remote: \(text)")
        Task { @MainActor in
            let bg = UIApplication.shared.beginBackgroundTask(withName: "remote") {}
            let said = await URLActions.perform("say", text)
            IntentLog.add("→ \(said)")
            if URLActions.isProblem(said) { AppModel.shared.player.voice.say(said) }
            AppModel.shared.showToast(said)
            UIApplication.shared.endBackgroundTask(bg)
        }
    }
}
