import Foundation

/// A learned route: a spoken trigger with {slots}, and the steps to replay with no model at all.
public struct Recipe: Codable {
    public var name: String
    public var trigger: String  // "search amazon for {query}"
    /// Each step has "do", and for click and type the "role" and "label" of the element, found again on the live screen at replay.
    public var steps: [[String: String]]
    public var uses = 0
}

public final class Recipes {
    let file: URL
    // The menu counts recipes on the main thread while a task saves one on its own, so every touch takes the lock.
    private let lock = NSLock()
    private var items: [Recipe] = []
    public var all: [Recipe] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }

    public init(file: URL) {
        self.file = file
        items = (try? JSONDecoder().decode([Recipe].self, from: Data(contentsOf: file))) ?? []
    }

    static func tidy(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: ".!?,")))
            .split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }

    /// The slot values if `request` fits `trigger`, ignoring case and end punctuation.
    // shortcut: the words must match exactly, "look up X on amazon" does not hit "search amazon for {query}"; the planner takes those, add fuzzy matching if misses are common
    public static func match(_ trigger: String, _ request: String) -> [String: String]? {
        var pattern = "^"
        var names: [String] = []
        var rest = Substring(tidy(trigger))
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            pattern += NSRegularExpression.escapedPattern(for: String(rest[..<open])) + "(.+?)"
            names.append(String(rest[rest.index(after: open)..<close]))
            rest = rest[rest.index(after: close)...]
        }
        pattern += NSRegularExpression.escapedPattern(for: String(rest)) + "$"
        let text = tidy(request)
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        var slots: [String: String] = [:]
        for (i, name) in names.enumerated() {
            guard let r = Range(m.range(at: i + 1), in: text) else { return nil }
            slots[name] = String(text[r])
        }
        return slots
    }

    public func find(_ request: String) -> (index: Int, slots: [String: String])? {
        for (i, r) in all.enumerated() {
            if let slots = Recipes.match(r.trigger, request) { return (i, slots) }
        }
        return nil
    }

    static func query(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._~"))) ?? s
    }

    /// A step with its {slots} filled in. Values going into a link are escaped so they cannot change where it points.
    public static func fill(_ step: [String: String], _ slots: [String: String]) -> [String: String] {
        var out = step
        for (key, value) in step where ["text", "url", "name"].contains(key) {
            var v = value
            for (slot, word) in slots { v = v.replacingOccurrences(of: "{\(slot)}", with: key == "url" ? query(word) : word) }
            out[key] = v
        }
        return out
    }

    /// Turns the steps that just worked into a recipe. Wherever a slot's words appear in a step they become the slot.
    public static func make(name: String, trigger: String, request: String, trail: [[String: Any]]) throws -> Recipe {
        guard !trail.isEmpty else { throw Fail("nothing has been done yet to save") }
        let hasSlots = trigger.contains("{")
        let slots = match(trigger, request)
        if hasSlots, slots == nil {
            throw Fail("the trigger must be the user's own words with {slots} in place of the parts that change. The user said: \(request)")
        }
        var steps: [[String: String]] = []
        for r in trail {
            var step: [String: String] = [:]
            for key in ["do", "role", "label", "text", "keys", "url", "name", "target"] {
                if let v = r[key] as? String, !v.isEmpty { step[key] = v }
            }
            if step["text"] == "[withheld]" { throw Fail("this task typed something private, so it is not saved as a route") }
            if step["do"] == "click", r["tier"] as? String == "vision" { step = ["do": "click", "target": step["label"] ?? ""] }
            for (slot, word) in slots ?? [:] {
                for key in ["text", "url", "name"] {
                    guard var v = step[key] else { continue }
                    for form in [word, query(word), word.replacingOccurrences(of: " ", with: "+")] {
                        v = v.replacingOccurrences(of: form, with: "{\(slot)}", options: .caseInsensitive)
                    }
                    step[key] = v
                }
            }
            steps.append(step)
        }
        return Recipe(name: name, trigger: tidy(trigger), steps: steps)
    }

    public func save(_ recipe: Recipe) {
        lock.lock()
        items.removeAll { $0.trigger.caseInsensitiveCompare(recipe.trigger) == .orderedSame }
        items.append(recipe)
        lock.unlock()
        write()
    }

    public func used(_ index: Int) {
        lock.lock()
        if items.indices.contains(index) { items[index].uses += 1 }
        lock.unlock()
        write()
    }

    private func write() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(all).write(to: file, options: .atomic)
    }
}
