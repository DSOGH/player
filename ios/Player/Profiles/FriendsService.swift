import CryptoKit
import Foundation
import UIKit

/// Friends & chat, compatible with the Player website. Messages are tiny encrypted notes passed through a
/// ntfy relay (ntfy.sh by default), which keeps them for a few hours; chats live on each device.
/// Each friendship has its own AES-256 key that only the two of you know (it travels in the invite code).
@MainActor
final class FriendsService: ObservableObject {
    @Published private(set) var me: FriendMe?
    @Published private(set) var list: [Friend] = []
    @Published private(set) var pending: [PendingInvite] = []
    @Published private(set) var removed: [String: Double] = [:]
    @Published private(set) var chats: [String: [ChatMessage]] = [:]
    /// the chat on screen (its messages aren't counted as unread)
    @Published var viewing: String? { didSet { if let v = viewing { markRead(v) }; restartPolling() } }
    /// friends' public playlists, by friend id
    @Published private(set) var pubs: [String: [PlaylistWire]] = [:]
    /// friends' posts, by friend id (newest first), and your own
    @Published private(set) var posts: [String: [ProfilePost]] = [:]
    @Published private(set) var myPosts: [ProfilePost] = []
    /// your public playlists, as friends should get them (set by the profile store)
    var publicLists: (() -> [PlaylistWire])?

    var onChange: (() -> Void)?
    var onCloudPing: (() -> Void)?

    private var keys: [String: SymmetricKey] = [:]
    private var selfKids: Set<String> = []
    private var profileId: String?
    private var pollTask: Task<Void, Never>?
    /// the live connection to the relay: messages arrive the moment they're sent
    private var streamTask: Task<Void, Never>?
    private var streamFor = ""
    @Published private(set) var live = false
    private var selfTimer: Task<Void, Never>?
    private var sig = ""
    private var fromSelf = false
    private var npSent: (id: String, at: Date)?
    /// your profile picture (small, base64) — goes out with your name
    private var myPhoto: String?

    var ready: Bool { me != nil }
    var unread: Int { list.reduce(0) { $0 + ($1.unread ?? 0) } }
    var ids: [String] { me.map { [$0.id] + ($0.alts ?? []) } ?? [] }
    private var relay: String { Settings.shared.relayBase }
    static let site = "https://dsogh.github.io/player/"

    private static func topic(_ id: String) -> String { "plyr_\(id)" }
    private static func npTopic(_ id: String) -> String { "plyr_\(id)_np" }
    private static func selfTopic(_ id: String) -> String { "plyr_\(id)_s" }
    /// a plain "you've got a message" (no content) that the free ntfy app can show while Player is closed
    static func bellTopic(_ id: String) -> String { "plyr_\(id)_b" }
    /// the topics to subscribe to in the ntfy app (one per identity friends know you by)
    var bellTopics: [String] { ids.map(Self.bellTopic) }
    private var inbox: String { ids.flatMap { [Self.topic($0), Self.npTopic($0), Self.selfTopic($0)] }.joined(separator: ",") }

    // MARK: - files

    private func stateURL(_ id: String) -> URL { FileManager.appSupport.appendingPathComponent("friends-\(id).json") }
    private func chatsURL(_ id: String) -> URL { FileManager.appSupport.appendingPathComponent("chats-\(id).json") }
    private func pubsURL(_ id: String) -> URL { FileManager.appSupport.appendingPathComponent("friendpubs-\(id).json") }
    private func postsURL(_ id: String) -> URL { FileManager.appSupport.appendingPathComponent("friendposts-\(id).json") }
    private func myPostsURL(_ id: String) -> URL { FileManager.appSupport.appendingPathComponent("myposts-\(id).json") }

    func load(profileId id: String) {
        unload()
        profileId = id
        let st = (try? Data(contentsOf: stateURL(id))).flatMap { try? JSONDecoder().decode(FriendsState.self, from: $0) } ?? FriendsState()
        me = st.me
        list = st.list
        pending = st.pending
        removed = st.removed
        chats = (try? Data(contentsOf: chatsURL(id))).flatMap { try? JSONDecoder().decode([String: [ChatMessage]].self, from: $0) } ?? [:]
        pubs = (try? Data(contentsOf: pubsURL(id))).flatMap { try? JSONDecoder().decode([String: [PlaylistWire]].self, from: $0) } ?? [:]
        posts = (try? Data(contentsOf: postsURL(id))).flatMap { try? JSONDecoder().decode([String: [ProfilePost]].self, from: $0) } ?? [:]
        myPosts = (try? Data(contentsOf: myPostsURL(id))).flatMap { try? JSONDecoder().decode([ProfilePost].self, from: $0) } ?? []
        rebuildKeys()
        sig = friendsSig()
        restartPolling()
    }

    func unload() {
        pollTask?.cancel()
        pollTask = nil
        streamTask?.cancel()
        streamTask = nil
        streamFor = ""
        live = false
        profileId = nil
        me = nil
        list = []
        pending = []
        removed = [:]
        chats = [:]
        pubs = [:]
        posts = [:]
        myPosts = []
        keys = [:]
        selfKids = []
    }

    func deleteFiles(profileId id: String) {
        try? FileManager.default.removeItem(at: stateURL(id))
        try? FileManager.default.removeItem(at: chatsURL(id))
        try? FileManager.default.removeItem(at: pubsURL(id))
        try? FileManager.default.removeItem(at: postsURL(id))
        try? FileManager.default.removeItem(at: myPostsURL(id))
    }

    private func persistPosts() {
        guard let id = profileId else { return }
        if let d = try? JSONEncoder().encode(posts) { try? d.write(to: postsURL(id), options: .atomic) }
        if let d = try? JSONEncoder().encode(myPosts) { try? d.write(to: myPostsURL(id), options: .atomic) }
    }

    private func persistPubs() {
        guard let id = profileId else { return }
        if let d = try? JSONEncoder().encode(pubs) { try? d.write(to: pubsURL(id), options: .atomic) }
    }

    private func persist() {
        guard let id = profileId else { return }
        let st = FriendsState(me: me, list: list, pending: pending, removed: removed)
        if let d = try? JSONEncoder().encode(st) { try? d.write(to: stateURL(id), options: .atomic) }
    }

    private func persistChats() {
        guard let id = profileId else { return }
        let c = chats, url = chatsURL(id)
        Task.detached(priority: .utility) {
            if let d = try? JSONEncoder().encode(c) { try? d.write(to: url, options: .atomic) }
        }
    }

    /// saved, and your other devices hear about friends added / renamed / removed
    private func save() {
        persist()
        onChange?()
        let s = friendsSig()
        if s != sig, !fromSelf, me != nil {
            sig = s
            selfTimer?.cancel()
            selfTimer = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 800_000_000)
                guard let self, !Task.isCancelled else { return }
                self.selfSend(["type": "friends", "list": self.sharedList(), "pending": self.pendingJSON(), "removed": self.removed])
            }
        }
    }

    private func sharedList() -> [JSONDict] {
        list.compactMap { f in
            var c = f
            c.unread = nil
            c.np = nil
            c.npAt = nil
            c.photo = nil          // pictures stay out of the sync copies (they come with each friend's profile)
            return JSONTools.dict(c)
        }
    }

    private func pendingJSON() -> [JSONDict] { pending.compactMap { JSONTools.dict($0) } }

    private func friendsSig() -> String {
        let a = list.map { "\($0.id)|\($0.kid)|\($0.nick ?? "")|\($0.name)" }.joined(separator: ",")
        return a + "#" + pending.map(\.kid).joined(separator: ",") + "#" + removed.keys.sorted().joined(separator: ",")
    }

    // MARK: - keys

    static func keyId(_ raw: Data) -> String { Codec.b64u(Data(SHA256.hash(data: raw)).prefix(6)) }

    private func rebuildKeys() {
        keys = [:]
        selfKids = []
        for f in list { addKey(f.key) }
        for p in pending { addKey(p.key) }
        ensureSelf()
    }

    @discardableResult
    private func addKey(_ b64: String) -> String? {
        guard let raw = Codec.unb64u(b64), raw.count == 32 else { return nil }
        let kid = Self.keyId(raw)
        keys[kid] = SymmetricKey(data: raw)
        return kid
    }

    private func ensureSelf() {
        guard var m = me else { return }
        if m.selfKey == nil {
            m.selfKey = Codec.b64u(Codec.randomBytes(32))
            me = m
            persist()
        }
        for k in [m.selfKey].compactMap({ $0 }) + (m.altSelf ?? []) {
            if let kid = addKey(k) { selfKids.insert(kid) }
        }
    }

    // MARK: - you

    func setup(name: String) {
        if me == nil {
            me = FriendMe(id: Codec.b64u(Codec.randomBytes(18)), name: nil, since: Date().timeIntervalSince1970 * 1000,
                          last: "all", selfKey: Codec.b64u(Codec.randomBytes(32)))
        }
        renameMe(name)
        ensureSelf()
        persist()
        onChange?()
        restartPolling()
    }

    func renameMe(_ name: String) {
        guard var m = me else { return }
        let n = String((name.isEmpty ? "Me" : name).prefix(40))
        let changed = m.name != nil && m.name != n
        m.name = n
        me = m
        persist()
        if changed { broadcastProfile() }
    }

    /// your name and picture, as friends receive them
    private func profileBody() -> JSONDict {
        var b: JSONDict = ["type": "profile", "name": me?.name ?? "Friend", "photo": myPhoto ?? "", "bio": me?.bio ?? ""]
        if let s = me?.song, let d = JSONTools.dict(s) { b["psong"] = d }
        return b
    }

    // MARK: - your profile and posts

    /// your bio and profile song (friends get them with your profile)
    func setBio(_ bio: String, song: SharedSong?) {
        guard var m = me else { return }
        let b = String(bio.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        guard m.bio ?? "" != b || m.song != song else { return }
        m.bio = b.isEmpty ? nil : b
        m.song = song
        me = m
        persist()
        broadcastProfile()
    }

    /// posts it: the photo goes up encrypted, then every friend gets the post. nil when it worked, else why not
    func publishPost(text: String, photo: UIImage?, song: SharedSong?, clip: Double) async -> String? {
        guard me != nil else { return "Turn on friends first." }
        var p = ProfilePost(id: Codec.b64u(Codec.randomBytes(9)), at: Date().timeIntervalSince1970 * 1000)
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        p.text = t.isEmpty ? nil : String(t.prefix(500))
        p.song = song
        p.clip = song == nil ? nil : clip
        if let photo {
            guard let prep = PostPhotos.prepare(photo) else { return "Couldn't read that photo." }
            PostPhotos.save(prep.full, for: p.id)
            p.thumb = prep.thumb
            p.ratio = prep.ratio
            if !list.isEmpty {
                if let up = await uploadPhoto(prep.full) {
                    p.pu = up.url
                    p.pk = up.key
                } else if p.thumb == nil {
                    PostPhotos.delete(p.id)
                    return "Couldn't send the photo (\(lastUploadProblem ?? "no connection?")). Try again in a bit."
                }
            }
        }
        guard p.text != nil || p.song != nil || photo != nil else { return "Add a photo, a song or some words." }
        myPosts.insert(p, at: 0)
        if myPosts.count > 60 {
            for old in myPosts[60...] { PostPhotos.delete(old.id) }
            myPosts = Array(myPosts.prefix(60))
        }
        persistPosts()
        sendPost(p)
        return nil
    }

    func deletePost(_ id: String) {
        myPosts.removeAll { $0.id == id }
        PostPhotos.delete(id)
        persistPosts()
        let body: JSONDict = ["type": "unpost", "mid": "unpost-\(id)", "i": id, "text": "Deleted a post"]
        for f in list { Task { await send(f, body, store: false) } }
    }

    private func sendPost(_ p: ProfilePost, to only: Friend? = nil) {
        guard let d = JSONTools.dict(p) else { return }
        var line = "📸 New post"
        if let t = p.text { line += ": \(t.prefix(80))" }
        if let s = p.song { line += " ♫ \(s.title) · \(s.artist)" }
        let body: JSONDict = ["type": "post", "mid": "post-\(p.id)", "post": d, "text": line + " (open it in the Player app)"]
        for f in only.map({ [$0] }) ?? list { Task { await send(f, body, store: false) } }
    }

    private(set) var lastUploadProblem: String?

    /// the photo, encrypted, as a relay attachment (the relay keeps it a few hours; friends save it when it arrives)
    private func uploadPhoto(_ jpeg: Data) async -> (url: String, key: String)? {
        guard let sealed = PostPhotos.seal(jpeg),
              let url = URL(string: "\(relay)/plyr_f_\(Codec.b64u(Codec.randomBytes(12)))") else { return nil }
        var r = URLRequest(url: url, timeoutInterval: 60)
        r.httpMethod = "PUT"
        r.httpBody = sealed.box
        r.setValue("p.bin", forHTTPHeaderField: "Filename")
        r.setValue("no", forHTTPHeaderField: "X-Cache")
        guard let res = try? await URLSession.shared.data(for: r) else { lastUploadProblem = "no connection?"; return nil }
        let code = (res.1 as? HTTPURLResponse)?.statusCode ?? 0
        guard code < 300, let j = JSONTools.parse(res.0), let att = j.dict("attachment"), let u = att.string("url") else {
            lastUploadProblem = code == 429 ? "the free relay's daily limit is used up" : code == 413 ? "the photo is too big for the relay" : "the relay said \(code)"
            return nil
        }
        lastUploadProblem = nil
        return (u, sealed.key)
    }

    /// a friend's post photo: from the phone if it's here, else fetched (and kept)
    func postPhoto(_ p: ProfilePost) async -> UIImage? {
        if let img = PostPhotos.image(p.id) { return img }
        guard let u = p.pu.flatMap(URL.init(string:)), let k = p.pk,
              let res = try? await URLSession.shared.data(from: u),
              ((res.1 as? HTTPURLResponse)?.statusCode ?? 0) < 300,
              let jpeg = PostPhotos.open(res.0, key: k), let img = UIImage(data: jpeg) else { return nil }
        PostPhotos.save(jpeg, for: p.id)
        return img
    }

    private func broadcastProfile() {
        guard me != nil, !list.isEmpty else { return }
        let body = profileBody()
        for f in list { Task { await send(f, body, store: false) } }
        if let id = profileId { UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "profileSentAt-\(id)") }
    }

    /// a new profile picture: friends see it next time they check in
    func setPhoto(_ photo: String?, announce: Bool = true) {
        let changed = photo != myPhoto
        myPhoto = photo
        if changed, announce { broadcastProfile() }
    }

    /// once a day, send your profile again, for friends who missed it (the relay keeps messages ~12 hours)
    func refreshProfileIfStale() {
        guard let id = profileId else { return }
        let last = UserDefaults.standard.double(forKey: "profileSentAt-\(id)")
        guard Date().timeIntervalSince1970 - last > 20 * 3600 else { return }
        if myPhoto != nil || me?.bio != nil || me?.song != nil { broadcastProfile() }
        // your posts from the last few days, for friends who were away (photos go up again: the relay forgets them)
        let recent = myPosts.filter { Date().timeIntervalSince1970 * 1000 - $0.at < 3 * 86400 * 1000 }.prefix(4)
        if !recent.isEmpty, !list.isEmpty {
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "profileSentAt-\(id)")
            Task {
                for var p in recent {
                    if p.pu != nil, let img = PostPhotos.image(p.id), let jpeg = img.jpegData(compressionQuality: 0.78),
                       let up = await uploadPhoto(jpeg) {
                        p.pu = up.url
                        p.pk = up.key
                    }
                    sendPost(p)
                }
            }
        }
        // public playlists too, for friends who were away longer than the relay keeps things
        let lists = publicLists?() ?? []
        if !lists.isEmpty {
            for w in lists { publish(w) }
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "profileSentAt-\(id)")
        }
    }

    // MARK: - playlists

    /// one of your playlists went public (or changed): every friend gets it
    func publish(_ w: PlaylistWire, to only: Friend? = nil) {
        guard me != nil, let d = JSONTools.dict(w) else { return }
        // a fixed id per playlist: the website shows this as one chat line, however often it's sent again
        let body: JSONDict = ["type": "pub", "mid": "pub-\(w.i)", "pl": d, "text": "🎶 Made a playlist public: \(w.n) (open it in the Player app)"]
        for f in only.map({ [$0] }) ?? list { Task { await send(f, body, store: false) } }
    }

    /// a playlist you made private again (or deleted)
    func unpublish(_ id: String) {
        guard me != nil else { return }
        let body: JSONDict = ["type": "unpub", "mid": "unpub-\(id)", "i": id, "text": "A shared playlist was made private"]
        for f in list { Task { await send(f, body, store: false) } }
    }

    /// a playlist into a friend's chat
    func sendPlaylist(_ f: Friend, _ w: PlaylistWire) {
        guard let d = JSONTools.dict(w) else { return }
        let n = w.total ?? 0
        Task { await send(f, ["type": "playlist", "text": "🎶 \(w.n) · \(n) song\(n == 1 ? "" : "s")", "pl": d]) }
    }

    // MARK: - invites

    /// "<my inbox id>.<friendship key>.<my name>" — as a link, a QR code or plain text
    func createInvite() -> (code: String, link: String)? {
        guard let m = me else { return nil }
        let raw = Codec.randomBytes(32)
        let key = Codec.b64u(raw)
        let kid = Self.keyId(raw)
        pending.append(PendingInvite(key: key, kid: kid, at: Date().timeIntervalSince1970 * 1000, via: m.id))
        if pending.count > 12 { pending.removeFirst(pending.count - 12) }
        keys[kid] = SymmetricKey(data: raw)
        save()
        let name = (m.name ?? "Friend").addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.!~*'()"))) ?? ""
        let code = "\(m.id).\(key).\(name)"
        return (code, Self.site + "#/friend/" + code)
    }

    // MARK: - the round code

    /// the round code only holds a short token: the invite itself waits on the relay, under a topic and a key
    /// that both come from the token (so only someone who saw the code can find and read it)
    private static func ringParts(_ token: UInt64) -> (topic: String, key: SymmetricKey) {
        let hex = String(format: "%014llx", token)
        let t = Codec.b64u(Data(SHA256.hash(data: Data("player-ring:\(hex)".utf8))))
        let k = SymmetricKey(data: Data(SHA256.hash(data: Data("player-ring-key:\(hex)".utf8))))
        return ("plyr_rc_" + String(t.prefix(22)), k)
    }

    /// put an invite up for a round code (kept by the relay for about 12 hours)
    func publishRing(token: UInt64, code: String) async -> Bool {
        await publishRingStatus(token: token, code: code) == nil
    }

    /// puts the round code's invite up, trying a few times; nil when it worked, else why not
    func publishRingStatus(token: UInt64, code: String) async -> String? {
        let parts = Self.ringParts(token)
        let iv = Codec.randomBytes(12)
        guard let plain = JSONTools.data(["code": code, "at": Date().timeIntervalSince1970 * 1000] as JSONDict),
              let nonce = try? AES.GCM.Nonce(data: iv), let box = try? AES.GCM.seal(plain, using: parts.key, nonce: nonce),
              let env = JSONTools.data(["v": 1, "iv": Codec.b64u(iv), "c": Codec.b64u(box.ciphertext + box.tag)] as JSONDict),
              let text = String(data: env, encoding: .utf8) else { return "couldn't lock the code" }
        var why: String?
        for wait in [0.0, 2, 5] {
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
            why = await postStatus(parts.topic, text, cache: true)
            if why == nil || why?.hasPrefix("the free relay") == true { break }
        }
        return why
    }

    /// the invite behind a scanned round code
    func lookupRing(_ token: UInt64) async -> String? {
        let parts = Self.ringParts(token)
        var c = URLComponents(string: "\(relay)/\(parts.topic)/json")
        c?.queryItems = [URLQueryItem(name: "poll", value: "1"), URLQueryItem(name: "since", value: "all")]
        guard let url = c?.url, let res = try? await URLSession.shared.data(from: url),
              ((res.1 as? HTTPURLResponse)?.statusCode ?? 0) == 200,
              let text = String(data: res.0, encoding: .utf8) else { return nil }
        var found: String?
        for line in text.split(separator: "\n") {
            guard let evt = JSONTools.parse(Data(line.utf8)), evt.string("event") == "message",
                  let body = evt.string("message"), let env = JSONTools.parse(Data(body.utf8)),
                  let iv = env.string("iv").flatMap(Codec.unb64u), let cdata = env.string("c").flatMap(Codec.unb64u), cdata.count > 16,
                  let nonce = try? AES.GCM.Nonce(data: iv),
                  let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: cdata.prefix(cdata.count - 16), tag: cdata.suffix(16)),
                  let plain = try? AES.GCM.open(box, using: parts.key), let msg = JSONTools.parse(plain),
                  let code = msg.string("code") else { continue }
            found = code     // the newest one wins
        }
        return found
    }

    static func parseCode(_ s: String) -> (id: String, key: String, name: String)? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        // a website link (…#/friend/<code>) or an app link (dsoghplayer://friend/<code>)
        if let r = t.range(of: "friend/", options: .backwards) { t = String(t[r.upperBound...]) }
        guard let re = try? NSRegularExpression(pattern: "^([A-Za-z0-9_-]{16,40})\\.([A-Za-z0-9_-]{40,46})\\.?(.*)$", options: [.dotMatchesLineSeparators]),
              let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
              let r1 = Range(m.range(at: 1), in: t), let r2 = Range(m.range(at: 2), in: t) else { return nil }
        var name = "Friend"
        if let r3 = Range(m.range(at: 3), in: t), !t[r3].isEmpty { name = String(t[r3]).removingPercentEncoding ?? String(t[r3]) }
        return (String(t[r1]), String(t[r2]), String(name.prefix(40)))
    }

    enum InviteError: LocalizedError {
        case invalid, own, notReady
        var errorDescription: String? {
            switch self {
            case .invalid: return "That isn’t a valid friend code."
            case .own: return "That’s your own code."
            case .notReady: return "Set up your friends profile first."
            }
        }
    }

    @discardableResult
    func acceptInvite(_ code: String) async throws -> Friend {
        guard let c = Self.parseCode(code) else { throw InviteError.invalid }
        guard let m = me else { throw InviteError.notReady }
        if ids.contains(c.id) { throw InviteError.own }
        guard let raw = Codec.unb64u(c.key), raw.count == 32 else { throw InviteError.invalid }
        let kid = Self.keyId(raw)
        var f: Friend
        if let i = list.firstIndex(where: { $0.id == c.id }) {
            list[i].key = c.key
            list[i].kid = kid
            list[i].name = c.name
            f = list[i]
        } else {
            f = Friend(id: c.id, name: c.name, key: c.key, kid: kid, color: FriendColors.forId(c.id),
                       added: Date().timeIntervalSince1970 * 1000, via: m.id, unread: 0)
            list.append(f)
            removed[c.id] = nil
        }
        keys[kid] = SymmetricKey(data: raw)
        save()
        // tell them who we are (encrypted with the key from their invite)
        await send(f, ["type": "hello", "from": f.via ?? m.id, "name": m.name ?? "Friend"], store: false)
        if myPhoto != nil { await send(f, profileBody(), store: false) }
        return f
    }

    func remove(_ id: String) {
        removed[id] = Date().timeIntervalSince1970 * 1000
        list.removeAll { $0.id == id }
        chats[id] = nil
        pubs[id] = nil
        persistChats()
        persistPubs()
        save()
    }

    func setNickname(_ id: String, _ nick: String) {
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        let n = nick.trimmingCharacters(in: .whitespaces)
        list[i].nick = n.isEmpty ? nil : String(n.prefix(40))
        save()
    }

    func markRead(_ id: String) {
        guard let i = list.firstIndex(where: { $0.id == id }), (list[i].unread ?? 0) > 0 else { return }
        list[i].unread = 0
        Notifier.shared.setBadge(unread)
        persist()
    }

    // MARK: - sending

    private func seal(_ obj: JSONDict, kid: String) -> String? {
        guard let key = keys[kid], let plain = JSONTools.data(obj) else { return nil }
        let iv = Codec.randomBytes(12)
        guard let nonce = try? AES.GCM.Nonce(data: iv), let box = try? AES.GCM.seal(plain, using: key, nonce: nonce) else { return nil }
        let env: JSONDict = ["v": 1, "k": kid, "iv": Codec.b64u(iv), "c": Codec.b64u(box.ciphertext + box.tag)]
        return JSONTools.data(env).flatMap { String(data: $0, encoding: .utf8) }
    }

    private func open(_ env: JSONDict) -> (JSONDict, String)? {
        guard let kid = env.string("k"), let key = keys[kid], let iv = env.string("iv").flatMap(Codec.unb64u),
              let c = env.string("c").flatMap(Codec.unb64u), c.count > 16,
              let nonce = try? AES.GCM.Nonce(data: iv),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: c.prefix(c.count - 16), tag: c.suffix(16)),
              let plain = try? AES.GCM.open(box, using: key), let msg = JSONTools.parse(plain) else { return nil }
        return (msg, kid)
    }

    private func post(_ topic: String, _ body: String, cache: Bool) async -> Bool {
        await postStatus(topic, body, cache: cache) == nil
    }

    /// nil when it went through, else why not (in words)
    private func postStatus(_ topic: String, _ body: String, cache: Bool) async -> String? {
        guard let url = URL(string: "\(relay)/\(topic)") else { return "the relay address in Settings › Friends isn't valid" }
        var r = URLRequest(url: url, timeoutInterval: 15)
        r.httpMethod = "POST"
        r.httpBody = Data(body.utf8)
        if cache { r.setValue("yes", forHTTPHeaderField: "X-Cache") }
        let res: (Data, URLResponse)
        do { res = try await URLSession.shared.data(for: r) } catch {
            let e = error as NSError
            if e.code == NSURLErrorNotConnectedToInternet { return "no internet connection" }
            if e.code == NSURLErrorTimedOut { return "the relay didn't answer in time" }
            return "couldn't reach the relay (\(e.localizedDescription))"
        }
        let code = (res.1 as? HTTPURLResponse)?.statusCode ?? 0
        if code < 300 { lastRelayStatus = nil; return nil }
        lastRelayStatus = code
        switch code {
        case 429: return "the free relay's limit for your network is used up for now (too many messages today). Try again later, or turn off “Show friends what I'm playing”"
        case 413: return "the message was too big for the relay"
        default: return "the relay said \(code)"
        }
    }

    /// the last error code from the relay (429 = sending too much)
    private(set) var lastRelayStatus: Int?

    /// Wakes the friend's phone through the ntfy app (if they use it) with who it's from, never what it says:
    /// the message itself stays encrypted. Tapping it opens the chat in Player.
    private func ring(_ f: Friend, type: String, from: String) {
        guard let url = URL(string: "\(relay)/\(Self.bellTopic(f.id))") else { return }
        let who = String((me?.name ?? "A friend").prefix(40))
        let what: String
        switch type {
        case "song": what = "sent you a song"
        case "hello": what = "added you as a friend"
        case "playlist": what = "sent you a playlist"
        default: what = "sent you a message"
        }
        var r = URLRequest(url: url, timeoutInterval: 15)
        r.httpMethod = "POST"
        r.httpBody = Data("\(who) \(what)".utf8)
        r.setValue("Player", forHTTPHeaderField: "Title")
        r.setValue(type == "song" || type == "playlist" ? "notes" : "speech_balloon", forHTTPHeaderField: "Tags")
        r.setValue("dsoghplayer://chat/\(from)", forHTTPHeaderField: "Click")
        Task { _ = try? await URLSession.shared.data(for: r) }
    }

    @discardableResult
    func send(_ f: Friend, _ body: JSONDict, store: Bool = true) async -> ChatMessage? {
        guard let m = me else { return nil }
        var msg: JSONDict = ["mid": Codec.b64u(Codec.randomBytes(9)), "at": Date().timeIntervalSince1970 * 1000, "from": f.via ?? m.id]
        for (k, v) in body { msg[k] = v }
        var stored = JSONTools.decode(ChatMessage.self, msg)
        if store, var s = stored {
            s.state = "sending"
            stored = s
            add(s, to: f.id)
        }
        let type = msg.string("type") ?? ""
        let topic = ["np", "profile", "pub", "unpub", "post", "unpost"].contains(type) ? Self.npTopic(f.id) : Self.topic(f.id)
        let ok: Bool
        var env = seal(msg, kid: f.kid)
        // the relay takes up to 4 KB per message: a picture that doesn't fit stays home
        if let e = env, e.utf8.count > 4000, msg["photo"] != nil {
            msg["photo"] = nil
            env = seal(msg, kid: f.kid)
        }
        // a post's tiny preview picture goes first, then its words are shortened
        if let e = env, e.utf8.count > 4000, var p = msg["post"] as? JSONDict {
            p["thumb"] = nil
            msg["post"] = p
            env = seal(msg, kid: f.kid)
            if let e2 = env, e2.utf8.count > 4000, let t = p["text"] as? String {
                p["text"] = String(t.prefix(140))
                msg["post"] = p
                msg["text"] = "📸 New post (open it in the Player app)"
                env = seal(msg, kid: f.kid)
            }
        }
        if let env { ok = await post(topic, env, cache: true) } else { ok = false }
        if ok, ["text", "song", "hello", "playlist"].contains(type) { ring(f, type: type, from: msg.string("from") ?? m.id) }
        if store, var s = stored {
            s.state = ok ? "sent" : "failed"
            replace(s, in: f.id)
            if ok {
                var copy = msg
                copy["state"] = nil
                selfSend(["type": "sent", "to": f.id, "m": copy]) // shows in this chat on your other devices
            }
            return s
        }
        return stored
    }

    func sendText(_ f: Friend, _ text: String) {
        Task { await send(f, ["type": "text", "text": String(text.prefix(2000))]) }
    }

    func sendSong(_ f: Friend, _ t: Track, at: Double = 0, note: String = "") {
        let song: JSONDict = ["title": t.title, "artist": t.artist, "album": t.album, "year": t.year,
                              "duration": Int(t.duration.rounded()), "at": max(0, Int(at.rounded()))]
        Task { await send(f, ["type": "song", "note": String(note.prefix(500)), "song": song]) }
    }

    func retry(_ fid: String, _ mid: String) {
        guard let f = list.first(where: { $0.id == fid }), var h = chats[fid], let i = h.firstIndex(where: { $0.mid == mid }) else { return }
        let m = h.remove(at: i)
        chats[fid] = h
        var body: JSONDict = ["type": m.type]
        if let t = m.text { body["text"] = t }
        if let n = m.note { body["note"] = n }
        if let s = m.song, let d = JSONTools.dict(s) { body["song"] = d }
        if let pl = m.pl, let d = JSONTools.dict(pl) { body["pl"] = d }
        Task { await send(f, body) }
    }

    /// "listening to" for your friends (only if it's switched on)
    func shareNowPlaying(_ t: Track) {
        guard me != nil, Settings.shared.shareNowPlaying, !list.isEmpty else { return }
        if let s = npSent, s.id == t.id, Date().timeIntervalSince(s.at) < 600 { return }
        // the free relay allows a few hundred messages a day: after it says no, rest for a while
        if lastRelayStatus == 429, let s = npSent, Date().timeIntervalSince(s.at) < 1800 { return }
        npSent = (t.id, Date())
        for f in list { Task { await send(f, ["type": "np", "title": t.title, "artist": t.artist], store: false) } }
    }

    /// to your own other devices (website, other phones), encrypted with a key only your account has
    func selfSend(_ body: JSONDict) {
        guard let m = me, let sk = m.selfKey, let raw = Codec.unb64u(sk) else { return }
        let kid = Self.keyId(raw)
        if keys[kid] == nil { keys[kid] = SymmetricKey(data: raw) }
        var msg = body
        msg["dev"] = Device.id
        msg["at"] = Date().timeIntervalSince1970 * 1000
        guard let env = seal(msg, kid: kid) else { return }
        let topic = Self.selfTopic(m.id)
        Task { _ = await post(topic, env, cache: false) }
    }

    // MARK: - chats

    private func add(_ m: ChatMessage, to id: String) {
        var h = chats[id] ?? []
        guard !h.contains(where: { $0.mid == m.mid }) else { return }
        h.append(m)
        h.sort { $0.at < $1.at }
        if h.count > 800 { h.removeFirst(h.count - 800) }
        chats[id] = h
        persistChats()
    }

    private func replace(_ m: ChatMessage, in id: String) {
        guard var h = chats[id], let i = h.firstIndex(where: { $0.mid == m.mid }) else { return }
        h[i] = m
        chats[id] = h
        persistChats()
    }

    /// find a song someone sent in your library
    func match(_ s: SharedSong, in library: LibraryStore) -> Track? {
        func norm(_ x: String?) -> String {
            (x ?? "").lowercased()
                .replacingOccurrences(of: "\\(.*?\\)|\\[.*?\\]", with: "", options: .regularExpression)
                .replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        }
        let nt = norm(s.title), na = norm(s.artist)
        var best: Track?, bestScore = 0
        for t in library.tracks where norm(t.title) == nt {
            var sc = 1
            let ta = norm(t.artist)
            if ta == na { sc += 3 } else if ta.contains(na) || na.contains(ta) { sc += 2 }
            if let al = s.album, norm(t.album) == norm(al) { sc += 1 }
            if let d = s.duration, abs(t.duration - d) < 3 { sc += 1 }
            if sc > bestScore { bestScore = sc; best = t }
        }
        return bestScore >= 3 ? best : nil
    }

    // MARK: - receiving

    private func restartPolling() {
        pollTask?.cancel()
        guard me != nil else { return }
        startStream()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                // a check now and then in case the live connection is down (it reconnects by itself)
                let bg = UIApplication.shared.applicationState == .background
                if !self.live, !bg || AppModel.shared.player.isPlaying { await self.poll() }
                let wait: UInt64 = self.live ? 60 : bg ? 30 : self.viewing != nil ? 3 : 10
                try? await Task.sleep(nanoseconds: wait * 1_000_000_000)
            }
        }
    }

    /// (Re)open the live connection. `force` after coming back from the background, when it may have died quietly.
    func startStream(force: Bool = false) {
        guard me != nil else { return }
        let topics = inbox
        guard !topics.isEmpty else { return }
        if !force, streamTask != nil, streamFor == topics { return }
        streamTask?.cancel()
        streamFor = topics
        streamTask = Task { [weak self] in
            var backoff: UInt64 = 1
            while !Task.isCancelled {
                guard let self else { return }
                let held = await self.listen(topics)
                guard !Task.isCancelled else { return }
                backoff = held ? 1 : min(30, backoff * 2)
                try? await Task.sleep(nanoseconds: backoff * 1_000_000_000)
            }
        }
    }

    /// one live connection to the relay; true if it stayed up for a while
    private func listen(_ topics: String) async -> Bool {
        guard let m = me else { return false }
        let since = (m.last.flatMap { $0 == "all" ? nil : $0 }) ?? "12h"
        var c = URLComponents(string: "\(relay)/\(topics)/json")
        c?.queryItems = [URLQueryItem(name: "since", value: since)]
        guard let url = c?.url else { return false }
        // the relay sends a keep-alive every 45 s or so; quiet for longer means the line is dead
        let r = URLRequest(url: url, timeoutInterval: 100)
        let began = Date()
        do {
            let (bytes, res) = try await URLSession.shared.bytes(for: r)
            guard (res as? HTTPURLResponse)?.statusCode == 200 else { return false }
            live = true
            for try await line in bytes.lines {
                if Task.isCancelled { break }
                guard let evt = JSONTools.parse(Data(line.utf8)) else { continue }
                await handle(evt)
            }
        } catch {}
        live = false
        return Date().timeIntervalSince(began) > 20
    }

    func poll() async {
        guard let m = me, !inbox.isEmpty else { return }
        let since = (m.last.flatMap { $0 == "all" ? nil : $0 }) ?? "12h"
        var c = URLComponents(string: "\(relay)/\(inbox)/json")
        c?.queryItems = [URLQueryItem(name: "poll", value: "1"), URLQueryItem(name: "since", value: since)]
        guard let url = c?.url, let res = try? await URLSession.shared.data(from: url),
              ((res.1 as? HTTPURLResponse)?.statusCode ?? 0) == 200,
              let text = String(data: res.0, encoding: .utf8) else { return }
        for line in text.split(separator: "\n") {
            guard let evt = JSONTools.parse(Data(line.utf8)) else { continue }
            await handle(evt)
        }
    }

    private func handle(_ evt: JSONDict) async {
        guard evt.string("event") == "message", let body = evt.string("message") else { return }
        if let id = evt.string("id"), var m = me {
            m.last = id
            me = m
            persist()
        }
        guard let env = JSONTools.parse(Data(body.utf8)), let opened = open(env) else { return }
        let msg = opened.0, kid = opened.1
        if selfKids.contains(kid) { handleSelf(msg); return }
        let from = msg.string("from") ?? ""
        let type = msg.string("type") ?? ""
        if type == "hello" {
            // someone accepted one of my invites
            let name = String((msg.string("name") ?? "Friend").prefix(40))
            if let i = list.firstIndex(where: { $0.id == from }) {
                list[i].name = name
                save()
            } else if let inv = pending.first(where: { $0.kid == kid }), !from.isEmpty {
                let nf = Friend(id: from, name: name, key: inv.key, kid: inv.kid, color: FriendColors.forId(from),
                                added: Date().timeIntervalSince1970 * 1000, via: inv.via ?? me?.id, unread: 0)
                list.append(nf)
                removed[from] = nil
                save()
                Notifier.shared.friendAdded(name, id: from)
                if myPhoto != nil || me?.bio != nil || me?.song != nil { let body = profileBody(); Task { await send(nf, body, store: false) } }
                for p in myPosts.prefix(3) { sendPost(p, to: nf) }
                for w in publicLists?() ?? [] { publish(w, to: nf) }
            }
            return
        }
        guard let i = list.firstIndex(where: { $0.id == from }), list[i].kid == kid else { return }
        switch type {
        case "np":
            let title = msg.string("title") ?? "", artist = msg.string("artist") ?? ""
            if list[i].np?.title != title { Notifier.shared.nowPlaying(list[i], title: title, artist: artist) }
            list[i].np = NowPlayingStatus(title: title, artist: artist)
            list[i].npAt = msg.double("at")
            persist()
        case "profile":
            list[i].name = String((msg.string("name") ?? list[i].name).prefix(40))
            if let ph = msg["photo"] as? String {
                // "" = they removed their picture
                if ph.isEmpty { list[i].photo = nil } else if ph.count < 6000, Data(base64Encoded: ph) != nil { list[i].photo = ph }
            }
            if let b = msg["bio"] as? String { list[i].bio = b.isEmpty ? nil : String(b.prefix(160)) }
            if msg["psong"] != nil || msg["bio"] != nil { list[i].song = JSONTools.decode(SharedSong.self, msg["psong"]) }
            save()
        case "post":
            guard let p = JSONTools.decode(ProfilePost.self, msg["post"]) else { return }
            var l = posts[from] ?? []
            if let k = l.firstIndex(where: { $0.id == p.id }) {
                l[k] = p
            } else {
                l.append(p)
                if Date().timeIntervalSince1970 * 1000 - p.at < 86400 * 1000 { Notifier.shared.newPost(list[i], p) }
            }
            l.sort { $0.at > $1.at }
            posts[from] = Array(l.prefix(40))
            for old in l.dropFirst(40) { PostPhotos.delete(old.id) }
            persistPosts()
            // keep the photo now: the relay only holds it a few hours
            if p.pu != nil { Task { _ = await postPhoto(p) } }
        case "unpost":
            guard let id = msg.string("i") else { return }
            posts[from]?.removeAll { $0.id == id }
            PostPhotos.delete(id)
            persistPosts()
        case "pub":
            guard var w = JSONTools.decode(PlaylistWire.self, msg["pl"]) else { return }
            w.o = nil
            var l = pubs[from] ?? []
            if let k = l.firstIndex(where: { $0.i == w.i }) {
                guard (w.at ?? 0) >= (l[k].at ?? 0) else { return }
                l[k] = w
            } else {
                l.append(w)
            }
            pubs[from] = Array(l.suffix(30))
            persistPubs()
        case "unpub":
            guard let id = msg.string("i") else { return }
            pubs[from]?.removeAll { $0.i == id }
            persistPubs()
        default:
            var clean = msg
            clean["state"] = nil
            guard let cm = JSONTools.decode(ChatMessage.self, clean) else { return }
            let had = chats[from]?.contains { $0.mid == cm.mid } ?? false
            add(cm, to: from)
            if !had, viewing != from || UIApplication.shared.applicationState != .active {
                if viewing != from { list[i].unread = (list[i].unread ?? 0) + 1 }
                persist()
                Notifier.shared.message(from: list[i], cm, viewing: viewing == from)
                Notifier.shared.setBadge(unread)
            }
        }
    }

    private func handleSelf(_ msg: JSONDict) {
        guard msg.string("dev") != Device.id else { return }
        switch msg.string("type") {
        case "sent":
            if let to = msg.string("to"), var m = msg.dict("m") {
                m["state"] = nil
                if let cm = JSONTools.decode(ChatMessage.self, m) { add(cm, to: to) }
            }
        case "friends":
            fromSelf = true
            importData(["list": msg["list"] ?? [Any](), "pending": msg["pending"] ?? [Any](), "removed": msg["removed"] ?? JSONDict()])
            fromSelf = false
            sig = friendsSig()
        case "cloud":
            onCloudPing?()
        default:
            break
        }
    }

    // MARK: - your other devices (cloud)

    /// your friends identity, friends, nicknames and recent chats, as the website stores them
    func exportData() -> JSONDict? {
        guard me != nil || !list.isEmpty else { return nil }
        var out: JSONDict = ["list": sharedList(), "pending": pendingJSON(), "removed": removed]
        if let m = me, let d = JSONTools.dict(m) { out["me"] = d } else { out["me"] = NSNull() }
        var c: JSONDict = [:]
        for f in list {
            guard let h = chats[f.id], !h.isEmpty else { continue }
            c[f.id] = h.suffix(200).compactMap { m -> JSONDict? in
                var x = m
                if x.state != "failed" { x.state = nil }
                return JSONTools.dict(x)
            }
        }
        out["chats"] = c
        return out
    }

    /// merge another device's copy: the same account on two devices ends up as one "you", nobody loses a
    /// friend or a message
    func importData(_ d: JSONDict) {
        var changed = false
        let theirMe = JSONTools.decode(FriendMe.self, d["me"])
        if let t = theirMe, let sk = t.selfKey, var m = me, sk != m.selfKey, !(m.altSelf ?? []).contains(sk) {
            m.altSelf = (m.altSelf ?? []) + [sk] + (t.altSelf ?? [])
            me = m
            changed = true
        }
        if let t = theirMe {
            if me == nil {
                var n = t
                if n.last == nil { n.last = "12h" }
                me = n
                changed = true
            } else if var m = me, !ids.contains(t.id) {
                let all = Array(NSOrderedSet(array: ids + [t.id] + (t.alts ?? []))) as? [String] ?? []
                let primary = list.isEmpty ? t.id : m.id
                for i in list.indices where list[i].via == nil { list[i].via = m.id }
                m.id = primary
                m.alts = all.filter { $0 != primary }
                if m.name == nil { m.name = t.name }
                me = m
                changed = true
            } else if var m = me {
                let all = Array(Set(ids + (t.alts ?? []))).filter { $0 != m.id }
                if all.count != (m.alts ?? []).count {
                    m.alts = all
                    me = m
                    changed = true
                }
            }
        }
        // removed on another device → removed here (unless re-added there later)
        for (id, v) in d.dict("removed") ?? [:] {
            let at = (v as? Double) ?? (v as? NSNumber)?.doubleValue ?? 0
            if (removed[id] ?? 0) < at { removed[id] = at; changed = true }
            if let k = list.firstIndex(where: { $0.id == id && ($0.added ?? 0) <= at }) { list.remove(at: k); changed = true }
        }
        for raw in d.dicts("list") {
            guard var f = JSONTools.decode(Friend.self, raw) else { continue }
            if let r = removed[f.id], r >= (f.added ?? 0) { continue }
            if f.via == nil { f.via = theirMe?.id }
            if let i = list.firstIndex(where: { $0.id == f.id }) {
                if raw["nick"] != nil, f.nick != list[i].nick { list[i].nick = f.nick; changed = true }
                if list[i].via == nil, f.via != nil { list[i].via = f.via; changed = true }
            } else {
                f.unread = 0
                list.append(f)
                changed = true
            }
        }
        for raw in d.dicts("pending") {
            guard var p = JSONTools.decode(PendingInvite.self, raw) else { continue }
            if pending.contains(where: { $0.kid == p.kid }) || list.contains(where: { $0.kid == p.kid }) { continue }
            if p.via == nil { p.via = theirMe?.id }
            pending.append(p)
            changed = true
        }
        var chatChanged = false
        for (id, v) in d.dict("chats") ?? [:] {
            for raw in (v as? [Any] ?? []).compactMap({ $0 as? JSONDict }) {
                guard let m = JSONTools.decode(ChatMessage.self, raw), !(chats[id]?.contains { $0.mid == m.mid } ?? false) else { continue }
                add(m, to: id)
                chatChanged = true
            }
        }
        if changed || chatChanged {
            rebuildKeys()
            persist()
            if changed, !fromSelf { onChange?() }
            restartPolling()
        }
    }
}
