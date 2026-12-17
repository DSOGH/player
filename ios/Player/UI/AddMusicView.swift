import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// Adding songs to Plex from the phone. Plex has no upload button, so the songs are copied straight into
/// the server's music folder (opened through the Files app, e.g. Files › Connect to Server › smb://your-pc),
/// sorted into Artist / Album folders the way Plex likes, and then Plex is asked to look for new music.
@MainActor
final class MusicImporter: ObservableObject {
    static let shared = MusicImporter()

    @Published private(set) var folderName: String?
    @Published private(set) var working = false
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    @Published private(set) var current: String?
    @Published private(set) var added: [String] = []
    @Published var message: String?

    private let key = "plexFolderBookmark"
    private static let audio: Set<String> = ["mp3", "m4a", "aac", "flac", "alac", "wav", "aif", "aiff", "ogg", "opus", "wma"]

    init() {
        folderName = folder()?.lastPathComponent
    }

    /// the music folder you picked, if it can still be opened
    func folder() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale) else { return nil }
        if stale, url.startAccessingSecurityScopedResource() {
            defer { url.stopAccessingSecurityScopedResource() }
            if let fresh = try? url.bookmarkData() { UserDefaults.standard.set(fresh, forKey: key) }
        }
        return url
    }

    func setFolder(_ url: URL) {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? url.bookmarkData() else {
            message = "Couldn't keep access to that folder. Try picking it again."
            return
        }
        UserDefaults.standard.set(data, forKey: key)
        folderName = url.lastPathComponent
        message = nil
    }

    func forgetFolder() {
        UserDefaults.standard.removeObject(forKey: key)
        folderName = nil
    }

    /// copy these songs into the Plex folder, then have Plex scan
    func add(_ files: [URL]) {
        guard !working else { return }
        guard let dest = folder() else {
            message = "Pick your Plex music folder first."
            return
        }
        working = true
        done = 0
        total = files.count
        added = []
        message = nil
        Task {
            let destOK = dest.startAccessingSecurityScopedResource()
            defer { if destOK { dest.stopAccessingSecurityScopedResource() } }
            var failed = 0
            for f in files {
                current = f.lastPathComponent
                if await copy(f, into: dest) { added.append(f.deletingPathExtension().lastPathComponent) } else { failed += 1 }
                done += 1
            }
            current = nil
            working = false
            if added.isEmpty {
                message = failed > 0 ? "Couldn't copy those files. Is the server folder still connected in Files?" : nil
                return
            }
            let scanned = await scan()
            var m = "Added \(added.count) song\(added.count == 1 ? "" : "s") to \(dest.lastPathComponent)."
            if failed > 0 { m += " \(failed) couldn't be copied." }
            m += scanned
                ? " Plex is looking for them now; they'll show up in a minute or two."
                : " Plex will find them on its next scan (only the server's owner can start one from here)."
            message = m
            if scanned {
                // pick them up once Plex has had a moment
                try? await Task.sleep(nanoseconds: 45_000_000_000)
                await AppModel.shared.refresh()
            }
        }
    }

    /// one song into Artist / Album / file
    private func copy(_ src: URL, into root: URL) async -> Bool {
        let ok = src.startAccessingSecurityScopedResource()
        defer { if ok { src.stopAccessingSecurityScopedResource() } }
        guard Self.audio.contains(src.pathExtension.lowercased()) else { return false }
        let (artist, album) = await Self.tags(src)
        let dir = root.appendingPathComponent(Self.clean(artist ?? "Unknown Artist"), isDirectory: true)
            .appendingPathComponent(Self.clean(album ?? "Unknown Album"), isDirectory: true)
        let first = dir.appendingPathComponent(Self.clean(src.lastPathComponent))
        return await Task.detached(priority: .userInitiated) { () -> Bool in
            let fm = FileManager.default
            var target = first
            var error: NSError?
            var copied = false
            NSFileCoordinator().coordinate(writingItemAt: dir, options: [], error: &error) { d in
                try? fm.createDirectory(at: d, withIntermediateDirectories: true)
            }
            // don't overwrite a different song that has the same file name
            var n = 2
            while fm.fileExists(atPath: target.path) {
                let base = src.deletingPathExtension().lastPathComponent
                target = dir.appendingPathComponent(Self.clean("\(base) (\(n)).\(src.pathExtension)"))
                n += 1
            }
            NSFileCoordinator().coordinate(readingItemAt: src, options: [], writingItemAt: target, options: [], error: &error) { from, to in
                copied = (try? fm.copyItem(at: from, to: to)) != nil
            }
            return copied
        }.value
    }

    private static func tags(_ url: URL) async -> (String?, String?) {
        let asset = AVURLAsset(url: url)
        guard let meta = try? await asset.load(.commonMetadata) else { return (nil, nil) }
        func value(_ id: AVMetadataIdentifier) async -> String? {
            guard let item = AVMetadataItem.metadataItems(from: meta, filteredByIdentifier: id).first,
                  let s = try? await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
            return s
        }
        return (await value(.commonIdentifierArtist), await value(.commonIdentifierAlbumName))
    }

    /// safe as a file or folder name on Windows, Mac and Linux servers
    nonisolated static func clean(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let out = s.components(separatedBy: bad).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return String((out.isEmpty ? "Untitled" : out).prefix(120))
    }

    /// ask Plex to look for new music in every music library
    private func scan() async -> Bool {
        guard let ep = AppModel.shared.endpoint, let sections = try? await PlexAPI.musicSections(ep) else { return false }
        var any = false
        for s in sections {
            let req = PlexAPI.request(PlexAPI.url(ep, "/library/sections/\(s.key)/refresh"), token: ep.token)
            if (try? await PlexAPI.data(req)) != nil { any = true }
        }
        return any
    }
}

struct AddMusicPage: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    @ObservedObject private var importer = MusicImporter.shared
    @State private var pickFolder = false
    @State private var pickSongs = false

    var body: some View {
        Form {
            Section {
                Button { pickFolder = true } label: {
                    HStack {
                        Label(importer.folderName == nil ? "Choose your Plex music folder" : "Music folder", systemImage: "folder.fill")
                        Spacer()
                        if let name = importer.folderName {
                            Text(name).foregroundStyle(Theme.text2).lineLimit(1)
                        }
                    }
                }
                if importer.folderName != nil {
                    Button("Use a different folder") { pickFolder = true }.font(.footnote)
                }
            } header: {
                Text("1 · Where your music lives")
            } footer: {
                Text("Pick the folder your Plex music library reads from. If it's on your computer or a NAS: open the Files app, tap ••• › Connect to Server, enter smb://your-computer-name (or its IP address) and sign in, then come back and choose the music folder there.")
            }
            .listRowBackground(Theme.card)

            Section {
                Button { pickSongs = true } label: {
                    Label("Add songs", systemImage: "plus.circle.fill").font(.headline)
                }
                .disabled(importer.folderName == nil || importer.working)
                if importer.working {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: Double(importer.done), total: Double(max(1, importer.total))).tint(Theme.accent)
                        Text("Copying \(importer.done + 1) of \(importer.total)" + (importer.current.map { " · \($0)" } ?? ""))
                            .font(.caption).foregroundStyle(Theme.text2).lineLimit(1)
                    }
                    .transition(.opacity)
                }
                if let m = importer.message {
                    Text(m).font(.footnote).foregroundStyle(m.hasPrefix("Added") ? Theme.green : .orange)
                        .transition(.opacity)
                }
            } header: {
                Text("2 · Songs")
            } footer: {
                Text("Choose songs from Files (iCloud Drive, On My iPhone, a USB drive…). They're sorted into Artist / Album folders, then Plex is asked to scan so they show up here.")
            }
            .listRowBackground(Theme.card)

            if !importer.added.isEmpty, !importer.working {
                Section("Just added") {
                    ForEach(importer.added.suffix(20), id: \.self) { name in
                        Label(name, systemImage: "music.note").lineLimit(1)
                    }
                }
                .listRowBackground(Theme.card)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: importer.working)
        .animation(.easeInOut(duration: 0.25), value: importer.message)
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("Add music")
        .navigationBarTitleDisplayMode(.inline)
        .background {
            // two pickers need two hosts (one view can only show one file picker)
            Color.clear
                .fileImporter(isPresented: $pickFolder, allowedContentTypes: [.folder]) { r in
                    if case let .success(url) = r { importer.setFolder(url) }
                }
            Color.clear
                .fileImporter(isPresented: $pickSongs, allowedContentTypes: [.audio], allowsMultipleSelection: true) { r in
                    if case let .success(urls) = r, !urls.isEmpty { importer.add(urls) }
                }
        }
    }
}
