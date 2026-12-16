import Foundation

/// Cuts a live microphone stream into the separate things people say, by loudness alone.
/// Speech starts when a block is clearly louder than the room, and ends after 0.7 s of quiet.
// shortcut: a loudness gate, so steady music or a TV keeps it "speaking" and the name is missed; use FluidAudio's voice detector if real rooms need it
public struct Utterances {
    public private(set) var room: Float = 0.003  // how loud the room is with nobody talking (RMS), learned as it goes
    public private(set) var level: Float = 0  // how loud the last block was
    private var clip: [Float] = []
    private var lead: [Float] = []  // the last 0.3 s of quiet, so the first syllable is not cut off
    private var quiet = 0.0
    private var speaking = false

    public init() {}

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
        guard quiet >= 0.7 || seconds >= 15 else { return nil }
        defer {
            speaking = false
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
    // by its middle, so a word whose edge moves a little between two hearings of the same sound stays on the same side
    private static func fresh(_ words: [Word], _ after: Double) -> [Word] { words.filter { ($0.start + $0.end) / 2 > after } }

    /// The words said after second `after`, as text.
    public static func text(_ words: [Word], after: Double) -> String { fresh(words, after).map { $0.text }.joined(separator: " ") }

    /// The sentences after second `after` that are finished and already followed by more words, each with the second it ended.
    /// The last sentence is never among them: while the person is still speaking it may yet grow.
    public static func ready(_ words: [Word], after: Double) -> [(text: String, end: Double)] {
        var out: [(text: String, end: Double)] = [], open: [String] = []
        let fresh = fresh(words, after)
        for (i, w) in fresh.enumerated() {
            open.append(w.text)
            guard let last = w.text.last, ".?!".contains(last), i < fresh.count - 1 else { continue }
            out.append((open.joined(separator: " "), w.end))
            open = []
        }
        return out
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
