import Foundation

/// Rewrites a DJ line so a voice says the names right ("Juice WRLD" → "Juice World", "Lil Yachty" → "Lil Yah-tee").
/// The screen still shows the real names: this only changes what's sent to the voice.
enum Pronounce {
    static let storeKey = "pronunciations"

    /// your own fixes (Settings › DJ voice › Name pronunciations): written → said
    static var custom: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: storeKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: storeKey) }
    }

    /// names voices get wrong, mostly stylized artist names. Longer ones are tried first.
    static let builtIn: [String: String] = [
        // hip-hop
        "Juice WRLD": "Juice World", "WRLD": "World",
        "Lil Yachty": "Lil Yotty", "Yachty": "Yotty",
        "Lil Uzi Vert": "Lil Oozy Vert", "Uzi": "Oozy",
        "Lil Tecca": "Lil Tekka", "Lil Nas X": "Lil Nahz Ex",
        "A$AP": "A-sap", "ASAP Rocky": "A-sap Rocky", "ASAP Ferg": "A-sap Ferg", "ASAP Mob": "A-sap Mob",
        "$uicideboy$": "Suicide Boys", "$uicideboys": "Suicide Boys", "Suicideboys": "Suicide Boys",
        "Ty Dolla $ign": "Ty Dolla Sign", "Travi$ Scott": "Travis Scott", "$NOT": "Snot",
        "XXXTENTACION": "Ex Ex Ex Ten-tah-see-on", "XXXTentacion": "Ex Ex Ex Ten-tah-see-on",
        "6LACK": "Black", "6ix9ine": "Six Nine", "2Pac": "Tupac", "21 Savage": "Twenty-One Savage",
        "SZA": "Sizza", "NAV": "Nav", "YNW Melly": "Y N W Melly", "NLE Choppa": "N L E Choppa",
        "NBA YoungBoy": "N B A YoungBoy", "YoungBoy": "Young Boy", "Playboi Carti": "Playboy Carti",
        "Yeat": "Yeet", "Trippie Redd": "Trippie Red", "DaBaby": "Da Baby", "Pi'erre Bourne": "Pee-air Born",
        "Lucki": "Lucky", "J. Cole": "J Cole", "MF DOOM": "M F Doom", "Megan Thee Stallion": "Megan the Stallion",
        "Quavo": "Kwahvo", "Roddy Ricch": "Roddy Rich", "Tyga": "Tiger", "Swae Lee": "Sway Lee",
        "Saint JHN": "Saint John", "iann dior": "Ian Dior", "Kid LAROI": "Kid La Roy", "The Kid LAROI": "The Kid La Roy",
        "G-Eazy": "G Easy", "SoFaygo": "So Fay Go", "Doechii": "Doe-chee", "GloRilla": "Glow-rilla",
        "Ye": "Yay", "KAYTRANADA": "Kay-tra-nada", "Kaytranada": "Kay-tra-nada",
        "Tory Lanez": "Tory Lah-nez", "Hoodrich Pablo Juan": "Hoodrich Pablo Wan",
        "BabyTron": "Baby Tron", "Rylo Rodriguez": "Rye-low Rodriguez", "BossMan Dlow": "Boss Man D Low",
        "Glokk40Spaz": "Glock Forty Spaz", "4Batz": "Four Bats", "Bktherula": "B K the Rula",
        "XO Tour Llif3": "X O Tour Life", "Llif3": "Life",
        // R&B and pop
        "PARTYNEXTDOOR": "Party Next Door", "dvsn": "Division", "H.E.R.": "Her", "SiR": "Sir",
        "Jhené Aiko": "Juh-nay Eye-ko", "Jhene Aiko": "Juh-nay Eye-ko", "Sade": "Shah-day", "Kehlani": "Keh-lah-nee",
        "Ke$ha": "Kesha", "P!nk": "Pink", "P!NK": "Pink", "BLACKPINK": "Black Pink", "Måneskin": "Mah-neh-skin",
        "blackbear": "black bear", "NIKI": "Nicky", "keshi": "Keh-shee", "Rosalía": "Rosa-lee-ah",
        "Beyoncé": "Bee-yon-say",
        "AC/DC": "A C D C", "MGMT": "M G M T", "M83": "M Eighty-Three", "CHVRCHES": "Churches",
        "Sigur Rós": "See-ur Rose", "Hozier": "Hoe-zee-er", "Labrinth": "Labyrinth", "Mötley Crüe": "Motley Crue",
    ]

    /// short all-caps words that are said as words, not spelled out
    private static let saidAsWords: Set<String> = ["DJ", "OK", "TV", "USA", "UK", "LA", "NYC", "ATL", "BTS", "TLC", "YG", "DMX", "EP", "LP", "AM", "PM",
                                                     "NBA", "NFL", "EDM", "AKA", "OG", "UFO", "OMG", "ABC", "AJR", "UGK", "OVO", "TDE", "MAAD", "EOD", "IDK", "BIA"]

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: (key: [String: String], rules: [(NSRegularExpression, String)])?

    private static func rules() -> [(NSRegularExpression, String)] {
        let mine = custom
        lock.lock(); defer { lock.unlock() }
        if let c = cached, c.key == mine { return c.rules }
        // yours win over the built-in ones
        var all = builtIn
        for (k, v) in mine where !k.trimmingCharacters(in: .whitespaces).isEmpty { all[k.trimmingCharacters(in: .whitespaces)] = v }
        let ordered = all.filter { $0.key != $0.value }.sorted { $0.key.count > $1.key.count }
        var out: [(NSRegularExpression, String)] = []
        for (written, said) in ordered {
            // whole names only: "Uzi" but not "Uzis…", "Ye" but not "Yeah"
            let pattern = "(?<![\\p{L}\\p{N}$])" + NSRegularExpression.escapedPattern(for: written) + "(?![\\p{L}\\p{N}])"
            // short names (Ye, Lil, NAV) only as written, so "ye" and "nav" in a sentence stay words
            let opts: NSRegularExpression.Options = written.count <= 3 ? [] : [.caseInsensitive]
            if let re = try? NSRegularExpression(pattern: pattern, options: opts) {
                out.append((re, NSRegularExpression.escapedTemplate(for: said)))
            }
        }
        cached = (mine, out)
        return out
    }

    /// what the voice should be given for `text`
    static func spoken(_ text: String) -> String {
        var s = text
        for (re, said) in rules() {
            s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: said)
        }
        s = generic(s)
        return s
    }

    /// simple other ways to write a name, to try by ear
    static func guesses(_ name: String) -> [String] {
        var out: [String] = []
        let words = name.split(separator: " ").map(String.init)
        let digits = ["0": "zero", "1": "one", "2": "two", "3": "three", "4": "four", "5": "five", "6": "six", "7": "seven", "8": "eight", "9": "nine"]
        // ALL CAPS as a word, and spelled out
        let titled = words.map { (w: String) -> String in
            w.count > 1 && w == w.uppercased() ? String(w.prefix(1)) + w.dropFirst().lowercased() : w
        }.joined(separator: " ")
        out.append(titled)
        let spelled = words.map { w -> String in
            w.count <= 5 && w == w.uppercased() && w.rangeOfCharacter(from: .letters) != nil ? w.map(String.init).joined(separator: " ") : w
        }.joined(separator: " ")
        out.append(spelled)
        // numbers in a word said as numbers
        var spoken = name
        for (k, v) in digits { spoken = spoken.replacingOccurrences(of: k, with: " \(v) ") }
        out.append(spoken.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces))
        // stylized letters back to normal
        out.append(name.replacingOccurrences(of: "$", with: "s").replacingOccurrences(of: "!", with: "i").replacingOccurrences(of: "0", with: "o"))
        return out.filter { $0 != name }
    }

    private static func sub(_ s: String, _ pattern: String, _ with: String, _ opts: NSRegularExpression.Options = []) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: opts) else { return s }
        return re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: with)
    }

    /// what's left over that voices stumble on
    private static func generic(_ text: String) -> String {
        var s = text
        s = sub(s, "\\b(?:feat|ft)\\.?(?=\\s)", "featuring", .caseInsensitive)
        s = sub(s, "\\s*&\\s*", " and ")
        s = sub(s, "\\bw/\\s*", "with ", .caseInsensitive)
        s = sub(s, "(?<=\\p{L})\\$(?=\\p{L}|\\b)", "s")   // stylized $ in a word
        s = sub(s, "\\$(?=\\p{L})", "S")
        s = sub(s, "(?<=\\p{L})!(?=\\p{L})", "i")          // stylized ! in a word
        s = sub(s, "[†✝♡♥❤︎★☆✰※~^_|<>{}#*]", " ")      // decoration
        // ALL-CAPS names: a word if it has vowels ("BROCKHAMPTON" → "Brockhampton"), spelled out if not ("WSTRN" → "W S T R N")
        if let re = try? NSRegularExpression(pattern: "\\b[A-Z]{3,}\\b") {
            let ns = s as NSString
            var out = "", last = 0
            for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                let w = ns.substring(with: m.range)
                if saidAsWords.contains(w) {
                    out += w
                } else if w.rangeOfCharacter(from: CharacterSet(charactersIn: "AEIOUY")) != nil {
                    out += String(w.prefix(1)) + w.dropFirst().lowercased()
                } else {
                    out += w.map(String.init).joined(separator: " ")
                }
                last = m.range.location + m.range.length
            }
            out += ns.substring(from: last)
            s = out
        }
        s = sub(s, "\\s{2,}", " ")
        return s.trimmingCharacters(in: .whitespaces)
    }
}
