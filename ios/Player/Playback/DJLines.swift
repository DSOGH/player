import Foundation

/// Picks from a list without repeating itself: the last two thirds of what it picked for that list are left out.
enum Fresh {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var used: [String: [Int]] = [:]

    static func pick(_ list: [String], _ key: String) -> String {
        guard !list.isEmpty else { return "" }
        lock.lock(); defer { lock.unlock() }
        let avoid = Set(used[key] ?? [])
        var choices = list.indices.filter { !avoid.contains($0) }
        if choices.isEmpty { choices = Array(list.indices) }
        let i = choices.randomElement()!
        var u = used[key] ?? []
        u.append(i)
        let keep = max(1, list.count * 2 / 3)
        if u.count > keep { u.removeFirst(u.count - keep) }
        used[key] = u
        return list[i]
    }

    /// true about `chance` of the time
    static func maybe(_ chance: Double) -> Bool { Double.random(in: 0..<1) < chance }
}

/// The DJ's own lines, for when there's no AI writer. {s} song, {a} artist, {p} the artist before, {pt} the song before,
/// {n} your name, {me} the DJ's name, {al} album, {y} year, {tod} time of day. Every line ends so a voice comes down.
enum DJLines {
    static func fill(_ line: String, _ v: [String: String]) -> String {
        var s = line
        for (k, x) in v { s = s.replacingOccurrences(of: "{\(k)}", with: x) }
        return s
    }

    static let hello = [
        "Hey {n}, it's {me}. I've got the music from here, starting with {a}.",
        "What's good {n}. {me} here, and we're starting off with {s}, by {a}.",
        "Welcome back {n}. Get comfortable, we're kicking things off with {a}.",
        "Hey {n}, {me} on the decks for you. First up, {s}.",
        "{n}! Good to have you. Let's open this up with {a}.",
        "Okay {n}, I've got a whole set lined up. We start with {s}.",
        "Yo {n}. It's {me}, and I already know where this is going. Starting with {a}.",
        "Hey hey, {n}. Let's get into it, first one's {s} by {a}.",
        "Alright {n}, phone down, volume up. Here's {a} to start.",
        "Good {tod} {n}. {me} here with your music, starting with {s}.",
        "{n}, I've been waiting for you. Let's start this off right, {a}.",
        "And we're live. Hey {n}, it's {me}, and first up is {s}.",
    ]

    static let reactions = [
        "Oh, this one.", "Okay, okay.", "Yo.", "Oh, you're gonna like this.", "Ooh.", "Alright, alright.",
        "Oh, we're doing this?", "Okay, I see you.", "Now we're talking.", "Here we go.", "Ah, yes.", "Oh, nice.",
        "Wait for it.", "Listen.", "Okay, real quick.", "Oh man.", "Yes, yes.", "Ayy.",
    ]

    static let after = [
        "That was {p}.", "{pt}, from {p}, right there.", "Coming out of {p}, okay.", "Shout out {p} for that one.",
        "That's {pt}, by {p}.", "{p}, never misses.", "Big one from {p} just now.", "Okay, that was {pt}.",
        "Love that one from {p}.", "That {p} track, man.", "Had to play some {p}.", "{pt}, what a song.",
        "And that was {p}, keeping it smooth.", "{p} with {pt}, back there.",
    ]

    static let song = [
        "And now, {a}, with {s}.", "Here's {s}, by {a}.", "Let's go over to {a}.", "This one's {s}, by {a}.",
        "Next up, {a}.", "Now it's {a}'s turn.", "Here comes {s}.", "Running it with {a}, {s}.",
        "We've got {s} from {a}.", "Time for some {a}.", "Let me give you {s}.", "Switching it up with {a}.",
        "Bringing in {a} with this one.", "{a} is up next, it's {s}.", "Over to {s}, by {a}.",
        "Let's get some {a} in here.", "I had to put {s} on.", "This is {a}, with {s}.",
        "You know this one, {s}.", "Coming up, {a}.", "Keeping it going with {a}.", "Now, {s}.",
        "Got {a} for you now.", "Little {a} for you.", "Sliding into {s}.", "Let's hear it for {a}.",
        "{s}, from {a}.", "And here's one from {a}, {s}.",
    ]

    static let quick = [
        "{s}, {a}.", "This is {a}.", "Here's {s}.", "{a}, keeping it moving.", "Now, {s}.", "{a} for you.",
        "Next one, {s}.", "Little {a} now.", "Over to {a}.", "{s}, let's go.", "Here comes {a}.", "Okay, {s}.",
        "Got some {a} now.", "Here's {a}.", "{s}, by {a}.",
    ]

    static let album = [
        "That's off {al}.", "From the album {al}.", "Pulled that one from {al}.", "Off {al}, a classic.",
        "{al}, what an album.", "This one's from {al}.",
    ]

    static let throwback = [
        "A little throwback, from {y}.", "Taking it back to {y}.", "This one's from {y}, still hits.",
        "{y}. Remember that?", "Back to {y} for a minute.", "Straight out of {y}.",
    ]

    static let callout = [
        "{n}, you're gonna like this.", "This one's for you, {n}.", "{n}, I know you love this one.",
        "Turn it up for me, {n}.", "{n}, trust me on this one.", "Picked this one just for you, {n}.",
        "You ready, {n}?", "{n}, this is your song.",
    ]

    static let timeOfDay: [String: [String]] = [
        "morning": ["Perfect for the morning.", "Good way to start the day.", "Morning energy, let's go.", "Wake up music, right here."],
        "afternoon": ["Afternoon vibes.", "Getting you through the afternoon.", "Keeping the afternoon going.", "Perfect for right now."],
        "evening": ["Evening vibes.", "Perfect for tonight.", "Setting the mood for the evening.", "Night's just getting started."],
        "late night": ["Late night vibes.", "For the late night crew.", "It's late, and this one fits.", "Still up? Me too."],
    ]

    static let mixUp = ["Picking the pace up a little.", "Turning the tempo up.", "Speeding things up.", "Let's get the energy up."]
    static let mixDown = ["Taking it down a notch.", "Slowing it down for a second.", "Bringing it down a little.", "Easing off for this one."]
    static let mixKey = ["Same key, so that one just slides right in.", "Smooth blend on that one.", "Those two go together perfectly."]

    static func closers(_ v: DJVibe) -> [String] {
        switch v {
        case .hype: return ["Let's go!", "Turn it up!", "Get loud!", "Here we go!", "Run it up!", "No skips!", "Make some noise!", "We're not stopping!"]
        case .chill: return ["Just vibe with it.", "Enjoy this one.", "Let it ride.", "Sit back for this one.", "Easy does it.", "Breathe it in.", "Nice and easy."]
        case .smooth: return ["Let it play.", "Stay close for this one.", "Enjoy it.", "Take it slow.", "This one's smooth.", "Just listen."]
        case .funny: return ["You're welcome.", "Try not to dance. You will.", "Thank me later.", "Here it is.", "Don't skip it, I'll know.", "Act surprised.", "I'm a genius, I know."]
        case .radio: return ["Here it is.", "Enjoy.", "Let's get into it.", "Stay with me.", "Coming right up.", "Turn it up."]
        case .friend: return ["Let's ride.", "Here we go.", "Run it.", "Turn it up a little.", "Trust me.", "You know the vibes.", "Let's get it.", "Let it play."]
        }
    }
}
