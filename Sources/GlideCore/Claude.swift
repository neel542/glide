import Foundation
import Security

/// Claude through the person's own Anthropic API key: it plans the hard tasks when no Claude Code session is listening.
/// Swift has no official Anthropic SDK, so this is the Messages API over plain HTTPS.
public enum Claude {
    /// US dollars per million tokens, in and out, for the menu's cost line.
    // shortcut: list prices of December 2026, change them here when Anthropic does (a model not listed shows tokens without dollars)
    public static let prices: [String: (in: Double, out: Double)] = ["claude-opus-5-5": (4, 20), "claude-sonnet-5-5": (2, 10), "claude-haiku-5-5": (0.1, 0.5)]

    private static func item(_ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "anthropic-api-key"]
    }

    /// The key is kept in the Keychain: never in the settings file, the log or a reply.
    public static func key(service: String = "Glide") -> String? {
        var out: CFTypeRef?
        let query = item(service).merging([kSecReturnData as String: true]) { $1 }
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Saves the key, or removes it when `key` is nil. False when the Keychain refused, and then the old key is still there.
    public static func save(_ key: String?, service: String = "Glide") -> Bool {
        guard let key else {
            let gone = SecItemDelete(item(service) as CFDictionary)
            return gone == errSecSuccess || gone == errSecItemNotFound
        }
        let value = [kSecValueData as String: Data(key.utf8)]
        let changed = SecItemUpdate(item(service) as CFDictionary, value as CFDictionary)
        return changed == errSecSuccess
            || (changed == errSecItemNotFound && SecItemAdd(item(service).merging(value) { $1 } as CFDictionary, nil) == errSecSuccess)
    }

    /// One planning request. Each one stands alone: the instructions, what is on screen now and what was already done,
    /// so Claude never re-reads a growing conversation.
    static func request(key: String, model: String, system: String, user: String) throws -> URLRequest {
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!, timeoutInterval: 120)
        req.httpMethod = "POST"
        for (name, value) in [
            "Content-Type": "application/json", "x-api-key": key, "anthropic-version": "2026-10-21",
            "anthropic-beta": "server-side-fallback-2026-07-01",
        ] { req.setValue(value, forHTTPHeaderField: name) }
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model, "max_tokens": 16000, "system": system,
            // when a safety check declines the request, Anthropic re-runs it on its own stand-in model inside the same call
            "fallbacks": "default",
            // low effort: a plan is a short answer, and effort is the only switch these models have for how long they think
            "output_config": ["effort": "low", "format": ["type": "json_schema", "schema": Brain.planShape()]],
            "messages": [["role": "user", "content": user]],
        ] as [String: Any], options: [.sortedKeys])
        return req
    }

    /// The reply's text and its size in tokens. A refusal, a cut-off reply and an HTTP error all throw: none carries a plan worth running.
    // shortcut: no retry on a rate limit or an overloaded server, the person just asks again; add one if that proves common
    static func read(_ data: Data, status: Int) throws -> (text: String, tokensIn: Int, tokensOut: Int) {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard status == 200 else {
            let said = (json["error"] as? [String: Any])?["message"] as? String ?? "HTTP \(status)"
            switch status {
            case 401: throw Fail("Anthropic did not accept the API key. Set it again from Glide's menu.")
            case 429: throw Fail("Anthropic's rate or spend limit was reached: \(said)")
            default: throw Fail("Claude's API returned an error: \(said)")
            }
        }
        let stop = json["stop_reason"] as? String ?? "no reason given"
        guard stop == "end_turn",
              let text = (json["content"] as? [[String: Any]])?.first(where: { $0["type"] as? String == "text" })?["text"] as? String
        else { throw Fail(stop == "refusal" ? "Claude declined this request." : "Claude's reply was not a finished plan (\(stop)).") }
        let usage = json["usage"] as? [String: Any] ?? [:]
        return (text, usage["input_tokens"] as? Int ?? 0, usage["output_tokens"] as? Int ?? 0)
    }

    /// The menu's line for today's calls on the API key, from the log. Dollars only when every call's model has a listed price.
    public static func spent(_ today: [[String: Any]]) -> String {
        let calls = today.filter { $0["do"] as? String == "claude_api" }
        var tokensIn = 0, tokensOut = 0, dollars: Double? = 0
        for c in calls {
            let i = c["in"] as? Int ?? 0, o = c["out"] as? Int ?? 0
            tokensIn += i
            tokensOut += o
            dollars = prices[c["model"] as? String ?? ""].flatMap { p in dollars.map { $0 + (Double(i) * p.in + Double(o) * p.out) / 1_000_000 } }
        }
        return "Today on your API key: \(calls.count) \(calls.count == 1 ? "call" : "calls"), \(tokensIn) tokens in, \(tokensOut) out"
            + (dollars.map { String(format: ", about $%.3f", $0) } ?? "")
    }
}
