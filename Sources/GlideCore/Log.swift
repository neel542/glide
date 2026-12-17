import Foundation

/// One JSON line per action, one file per day, old files dropped.
public final class Log {
    public let dir: URL
    private let lock = NSLock()  // the work queue and the socket threads both write

    public init(dir: URL, keepDays: Double = 30) {
        self.dir = dir
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let cutoff = Date().addingTimeInterval(-keepDays * 86400)
        for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where f.pathExtension == "jsonl" {
            if let d = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, d < cutoff {
                try? fm.removeItem(at: f)
            }
        }
    }

    public func write(_ entry: [String: Any]) {
        var e = entry
        let stamp = ISO8601DateFormatter().string(from: Date())
        e["t"] = stamp
        guard var data = try? JSONSerialization.data(withJSONObject: e, options: [.sortedKeys]) else { return }
        data.append(10)
        let file = dir.appendingPathComponent(stamp.prefix(10) + ".jsonl")
        lock.lock()
        defer { lock.unlock() }
        if let h = try? FileHandle(forWritingTo: file) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: data)
        } else {
            try? data.write(to: file)
        }
    }

    /// Today's entries, for the menu's small counters.
    public func today() -> [[String: Any]] {
        let file = dir.appendingPathComponent(ISO8601DateFormatter().string(from: Date()).prefix(10) + ".jsonl")
        return ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
        }
    }
}

/// What was asked and what Glide did about it, one line a request, kept on this Mac for the Activity list.
public struct History {
    public let file: URL

    public init(file: URL) {
        self.file = file
        // the list shows the newest hundred, so an old file is cut back to its last five hundred lines when Glide starts
        let lines = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n")
        if lines.count > 1000 { try? (lines.suffix(500).joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8) }
    }

    public func add(_ entry: [String: Any]) {
        var e = entry
        e["t"] = ISO8601DateFormatter().string(from: Date())
        guard var data = try? JSONSerialization.data(withJSONObject: e, options: [.sortedKeys]) else { return }
        data.append(10)
        if let h = try? FileHandle(forWritingTo: file) {
            let size = (try? h.seekToEnd()) ?? 0
            try? h.write(contentsOf: data)
            try? h.close()
            // the list shows the newest hundred and is read every two seconds while the window is open: a Mac that stays on is cut back too
            if size > 1_000_000 { _ = History(file: file) }
        } else {
            FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600])
        }
    }

    /// The newest requests, newest first.
    public func recent(_ count: Int = 100) -> [[String: Any]] {
        ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").suffix(count).reversed()
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }

    public func clear() { try? FileManager.default.removeItem(at: file) }
}
