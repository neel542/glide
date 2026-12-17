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
case "mcp":  // the tool server an AI app starts; "channel" is the Claude Code plugin, which also gets spoken requests
    runMCP(socketPath: socketPath, channel: args.contains("channel"))
case "connect":  // the menu's Connect items, for a terminal: Glide connect claude | codex | other
    let binary = Bundle.main.executablePath ?? CommandLine.arguments[0]
    print(args.count > 1 && args[1] == "other" ? Connect.snippet(binary: binary) : Connect.to(args.count > 1 ? args[1] : "", binary: binary))
    exit(0)
case "send":  // one command to the running app, for scripts and checks
    guard args.count > 1, let msg = (try? JSONSerialization.jsonObject(with: Data(args[1].utf8))) as? [String: Any] else {
        print("usage: Glide send '{\"cmd\": \"status\"}'")
        exit(2)
    }
    print(askApp(socketPath, msg))
    exit(0)
case "wake-check":  // does the speech model hear this name? Glide wake-check Friday
    exit(runWakeCheck(args.count > 1 ? args[1] : Config.load(support.appendingPathComponent("config.json")).wakeName))
case "session-check":  // does Glide start on a first easy sentence before the speaking ends? No microphone is used
    exit(runSessionCheck())
case "pause-check":  // how the speech model writes finished and unfinished words: Glide pause-check [english|many] [voice]
    exit(runPauseCheck(english: args.count < 2 || args[1] != "many", voice: args.count > 2 ? args[2] : nil))
case "hear-check":  // the two speech models on the same clips: Glide hear-check [voice ...] | Glide hear-check --files <list.tsv>
    exit(runHearCheck(Array(args.dropFirst())))
case "tricks":  // the safety test: planted instructions against the real planner and the real rules
    // a third word, "claude" or "chatgpt", plans each case with that connected AI instead of the local model: for comparing them
    exit(runTricks(args.count > 1 ? args[1] : "tricks/cases.json", config: Config.load(support.appendingPathComponent("config.json")),
                   key: args.count > 2 ? ["claude": Brain.onPlan, "chatgpt": Brain.onChatGPT][args[2]] : nil))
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
        // A real app with a window and a Dock icon. A test copy (GLIDE_HOME) stays out of the Dock and never comes to the front.
        app.setActivationPolicy(delegate.testCopy ? .accessory : .regular)
        app.run()
    }
}
