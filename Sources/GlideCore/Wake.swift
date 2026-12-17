import Foundation

/// Cuts a live microphone stream into the separate things people say, by loudness alone.
/// Speech starts when a block is clearly louder than the room, and ends after `patience` seconds of quiet.
// shortcut: a loudness gate, so steady music or a TV keeps it "speaking" and the name is missed; use FluidAudio's voice detector if real rooms need it
public struct Utterances {
    public private(set) var room: Float = 0.003  // how loud the room is with nobody talking (RMS), learned as it goes
    public private(set) var level: Float = 0  // how loud the last block was
    private var clip: [Float] = []
    private var lead: [Float] = []  // the last 0.3 s of quiet, so the first syllable is not cut off
    public private(set) var quiet = 0.0  // seconds since the last sound of the thing being said
    /// How long a pause ends the thing being said. Whoever reads the words so far shortens it after a finished sentence and lengthens it mid-thought.
    public var patience = 0.7
    private var speaking = false

    public init() {}

    /// The longest thing said that is kept whole, in seconds. Past it the clip is handed on mid-sentence.
    /// (At 30 s, a minute of dictation on 17 Dec 2026 came as three requests, cut mid-word, and each one wiped the one before.)
    // shortcut: with steady noise the gate never closes, so a clip of noise now runs this long before it is dropped; a voice detector would end it sooner
    public static let longest = 120.0

    /// How loud the voice in a clip is: its loud moments, not its one loudest sample, so a pop on the line does not count as a voice.
    public static func loudness(_ samples: [Float]) -> Float {
        guard samples.count >= 16 else { return 0 }
        let some = stride(from: 0, to: samples.count, by: 16).map { abs(samples[$0]) }.sorted()
        return some[some.count * 995 / 1000]
    }

    /// A faint recording brought up to a normal level, as a headset's microphone in call mode can deliver one.
    public static func leveled(_ samples: [Float]) -> [Float] {
        guard samples.count > 1600 else { return samples }
        let loud = loudness(samples)
        guard loud > 0.0005, loud < 0.2 else { return samples }  // silence stays silence, and a normal level is left alone
        let gain = 0.4 / loud
        return samples.map { max(-1, min(1, $0 * gain)) }
    }

    /// The thing being said right now, from its start, or nil between two of them.
    public var sofar: [Float]? { speaking ? clip : nil }

    /// Give it each block of samples as it arrives. Returns a finished utterance when one has just ended.
    public mutating func feed(_ block: [Float], rate: Double) -> [Float]? {
        guard !block.isEmpty, rate > 0 else { return nil }
        level = (block.reduce(0) { $0 + $1 * $1 } / Float(block.count)).squareRoot()
        let loud = level > max(0.008, room * 3)
        if !speaking {
            guard loud else {
                room = room * 0.95 + level * 0.05
                lead = Array((lead + block).suffix(Int(rate * 0.3)))
                return nil
            }
            speaking = true
            clip = lead
            quiet = 0
        }
        clip += block
        quiet = loud ? 0 : quiet + Double(block.count) / rate
        let seconds = Double(clip.count) / rate
        guard quiet >= patience || seconds >= Utterances.longest else { return nil }
        defer {
            speaking = false
            quiet = 0
            clip = []
            lead = []
        }
        return seconds - quiet - 0.3 >= 0.25 ? clip : nil  // a click or a cough is not worth a transcription
    }
}

/// A word as it was heard, with the second into the clip at which it began and ended.
public typealias Word = (text: String, start: Double, end: Double)

/// Something still being said, looked at before it is finished.
public enum Sentences {
    /// How many things must be changed, dropped or added to turn one list into the other (letters of a name, words of a sentence).
    public static func edits<T: Equatable>(_ a: [T], _ b: [T]) -> Int {
        var row = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var last = row[0]
            row[0] = i + 1
            for (j, y) in b.enumerated() { (last, row[j + 1]) = (row[j + 1], min(row[j + 1] + 1, row[j] + 1, last + (x == y ? 0 : 1))) }
        }
        return row[b.count]
    }

    /// Names a speech model cannot know (a colleague, a product) put back the way the person writes them: "Anita" is Anitha.
    /// `words` is the person's own list. One heard word is taken for a listed one when four letters in five agree, so an ordinary
    /// word that close to a listed one is changed too: the list is theirs to keep short. Two heard words are never joined into a
    /// name here ("seller is" would become Sellerise): those go to the planner, which reads the sentence.
    public static func spelled(_ text: String, words: [String]) -> String {
        let known = words.map { (word: $0.trimmingCharacters(in: .whitespaces), letters: Array($0.lowercased().filter { $0.isLetter || $0.isNumber })) }.filter { $0.letters.count >= 4 }
        guard !known.isEmpty else { return text }
        return text.split(separator: " ", omittingEmptySubsequences: false).map { heard -> String in
            let letters = Array(heard.lowercased().filter { $0.isLetter || $0.isNumber })
            guard letters.count >= 4, let best = known.map({ (word: $0.word, score: 1 - Double(edits(letters, $0.letters)) / Double(max(letters.count, $0.letters.count))) }).max(by: { $0.score < $1.score }),
                  best.score >= 0.8 else { return String(heard) }
            // what came before and after the word stays: an opening quote, the comma or full stop that ended it
            let lead = heard.prefix { !$0.isLetter && !$0.isNumber }, tail = String(heard.reversed().prefix { !$0.isLetter && !$0.isNumber }.reversed())
            return String(lead) + best.word + tail
        }.joined(separator: " ")
    }

    /// Two speech models heard the same clip. The stronger one's words are taken only when both heard about as much: a model of its
    /// kind can write a fluent sentence over noise, and the quick one cannot, so a big gap means the stronger one made words up.
    public static func agree(quick: String, sharp: String) -> Bool {
        let a = quick.split(separator: " ").count, b = sharp.split(separator: " ").count
        return a > 0 && b > 0 && b <= a * 2 + 2 && a <= b * 2 + 3  // clean text drops "um" and repeats, so it may be the shorter by more
    }

    // by its middle, so a word whose edge moves a little between two hearings of the same sound stays on the same side
    private static func fresh(_ words: [Word], _ after: Double) -> [Word] { words.filter { ($0.start + $0.end) / 2 > after } }

    /// The words said after second `after`, as text.
    public static func text(_ words: [Word], after: Double) -> String { fresh(words, after).map { $0.text }.joined(separator: " ") }

    /// Words that begin a new step. After "and", one of them shows that the step before it is finished.
    static let verbs: Set<String> = ["open", "go", "search", "type", "click", "play", "close", "scroll", "write", "find", "show", "make", "take", "tell", "send",
                                     "create", "google", "switch", "launch", "start", "press", "select", "check", "read", "look", "put", "save", "copy", "paste",
                                     "move", "minimize", "hide", "pause", "stop"]

    /// The steps after second `after` that are finished and already followed by more words, each with the second it ended.
    /// `whole`: it ended as a sentence. Otherwise it ended at "then", "and then", "after that" or "and" before a new step
    /// ("open Calculator and type..."), and `end` is past those joining words.
    /// The last step is never among them: while the person is still speaking it may yet grow.
    public static func ready(_ words: [Word], after: Double) -> [(text: String, end: Double, whole: Bool)] {
        var out: [(text: String, end: Double, whole: Bool)] = [], open: [String] = []
        let fresh = fresh(words, after)
        func bare(_ i: Int) -> String { i < fresh.count ? fresh[i].text.lowercased().trimmingCharacters(in: .punctuationCharacters) : "" }
        var i = 0
        while i < fresh.count {
            open.append(fresh[i].text)
            var joiners = 0  // joining words after this one that end the step, when a word follows them
            if bare(i + 1) == "then" { joiners = 1 }
            else if bare(i + 1) == "and", bare(i + 2) == "then" { joiners = 2 }
            else if bare(i + 1) == "after", bare(i + 2) == "that" { joiners = 2 }
            else if bare(i + 1) == "and", verbs.contains(bare(i + 2)) { joiners = 1 }
            if let last = fresh[i].text.last, ".?!".contains(last), i < fresh.count - 1 {
                out.append((open.joined(separator: " "), fresh[i].end, true))
                open = []
            } else if joiners > 0, i + joiners + 1 < fresh.count {
                out.append((open.joined(separator: " "), fresh[i + joiners].end, false))
                open = []
                i += joiners
            }
            i += 1
        }
        return out
    }

    private static let dangling: Set<String> = ["and", "then", "to", "the", "a", "an", "for", "with", "on", "in", "of", "or", "but", "so", "my", "your", "that",
                                                "which", "from", "at", "by", "into", "also", "is", "are", "um", "uh"]

    /// False when the speech model left the words open: no full stop, or a last word that leads on ("A merchant, not Amazon merchant and").
    /// True proves little: the model closes most clips with a full stop, even one cut mid-sentence.
    public static func finished(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = t.last, ".?!".contains(last) else { return false }
        let word = t.split(separator: " ").last.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) } ?? ""
        return !dangling.contains(word)
    }

    private static let fillers: Set<String> = ["ok", "okay", "mm", "mhm", "hmm", "hm", "uh", "um", "yeah", "yep", "oh", "ah", "huh", "right", "so", "well",
                                               "alright", "h", "and", "the", "a", "i"]

    /// One or two words that ask for nothing ("Okay.", "Mm-hmm."). Not worth a model's time, unless they answer a question.
    public static func filler(_ text: String) -> Bool {
        let words = text.lowercased().split { !$0.isLetter }.map(String.init)
        return words.count <= 2 && words.allSatisfy { fillers.contains($0) }
    }
}

public enum Wake {
    static let greetings = ["hey", "hay", "ok", "okay", "hi", "hello", "yo", "a", "uh", "um"]  // with the ways a speech model spells a quick "hey"

    /// What was said after the name, or nil when the words do not begin with the name.
    /// A greeting before the name is fine. A name of five letters or more also counts when it is one letter off or sounds the same,
    /// because speech models spell names their own way ("Jervis", "Jarwis" or "Charvis" for "Jarvis").
    public static func command(in heard: String, name: String) -> String? {
        func plain(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        func words(_ s: String) -> [(text: String, end: String.Index)] {
            var out: [(String, String.Index)] = []
            s.enumerateSubstrings(in: s.startIndex..., options: .byWords) { word, range, _, _ in
                if let word { out.append((plain(word), range.upperBound)) }
            }
            return Array(out.drop { greetings.contains($0.0) })
        }
        func same(_ said: String, _ name: String) -> Bool {
            said == name || (name.count >= 5 && (distance(said, name) <= 1 || sound(said) == sound(name)))
        }
        let want = words(name).map(\.text)
        var said = words(heard)
        // a one-word name heard as two words ("Jar vis") is put back together
        if want.count == 1, said.count >= 2, !same(said[0].text, want[0]), same(said[0].text + said[1].text, want[0]) {
            said.replaceSubrange(0...1, with: [(want[0], said[1].end)])
        }
        guard !want.isEmpty, said.count >= want.count else { return nil }
        for (i, w) in want.enumerated() where !same(said[i].text, w) { return nil }
        return heard[said[want.count - 1].end...].trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }

    /// Roughly how a word sounds: letters that speech models swap for each other become the same letter, and vowels after the first letter go.
    static func sound(_ word: String) -> String {
        let swaps: [Character: Character] = ["w": "v", "g": "j", "z": "s", "c": "k", "q": "k"]
        var out = ""
        for (i, c) in word.replacingOccurrences(of: "ch", with: "j").replacingOccurrences(of: "sh", with: "s").enumerated() {
            let c = swaps[c] ?? c
            if (i > 0 && "aeiouyh".contains(c)) || out.last == c { continue }
            out.append(c)
        }
        return out
    }

    /// How many single-letter changes turn one word into the other.
    static func distance(_ a: String, _ b: String) -> Int {
        let b = Array(b)
        var row = Array(0...b.count)
        for (i, ca) in a.enumerated() {
            var diagonal = row[0]
            row[0] = i + 1
            for (j, cb) in b.enumerated() {
                let above = row[j + 1]
                row[j + 1] = min(above + 1, row[j] + 1, diagonal + (ca == cb ? 0 : 1))
                diagonal = above
            }
        }
        return row[b.count]
    }
}
