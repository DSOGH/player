import Network
import UIKit

/// A tiny web address only this iPhone can reach: http://127.0.0.1:52817/say?q=<what you said>
/// The "DJ request" shortcut calls it with "Get Contents of URL", which Siri runs with the phone locked and in CarPlay,
/// and nothing opens. Every Player uses the same address, so one shortcut works for everyone: share it by iCloud link.
/// It answers while Player is open or playing (iOS puts a long-paused Player to sleep).
@MainActor
final class LocalServer {
    static let shared = LocalServer()
    static let port: UInt16 = 52817
    static var sayURL: String { "http://127.0.0.1:\(port)/say?q=" }

    private var listener: NWListener?

    func start() {
        open()
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                // after a sleep the old listener may be dead
                if self?.listener?.state != .ready { self?.open() }
            }
        }
    }

    private func open() {
        listener?.cancel()
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredInterfaceType = .loopback      // only this iPhone can reach it
        guard let port = NWEndpoint.Port(rawValue: Self.port), let l = try? NWListener(using: params, on: port) else {
            IntentLog.add("local address: couldn't open")
            return
        }
        l.newConnectionHandler = { c in
            Task { @MainActor in LocalServer.shared.serve(c) }
        }
        l.stateUpdateHandler = { state in
            if case .failed = state {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    LocalServer.shared.open()
                }
            }
        }
        l.start(queue: .main)
        listener = l
    }

    private func serve(_ c: NWConnection) {
        c.start(queue: .main)
        c.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
            let head = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            // "GET /say?q=play%20lucid%20dreams HTTP/1.1"
            let target = head.split(separator: "\r\n").first?.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            Task { @MainActor in
                let said = await LocalServer.run(target)
                let body = Data((said + "\n").utf8)
                let header = "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                c.send(content: Data(header.utf8) + body, completion: .contentProcessed { _ in c.cancel() })
            }
        }
    }

    /// "/say?q=…", "/skip", "/toggle", "/song?q=…": the same words as the dsoghplayer://do/ links
    private static func run(_ target: String) async -> String {
        guard let comps = URLComponents(string: "http://x" + target) else { return "I didn't catch that." }
        let what = comps.path.split(separator: "/").first.map { String($0).lowercased() } ?? "say"
        let q = comps.queryItems?.first { $0.name == "q" }?.value ?? ""
        IntentLog.add("local: \(what) \(q)")
        let bg = UIApplication.shared.beginBackgroundTask(withName: "local") {}
        defer { UIApplication.shared.endBackgroundTask(bg) }
        let said = await URLActions.perform(what.isEmpty ? "say" : what, q)
        IntentLog.add("→ \(said)")
        AppModel.shared.showToast(said)
        return said
    }
}
