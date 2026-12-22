import SwiftUI
import UIKit

/// This phone, as the website's cloud data knows it
enum Device {
    static var id: String {
        if let v = UserDefaults.standard.string(forKey: "playerDeviceId") { return v }
        let v = Codec.randomBase36(8)
        UserDefaults.standard.set(v, forKey: "playerDeviceId")
        return v
    }
    static var name: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad app" : "iPhone app" }
}

/// The "Player sync" playlist on the Plex server: every profile's likes, playlists and friends, stored in
/// its description exactly like the website does (PLAYERSYNC1: + base64 gzip JSON).
enum CloudStore {
    static let title = "Player sync"
    static let magic = "PLAYERSYNC1:"

    static func find(_ ep: PlexEndpoint) async throws -> JSON? {
        let mc = try await PlexAPI.container(ep, "/playlists", ["playlistType": "audio"])
        return mc.arr("Metadata").first { $0.str("title") == title }
    }

    /// the whole box ({v:2, at, profiles:{cid: entry}}), or nil when nothing's saved yet
    static func read(_ ep: PlexEndpoint) async throws -> JSONDict? {
        guard let pl = try await find(ep), let key = pl.str("ratingKey") else { return nil }
        var summary = pl.str("summary")
        if summary == nil {
            let mc = try await PlexAPI.container(ep, "/playlists/\(key)")
            summary = mc.arr("Metadata").first?.str("summary")
        }
        guard let sum = summary, let r = sum.range(of: magic) else { return nil }
        let b64 = sum[r.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard let gz = Data(base64Encoded: b64), let raw = Codec.gunzip(gz), let d = JSONTools.parse(raw) else { return nil }
        return box(d)
    }

    /// older saves held a single account: wrap them so they become one entry among many
    static func box(_ d: JSONDict) -> JSONDict {
        if d["profiles"] is JSONDict { return d }
        let cid = d.string("cid") ?? "legacy"
        var e = d
        e["cid"] = cid
        return ["v": 2, "at": d.double("at") ?? 0, "profiles": [cid: e]]
    }

    static func write(_ ep: PlexEndpoint, box: JSONDict, serverId: String, anyKey: String?) async throws {
        var key = try await find(ep)?.str("ratingKey")
        if key == nil {
            guard let anyKey else { throw PlexError.bad }
            let uri = "server://\(serverId)/com.plexapp.plugins.library/library/metadata/\(anyKey)"
            let u = PlexAPI.url(ep, "/playlists", ["type": "audio", "title": title, "smart": "0", "uri": uri])
            let j = try await PlexAPI.json(PlexAPI.request(u, token: ep.token, method: "POST", timeout: 20)) as? JSON
            key = (j?["MediaContainer"] as? JSON)?.arr("Metadata").first?.str("ratingKey")
            guard key != nil else { throw PlexError.bad }
        }
        let profiles = box.dict("profiles") ?? [:]
        // if the server refuses a long description, each profile keeps its essentials first
        func each(_ f: (JSONDict) -> JSONDict) -> JSONDict {
            var b = box
            b["profiles"] = profiles.mapValues { ($0 as? JSONDict).map(f) ?? [:] }
            return b
        }
        func liteFriends(_ f: Any?) -> Any? {
            guard var fr = f as? JSONDict else { return f }
            if let chats = fr.dict("chats") { fr["chats"] = chats.mapValues { (($0 as? [Any]) ?? []).suffix(30).map { $0 } } }
            return fr
        }
        // listening stats keep their newest months first
        func recent(_ by: Any?, _ months: Int) -> Any? {
            guard let by = by as? JSONDict else { return by }
            return by.mapValues { v -> Any in
                guard var d = v as? JSONDict, let pl = d.dict("plays") else { return v }
                let keep = pl.keys.sorted().suffix(months)
                d["plays"] = pl.filter { keep.contains($0.key) }
                return d
            }
        }
        let tries: [JSONDict] = [
            box,
            each { var d = $0; d["friends"] = liteFriends(d["friends"]); d["statsBy"] = recent(d["statsBy"], 6); d["trimmed"] = true; return d },
            each { var d = $0; d["friends"] = liteFriends(d["friends"]); d["statsBy"] = recent(d["statsBy"], 2); d["trimmed"] = true; return d },
            each { var d = $0; d["friends"] = liteFriends(d["friends"]); d["statsBy"] = nil; d["trimmed"] = true; return d },
            each { var d = $0; d["friends"] = liteFriends(d["friends"]); d["statsBy"] = nil; d["bpm"] = [:] as JSONDict; d["plDeleted"] = [:] as JSONDict; d["trimmed"] = true; return d },
        ]
        let n = profiles.count
        var last: Error = PlexError.bad
        for t in tries {
            guard let json = JSONTools.data(t), let gz = Codec.gzip(json) else { continue }
            let text = "Saved by Player — \(n) account\(n > 1 ? "s" : "") kept on all your devices. Please don’t delete.\n\n" + magic + gz.base64EncodedString()
            let u = PlexAPI.url(ep, "/playlists/\(key!)", ["summary": text])
            do {
                _ = try await PlexAPI.data(PlexAPI.request(u, token: ep.token, method: "PUT", timeout: 30))
                return
            } catch { last = error }
        }
        throw last
    }
}

/// A profile someone made on another device (the website, or another phone)
struct RemoteProfile: Identifiable, Hashable {
    let cid: String
    let name: String
    let color: Int
    let pin: String
    let at: Double
    let device: String
    var photo: String?
    var id: String { cid }
    var gradient: [Color] { ProfileColors.gradient(color) }
    var initial: String { String(name.prefix(1)).uppercased() }
}

/// Everyone who listens on this Plex account. Each person has their own likes, playlists and friends.
@MainActor
final class ProfileStore: ObservableObject {
    @Published private(set) var profiles: [LocalProfile] = []
    @Published private(set) var activeId: String?
    @Published private(set) var remote: [RemoteProfile] = []
    @Published private(set) var cloudText: String?
    @Published private(set) var cloudError: String?
    @Published private(set) var cloudBusy = false
    /// looking on the Plex server for profiles saved by another install / the website
    @Published private(set) var lookingRemote = false
    @Published private(set) var remoteError: String?
    /// the list from the server has been read at least once since the app opened
    @Published private(set) var remoteChecked = false
    @Published private(set) var lastSaved: Date?
    /// public playlists of the other people on this Plex server
    @Published private(set) var publicHere: [PlaylistWire] = []
    private var pubTask: Task<Void, Never>?

    let friends = FriendsService()
    private let fileURL = FileManager.appSupport.appendingPathComponent("profiles.json")
    private var pushTask: Task<Void, Never>?
    private var dirty = false
    private var lastPull: Date = .distantPast

    var active: LocalProfile? { profiles.first { $0.id == activeId } }
    private var library: LibraryStore { AppModel.shared.library }
    private var ep: PlexEndpoint? { AppModel.shared.endpoint }

    init() {
        if let d = try? Data(contentsOf: fileURL), let p = try? JSONDecoder().decode([LocalProfile].self, from: d) {
            profiles = p
        }
        let last = UserDefaults.standard.string(forKey: "activeProfile")
        // a profile with a PIN asks for it again after the app restarts; one without opens by itself
        if let p = profiles.first(where: { $0.id == last }), !p.hasPin { activeId = p.id }
        friends.onChange = { [weak self] in self?.schedulePush() }
        friends.onCloudPing = { [weak self] in Task { await self?.pull(force: true) } }
        friends.publicLists = { [weak self] in self?.myPublicWires() ?? [] }
    }

    // MARK: - public playlists

    private func myPublicWires() -> [PlaylistWire] {
        library.user.playlists.filter { $0.isPublic == true }.map { library.wire($0, owner: active?.name, limit: 2000) }
    }

    /// after any change: friends get public playlists that are new or changed, and hear about ones made private
    private func publicChanged() {
        pubTask?.cancel()
        pubTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            self?.sendPublic()
        }
    }

    private func sendPublic() {
        guard let pid = activeId, friends.ready else { return }
        let key = "publishedPlaylists-\(pid)"
        var sent = (UserDefaults.standard.dictionary(forKey: key) as? [String: Double]) ?? [:]
        let lists = library.user.playlists.filter { $0.isPublic == true }
        for p in lists where sent[p.id] != p.updated {
            friends.publish(library.wire(p, owner: active?.name, limit: 2000))
            sent[p.id] = p.updated
        }
        let live = Set(lists.map(\.id))
        for id in sent.keys where !live.contains(id) {
            friends.unpublish(id)
            sent[id] = nil
        }
        UserDefaults.standard.set(sent, forKey: key)
    }

    private func save() {
        if let d = try? JSONEncoder().encode(profiles) { try? d.write(to: fileURL, options: .atomic) }
    }

    /// called once the library is loaded: open the profile chosen last time
    func start() {
        library.onUserChange = { [weak self] in
            self?.schedulePush()
            self?.publicChanged()
        }
        if let p = active { open(p) }
    }

    // MARK: - choosing

    func open(_ p: LocalProfile) {
        if activeId != p.id { pushNow() }
        activeId = p.id
        UserDefaults.standard.set(p.id, forKey: "activeProfile")
        // the first profile on this phone takes over what was used before profiles existed
        if !FileManager.default.fileExists(atPath: FileManager.appSupport.appendingPathComponent("profile-\(p.id).json").path),
           FileManager.default.fileExists(atPath: FileManager.appSupport.appendingPathComponent("profile-default.json").path),
           profiles.count == 1 {
            try? FileManager.default.copyItem(at: FileManager.appSupport.appendingPathComponent("profile-default.json"),
                                              to: FileManager.appSupport.appendingPathComponent("profile-\(p.id).json"))
        }
        library.loadUser(p.id)
        library.seedLikesFromPlex()
        friends.load(profileId: p.id)
        friends.setPhoto(p.photo, announce: false)
        friends.refreshProfileIfStale()
        AppModel.shared.player.voice.listenerName = p.name.split(separator: " ").first.map(String.init)
        Task { await sync() }
    }

    /// back to "Who's listening?"
    func switchProfile() {
        pushNow()
        activeId = nil
        friends.unload()
        Task { await refreshRemote() }
    }

    func checkPin(_ p: LocalProfile, _ pin: String) -> Bool {
        p.pin == Codec.sha256Hex("player-pin:" + pin)
    }

    func checkPin(_ r: RemoteProfile, _ pin: String) -> Bool {
        r.pin == Codec.sha256Hex("player-pin:" + pin)
    }

    @discardableResult
    func create(name: String, color: Int, pin: String?) -> LocalProfile {
        let p = LocalProfile(id: UUID().uuidString, cid: "p" + Codec.randomBase36(8), name: String(name.prefix(40)),
                             color: color, pin: pin.flatMap { $0.isEmpty ? nil : Codec.sha256Hex("player-pin:" + $0) } ?? "",
                             created: Date().timeIntervalSince1970)
        profiles.append(p)
        save()
        open(p)
        dirty = true
        return p
    }

    /// open a profile made on another device: everything it saved comes along
    func adopt(_ r: RemoteProfile) {
        if let p = profiles.first(where: { $0.cid == r.cid }) { open(p); return }
        let p = LocalProfile(id: UUID().uuidString, cid: r.cid, name: r.name, color: r.color, pin: r.pin,
                             created: Date().timeIntervalSince1970, photo: r.photo)
        profiles.append(p)
        save()
        remote.removeAll { $0.cid == r.cid }
        open(p)
    }

    func update(_ id: String, name: String? = nil, color: Int? = nil, pin: String?? = nil) {
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return }
        if let name { profiles[i].name = String(name.prefix(40)) }
        if let color { profiles[i].color = color }
        if let pin { profiles[i].pin = pin.flatMap { $0.isEmpty ? nil : Codec.sha256Hex("player-pin:" + $0) } ?? "" }
        save()
        if id == activeId {
            AppModel.shared.player.voice.listenerName = profiles[i].name.split(separator: " ").first.map(String.init)
            if name != nil { friends.renameMe(profiles[i].name) }
            schedulePush()
        }
    }

    /// a new profile picture (nil removes it): shown here, sent to friends, saved for your other devices
    func setPhoto(_ id: String, _ img: UIImage?) {
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[i].photo = ProfilePhotos.save(img, cid: profiles[i].cid)
        save()
        if id == activeId {
            friends.setPhoto(profiles[i].photo)
            schedulePush(after: 3)
        }
    }

    /// remove from this phone (and, if asked, from every device)
    func remove(_ p: LocalProfile, everywhere: Bool) async {
        if p.id == activeId { activeId = nil; friends.unload() }
        profiles.removeAll { $0.id == p.id }
        save()
        library.deleteUser(p.id)
        friends.deleteFiles(profileId: p.id)
        guard everywhere, let ep, var box = try? await CloudStore.read(ep) else { await refreshRemote(); return }
        var pr = box.dict("profiles") ?? [:]
        pr[p.cid] = nil
        box["profiles"] = pr
        try? await CloudStore.write(ep, box: box, serverId: library.serverId, anyKey: library.tracks.first?.id)
        await refreshRemote()
    }

    // MARK: - cloud

    /// profiles in the cloud that aren't on this phone yet
    func refreshRemote() async {
        guard Settings.shared.cloudSync, let ep, !lookingRemote else { return }
        lookingRemote = true
        defer { lookingRemote = false }
        // a fresh install can still be finding the server's address: try a few times
        for attempt in 0..<4 {
            do {
                let box = try await CloudStore.read(ep) ?? ["v": 2, "profiles": JSONDict()]
                listRemote(box)
                remoteError = nil
                remoteChecked = true
                return
            } catch {
                remoteError = "Couldn't reach your Plex server to look for saved profiles."
                if attempt < 3 { try? await Task.sleep(nanoseconds: UInt64(2 + attempt * 3) * 1_000_000_000) }
            }
        }
    }

    private func listRemote(_ box: JSONDict) {
        let mine = Set(profiles.map(\.cid))
        let me = active?.cid
        publicHere = (box.dict("profiles") ?? [:]).values.flatMap { v -> [PlaylistWire] in
            guard let d = v as? JSONDict, let cid = d.string("cid"), cid != me else { return [] }
            let owner = d.dict("profile")?.string("name")
            return d.dicts("playlists").compactMap { raw -> PlaylistWire? in
                guard (raw["public"] as? Bool) == true, let id = raw.string("id") else { return nil }
                let ids = raw.strings("trackIds")
                return PlaylistWire(i: id, n: raw.string("name") ?? "Playlist", o: owner?.isEmpty == false ? owner : "Listener",
                                    at: raw.double("updated"), c: raw.string("cover"), total: ids.count, z: nil, ids: ids)
            }
        }
        .sorted { ($0.at ?? 0) > ($1.at ?? 0) }
        remote = (box.dict("profiles") ?? [:]).values.compactMap { v -> RemoteProfile? in
            guard let d = v as? JSONDict, let cid = d.string("cid"), !mine.contains(cid) else { return nil }
            let pr = d.dict("profile") ?? [:]
            let name = pr.string("name") ?? ""
            let ph = pr.string("photo")
            return RemoteProfile(cid: cid, name: name.isEmpty ? "Listener" : name, color: Int(pr.double("color") ?? 1),
                                 pin: pr.string("pin") ?? "", at: d.double("at") ?? 0, device: d.string("device") ?? "",
                                 photo: ph?.isEmpty == false ? ph : nil)
        }
        .sorted { $0.at > $1.at }
    }

    func schedulePush(after seconds: Double = 15) {
        dirty = true
        pushTask?.cancel()
        pushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.sync()
        }
    }

    /// the app is going to the background, or the profile is changing: save what's waiting
    func pushNow() {
        guard dirty else { return }
        pushTask?.cancel()
        Task { await sync() }
    }

    /// called when the app comes back: pick up what other devices changed (not too often)
    func pull(force: Bool = false) async {
        guard force || Date().timeIntervalSince(lastPull) > 60 else { return }
        await sync()
    }

    /// read the cloud, merge this profile's entry in, then save this profile's entry back
    func sync() async {
        // no profile open yet (a new install): show the ones saved on the server to pick from
        if active == nil {
            await refreshRemote()
            return
        }
        guard Settings.shared.cloudSync, let ep, let p = active, !cloudBusy, !library.tracks.isEmpty, !library.serverId.isEmpty else { return }
        cloudBusy = true
        defer { cloudBusy = false }
        lastPull = Date()
        do {
            var box = try await CloudStore.read(ep) ?? ["v": 2, "at": 0, "profiles": JSONDict()]
            listRemote(box)
            var profilesBox = box.dict("profiles") ?? [:]
            let before = profilesBox[p.cid] as? JSONDict
            readStats(before?.dict("statsBy"))
            if let before {
                let fromOther = (before.string("did").map { $0 != Device.id }) ?? (before.string("device") != Device.name)
                if fromOther, (before.double("at") ?? 0) > library.user.pulledAt { apply(before, to: p) }
            }
            // new listens go up every few hours, even when nothing else changed
            let pushedSec = library.user.pushedAt / 1000
            let statsDue = (library.user.plays.last?.t ?? 0) > pushedSec && Date().timeIntervalSince1970 - pushedSec > 3 * 3600
            guard dirty || statsDue || before == nil || library.user.pushedAt == 0 else { cloudError = nil; return }
            let entry = snapshot(active ?? p, before: before)
            profilesBox[p.cid] = entry
            box["profiles"] = profilesBox
            box["v"] = 2
            box["at"] = entry["at"]
            try await CloudStore.write(ep, box: box, serverId: library.serverId, anyKey: library.tracks.first?.id)
            dirty = false
            let at = entry.double("at") ?? 0
            library.updateUser(sync: false) { u in
                u.pushedAt = at
                u.pulledAt = max(u.pulledAt, at)
            }
            lastSaved = Date()
            cloudError = nil
            friends.selfSend(["type": "cloud"])
        } catch {
            cloudError = "Couldn’t save to Plex (\(error.localizedDescription))"
        }
    }

    /// this profile's entry in the cloud: what we manage, on top of what the website keeps there
    /// (its settings, listening stats and so on stay as they were)
    private func snapshot(_ p: LocalProfile, before: JSONDict?) -> JSONDict {
        var e = before ?? [:]
        let u = library.user
        e["v"] = 1
        e["cid"] = p.cid
        e["at"] = Date().timeIntervalSince1970 * 1000
        e["device"] = Device.name
        e["did"] = Device.id
        var pr = (before?.dict("profile")) ?? [:]
        pr["name"] = p.name
        pr["color"] = p.color
        pr["pin"] = p.pin
        pr["photo"] = p.photo ?? ""     // "" = no picture (a missing field means "not known", e.g. saved by the website)
        e["profile"] = pr
        let old = Dictionary((before?.dicts("playlists") ?? []).compactMap { d in d.string("id").map { ($0, d) } }, uniquingKeysWith: { a, _ in a })
        e["playlists"] = u.playlists.map { pl -> JSONDict in
            var d = old[pl.id] ?? [:]
            d["id"] = pl.id
            d["name"] = pl.name
            d["trackIds"] = pl.trackIds
            d["created"] = pl.created
            d["updated"] = pl.updated
            if let desc = pl.desc { d["desc"] = desc }
            d["cover"] = pl.cover
            d["public"] = pl.isPublic == true ? true : nil
            return d
        }
        var dead = before?.dict("plDeleted") ?? [:]
        for (k, v) in u.plDeleted { dead[k] = max(v, dead.double(k) ?? 0) }
        e["plDeleted"] = dead
        e["likes"] = u.likes
        if let f = friends.exportData() { e["friends"] = f }
        if e["settings"] == nil { e["settings"] = JSONDict() }
        e["statsBy"] = statsBy(before?.dict("statsBy"))
        return e
    }

    // MARK: - listening stats (Replay)

    /// One entry per device, the same as the website keeps:
    /// {deviceId: {name, at, plays: {"2026-12": [[songId, startedAt, seconds], ...]}}}.
    /// This phone sends its last 12 months only, so the save on Plex stays small.
    private func statsBy(_ old: JSONDict?) -> JSONDict {
        var by = old ?? [:]
        let since = Date().timeIntervalSince1970 - 365 * 86400
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM"
        var ids: [String: String] = [:]
        var months: [String: [[Any]]] = [:]
        let mine = library.user.plays
        let listened = library.listenedSeconds(mine)
        for (i, p) in mine.enumerated() where p.t >= since {
            let w = ids[p.k] ?? Codec.webTrackId(server: library.serverId, key: p.k)
            ids[p.k] = w
            // the seconds really listened (not the song's length)
            let secs = Int(listened[i].rounded())
            months[f.string(from: Date(timeIntervalSince1970: p.t)), default: []].append([w, Int(p.t), secs])
        }
        by[Device.id] = ["name": Device.name, "at": Date().timeIntervalSince1970 * 1000, "plays": months] as JSONDict
        // only the 8 devices heard from most recently
        if by.count > 8 {
            let keep = by.sorted { (($0.value as? JSONDict)?.double("at") ?? 0) > (($1.value as? JSONDict)?.double("at") ?? 0) }.prefix(8)
            by = Dictionary(keep.map { ($0.key, $0.value) }, uniquingKeysWith: { a, _ in a })
        }
        return by
    }

    /// listens your other devices saved: shown in Replay and On repeat (kept in memory, not stored again here)
    private func readStats(_ by: JSONDict?) {
        var out: [Play] = []
        for (did, v) in by ?? [:] where did != Device.id {
            guard let months = (v as? JSONDict)?.dict("plays") else { continue }
            for (_, arr) in months {
                for e in (arr as? [Any]) ?? [] {
                    guard let row = e as? [Any], row.count >= 2, let w = row[0] as? String, let k = library.webIdToKey[w],
                          let t = (row[1] as? NSNumber)?.doubleValue else { continue }
                    let secs = row.count >= 3 ? (row[2] as? NSNumber)?.doubleValue : nil
                    out.append(Play(k: k, t: t, s: secs))
                }
            }
        }
        library.setCloudPlays(out)
    }

    /// merge another device's copy into this phone: nothing here is thrown away, newer wins per playlist
    private func apply(_ d: JSONDict, to p: LocalProfile) {
        if let pr = d.dict("profile"), let i = profiles.firstIndex(where: { $0.id == p.id }) {
            if let n = pr.string("name"), !n.isEmpty { profiles[i].name = n }
            if let c = pr.double("color") { profiles[i].color = Int(c) }
            if let pin = pr.string("pin") { profiles[i].pin = pin }
            if let ph = pr.string("photo") {
                let new = ph.isEmpty ? nil : ph
                if new != profiles[i].photo {
                    profiles[i].photo = new
                    ProfilePhotos.forgetSharp(cid: profiles[i].cid)
                    if profiles[i].id == activeId { friends.setPhoto(new) }
                }
            }
            save()
        }
        let at = d.double("at") ?? 0
        library.updateUser(sync: false) { u in
            var dead = u.plDeleted
            for (k, v) in d.dict("plDeleted") ?? [:] { if let t = (v as? Double) ?? (v as? NSNumber)?.doubleValue { dead[k] = max(t, dead[k] ?? 0) } }
            for raw in d.dicts("playlists") {
                guard let id = raw.string("id") else { continue }
                let updated = raw.double("updated") ?? 0
                if let t = dead[id], t >= updated { continue }
                var pl = UserPlaylist(id: id, name: raw.string("name") ?? "Playlist", trackIds: raw.strings("trackIds"),
                                      created: raw.double("created") ?? updated, updated: updated, desc: raw.string("desc"))
                pl.cover = raw.string("cover")
                pl.isPublic = (raw["public"] as? Bool) == true ? true : nil
                if let i = u.playlists.firstIndex(where: { $0.id == id }) {
                    if updated > u.playlists[i].updated {
                        if Set(u.playlists[i].trackIds) == Set(pl.trackIds) { pl.undoOrder = u.playlists[i].undoOrder }
                        u.playlists[i] = pl
                    }
                } else {
                    u.playlists.append(pl)
                }
            }
            u.playlists.removeAll { pl in dead[pl.id].map { pl.updated <= $0 } ?? false }
            u.plDeleted = dead
            for w in d.strings("likes") where !u.likes.contains(w) && u.unliked[w] == nil { u.likes.append(w) }
            u.pulledAt = at
        }
        if let f = d.dict("friends") { friends.importData(f) }
    }
}
