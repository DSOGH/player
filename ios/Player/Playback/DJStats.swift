import Foundation

/// Little true things about your listening the DJ can mention ("you've played Juice WRLD for about 6 hours
/// in the last 3 days"). Worked out from the plays this profile remembers.
@MainActor
enum DJStats {
    struct Fact {
        /// a sentence the DJ can say as is
        let line: String
        /// the same, as a plain note for the AI writer
        let note: String
    }

    private static func artistName(_ t: Track) -> String { t.albumArtist.isEmpty ? t.artist : t.albumArtist }

    private static func hours(_ seconds: Double) -> String {
        let h = seconds / 3600
        if h < 1 { return "about \(max(5, Int((seconds / 60 / 5).rounded()) * 5)) minutes" }
        if h < 1.5 { return "about an hour" }
        if h < 10 { return "about \(Int(h.rounded())) hours" }
        return "over \(Int(h)) hours"
    }

    private static func ordinal(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .ordinal
        return f.string(from: NSNumber(value: n)) ?? "\(n)th"
    }

    /// what's true right now about this song and its artist (most interesting first)
    static func facts(for t: Track, library: LibraryStore) -> [Fact] {
        let now = Date().timeIntervalSince1970
        let plays = library.playsInOrder
        guard plays.count >= 5 else { return [] }
        // minutes really listened (skips and pauses don't count)
        let listened = library.listenedSeconds(plays)
        let byId = library.trackById
        let who = artistName(t)
        let whoKey = LibraryStore.norm(who)
        var out: [Fact] = []

        func artistSeconds(days: Double) -> (Double, Int) {
            var s = 0.0, n = 0
            for (i, p) in plays.enumerated() where p.t >= now - days * 86400 {
                guard let x = byId[p.k], LibraryStore.norm(artistName(x)) == whoKey else { continue }
                s += listened[i]
                if LibraryStore.counts(listened[i], duration: x.duration) { n += 1 }
            }
            return (s, n)
        }

        // time with this artist lately
        for days in [3.0, 7.0, 30.0] {
            let (s, n) = artistSeconds(days: days)
            if n >= 4, s >= 20 * 60 {
                let span = days == 3 ? "the last 3 days" : days == 7 ? "the last week" : "the last month"
                out.append(Fact(line: "You've played \(who) for \(hours(s)) in \(span). Let's keep it up.",
                                note: "the listener has played \(who) for \(hours(s)) in \(span) (\(n) songs)"))
                break
            }
        }

        // this song
        let songPlays = plays.indices.filter { plays[$0].k == t.id && LibraryStore.counts(listened[$0], duration: t.duration) }.map { plays[$0] }
        let week = songPlays.filter { $0.t >= now - 7 * 86400 }.count
        if week >= 3 {
            out.append(Fact(line: "That's your \(ordinal(week + 1)) time on this one this week. You really love it.",
                            note: "this is the listener's \(ordinal(week + 1)) play of this song this week"))
        } else if songPlays.count >= 10 {
            out.append(Fact(line: "You've played this one \(songPlays.count) times. An all-time favorite.",
                            note: "the listener has played this song \(songPlays.count) times in total"))
        } else if songPlays.isEmpty {
            out.append(Fact(line: "First time you're hearing this one here.", note: "the listener has never played this song in the app before"))
        } else if let last = songPlays.map(\.t).max(), now - last > 60 * 86400 {
            let f = DateFormatter()
            f.dateFormat = "MMMM"
            let month = f.string(from: Date(timeIntervalSince1970: last))
            out.append(Fact(line: "You haven't played this since \(month). Welcome back to it.",
                            note: "the listener last played this song in \(month), a while ago"))
        }

        // where the artist ranks this month
        let month = library.replay(since: Date().addingTimeInterval(-30 * 86400))
        if let i = month.artists.prefix(5).firstIndex(where: { LibraryStore.norm($0.name) == whoKey }), month.artists.count >= 5 {
            let rank = i == 0 ? "your number one artist" : "number \(i + 1) on your list"
            out.append(Fact(line: "\(who) is \(rank) this month.", note: "\(who) is \(rank) in the listener's top artists this month"))
        }

        // today
        let midnight = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        let today = plays.indices.filter { plays[$0].t >= midnight }.map { listened[$0] }.reduce(0, +)
        if today >= 90 * 60 {
            out.append(Fact(line: "You've been listening for \(hours(today)) today. Respect.",
                            note: "the listener has listened for \(hours(today)) today"))
        }

        // a streak of days with this artist
        var days = Set<Int>()
        let cal = Calendar.current
        for (i, p) in plays.enumerated() where p.t >= now - 14 * 86400 {
            guard let x = byId[p.k], LibraryStore.norm(artistName(x)) == whoKey, LibraryStore.counts(listened[i], duration: x.duration) else { continue }
            days.insert(cal.ordinality(of: .day, in: .era, for: Date(timeIntervalSince1970: p.t)) ?? 0)
        }
        if let todayN = cal.ordinality(of: .day, in: .era, for: Date()) {
            var streak = 0
            var d = days.contains(todayN) ? todayN : todayN - 1
            while days.contains(d) { streak += 1; d -= 1 }
            if streak >= 3 {
                out.append(Fact(line: "That's \(streak) days in a row with \(who). The streak lives on.",
                                note: "the listener has played \(who) \(streak) days in a row"))
            }
        }
        return out
    }
}
