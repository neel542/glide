import Foundation

/// Hooks Glide's tool server into AI apps. They all speak MCP, so each needs only the path to this binary and the word "mcp".
public enum Connect {
    /// The block Cursor, the Claude desktop app, Gemini CLI, Windsurf and most others take in their MCP settings file.
    public static func snippet(binary: String) -> String {
        let block: [String: Any] = ["mcpServers": ["glide": ["command": binary, "args": ["mcp"]]]]
        let data = try? JSONSerialization.data(withJSONObject: block, options: [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys])
        return String(decoding: data ?? Data(), as: UTF8.self)
    }

    /// Adds Glide to Codex's settings file, which the Codex app and its command line share. False when Glide was already in it.
    /// shortcut: an entry that is already there is left alone, even one with an old path; edit the file by hand if Glide.app moves.
    public static func codex(binary: String, file: URL) throws -> Bool {
        let old = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        if old.contains("[mcp_servers.glide]") { return false }
        // a JSON string is also a valid TOML string once "/" is left unescaped
        let path = String(decoding: try JSONSerialization.data(withJSONObject: binary, options: [.fragmentsAllowed, .withoutEscapingSlashes]), as: UTF8.self)
        let block = (old.isEmpty || old.hasSuffix("\n") ? "" : "\n") + "\n[mcp_servers.glide]\ncommand = \(path)\nargs = [\"mcp\"]\n"
        // appended in place, so the file keeps its owner, its permissions and everything already in it
        if !FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: file.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(block.utf8))
        return true
    }

    /// Registers Glide for every Claude Code session through Claude Code's own command. Returns what it printed and whether it worked.
    public static func claude(binary: String) -> (ok: Bool, output: String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        // A login shell, because an app started from the Finder does not have the PATH that `claude` is on.
        // The path travels as $0, never pasted into the command text, so no character in it can be read as shell.
        p.arguments = ["-lic", "claude mcp add --scope user glide -- \"$0\" mcp", binary]
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (false, "\(error.localizedDescription)") }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return (p.terminationStatus == 0, output)
    }

    /// One connection by name ("claude" or "codex"), answered with the line to show the person.
    public static func to(_ target: String, binary: String) -> String {
        switch target {
        case "codex":
            let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/config.toml")
            do {
                return try codex(binary: binary, file: file) ? "Codex is connected. Quit and reopen Codex to see Glide." : "Codex was already connected."
            } catch { return "Could not write Codex's settings: \(error.localizedDescription)" }
        case "claude":
            let r = claude(binary: binary)
            if r.ok { return "Claude Code is connected. New sessions will have Glide." }
            if r.output.contains("already exists") { return "Claude Code was already connected." }
            return r.output.contains("command not found") ? "Claude Code is not installed on this Mac." : "Claude Code said no: \(r.output.suffix(160))"
        default:
            return "Choose claude, codex or other."
        }
    }
}
