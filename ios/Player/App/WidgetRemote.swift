import Foundation

/// Hears the widgets' buttons: a widget leaves a command in the shared folder and pings; Player does it
/// right away, without opening (it's awake in the background while music plays, and a while after a pause).
@MainActor
final class WidgetRemote {
    static let shared = WidgetRemote()
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            Task { @MainActor in WidgetRemote.shared.run() }
        }, WidgetMailbox.ping as CFString, nil, .deliverImmediately)
        run()
    }

    /// does what's waiting (only fresh presses: an old one could start music out of nowhere)
    func run() {
        let now = Date().timeIntervalSince1970
        for c in WidgetMailbox.take() where now - c.at < 90 {
            IntentLog.add("widget button: \(c.cmd)")
            let parts = c.cmd.split(separator: "/", maxSplits: 1).map(String.init)
            Task {
                let said = await URLActions.perform(parts.first ?? "", parts.count > 1 ? parts[1] : "")
                IntentLog.add("→ \(said)")
                WidgetBridge.shared.schedule(force: true)
            }
        }
    }
}
