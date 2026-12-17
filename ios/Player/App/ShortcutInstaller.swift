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
        ("DJ time", "Starts the DJ"),
        ("Song request", "Siri asks what to play"),
        ("Play an artist", "Siri asks which artist, then mixes them"),
        ("Queue a song", "Siri asks what to add to the queue"),
        ("Player playlist", "Siri asks which playlist"),
        ("Player liked songs", "Plays your liked songs"),
        ("Shuffle Player", "Shuffles all your music"),
        ("Resume Player", "Picks up where you left off"),
        ("More like this", "Plays more like the song that's on"),
        ("Like this song", "Adds the song that's on to Liked Songs"),
        ("Add this to a playlist", "Siri asks which playlist"),
        ("Player pause", "Pauses or plays"),
        ("Player skip", "Skips to the next song"),
        ("Player go back", "Goes back a song"),
        ("What's playing in Player", "Shows the song that's on"),
        ("Player sleep timer", "Siri asks how many minutes"),
    ]

    let items: [Item] = {
        guard let dir = Bundle.main.url(forResource: "Shortcuts", withExtension: nil) else { return [] }
        return known.compactMap { name, does in
            let u = dir.appendingPathComponent(name + ".shortcut")
            guard let size = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? Int, size > 0 else { return nil }
            return Item(id: name, does: does, url: u)
        }
    }()

    @Published private(set) var added: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "shortcutsAdded") ?? [])
    @Published private(set) var waiting: [Item] = []
    @Published private(set) var current: Item?

    private var doc: UIDocumentInteractionController?
    private var sent = false

    override init() {
        super.init()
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
