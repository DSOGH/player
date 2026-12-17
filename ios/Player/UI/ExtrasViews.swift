import SwiftUI

// MARK: - Replay: your listening, any time (not just once a year)

struct ReplayView: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var player: PlayerController
    @State private var period = 0

    private static let periods = ["4 weeks", "6 months", "This year", "All time"]

    private var since: Date? {
        let now = Date()
        switch period {
        case 0: return now.addingTimeInterval(-28 * 86400)
        case 1: return now.addingTimeInterval(-182 * 86400)
        case 2: return Calendar.current.date(from: Calendar.current.dateComponents([.year], from: now))
        default: return nil
        }
    }

    var body: some View {
        let r = library.replay(since: since)
        let top = Array(r.songs.prefix(50))
        List {
            VStack(alignment: .leading, spacing: 16) {
                Picker("Period", selection: $period) {
                    ForEach(0..<Self.periods.count, id: \.self) { Text(Self.periods[$0]).tag($0) }
                }
                .pickerStyle(.segmented)
                HStack(spacing: 10) {
                    tile("\(r.minutes)", "minutes")
                    tile("\(r.songs.count)", "songs")
                    tile("\(r.artists.count)", "artists")
                }
                if let a = r.artists.first {
                    Text("Your top artist: \(a.name) · \(a.count) plays").font(.subheadline.weight(.semibold))
                }
                if !top.isEmpty {
                    HStack(spacing: 10) {
                        PillButton(title: "Play top songs", icon: "play.fill", filled: true) { player.play(top.map(\.track), from: "Your Replay") }
                        PillButton(title: "DJ Set", icon: "dial.medium.fill") { player.playDJSet(top.map(\.track), from: "Your Replay · DJ set") }
                    }
                }
            }
            .padding(16)
            .background(LinearGradient(colors: [Theme.accent.opacity(0.55), Theme.accent2.opacity(0.45)], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            if r.plays == 0 {
                Text("Nothing here yet. Play some music and your Replay fills in as you listen.")
                    .foregroundStyle(Theme.text2).listRowBackground(Color.clear)
            }
            if !r.artists.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 16) {
                            ForEach(Array(r.artists.prefix(15).enumerated()), id: \.element.id) { i, a in
                                NavigationLink(value: Route.artist(a.artist ?? Artist(id: "", title: a.name, thumb: nil))) {
                                    VStack(spacing: 6) {
                                        ArtworkView(thumb: a.thumb, size: 300, corner: 60).frame(width: 110, height: 110)
                                            .overlay(alignment: .topLeading) {
                                                Text("\(i + 1)").font(.caption.bold()).padding(6).background(.black.opacity(0.6), in: Circle())
                                            }
                                        Text(a.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                        Text("\(a.count) plays").font(.caption).foregroundStyle(Theme.text2)
                                    }
                                    .frame(width: 115)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 0))
                } header: {
                    Text("Top artists").font(.title3.bold()).foregroundStyle(.white).textCase(nil)
                }
            }
            if !top.isEmpty {
                Section {
                    ForEach(Array(top.enumerated()), id: \.element.id) { i, c in
                        Button { player.play(top.map(\.track), start: i, from: "Your Replay") } label: {
                            HStack(spacing: 10) {
                                Text("\(i + 1)").font(.headline.monospacedDigit()).foregroundStyle(i < 3 ? Theme.accent : Theme.text2).frame(width: 28)
                                TrackRow(track: c.track)
                                Text("×\(c.count)").font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(Theme.text2)
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                        .trackSwipes(c.track)
                    }
                } header: {
                    Text("Top songs").font(.title3.bold()).foregroundStyle(.white).textCase(nil)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("Your Replay")
        .animation(.easeInOut(duration: 0.2), value: period)
    }

    private func tile(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.system(size: 26, weight: .heavy, design: .rounded)).lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.caption.weight(.semibold)).opacity(0.85)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// The Replay card on Home
struct ReplayBanner: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    @EnvironmentObject var library: LibraryStore

    var body: some View {
        let r = library.replay(since: Date().addingTimeInterval(-28 * 86400))
        NavigationLink(value: Route.replay) {
            HStack(spacing: 14) {
                Image(systemName: "chart.bar.xaxis").font(.system(size: 26, weight: .bold))
                    .frame(width: 54, height: 54)
                    .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Your Replay").font(.headline)
                    Text(r.plays == 0 ? "Your top songs and artists, as you listen"
                         : "\(r.minutes) min in the last 4 weeks" + (r.artists.first.map { " · top: \($0.name)" } ?? ""))
                        .font(.caption).opacity(0.9).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.bold()).opacity(0.7)
            }
            .foregroundStyle(.white)
            .padding(12)
            .background(LinearGradient(colors: [Theme.accent, Theme.accent2], startPoint: .leading, endPoint: .trailing),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Song details

/// Everything about a song: tempo, key, quality, and how often you've played it
struct SongInfoSheet: View {
    let track: Track
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var an: Analysis?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        ArtworkView(thumb: track.thumb, size: 300, corner: 8).frame(width: 76, height: 76)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(track.title).font(.headline).lineLimit(2)
                            Text(track.artist).font(.subheadline).foregroundStyle(Theme.text2).lineLimit(1)
                            Text(track.album).font(.caption).foregroundStyle(Theme.text3).lineLimit(1)
                        }
                    }
                    .listRowBackground(Color.clear)
                }
                Section("Song") {
                    if track.year > 0 { row("Year", "\(track.year)") }
                    if !track.genre.isEmpty { row("Genre", track.genre.replacingOccurrences(of: ";", with: ", ")) }
                    row("Length", formatTime(track.duration))
                    if track.index > 0 { row("Track", track.disc > 1 ? "Disc \(track.disc) · \(track.index)" : "\(track.index)") }
                }
                Section("Sound") {
                    row("Format", [track.codec.uppercased(), track.formatBadge].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    if track.bitrate > 0 { row("Bitrate", "\(track.bitrate) kbps") }
                    row("Tempo", an?.bpm.map { String(format: "%.0f BPM", $0) } ?? "Not measured yet")
                    row("Key", keyText)
                    if let a = an {
                        row("Loudness", String(format: "%.1f dB", a.loudness))
                        row("Volume levelling", String(format: "%+.1f dB", a.gainDB))
                        if a.beatMatchable { row("Beat-matching", "Steady beat — mixes in time") }
                    }
                }
                Section("You") {
                    row("Plays", "\(library.playCount(track))")
                    if let d = library.lastPlayed(track) { row("Last played", d.formatted(.relative(presentation: .named))) }
                    if track.addedAt > 0 { row("Added", Date(timeIntervalSince1970: track.addedAt).formatted(date: .abbreviated, time: .omitted)) }
                    row("Liked", library.isLiked(track) ? "Yes" : "No")
                    row("DJ & radio", library.isHidden(track) ? "Hidden" : "Included")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle("Song details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { an = await AnalysisStore.shared.cached(track.id) }
        }
    }

    private var keyText: String {
        guard let a = an, let name = a.keyName else { return "—" }
        if let c = a.key { return "\(name) · \(c)" }
        return name
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(Theme.text2)
            Spacer()
            Text(value).multilineTextAlignment(.trailing)
        }
        .listRowBackground(Theme.card)
    }
}
