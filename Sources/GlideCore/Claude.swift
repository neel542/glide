import Foundation
import Security

/// Claude through the person's own Anthropic API key: it plans the hard tasks when no Claude Code session is listening.
/// Swift has no official Anthropic SDK, so this is the Messages API over plain HTTPS.
public enum Claude {
    /// US dollars per million tokens, in and out, for the cost shown in the Activity list.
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

    /// Where the Claude Code command is on this Mac and the PATH it runs with (it is a Node script), asked once of the person's own login shell.
    public static let code = find("claude")

    /// A command the person installed, as their own login shell finds it, and that shell's PATH.
    static func find(_ name: String) -> (path: String, env: String)? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        // An interactive login shell, as Connect uses: nvm, npm and ~/.local/bin are usually put on the PATH in ~/.zshrc, which a plain
        // login shell does not read. The answer is marked, so whatever the shell prints as it starts cannot be taken for it.
        p.arguments = ["-lic", "printf '@@%s@@%s\\n' \"$(command -v \(name))\" \"$PATH\""]
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        guard let line = text.split(separator: "\n").last(where: { $0.hasPrefix("@@") }) else { return nil }
        let parts = line.dropFirst(2).components(separatedBy: "@@")
        guard parts.count == 2, parts[0].hasPrefix("/"), FileManager.default.isExecutableFile(atPath: parts[0]) else { return nil }
        return (parts[0], parts[1])
    }

    /// Runs a command to its end and returns what it printed. `input` is what it reads, `folder` where it runs, and after `limit`
    /// seconds it is stopped. What it prints as errors goes to `errors` when a file is given, and nowhere otherwise.
    static func launch(_ command: (path: String, env: String), _ arguments: [String], input: String = "", folder: URL = FileManager.default.temporaryDirectory,
                       errors: URL? = nil, limit: Double = 120) throws -> Data {
        let p = Process(), stdin = Pipe(), stdout = Pipe()
        p.executableURL = URL(fileURLWithPath: command.path)
        p.arguments = arguments
        p.environment = ProcessInfo.processInfo.environment.merging(["PATH": command.env]) { $1 }
        p.currentDirectoryURL = folder
        // a file, not a pipe: a pipe nobody reads fills up and the command waits on it for ever
        let said = errors.flatMap { FileManager.default.createFile(atPath: $0.path, contents: nil) ? FileHandle(forWritingAtPath: $0.path) : nil }
        (p.standardInput, p.standardOutput, p.standardError) = (stdin, stdout, said ?? FileHandle.nullDevice)
        try p.run()
        let late = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: late)
        stdin.fileHandleForWriting.write(Data(input.utf8))
        try? stdin.fileHandleForWriting.close()
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        late.cancel()
        return data
    }

    /// One plan from Claude through Claude Code: its own sign-in and the person's own plan. Nothing of Claude Code's is loaded with it:
    /// no tools, no settings, no saved session, so each call reads only the planner's instructions and the one screen.
    // shortcut: a new process per plan (about 1.5 s of each wait is its start-up) and no calling it off mid-answer; keep one running in stream mode if this becomes the daily path
    public static func viaCode(system: String, user: String, model: String, schema: [String: Any]) throws -> (text: String, tokensIn: Int, tokensOut: Int) {
        guard let code else { throw Fail("Claude Code was not found on this Mac. Install it, sign in once in a terminal, then ask again.") }
        // the folder is not the person's project: nothing there is read
        return try readCode(launch(code, ["-p", "--model", model, "--effort", "low", "--system-prompt", system, "--output-format", "json",
                                          "--json-schema", String(decoding: try JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys]), as: UTF8.self),
                                          "--tools", "", "--no-session-persistence", "--strict-mcp-config", "--setting-sources", ""], input: user))
    }

    /// Claude Code's reply to one print-mode call: the plan, and how many tokens were read and written.
    static func readCode(_ data: Data) throws -> (text: String, tokensIn: Int, tokensOut: Int) {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Fail("Claude Code did not answer. Run claude once in a terminal to check it is signed in, then ask again.")
        }
        let said = json["result"] as? String ?? ""
        if json["is_error"] as? Bool == true { throw Fail("Claude Code returned an error: \(said.prefix(200))") }
        let plan = json["structured_output"].flatMap { try? JSONSerialization.data(withJSONObject: $0) }.map { String(decoding: $0, as: UTF8.self) }
        let u = json["usage"] as? [String: Any] ?? [:]
        func n(_ key: String) -> Int { u[key] as? Int ?? 0 }
        return (plan ?? said, n("input_tokens") + n("cache_creation_input_tokens") + n("cache_read_input_tokens"), n("output_tokens"))
    }
}
