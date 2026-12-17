import SwiftUI

/// What the DJ plays: its own pick, genres, artists, more like what's on, or songs you choose
struct DJStartView: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var settings: Settings
    @Environment(\.dismiss) private var dismiss

    enum Mode: String, CaseIterable, Identifiable {
        case pick, like, genres, artists, songs
        var id: String { rawValue }
        var title: String {
            switch self {
            case .pick: return "DJ’s pick"
            case .like: return "Like what’s playing"
            case .genres: return "Genres"
            case .artists: return "Artists"
            case .songs: return "Pick songs"
            }
        }
        var blurb: String {
            switch self {
            case .pick: return "Whatever the DJ feels from your favourites — one lane, no whiplash"
            case .like: return "Keeps this song going with ones that sound like it"
            case .genres: return "Choose one or more genres"
            case .artists: return "Choose artists, plus songs that fit with them"
            case .songs: return "Hand-pick songs and the DJ mixes them in the best order"
            }
        }
        var icon: String {
            switch self {
            case .pick: return "sparkles"
            case .like: return "waveform.path.ecg"
            case .genres: return "guitars.fill"
            case .artists: return "music.mic"
            case .songs: return "checklist"
            }
        }
    }

    @State private var mode: Mode = .pick
    @State private var genres: Set<String> = []
    @State private var artists: Set<String> = []
    @State private var songs: [Track] = []
    @State private var query = ""
    @State private var length = 40
    @State private var addSimilar = true

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(Mode.allCases) { m in
                            if m != .like || player.current != nil { modeCard(m) }
                        }
                    }
                    Text(mode.blurb).font(.subheadline).foregroundStyle(Theme.text2)
                        .id(mode)
                        .transition(.opacity.combined(with: .move(edge: .leading)))

                    Group {
                        switch mode {
                        case .genres: genrePicker
                        case .artists: artistPicker
                        case .songs: songPicker
                        default: EmptyView()
                        }
                    }
                    .transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .bottom)), removal: .opacity))

                    VStack(alignment: .leading, spacing: 12) {
                        if mode != .songs || addSimilar {
                            Picker("Set length", selection: $length) {
                                Text("Short").tag(20)
                                Text("An hour").tag(40)
                                Text("Long").tag(80)
                                Text("All night").tag(150)
                            }
                            .pickerStyle(.segmented)
                        }
                        if mode == .songs || mode == .artists {
                            Toggle(mode == .songs ? "Add songs that fit with them" : "Add similar artists too", isOn: $addSimilar)
                        }
                        Picker("Style", selection: $settings.djStyle) {
                            ForEach(DJStyle.allCases) { s in Text(s.title).tag(s) }
                        }
                        .pickerStyle(.segmented)
                        Toggle("DJ talks between songs", isOn: Binding(get: { settings.voice != .off },
                                                                        set: { settings.voice = $0 ? .short : .off }))
                    }
                    .padding()
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .padding()
                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: mode)
            }
            .background(Theme.bg)
            .navigationTitle("Start the DJ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                Button(action: go) {
                    Label(goTitle, systemImage: "play.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity).padding(.vertical, 15)
                        .background(LinearGradient(colors: [Theme.accent, Theme.accent2], startPoint: .leading, endPoint: .trailing),
                                    in: Capsule())
                        .foregroundStyle(.white)
                        .shadow(color: Theme.accent.opacity(0.4), radius: 14, y: 6)
                }
                .buttonStyle(PressableStyle())
                .disabled(!ready)
                .opacity(ready ? 1 : 0.5)
                .padding(.horizontal)
                .padding(.bottom, 8)
                .background(Theme.bg.opacity(0.9))
            }
        }
    }

    // MARK: pieces

    private func modeCard(_ m: Mode) -> some View {
        let on = mode == m
        return Button {
            if settings.haptics { UISelectionFeedbackGenerator().selectionChanged() }
            mode = m
            query = ""
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: m.icon).font(.title2.weight(.semibold))
                    .symbolRenderingMode(.hierarchical)
                Text(m.title).font(.subheadline.weight(.bold)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 78, alignment: .leading)
            .padding(14)
            .background(on ? AnyShapeStyle(LinearGradient(colors: [Theme.accent, Theme.accent2], startPoint: .topLeading, endPoint: .bottomTrailing))
                           : AnyShapeStyle(Theme.card),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(.white.opacity(on ? 0.25 : 0.06)))
            .scaleEffect(on ? 1.02 : 1)
            .foregroundStyle(.white)
        }
        .buttonStyle(PressableStyle())
    }

    private var genrePicker: some View {
        let all = library.genreCounts.prefix(48)
        return FlowLayout(spacing: 8) {
            ForEach(Array(all), id: \.0) { g, n in
                let on = genres.contains(g)
                Button {
                    if on { genres.remove(g) } else { genres.insert(g) }
                } label: {
                    HStack(spacing: 5) {
                        if on { Image(systemName: "checkmark").font(.caption2.weight(.heavy)) }
                        Text(g)
                        Text("\(n)").foregroundStyle(on ? .white.opacity(0.7) : Theme.text3)
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 13).padding(.vertical, 8)
                    .background(on ? Theme.accent : Theme.card2, in: Capsule())
                    .foregroundStyle(.white)
                }
                .buttonStyle(PressableStyle())
                .animation(.spring(response: 0.25, dampingFraction: 0.7), value: on)
            }
        }
    }

    private var artistPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            searchField("Find an artist")
            let picked = library.artists.filter { artists.contains($0.id) }
            if !picked.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(picked) { a in
                            Button { artists.remove(a.id) } label: {
                                HStack(spacing: 6) {
                                    ArtworkView(thumb: a.thumb, size: 120, corner: 12).frame(width: 24, height: 24)
                                    Text(a.title).lineLimit(1)
                                    Image(systemName: "xmark").font(.caption2.weight(.bold))
                                }
                                .font(.footnote.weight(.semibold))
                                .padding(.leading, 4).padding(.trailing, 10).padding(.vertical, 4)
                                .background(Theme.accent, in: Capsule())
                            }
                            .buttonStyle(PressableStyle())
                            .transition(.scale.combined(with: .opacity))
                        }
                    }
                }
            }
            LazyVStack(spacing: 2) {
                ForEach(artistList) { a in
                    let on = artists.contains(a.id)
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) {
                            if on { artists.remove(a.id) } else { artists.insert(a.id) }
                        }
                    } label: {
                        HStack(spacing: 12) {
                            ArtworkView(thumb: a.thumb, size: 120, corner: 21).frame(width: 42, height: 42)
                            Text(a.title).lineLimit(1)
                            Spacer()
                            Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                .font(.title3).foregroundStyle(on ? Theme.accent : Theme.text3)
                        }
                        .padding(.vertical, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var songPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            searchField("Find songs")
            if !songs.isEmpty {
                Text("\(songs.count) picked").font(.caption.weight(.bold)).foregroundStyle(Theme.accent)
            }
            LazyVStack(spacing: 2) {
                ForEach(songList) { t in
                    let on = songs.contains { $0.id == t.id }
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) {
                            if on { songs.removeAll { $0.id == t.id } } else { songs.append(t) }
                        }
                    } label: {
                        HStack(spacing: 12) {
                            ArtworkView(thumb: t.thumb, size: 120, corner: 5).frame(width: 42, height: 42)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(t.title).lineLimit(1)
                                Text(t.artist).font(.caption).foregroundStyle(Theme.text2).lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: on ? "checkmark.circle.fill" : "plus.circle")
                                .font(.title3).foregroundStyle(on ? Theme.accent : Theme.text3)
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func searchField(_ prompt: String) -> some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.text3)
            TextField(prompt, text: $query).autocorrectionDisabled()
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.text3) }
            }
        }
        .padding(10)
        .background(Theme.card2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    /// your most-played artists first, then everyone
    private var artistList: [Artist] {
        if !query.isEmpty {
            return Array(library.artists.filter { $0.title.localizedCaseInsensitiveContains(query) }.prefix(60))
        }
        let top = library.replay(since: nil).artists.prefix(20).compactMap(\.artist)
        let ids = Set(top.map(\.id))
        return Array((top + library.artists.filter { !ids.contains($0.id) }).prefix(80))
    }

    private var songList: [Track] {
        if !query.isEmpty {
            return Array(library.tracks.filter { $0.title.localizedCaseInsensitiveContains(query) || $0.artist.localizedCaseInsensitiveContains(query) }.prefix(80))
        }
        let picked = Set(songs.map(\.id))
        return songs + Array((library.onRepeat + library.likedTracks).filter { !picked.contains($0.id) }.prefix(60))
    }

    private var ready: Bool {
        switch mode {
        case .pick: return !library.tracks.isEmpty
        case .like: return player.current != nil
        case .genres: return !genres.isEmpty
        case .artists: return !artists.isEmpty
        case .songs: return !songs.isEmpty
        }
    }

    private var goTitle: String {
        switch mode {
        case .pick: return "Let the DJ cook"
        case .like: return "Keep this vibe going"
        case .genres: return genres.isEmpty ? "Pick a genre" : "Play \(genres.count == 1 ? genres.first! : "\(genres.count) genres")"
        case .artists: return artists.isEmpty ? "Pick an artist" : "Play \(artists.count) artist\(artists.count == 1 ? "" : "s")"
        case .songs: return songs.isEmpty ? "Pick some songs" : "Mix \(songs.count) song\(songs.count == 1 ? "" : "s")"
        }
    }

    // MARK: building the set

    private func go() {
        if settings.haptics { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
        let (avoid, avoidArtists) = player.sessionAvoid
        let n = length
        var set: [Track] = []
        var from = "DJ"
        switch mode {
        case .pick:
            guard let r = DJBuilder.pick(library, n: n, avoid: avoid, avoidArtists: avoidArtists) else { return }
            (set, from) = r
        case .like:
            guard let cur = player.current else { return }
            let more = library.radio(seed: cur, exclude: Set(player.queue.prefix(player.index + 1).map(\.id)), count: n, strict: true,
                                     avoid: avoid, avoidArtists: avoidArtists)
            player.startDJ(more, from: "DJ · like \(cur.title)", keepCurrent: true)
            dismiss()
            return
        case .genres:
            (set, from) = DJBuilder.genres(library, genres, n: n, avoid: avoid, avoidArtists: avoidArtists)
        case .artists:
            let chosen = library.artists.filter { artists.contains($0.id) }
            var pool: [Track] = []
            let per = max(4, (addSimilar ? n / 2 : n) / max(1, chosen.count))
            for a in chosen { pool += (library.tracksByArtist[a.id] ?? []).filter { !avoid.contains($0.id) }.shuffled().prefix(per) }
            if addSimilar, let seed = pool.randomElement() {
                for s in chosen.compactMap({ library.tracksByArtist[$0.id]?.randomElement() }) + [seed] {
                    pool += library.radio(seed: s, exclude: Set(pool.map(\.id)), count: max(3, (n - pool.count) / max(1, chosen.count)),
                                          strict: true, avoid: avoid, avoidArtists: avoidArtists)
                    if pool.count >= n { break }
                }
            }
            set = Array(pool.shuffled().prefix(max(n, chosen.count * per)))
            from = "DJ · " + chosen.prefix(2).map(\.title).joined(separator: " + ") + (chosen.count > 2 ? " +\(chosen.count - 2)" : "")
        case .songs:
            set = songs
            if addSimilar {
                var ids = Set(set.map(\.id))
                for s in songs.shuffled() where set.count < max(n, songs.count) {
                    let more = library.radio(seed: s, exclude: ids, count: max(2, (n - songs.count) / max(1, songs.count)), strict: true,
                                             avoid: avoid, avoidArtists: avoidArtists)
                    set += more
                    ids.formUnion(more.map(\.id))
                }
            }
            from = "DJ · your picks"
        }
        player.startDJ(set, from: from)
        dismiss()
    }

}

/// The DJ's sets, shared by the start screen and CarPlay
@MainActor
enum DJBuilder {
    /// a favourite to start from, and the rest from the same world of music
    static func pick(_ library: LibraryStore, n: Int, avoid: Set<String>, avoidArtists: Set<String>) -> ([Track], String)? {
        let liked = Array(library.likedTracks.shuffled().prefix(30))
        let recent: [Track] = library.history.prefix(40).compactMap { library.trackById[$0] }
        let seeds: [Track] = library.onRepeat + liked + recent
        guard let seed = seeds.filter({ !avoid.contains($0.id) }).randomElement() ?? library.tracks.randomElement() else { return nil }
        let set = [seed] + library.radio(seed: seed, exclude: [seed.id], count: n - 1, strict: true, avoid: avoid, avoidArtists: avoidArtists)
        return (set, "DJ · \(seed.genre.split(separator: ";").first.map(String.init) ?? "your favourites")")
    }

    static func genres(_ library: LibraryStore, _ genres: Set<String>, n: Int, avoid: Set<String>, avoidArtists: Set<String>) -> ([Track], String) {
        let wanted = Set(genres.map { $0.lowercased() })
        let pool = library.tracks.filter { t in
            !avoid.contains(t.id) && !avoidArtists.contains(t.artistKey) &&
                t.genre.lowercased().split(separator: ";").contains { wanted.contains($0.trimmingCharacters(in: .whitespaces)) }
        }
        // no artist more than three times
        var per: [String: Int] = [:]
        var out: [Track] = []
        for t in pool.shuffled() where per[t.artistKey, default: 0] < 3 {
            per[t.artistKey, default: 0] += 1
            out.append(t)
            if out.count >= n { break }
        }
        return (out, "DJ · " + genres.sorted().prefix(2).joined(separator: " + "))
    }
}

/// chips that wrap onto the next line
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 360
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > w, x > 0 {
                x = 0
                y += row + spacing
                row = 0
            }
            x += s.width + spacing
            row = max(row, s.height)
        }
        return CGSize(width: w, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += row + spacing
                row = 0
            }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            row = max(row, s.height)
        }
    }
}
