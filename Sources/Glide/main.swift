import AppKit
import GlideCore
import GlideMCP

signal(SIGPIPE, SIG_IGN)
// GLIDE_HOME lets a test run keep its settings, log and socket apart from the real ones
let support = ProcessInfo.processInfo.environment["GLIDE_HOME"].map { URL(fileURLWithPath: $0) }
    ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Glide")
try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
let socketPath = support.appendingPathComponent("glide.sock").path
let args = Array(CommandLine.arguments.dropFirst())

switch args.first {
case "mcp":  // started by Claude Code as the plugin's tool server
    runMCP(socketPath: socketPath)
case "send":  // one command to the running app, for scripts and checks
    guard args.count > 1, let msg = (try? JSONSerialization.jsonObject(with: Data(args[1].utf8))) as? [String: Any] else {
        print("usage: Glide send '{\"cmd\": \"status\"}'")
        exit(2)
    }
    print(askApp(socketPath, msg))
    exit(0)
case "tricks":  // the safety test: planted instructions against the real planner and the real rules
    exit(runTricks(args.count > 1 ? args[1] : "tricks/cases.json", config: Config.load(support.appendingPathComponent("config.json"))))
default:
    // Anything but "nobody is listening" means a Glide is there, even one too busy to answer in two seconds.
    // Starting a second one would take its socket away.
    if !askApp(socketPath, ["cmd": "status"], timeout: 2).contains("is not running") {
        print("Glide is already running.")
        exit(0)
    }
    MainActor.assumeIsolated {  // this file's top level already runs on the main thread
        let app = NSApplication.shared
        let delegate = App(support: support, socketPath: socketPath)
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
