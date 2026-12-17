import UIKit

/// The ready-made Siri shortcuts that come inside Player (signed when the app is built). Each opens a
/// dsoghplayer://do/... link. "Add all" hands them to the Shortcuts app one after another: you tap
/// Add Shortcut there, come back, and the next one opens.
@MainActor
final class ShortcutInstaller: NSObject, ObservableObject, UIDocumentInteractionControllerDelegate {
    static let shared = ShortcutInstaller()

    struct Item: Identifiable, Hashable {
        let id: String      // its name, which is also what you say to Siri
        let does: String
        let url: URL
    }

    private static let known: [(String, String)] = [
        ("DJ request", "Say anything: “play Lucid Dreams”, “skip”, “my gym playlist”, “sleep in 20 minutes”"),
        ("DJ time", "Starts the DJ"),
        ("Song request", "Siri asks what to play"),
        ("Artist mix", "Siri asks which artist, then mixes them"),
        ("Queue request", "Siri asks what to add to the queue"),
        ("Playlist time", "Siri asks which playlist"),
        ("Liked songs mix", "Plays your liked songs"),
        ("Mix it all", "Shuffles all your music"),
        ("Back to my music", "Picks up where you left off"),
        ("Keep this vibe", "Plays more like the song that's on"),
        ("Save this song", "Adds the song that's on to Liked Songs"),
        ("Save to a playlist", "Siri asks which playlist"),
        ("DJ break", "Pauses, or plays again"),
        ("Switch it up", "Skips to the next song"),
        ("Run it back", "Goes back a song"),
        ("Track check", "The DJ says what song this is"),
        ("DJ sleep timer", "Siri asks how many minutes"),
    ]

    /// signed shortcuts: built into the app, or sent from a Mac (see `command`)
    @Published private(set) var items: [Item] = []

    private static var received: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("SignedShortcuts")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private func load() {
        let dirs = [Self.received] + [Bundle.main.url(forResource: "Shortcuts", withExtension: nil)].compactMap { $0 }
        items = Self.known.compactMap { name, does in
            for dir in dirs {
                let u = dir.appendingPathComponent(name + ".shortcut")
                if let size = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? Int, size > 0 {
                    return Item(id: name, does: does, url: u)
                }
            }
            return nil
        }
    }

    // MARK: getting them signed on a Mac
    // The command downloads the unsigned shortcuts, signs them (needs a Mac signed into iCloud) and sends them back
    // on the ntfy relay under a private code. Player picks them up from there: no files to move, no accounts.

    private static let relay = "https://ntfy.sh"

    let code: String = {
        if let c = UserDefaults.standard.string(forKey: "shortcutCode") { return c }
        let chars = Array("abcdefghijkmnpqrstuvwxyz23456789")
        let c = String((0..<16).map { _ in chars.randomElement()! })
        UserDefaults.standard.set(c, forKey: "shortcutCode")
        return c
    }()

    var command: String {
        "curl -sL https://raw.githubusercontent.com/DSOGH/player/ios-app/ios/tools/sign_shortcuts.sh | bash -s \(code)"
    }

    @Published private(set) var checking = false
    @Published private(set) var status: String?

    /// looks for shortcuts sent from the Mac; true if new ones arrived
    @discardableResult
    func checkForSigned() async -> Bool {
        guard !checking else { return false }
        checking = true
        defer { checking = false }
        guard let u = URL(string: "\(Self.relay)/plyr_sc_\(code)/json?poll=1&since=all"),
              let (d, _) = try? await URLSession.shared.data(from: u),
              let text = String(data: d, encoding: .utf8) else { status = "Couldn't check (no connection?)"; return false }
        // newest message with a file
        var file: URL?
        for line in text.split(separator: "\n") {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let a = o["attachment"] as? [String: Any], let s = a["url"] as? String, let fu = URL(string: s) else { continue }
            file = fu
        }
        guard let file else { status = items.isEmpty ? "Waiting for the Mac…" : nil; return false }
        guard let (fd, _) = try? await URLSession.shared.data(from: file), let bundle = String(data: fd, encoding: .utf8) else {
            status = "Couldn't download them. Try again."
            return false
        }
        // one shortcut per line: name <tab> base64
        let names = Set(Self.known.map(\.0))
        var got = 0
        for line in bundle.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            guard parts.count == 2, names.contains(parts[0]),
                  let data = Data(base64Encoded: parts[1]), data.starts(with: Data("AEA1".utf8)) else { continue }
            try? data.write(to: Self.received.appendingPathComponent(parts[0] + ".shortcut"), options: .atomic)
            got += 1
        }
        load()
        let lines = bundle.split(separator: "\n").count
        status = got > 0 ? "Got \(got) signed shortcuts from the Mac."
            : lines > 0 ? "That's the first batch, from before they were renamed. Run the command on the Mac again."
            : "The Mac sent nothing usable. Run the command again."
        return got > 0
    }

    @Published private(set) var added: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "shortcutsAdded") ?? [])
    @Published private(set) var waiting: [Item] = []
    @Published private(set) var current: Item?

    private var doc: UIDocumentInteractionController?
    private var sent = false

    override init() {
        super.init()
        load()
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.current != nil, self.sent else { return }
                // back from Shortcuts: on to the next one
                self.current = nil
                try? await Task.sleep(nanoseconds: 700_000_000)
                self.next()
            }
        }
    }

    var allAdded: Bool { !items.isEmpty && items.allSatisfy { added.contains($0.id) } }

    func addAll() {
        waiting = items.filter { !added.contains($0.id) }
        if waiting.isEmpty { waiting = items }
        next()
    }

    func add(_ item: Item) {
        waiting = []
        open(item)
    }

    func stop() {
        waiting = []
        current = nil
    }

    private func next() {
        guard !waiting.isEmpty else { current = nil; return }
        open(waiting.removeFirst())
    }

    private func open(_ item: Item) {
        guard let view = Self.topController()?.view else { return }
        let c = UIDocumentInteractionController(url: item.url)
        c.name = item.id
        c.delegate = self
        doc = c
        current = item
        sent = false
        if !c.presentOpenInMenu(from: CGRect(x: view.bounds.midX, y: view.bounds.maxY - 80, width: 1, height: 1), in: view, animated: true) {
            current = nil
            waiting = []
        }
    }

    // MARK: UIDocumentInteractionControllerDelegate

    nonisolated func documentInteractionController(_ controller: UIDocumentInteractionController, willBeginSendingToApplication application: String?) {
        Task { @MainActor in
            self.sent = true
            if let name = self.current?.id {
                self.added.insert(name)
                UserDefaults.standard.set(Array(self.added), forKey: "shortcutsAdded")
            }
        }
    }

    nonisolated func documentInteractionControllerDidDismissOpenInMenu(_ controller: UIDocumentInteractionController) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000)
            // closed without picking Shortcuts: stop the run
            if !self.sent { self.current = nil; self.waiting = [] }
        }
    }

    static func topController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first?.windows.first
        var top = window?.rootViewController
        while let p = top?.presentedViewController { top = p }
        return top
    }
}
