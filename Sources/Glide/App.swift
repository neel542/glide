import AppKit
import AVFoundation
import GlideCore
import GlideHUD
import GlideVoice
import SwiftUI

/// The app: joins the window, the menu-bar menu, the voice, the overlay, the pilot and the local socket.
@MainActor
final class App: NSObject, NSApplicationDelegate, NSMenuDelegate, ObservableObject {
    let support: URL
    let socketPath: String
    let configFile: URL
    @Published var config: Config
    let hud = HUD()
    let voice = Voice()
    let recorder = Recorder()
    let work = DispatchQueue(label: "glide.work")  // everything that plans or acts runs here, one request at a time
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    var pilot: Pilot!
    var log: Log!
    var hotkey: Hotkey?
    var presses = 0  // times the shortcut arrived, for checks
    var pressure: DispatchSourceMemoryPressure?
    var voiceReady = false
    /// The shortcut's session: every thing said is a request until the shortcut is pressed again. The menu bar icon shows it.
    /// The bird from Glide's logo, drawn by macOS in the menu bar's own colour.
    static let bird: NSImage? = {
        let image = NSImage(named: "MenuIcon") ?? NSImage(systemSymbolName: "circle.circle", accessibilityDescription: nil)
        image?.isTemplate = true
        image?.size = NSSize(width: 18, height: 18)
        image?.accessibilityDescription = "Glide"
        return image
    }()
    var hearing = false {
        didSet { item.button?.image = hearing ? NSImage(systemSymbolName: "waveform.circle.fill", accessibilityDescription: "Glide is listening") : App.bird }
    }
    var turn = 0  // goes up when "stop" or a typed request arrives, so what was said and still waits its turn is dropped
    var spoken = 0  // goes up with each thing said in a session, so only a silent session ends itself
    var utterance = 0  // goes up as each thing said ends, so a look at its words that comes back late is dropped
    /// The stronger model's reading of the thing being said, begun during its last pause: how many samples it was given, two of
    /// them to know the clip by, and the reading on its way.
    var early: (count: Int, middle: Float, last: Float, reading: Task<(text: String, words: [Word])?, Never>)?
    var voices: [Float] = []  // how loud the last things said were, to tell a far-off voice from the person's own
    var earlyBusy = false  // one such reading at a time: a speaker who pauses often does not stack them up
    var startedUntil = 0.0  // seconds into the thing being said that Glide has already started on
    var partBusy = false  // one look at the words so far at a time
    var warmedFor = -1  // the thing being said for which the screen was already loaded into the planner
    var warming = false
    var stopping = false
    var lastEscape = Date.distantPast
    var muted = false  // in a session: the microphone is closed until the button is pressed again
    var writingUntil = Date.distantPast  // while an answer of Glide's is on screen, "make it bigger" means that writing
    let warmer = DispatchQueue(label: "glide.warm")  // off the work queue: "open Chrome" never waits behind a warm-up
    @Published var shown = HUDState.idle  // what the overlay shows, which the window's ring follows
    @Published var last = ""  // the last line Glide showed, repeated in the window
    @Published var status = Status()
    @Published var typing = ""  // what is in the window's request box
    @Published var pane = "activity" { didSet { fit() } }  // which half of the window shows: what Glide did, or its settings
    var busy = 0 { didSet { syncStop() } }  // requests being worked on or waiting their turn
    @Published var overheard = ""  // the last thing the waiting microphone heard, shown in the window while it is open and kept nowhere else
    var settling = 0  // goes up each time the microphone changes under the wait for the name
    var window: NSWindow?
    var lastApp: NSRunningApplication?  // the app in front before Glide's own window: the one a request is about
    var armedUntil = Date.distantPast  // after the name alone, or a question from Glide, the next thing said is the request
    private var asked = ""  // the request in hand, shown small above its answer
    private var arrowUntil = Date.distantPast
    let testCopy = ProcessInfo.processInfo.environment["GLIDE_HOME"] != nil
    var changes = 0  // goes up whenever the overlay changes, so a delayed hide only acts if nothing happened since

    init(support: URL, socketPath: String) {
        self.support = support
        self.socketPath = socketPath
        configFile = support.appendingPathComponent("config.json")
        config = Config.load(configFile)
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        Keys.readLayout()
        log = Log(dir: support.appendingPathComponent("log"))
        if !FileManager.default.fileExists(atPath: configFile.path) {
            // A first launch. Where Option+7 types a character people need (the | of German-style keyboards), taking it as the
            // shortcut would take that character away from every app, so the shortcut starts as Option+Space there.
            if !Keys.optionSeven.isEmpty, "|[]{}\\@~".contains(Keys.optionSeven) { config.shortcut = "option+space" }
            config.save(configFile)  // so there is a file to edit
        }

        let agent = Agent(config: config, log: log) { [unowned self] ask in
            // Called from the work queue; the person answers on screen. Asked through the run loop and not the main queue,
            // which would stay blocked for as long as the question is up, freezing the overlay and the menu.
            var yes = false
            let answered = DispatchSemaphore(value: 0)
            RunLoop.main.perform(inModes: [.common]) {
                yes = MainActor.assumeIsolated { self.confirm(ask) }
                answered.signal()
            }
            answered.wait()
            return yes
        }
        agent.onTarget = { [unowned self] rect, label, kind in DispatchQueue.main.async {
            switch kind {
            case "type": self.hud.typing(in: rect, label: label)
            case "point", "circle":
                guard let rect else { return }
                if kind == "point" { self.hud.arrow(to: rect, label: label) } else { self.hud.circle(rect) }
                self.arrowUntil = Date() + 4  // the overlay stays until the mark has faded
            default: self.hud.point(at: rect, label: label)
            }
        } }
        let pilot = Pilot(agent: agent, brain: Brain(config: config), recipes: Recipes(file: support.appendingPathComponent("recipes.json")), log: log)
        pilot.onState = { [unowned self] state, text in DispatchQueue.main.async { self.show(state, text) } }
        hud.onButton = { [unowned self] kind in
            self.log.write(["do": kind == .stop ? "stop" : kind == .mic ? "mute" : "unmute", "by": "button"])
            if kind == .stop { self.ask("stop") } else { self.mute(kind == .mic) }
        }
        pilot.onSteps = { [unowned self] lines, done in DispatchQueue.main.async {
            if done > 0 { self.hud.typingDone() }  // a step just ended: if it was typing, its mark goes
            self.hud.steps(lines, done: done)
        } }
        pilot.onDone = { [unowned self] big in DispatchQueue.main.async { self.hud.finish(confetti: big) } }
        pilot.onConfig = { [unowned self] c in DispatchQueue.main.async {  // "change the model to Claude": the same two settings the menu sets
            (self.config.brain, self.config.connect) = (c.brain, c.connect)
            self.config.save(self.configFile)
        } }
        // so the person knows they were heard, why nothing happened, and how to be taken at their word
        pilot.onSkipped = { [unowned self] in DispatchQueue.main.async { MainActor.assumeIsolated {
            if self.busy <= 1 { self.flash("Heard, but not taken as said to me. Start with \"\(self.config.wakeName)\" to be sure.") }
        } } }
        pilot.brain.apps = App.appNames()
        pilot.say = { [unowned self] text in DispatchQueue.main.async { self.speak(text) } }
        // A test copy (GLIDE_HOME) never sees the real key, so a test can never spend the person's money.
        if testCopy { pilot.apiKey = { nil } }
        pilot.history = History(file: support.appendingPathComponent("history.jsonl"))
        pilot.memory = support.appendingPathComponent("memory.txt")
        self.pilot = pilot

        let work = work
        do {
            try serve(path: socketPath) { msg in
                // Claude's twice-a-second check for work must not wait behind a running task
                let cmd = msg["cmd"] as? String
                if cmd == "permissions" {  // opens the system's own request, which is what puts Glide in the list its switch lives in
                    let screen = msg["which"] as? String == "screen"
                    DispatchQueue.main.async { screen ? self.allowScreen() : self.allowAccessibility() }
                    return ["status": "ok"]
                }
                if cmd == "menu" {  // the menu as text, for checks: a script cannot open a menu-bar menu
                    return ["status": "ok", "menu": DispatchQueue.main.sync { MainActor.assumeIsolated { self.menuText() } }]
                }
                if cmd == "window" {  // opens the window, or with "png" draws it into that file without showing it, for checks
                    let png = msg["png"] as? String
                    if let pane = msg["pane"] as? String { DispatchQueue.main.sync { MainActor.assumeIsolated { self.pane = pane } } }
                    if let text = msg["hud"] as? String, let png {  // the overlay with this text instead, drawn the same way
                        // "state": the resting pill of a session as well, with its button, at the size the settings give it
                        let state = msg["state"] as? String
                        let tiff = DispatchQueue.main.sync { MainActor.assumeIsolated {
                            let factor = App.sizes.first { $0.key == self.config.overlaySize }?.factor ?? 1
                            return HUD.preview(state == "muted" ? .muted : state == "listening" ? .listening : .acting, text: text, steps: [], done: 0, size: CGSize(width: 900, height: 260),
                                               button: state == "muted" ? .muted : state == "listening" ? .mic : nil, factor: state == nil ? 1 : factor).tiffRepresentation
                        } }
                        let ok = (try? tiff.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }?.write(to: URL(fileURLWithPath: png))) != nil
                        return ["status": ok ? "ok" : "error"]
                    }
                    return ["status": DispatchQueue.main.sync { MainActor.assumeIsolated { self.openWindow(png: png) } } ? "ok" : "error"]
                }
                if cmd == "bar" {  // opens the type bar, as the menu item does; with "png", draws it to that file without showing it
                    return DispatchQueue.main.sync { MainActor.assumeIsolated {
                        guard let png = msg["png"] as? String else {
                            self.openBar()
                            return ["status": "ok", "open": self.bar.isVisible, "key": self.bar.isKeyWindow, "front": NSApp.isActive]
                        }
                        self.bar.open(hint: "Ask \(self.config.wakeName), or say what to do")
                        self.bar.orderOut(nil)
                        guard let view = self.bar.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return ["status": "error"] }
                        view.cacheDisplay(in: view.bounds, to: rep)
                        return ["status": (try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: png))) != nil ? "ok" : "error"]
                    } }
                }
                if cmd == "question", let png = msg["png"] as? String {  // the question before a send, drawn into that file without being shown or asked
                    return DispatchQueue.main.sync { MainActor.assumeIsolated {
                        let p = AskPanel.make("Send it?", "Click \"Send\" in Google Chrome\nThis looks like it sends, deletes, pays or posts, and may not be undoable.", yes: "Yes, send it", alwaysFor: nil,
                                              forever: msg["once"] != nil ? nil : "Always allow: Glide will send in web.whatsapp.com without asking again. Undo it in the menu, under Safety.")
                        guard let view = p.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return ["status": "error"] }
                        view.cacheDisplay(in: view.bounds, to: rep)
                        return ["status": (try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: png))) != nil ? "ok" : "error"]
                    } }
                }
                if cmd == "hud" {  // is the overlay really on screen? The app's own answer, for checks
                    return DispatchQueue.main.sync { MainActor.assumeIsolated {
                        if self.testCopy, msg["press"] != nil, let b = self.hud.button { self.hud.onButton?(b) }  // a test copy only: the pill's button, pressed
                        return ["status": "ok", "hidden": NSApp.isHidden, "active": NSApp.isActive, "shown": "\(self.shown)", "stop": self.hud.button == .stop, "mic": self.hud.button == .mic ? "on" : self.hud.button == .muted ? "muted" : "",
                                "size": self.config.overlaySize, "text": self.last.count]
                    } }
                }
                if cmd == "wake" {  // is the wait for the name alive? Numbers only, never words
                    return DispatchQueue.main.sync { MainActor.assumeIsolated {
                        let w = self.voice.waiting
                        return ["status": "ok", "on": self.config.wake, "running": w.running, "blocks": w.blocks, "level": w.level, "room": w.room]
                    } }
                }
                if cmd == "status" {  // with the app's own part: does it hold the shortcut, how often did it arrive, is a session on
                    var reply = work.sync { pilot.command(msg) }
                    let (held, presses, hearing) = DispatchQueue.main.sync { MainActor.assumeIsolated { (self.hotkey != nil, self.presses, self.hearing) } }
                    reply["shortcut"] = held
                    reply["presses"] = presses
                    reply["speech"] = self.voice.isSharp ? "two models" : "quick model only"  // has the stronger speech model loaded?
                    reply["strong"] = self.voice.isBest ? "full" : self.voice.isSharp ? "small" : "none"  // which stronger model is loaded
                    reply["hearing"] = hearing
                    // are the two commands there for this app to call? (which one is used is "connect" in the settings)
                    reply["plan"] = Claude.code != nil
                    reply["chatgpt"] = ChatGPT.code != nil
                    return reply
                }
                if self.testCopy, cmd == "hear_clip", let path = msg["path"] as? String {
                    // A test copy only: a recording read as the microphone's would be, first a quarter second into the pause
                    // after it and then, when the pause has run out, as the finished thing said. Answers with the words and the wait.
                    guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path)),
                          let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
                          (try? file.read(into: buffer)) != nil, let channel = buffer.floatChannelData?[0] else { return ["status": "error", "detail": "cannot read \(path)"] }
                    let rate = file.processingFormat.sampleRate, pause = msg["pause"] as? Double ?? 0.9
                    let clip = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
                    let quiet = { (seconds: Double) in [Float](repeating: 0, count: Int(rate * seconds)) }
                    if msg["early"] as? Bool != false {
                        DispatchQueue.main.sync { MainActor.assumeIsolated { self.readEarly(clip + quiet(0.25), rate) } }
                    }
                    Thread.sleep(forTimeInterval: max(0, pause - 0.25))
                    // read only: nothing is asked of a planner and nothing shows on screen
                    let done = DispatchSemaphore(value: 0)
                    nonisolated(unsafe) var reply: [String: Any] = [:]
                    Task { @MainActor in
                        let begun = self.early, t0 = CFAbsoluteTimeGetCurrent()
                        self.early = nil
                        let r = await self.reading(of: clip + quiet(pause), rate, sharp: true, begun: begun)
                        reply = ["status": "ok", "text": r.heard?.text ?? "", "early": r.early, "ms": Int((CFAbsoluteTimeGetCurrent() - t0) * 1000),
                                 "model": self.voice.isBest ? "full" : self.voice.isSharp ? "small" : "quick"]
                        done.signal()
                    }
                    done.wait()
                    return reply
                }
                if self.testCopy, cmd == "call" || cmd == "hear" {  // a test copy only, which never opens a microphone: the shortcut, and a thing said in its session (or, with "typed", typed)
                    return DispatchQueue.main.sync { MainActor.assumeIsolated {
                        if cmd == "call" { self.call() } else if msg["typed"] as? Bool == true { self.ask(msg["text"] as? String ?? "") } else { self.said(msg["text"] as? String ?? "", session: true) }
                        return ["status": "ok", "hearing": self.hearing, "bar": self.bar.isVisible]
                    } }
                }
                if cmd == "ask", let text = msg["text"] as? String {  // asked over the socket: its answer shows under the request, as a typed one does
                    DispatchQueue.main.async { MainActor.assumeIsolated { self.asked = text; self.hud.question("") } }
                }
                return cmd == "next_request" ? pilot.poll() : work.sync { pilot.command(msg) }
            }
        } catch {
            log.write(["do": "socket", "status": "error", "detail": error.localizedDescription])
        }

        item.button?.image = App.bird
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        NSApp.mainMenu = mainMenu()

        voice.onLevel = { [unowned self] level in self.hud.level(level) }
        hud.size = App.factor(config.overlaySize)
        // A test copy (GLIDE_HOME) never takes the shortcut: with the real Glide also running, both would act on the same words.
        if !testCopy { armShortcut() }
        // Escape twice in a row stops whatever Glide is doing, from any app: the way out while a burst of clicks holds the pointer.
        // Only that one key is looked at, and nothing typed is kept.
        // shortcut: two Escape steps of Glide's own inside 0.4 s would stop it too; no plan does that today
        NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [unowned self] e in
            guard e.keyCode == 53 else { return }
            MainActor.assumeIsolated {
                if Date().timeIntervalSince(self.lastEscape) < 0.4, self.busy > 0 || [.thinkingClaude, .acting, .waiting].contains(self.shown) {
                    self.log.write(["do": "stop", "by": "escape"])
                    self.ask("stop")
                }
                self.lastEscape = Date()
            }
        }
        Task {
            do {
                // the very first launch compiles the speech models, about 20 seconds, once. The voice that speaks is only loaded when replies are spoken.
                try await voice.prepare(english: config.speech == "english", speaking: config.speak)
                voiceReady = true
                wait()
                // The stronger speech model writes each finished thing said. It is fetched once (about 590 MB) and until it is
                // there, and whenever it cannot be had, the quick model does it alone. A test copy has no microphone to hear with.
                // (GLIDE_HEAR lets a test copy load it too, to be played recordings over its socket.)
                if !testCopy || ProcessInfo.processInfo.environment["GLIDE_HEAR"] != nil, config.speech == "english" { await sharpen() }
            } catch {
                log.write(["do": "voice", "status": "error", "detail": "\(error)"])
            }
        }

        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [unowned self] in
            self.log.write(["do": "memory", "status": "pressure"])
            self.flash("Memory is tight. Closing a heavy app will keep Glide fast.")
        }
        source.resume()
        pressure = source

        let me = ProcessInfo.processInfo.processIdentifier
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != me { lastApp = front }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [unowned self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { if let app, app.processIdentifier != me { self.lastApp = app } }
        }
        // A change of input stops the microphone, and the wait for the name with it. A Bluetooth headset does this to itself
        // a moment after its microphone opens (it switches to its call mode), so start again only once it has settled.
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [unowned self] _ in
            MainActor.assumeIsolated {
                self.settling += 1
                let tag = self.settling
                self.log.write(["do": "wake", "status": "microphone changed"])
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { if tag == self.settling { self.wait() } } }
            }
        }
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [unowned self] _ in
            MainActor.assumeIsolated { if self.window?.isVisible == true { self.refresh() } }
        }
        // Started by a person, the window opens. Started with --background (a restart after an update), it stays out of the way.
        if !testCopy, !CommandLine.arguments.contains("--background") { openWindow() }
    }

    /// So a quit can be told from a crash or a kill afterwards: those leave no line.
    func applicationWillTerminate(_ note: Notification) { log.write(["do": "quit"]) }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        openWindow()  // a click on the Dock icon
        return false
    }

    // MARK: window

    @objc func openGlide() { openWindow() }

    /// Opens Glide's window. With `png` it is drawn into that file without being shown, so a check can look at it.
    @discardableResult
    func openWindow(png: String? = nil) -> Bool {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 640), styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "Glide"
            w.titlebarAppearsTransparent = true
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.appearance = NSAppearance(named: .darkAqua)
            let glass = NSVisualEffectView()  // the same dark glass as the overlay's pill
            glass.material = .hudWindow
            glass.blendingMode = .behindWindow
            glass.state = .active
            let host = NSHostingView(rootView: MainView(app: self))
            host.frame = glass.bounds
            host.autoresizingMask = [.width, .height]
            glass.addSubview(host)
            w.contentView = glass
            w.center()
            w.setFrameAutosaveName("Glide")
            window = w
        }
        status.hasKey = pilot.apiKey() != nil
        refresh()
        guard let png else {
            window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return true
        }
        guard let view = window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.layoutSubtreeIfNeeded()
        view.cacheDisplay(in: view.bounds, to: rep)
        return (try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: png))) != nil
    }

    func refresh() {
        var s = status
        s.claude = pilot.claudeConnected
        s.accessibility = AXIsProcessTrusted()
        s.microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        s.sight = CGPreflightScreenCaptureAccess()
        let rows = pilot.history?.recent() ?? []
        let iso = ISO8601DateFormatter(), clock = DateFormatter()
        clock.dateFormat = "d MMM, h:mm a"
        var spent = 0.0
        s.entries = rows.enumerated().map { i, e in
            let ms = e["ms"] as? Int ?? 0, usd = e["usd"] as? Double, at = (e["t"] as? String).flatMap(iso.date)
            if let usd, let at, Calendar.current.isDateInToday(at) { spent += usd }
            return Entry(id: rows.count - i, time: at.map(clock.string) ?? "", asked: e["asked"] as? String ?? "", said: e["said"] as? String ?? "",
                         by: e["by"] as? String ?? "", status: e["status"] as? String ?? "",
                         took: (ms < 1000 ? "\(ms) ms" : String(format: "%.1f s", Double(ms) / 1000)) + (usd.map { String(format: "  $%.4f", $0) } ?? ""),
                         steps: (e["steps"] as? [String] ?? []).joined(separator: "  \u{2192}  "))
        }
        s.spentToday = spent
        status = s
        fit()
        let brain = pilot.brain, url = config.localURL
        DispatchQueue.global().async {  // asks LM Studio, which takes half a second when it is not running
            let models = brain.models(at: url)
            // and the two commands a connected AI is reached through: found once, and asked whether they are signed in
            let claude = Claude.code == nil ? "Claude (install Claude Code first)" : "Claude"
            let chatgpt = ChatGPT.code == nil ? "ChatGPT (install the ChatGPT app first)"
                : ChatGPT.signedIn ? "ChatGPT" : "ChatGPT (sign in to the ChatGPT app first)"
            DispatchQueue.main.async { MainActor.assumeIsolated {
                if self.status.models != models { self.status.models = models }
                if self.status.claudePlan != claude { self.status.claudePlan = claude }
                if self.status.chatgpt != chatgpt { self.status.chatgpt = chatgpt }
            } }
        }
    }

    /// The window is as tall as what it shows: the list gets room, the settings only their rows. Its top edge stays where it is.
    func fit() {
        guard let w = window else { return }
        var height: CGFloat = status.entries.isEmpty ? 250 : 640  // an empty list is one line, not a tall blank
        if pane == "settings" {
            // measured on the drawn window: the columns start 158 points down, each section takes 55 points and 37 a row
            let (left, right) = settingsColumns
            func tall(_ sections: [Int]) -> CGFloat { sections.reduce(0) { $0 + 55 + 37 * CGFloat($1) } }
            height = 158 + max(tall(left), tall(right))
        }
        var f = w.frame
        guard abs(f.height - height) > 1 else { return }
        f.origin.y += f.height - height
        f.size.height = height
        w.setFrame(f, display: true, animate: w.isVisible)
    }

    /// The rows of each settings section, left column then right, under the same conditions the window shows them.
    var settingsColumns: (left: [Int], right: [Int]) {
        let thinks = 3 + (config.brain == "connected" ? 0 : 1) + (status.hasKey ? 1 : 0)  // mode, connected AI, local model, key, model on the key
        let voice = 6 + (config.wake ? 1 + (overheard.isEmpty ? 0 : 1) : 0)  // shortcut, listen, name, last heard, speak, hearing, names, ignore
        let needs = [status.accessibility, status.microphone, status.sight].filter { !$0 }.count
        let safety = App.switches.count + (config.alwaysAllow.isEmpty ? 0 : 1)
        let teach = 1 + (pilot.recipes.all.isEmpty ? 0 : 1)  // teach, and the saved tasks once there are some
        return ([thinks, voice], (needs > 0 ? [needs] : []) + [safety, 1, teach])  // then overlay
    }

    /// The one line at the top of the window: what Glide is doing, or what it needs before it can do anything.
    var headline: String {
        switch shown {
        case .listening: return "Listening"
        case .thinkingLocal: return "Thinking on this Mac"
        case .thinkingClaude: return "Asking \(config.connect == "chatgpt" ? "ChatGPT" : "Claude")"
        case .acting: return "Working"
        case .waiting: return "Waiting for you"
        default: break
        }
        if !status.accessibility { return "Turn on Accessibility so Glide can click and type" }
        // what is missing before anything can be planned: a local model, or an AI to connect
        let nothingConnected = config.connect.isEmpty && !status.hasKey && !status.claude
        if config.brain == "connected", nothingConnected { return "Pick a connected AI in Settings" }
        if status.models.isEmpty, config.brain == "local" || (config.brain == "auto" && nothingConnected) {
            return config.brain == "local" ? "Open LM Studio and load a model" : "Open LM Studio and load a model, or pick a connected AI in Settings"
        }
        return "Press \(Hotkey.label(config.shortcut)), then say or type it" + (config.wake ? ", or say \"\(config.wakeName)\"" : "")
    }

    /// A two-way link from a control in the window to one setting, saved as it changes.
    func bind<T>(_ key: WritableKeyPath<Config, T>) -> Binding<T> {
        Binding(get: { self.config[keyPath: key] }, set: {
            self.config[keyPath: key] = $0
            self.save()
        })
    }

    /// The menus every Mac app has. Paste, Close and Quit come from here.
    func mainMenu() -> NSMenu {
        let bar = NSMenu()
        func add(_ title: String, _ items: [(String, Selector?, String)]) {
            let m = NSMenu(title: title)
            for (name, action, key) in items {
                m.addItem(name.isEmpty ? .separator() : NSMenuItem(title: name, action: action, keyEquivalent: key))
            }
            let top = NSMenuItem()
            top.submenu = m
            bar.addItem(top)
        }
        add("Glide", [("Open Glide", #selector(openGlide), "0"), ("", nil, ""), ("Hide Glide", #selector(NSApplication.hide(_:)), "h"),
                      ("Quit Glide", #selector(NSApplication.terminate(_:)), "q")])
        add("Edit", [("Undo", Selector(("undo:")), "z"), ("Redo", Selector(("redo:")), "Z"), ("", nil, ""), ("Cut", #selector(NSText.cut(_:)), "x"),
                     ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")])
        add("Window", [("Close", #selector(NSWindow.performClose(_:)), "w"), ("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")])
        return bar
    }

    // MARK: requests

    /// One request, however it arrived: spoken after the shortcut, spoken after the name, or typed.
    /// `inTurn`: said during a listening session, so it waits behind the task in hand. Anything typed replaces that task.
    /// `overheard`: said in a session without the name, so it may not be for Glide: nothing lights up until the planner says it is.
    func ask(_ text: String, inTurn: Bool = false, overheard: Bool = false, spoken: Bool = false) {
        if restyle(text) { return }
        armedUntil = .distantPast
        let stop = Pilot.isStop(text)
        if !inTurn || stop { turn += 1 }
        // A new request replaces the one in hand, and "stop" only ends it.
        // (an AI app driving Glide over the socket shows as acting or waiting with nothing of Glide's own running)
        let running = busy > 0 || [.thinkingClaude, .acting, .waiting].contains(shown)
        if !inTurn || stop, running { pilot.cancel() }
        if stop {
            stopping = true  // the button goes at once, though the model may take a moment to come back
            syncStop()
            let pilot = pilot!
            work.async { pilot.forgetQuestion() }
            return flash(running ? "Stopped." : "Okay.")  // "wait" with nothing running is still answered
        }
        // Asked with Glide's own window in front: the request is about the app behind it, so that app comes back first.
        let back = NSApp.isActive
        if back {  // the window steps aside and the app behind it comes forward. Never NSApp.hide: that hides the overlay too.
            window?.orderOut(nil)
            if !(lastApp.map { !$0.isTerminated && $0.activate() } ?? false) { NSApp.deactivate() }
        }
        let waits = inTurn && busy > 0, mine = turn
        if !waits { begin(text, quiet: overheard) }
        let pilot = pilot!
        busy += 1
        work.asyncAfter(deadline: .now() + (back ? 0.4 : 0)) {
            // Its turn has come. It shows and runs now, unless "stop" or a typed request arrived while it waited.
            if waits, !DispatchQueue.main.sync(execute: { MainActor.assumeIsolated {
                if mine == self.turn { self.begin(text, quiet: overheard) } else { self.busy -= 1 }
                return mine == self.turn
            } }) { return }
            let reply = pilot.handle(text, heard: overheard, spoken: spoken)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self.busy -= 1
                if self.hearing { self.warm() }  // what was just done changed the screen: load it now, before the next thing is said
                if reply["status"] as? String == "ask_user", let question = reply["say"] as? String, self.config.wake || self.hearing { self.arm(question, for: 20) }
            } }
        }
    }

    private func begin(_ text: String, quiet: Bool = false) {
        stopping = false
        asked = text
        hud.question("")
        guard quiet else { return show(.thinkingLocal, text) }
        changes += 1  // the words stay in the pill as they were heard, and nothing else changes yet
        hud.steps([], done: 0)
        hud.text(text)
        set(.listening)
    }

    static let inks: [String: NSColor] = ["red": .systemRed, "yellow": .systemYellow, "green": .systemGreen, "blue": .systemBlue, "orange": .systemOrange,
                                          "pink": .systemPink, "purple": .systemPurple]

    /// "Write that in red", "make it way bigger", "get rid of that": said while Glide's own writing is on screen, the words are
    /// about that writing, so it changes at once and no model is asked. With nothing of Glide's showing they are an ordinary request.
    func restyle(_ text: String) -> Bool {
        guard busy == 0, Date() < writingUntil, !last.isEmpty, let change = Pilot.restyle(text) else { return false }
        log.write(["do": "restyle"])
        switch change {
        case .clear:
            writingUntil = .distantPast
            changes += 1
            rest()
            return true
        case .ink(let name): hud.ink = App.inks[name]  // white is nil: the usual ink
        case .bigger, .smaller:
            let now = App.sizes.firstIndex { $0.key == config.overlaySize } ?? 2
            config.overlaySize = App.sizes[min(max(now + (change == .bigger ? 1 : -1), 0), App.sizes.count - 1)].key
            save()
            hud.size = App.factor(config.overlaySize)
        }
        changes += 1
        hud.text(last, written: true)  // the same words again, in the new ink or size
        if shown == .idle || shown == .listening { set(.acting) }
        writingUntil = Date() + hud.readTime
        hide(after: hud.readTime)
        return true
    }

    /// Loads the screen in front into the local planner while nothing is being asked, so the next plan has only the request to read.
    func warm() {
        guard busy == 0, !warming, config.brain != "connected", let pilot else { return }
        warming = true
        let warmer = warmer
        work.async {
            (pilot.agent.tabs, pilot.agent.reading) = (false, false)  // what most requests read, so the next plan finds this list already loaded
            let screen = pilot.agent.read()
            warmer.async {
                pilot.brain.warm(screen: screen)
                DispatchQueue.main.async { MainActor.assumeIsolated { self.warming = false } }
            }
        }
    }

    lazy var bar: TypeBar = {
        let bar = TypeBar()
        bar.onSend = { [unowned self] text in
            self.log.write(["do": "heard", "by": "typing", "chars": text.count])
            if self.recorder.isRecording { return self.learned(text) }  // the name of the task being taught
            self.ask(text)
        }
        bar.onClose = { [unowned self] in if self.hearing, self.shown == .idle { self.rest() } }  // the pill takes over from the bar
        return bar
    }()

    /// The type bar comes up over whatever app is in front; the same key or menu item closes it again.
    @objc func openBar() {
        if bar.isVisible { return bar.orderOut(nil) }
        bar.open(hint: "Ask \(config.wakeName), or say what to do")
    }

    func typed() {
        let text = typing.trimmingCharacters(in: .whitespacesAndNewlines)
        typing = ""
        if text.isEmpty { return }
        log.write(["do": "heard", "by": "typing", "chars": text.count])
        ask(text)
    }

    // MARK: waiting for the name

    /// Opens the microphone to wait for the name, or closes it when that is switched off. Safe to call at any time.
    func wait() {
        guard hearing && !muted || config.wake && !hearing, voiceReady, !testCopy, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return voice.stopWaiting() }
        do {
            let part: (([Float], Double) -> Void)? = hearing ? { [unowned self] clip, rate in MainActor.assumeIsolated { self.partial(clip, rate) } } : nil
            let pause: (([Float], Double, Int) -> Void)? = hearing ? { [unowned self] clip, rate, tag in MainActor.assumeIsolated { self.paused(clip, rate, tag) } } : nil
            try voice.startWaiting(partial: part, pause: pause) { [unowned self] clip, rate in MainActor.assumeIsolated { self.heard(clip, rate) } }
            log.write(["do": "wake", "status": "waiting"])
        } catch {
            log.write(["do": "wake", "status": "no microphone: \(error)"])
        }
    }

    func setWake(_ on: Bool) {
        config.wake = on
        save()
        log.write(["do": "wake", "on": on])
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if on, mic == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in DispatchQueue.main.async { MainActor.assumeIsolated { self.wait() } } }
        } else if on, mic != .authorized {
            flash("The microphone is off for Glide. Turn it on in System Settings, Privacy & Security, Microphone.")
        }
        wait()
    }

    @objc func toggleWake() { setWake(!config.wake) }

    /// The overlay's sizes, smallest first. The first is the size it was first built at, which read as too small on a desk monitor.
    static let sizes: [(key: String, title: String, factor: CGFloat)] = [("small", "Small", 1), ("medium", "Medium", 1.3), ("large", "Large", 1.6), ("huge", "Extra large", 2)]
    static func factor(_ key: String) -> CGFloat { sizes.first { $0.key == key }?.factor ?? 1.6 }

    func setOverlaySize(_ key: String) {
        config.overlaySize = key
        save()
        hud.size = App.factor(key)
        if busy == 0 { flash("This is the \(App.sizes.first { $0.key == key }?.title.lowercased() ?? key) size") }  // shown at once, in the size picked
    }

    func setShortcut(_ chord: String) {
        config.shortcut = chord
        save()
        if !testCopy { armShortcut() }
    }

    /// Something was just said near the microphone. It is turned into text on this Mac. In the shortcut's session it is a request;
    /// otherwise it is dropped unless it starts with the name.
    func heard(_ clip: [Float], _ rate: Double) {
        guard hearing || config.wake else { return }
        utterance += 1
        let session = hearing, armed = Date() < armedUntil, from = startedUntil
        startedUntil = 0
        let busy = !(armed || shown == .idle)  // with a task, a question or a message: by name, only "stop" gets through then
        let begun = early, t0 = CFAbsoluteTimeGetCurrent()
        early = nil
        Task {
            // what is acted on is written by the stronger model; words only listened to for the name stay with the quick one
            let (heard, reused) = await reading(of: clip, rate, sharp: session || armed, begun: session ? begun : nil)
            let text = Sentences.spelled((heard?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines), words: config.words)
            let loud = Utterances.loudness(clip)
            // How the microphone delivered it, in numbers and never in words: a faint voice, a loud room or a clipped signal
            // can then be told apart from a speech model that simply wrote it wrong.
            let dB = { (x: Float) in Int((20 * log10(max(x, 1e-5))).rounded()) }
            log.write(["do": "clip", "seconds": (Double(clip.count) / rate * 10).rounded() / 10, "rate": Int(rate), "chars": text.count,
                       "ms": Int((CFAbsoluteTimeGetCurrent() - t0) * 1000), "early": reused, "model": voice.isBest ? "full" : voice.isSharp ? "small" : "quick",
                       "peak": dB(clip.reduce(0) { max($0, abs($1)) }), "level": dB((clip.reduce(0) { $0 + $1 * $1 } / Float(max(clip.count, 1))).squareRoot()),
                       "voice": dB(loud), "room": dB(voice.waiting.room)])
            let named = Wake.command(in: text, name: config.wakeName)
            // a first sentence started while the rest was still being said is taken off the front
            let left = from > 0 ? Sentences.spelled(Sentences.text(heard?.words ?? [], after: from), words: config.words) : text
            let request = left.isEmpty ? nil : named ?? (session || armed ? left : nil)
            // While the window is open the person is setting this up: show what was heard, so a name the speech model spells
            // another way can be seen and fixed, and count it in the log (its length, never its words).
            if window?.isVisible == true {
                overheard = text
                log.write(["do": "overheard", "seconds": (Double(clip.count) / rate * 10).rounded() / 10, "chars": text.count, "name": named != nil])
            }
            // Far quieter than everything else said into this microphone: someone across the room, or the person turned away to talk
            // to somebody else. (17 Dec 2026: two clips 14 and 17 dB under the rest were taken as requests and answered.)
            let usual = voices.sorted()
            if session, named == nil, !armed, config.skipOthers, !AskPanel.isUp, usual.count >= 3, loud < usual[usual.count / 2] / 4 {
                log.write(["do": "skipped", "chars": left.count, "by": "faint"])
                return live("")
            }
            voices = Array((voices + [loud]).suffix(20))
            // "Okay.", "Mm-hmm.": nothing is asked, so no model is. Unless Glide is waiting for an answer, where one word can be it.
            // ("Right." between spoken arrow keys is the key)
            if session, named == nil, !armed, config.skipOthers, !AskPanel.isUp, Sentences.filler(left), !(pilot.steering && left.lowercased().contains("right")) {
                log.write(["do": "skipped", "chars": left.count, "by": "filler"])
                return live("")
            }
            if let request { said(request, session: session, busy: busy, direct: named != nil) } else { live("") }
        }
    }

    /// The stronger model starts on the words a quarter second into the pause that may end them, so its 0.8 s are spent while
    /// Glide waits for the pause to run out. If the speaker goes on instead, this reading is simply not used.
    func readEarly(_ clip: [Float], _ rate: Double) {
        // (a clip past one 35 s window takes a window's time for every 30 s of it: read once, when it has ended)
        guard voice.isSharp, !earlyBusy, !clip.isEmpty, clip.count <= Int(rate * 35) else {
            // the reading still running is of an earlier pause: it must not stand in for a clip with more words after it
            return early = nil
        }
        earlyBusy = true
        early = (clip.count, clip[clip.count / 2], clip[clip.count - 1], Task {
            let heard = try? await voice.hear(clip, rate: rate, sharp: true)
            earlyBusy = false
            return heard
        })
    }

    /// The words of a finished clip, written by the stronger model when `sharp`. A reading begun during the pause stands for it
    /// when the clip is that same sound with silence after it.
    func reading(of clip: [Float], _ rate: Double, sharp: Bool, begun: (count: Int, middle: Float, last: Float, reading: Task<(text: String, words: [Word])?, Never>)?) async -> (heard: (text: String, words: [Word])?, early: Bool) {
        if let b = begun, b.count <= clip.count, clip.count - b.count < Int(rate * 2), clip[b.count / 2] == b.middle, clip[b.count - 1] == b.last,
           let heard = await b.reading.value {
            return (heard, true)
        }
        return (try? await voice.hear(clip, rate: rate, sharp: sharp), false)
    }

    /// A quarter second into a pause. A request Glide knows by heart ("open Chrome") ends after a short pause, and words the speech
    /// model left open ("open four windows and") are given longer, so one request is not cut in two.
    // Measured (Glide pause-check): the speech model closes 45 of 64 clips cut mid-sentence with a full stop, so a full stop proves
    // nothing and never shortens the pause. What it leaves open was unfinished every time (0 of 10 whole sentences).
    func paused(_ clip: [Float], _ rate: Double, _ tag: Int) {
        guard hearing else { return }
        readEarly(clip, rate)
        let long = clip.count > Int(rate * 20)  // how a long dictation ends is in its last words: it is not read from its start at every pause
        Task {
            guard let heard = try? await voice.hear(long ? Array(clip.suffix(Int(rate * 12))) : clip, rate: rate) else { return }
            let left = long ? heard.text : Sentences.text(heard.words, after: startedUntil)
            // (16 Dec 2026: 0.45, 0.7 and 1.1 s cut the person off in the middle of a thought. A person thinking aloud pauses longer than that.)
            voice.end(after: Pilot.needsNoThought(left) ? 0.5 : Sentences.finished(heard.text) ? 0.9 : 1.6, pause: tag)
        }
    }

    /// A second or so into something being said in a session. The words so far show at once, and a first sentence that needs
    /// no thought ("Open Chrome.") is started now, while the rest is still being said.
    func partial(_ clip: [Float], _ rate: Double) {
        guard hearing, !partBusy else { return }
        partBusy = true
        let mine = utterance
        if warmedFor != mine {
            warmedFor = mine
            warm()
        }
        let long = clip.count > Int(rate * 20)  // and its words so far are shown from its last ones
        Task {
            let heard = try? await voice.hear(long ? Array(clip.suffix(Int(rate * 12))) : clip, rate: rate)
            partBusy = false
            guard let heard, hearing, mine == utterance, !heard.text.isEmpty else { return }
            if long { return live(heard.text) }
            for step in Sentences.ready(heard.words, after: startedUntil) {
                // Only what needs no model, and only in order: "open Calculator" starts at "open Calculator and...".
                // A longer instruction is understood whole: cut up, "his channel" and "the second one" would lose what they point at.
                guard Pilot.needsNoThought(step.text, whole: step.whole) else { break }
                startedUntil = step.end
                said(step.text, session: true, direct: true)
            }
            live(startedUntil > 0 ? Sentences.text(heard.words, after: startedUntil) : heard.text)
        }
    }

    /// The words being said, shown as they come: in the bar while it is open, else in the pill. Never over a task's own lines.
    func live(_ words: String) {
        if bar.isVisible { return bar.hint(words.isEmpty ? "Listening. Say it, or type it" : String(words.suffix(64))) }
        guard hearing, busy == 0 else { return }
        if words.isEmpty { return rest() }
        changes += 1  // an answer still on screen gives way to what is being said now
        hud.question("")
        hud.steps([], done: 0)
        hud.text(words)
        set(.listening)
    }

    /// A request that was spoken. In a session it waits its turn behind the task in hand; by name, only "stop" interrupts one.
    /// `direct`: the name was used, or the words are a step Glide knows by heart, so they are for Glide beyond doubt.
    func said(_ request: String, session: Bool, busy: Bool = false, direct: Bool = false) {
        // a session that ended meanwhile hears nothing more, and neither does a muted one: words still being turned into text when the button was pressed are dropped
        guard session ? hearing && !muted : !busy || Pilot.isStop(request) else { return }
        log.write(["do": "heard", "by": session ? "shortcut" : "name", "chars": request.count])
        // The question before a risky step takes a spoken answer as well as a click: "yes" or the step's own word, "no" or "don't".
        // (not when a call or a video may be what was heard: "okay" from a speaker is not the person's yes)
        if AskPanel.isUp, direct || !(config.skipOthers && Others.mayBeHeard()), let yes = Pilot.answer(request) {
            let always = yes && Pilot.isAlways(request)
            log.write(["do": "answered", "by": "voice", "yes": yes, "always": always])
            AskPanel.spoken(yes, always: always)
            // "No, go back instead": the no is taken, and the whole thing said is the next request
            if yes || request.split(whereSeparator: { !$0.isLetter }).count <= 4 { return }
        }
        if request.isEmpty { return arm("Yes?", for: 8) }
        if recorder.isRecording { return learned(request) }
        if session, Pilot.isGoodbye(request) { return hangUp("Stopped listening.") }
        if session, Pilot.isMute(request) {
            log.write(["do": "mute", "by": "voice"])
            return mute(true)
        }
        if session {
            bar.orderOut(nil)  // it was said, so the keyboard goes back to the app in front
            quietEnds()
        }
        // Words in a session the person opened are theirs unless something else may be talking: a call or a dictation tool on the
        // microphone, or sound from speakers. Only then is the planner asked whether they were meant for Glide.
        ask(request, inTurn: session, overheard: session && !direct && config.skipOthers && Others.mayBeHeard(), spoken: true)
    }

    /// The apps installed here, by the names people say. They go to the local planner with a spoken request, so a name the speech
    /// model got wrong can be read right.
    static func appNames() -> [String] {
        let folders = ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"]
        let names = folders.flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }.filter { $0.hasSuffix(".app") }.map { String($0.dropLast(4).prefix(40)) }
        return Array(Set(names).sorted().prefix(150))
    }

    /// Shows that the next thing said is taken as the request, with no name needed.
    func arm(_ line: String, for seconds: Double) {
        armedUntil = Date() + seconds
        changes += 1
        hud.steps([], done: 0)
        hud.text(line)
        set(.listening)
        hide(after: seconds)
    }

    // MARK: overlay

    func set(_ state: HUDState) {
        shown = state == .stopped ? .idle : state
        // A hidden app shows none of its windows, the overlay included, and Hide Others in any app hides Glide.
        // So the overlay brings the app back, without its window and without taking the keyboard.
        if state != .idle, NSApp.isHidden {
            window?.orderOut(nil)
            NSApp.unhideWithoutActivation()
        }
        hud.set(state)
        syncStop()
    }

    /// The pill's one button: stop while a task of Glide's own is thinking, acting or waiting for a yes; the microphone while it only
    /// listens, red once muted.
    // shortcut: no stop button while an AI app drives Glide over the socket (nothing of Glide's own is running then); stop that task in the app, or with the word "stop"
    func syncStop() {
        hud.button = busy > 0 && !stopping && [.thinkingLocal, .thinkingClaude, .acting, .waiting].contains(shown) ? .stop
            : hearing && (shown == .listening || shown == .muted) ? (muted ? .muted : .mic) : nil
    }

    /// Muted, the session stays but the microphone is closed: Glide rests, hears nothing and does not time out. The button again, and it listens.
    func mute(_ on: Bool) {
        guard hearing else { return }
        muted = on
        bar.orderOut(nil)  // the pill is where muted shows, and it only shows with the bar away
        wait()
        if !on { quietEnds() }  // the three quiet minutes start again
        changes += 1
        if busy == 0 { rest() }
        syncStop()
    }

    func hide(after seconds: Double) {
        let tag = changes
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [self] in
            if changes == tag { rest() }
        }
    }

    func show(_ state: Pilot.State, _ text: String) {
        changes += 1
        if !text.isEmpty {
            hud.text(text, written: state == .idle || state == .stopped)
            last = text
        }
        switch state {
        case .thinkingLocal:
            hud.steps([], done: 0)
            set(.thinkingLocal)
        case .thinkingClaude:
            hud.question(last == asked ? "" : asked)
            set(.thinkingClaude)
            hide(after: 120)  // Claude never came back
        case .acting:
            hud.question(last == asked ? "" : asked)  // the task stays in sight above the step in hand
            set(.acting)
        case .stopped:
            hud.question(asked)
            if shown == .idle { set(.waiting) }  // something must be on screen to show the reason on
            set(.stopped)
            // in a session the pill comes back once the reason was read: the microphone is still open, and that is never unmarked
            if hearing { hide(after: max(0.5, hud.readTime - 0.2)) }
        case .idle:
            if text.isEmpty { return rest() }
            hud.question(asked)  // the answer reads apart from what was asked
            if shown == .idle { set(.acting) }
            hide(after: max(hud.readTime, arrowUntil.timeIntervalSinceNow))  // long enough to read the last line, or a whole written answer
            writingUntil = Date() + hud.readTime + 20  // and for a while after, the person may still say how they want it written
        }
    }

    func flash(_ text: String) {
        changes += 1
        hud.question("")
        hud.steps([], done: 0)
        hud.text(text)
        last = text
        if shown == .idle { set(.waiting) }
        hide(after: hud.readTime)
    }

    func speak(_ text: String) {
        guard config.speak, voiceReady else { return }
        Task {
            try? await voice.prepare(english: config.speech == "english")  // spoken replies were switched on after launch: the voice loads now, once
            try? await voice.speak(text)
        }
    }

    /// The pause before anything risky: one question ("Send it?") and one button that says what it lets happen ("Yes, send it").
    func confirm(_ ask: Ask) -> Bool {
        changes += 1
        let front = NSWorkspace.shared.frontmostApplication?.localizedName
        set(.waiting)
        hud.text("Waiting for your OK")
        speak("I need your OK.")
        let verb = ask.verb
        let every = ask.always  // "send@web.whatsapp.com", for the questions that can be answered once and for all
        let r = AskPanel.ask(verb == "do" ? "Go ahead?" : verb.prefix(1).uppercased() + verb.dropFirst() + " it?", ask.what + (front.map { " in \($0)" } ?? "") + "\n" + ask.why,
                             yes: "Yes, \(verb) it", alwaysFor: ask.site,
                             forever: every == nil ? nil : "Always allow: Glide will \(verb) in \(ask.place ?? "this app") without asking again. Undo it in the menu, under Safety.")
        log.write(["do": "asked", "why": ask.why, "allowed": r.yes, "always": r.forever, "held_keyboard": r.key])  // the reason, not the words: those can be the secret itself
        if r.forever, let every, !config.alwaysAllow.contains(every) {
            config.alwaysAllow.append(every)
            save()
        }
        if r.yes, r.always, let site = ask.site, !config.trustedHosts.contains(site) {
            config.trustedHosts.append(site)
            save()
        }
        if r.yes { set(.acting) }
        return r.yes
    }

    // MARK: the shortcut

    /// Takes the shortcut from the system. A change of keys lets go of the old ones first.
    func armShortcut() {
        hotkey = nil
        hotkey = Hotkey(config.shortcut) { [unowned self] in MainActor.assumeIsolated { self.call() } }
        if hotkey == nil { log.write(["do": "shortcut", "status": "refused", "keys": config.shortcut]) }
    }

    /// The shortcut was pressed. The bar comes up for typing and Glide listens: every thing said is a request,
    /// until the shortcut is pressed again.
    @objc func call() {
        presses += 1
        if hearing, muted {  // muted, the shortcut is how to talk again: it does not end the session
            log.write(["do": "unmute", "by": "shortcut"])
            return mute(false)
        }
        if hearing { return hangUp("Stopped listening.") }
        if bar.isVisible { return bar.orderOut(nil) }
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if mic == .notDetermined { AVCaptureDevice.requestAccess(for: .audio) { _ in } }  // the person just called Glide, so this is the moment to ask
        hearing = testCopy || (voiceReady && mic == .authorized)  // a test copy holds a session without a microphone
        if hearing { wait() }
        // a headset that was just switched to is still settling into its call mode, and the engine refuses its format until it has: one more try
        if hearing, !testCopy, !voice.waiting.running {
            usleep(700_000)
            wait()
        }
        let failed = hearing && !testCopy && !voice.waiting.running
        if failed { hearing = false }  // this Mac has no microphone to open
        log.write(["do": "listening", "on": hearing, "voice": voiceReady, "microphone": mic == .authorized])
        bar.open(hint: hearing ? "Listening. Say it, or type it" : failed ? "The microphone did not start. Type it, or press \(Hotkey.short(config.shortcut)) again"
            : !voiceReady && mic == .authorized ? "Speech is still loading (the first launch fetches it). Type for now" : "Type what you want done")
        guard hearing else { return }
        warm()
        quietEnds()  // no pill yet: the bar is up in its place and says the same
    }

    func hangUp(_ line: String) {
        hearing = false
        muted = false
        bar.orderOut(nil)
        wait()  // closes the microphone, unless the name is still being waited for
        log.write(["do": "listening", "on": false])
        guard busy == 0 else { return }  // a task still running keeps the overlay: it only stops being listened to
        shown = .idle
        flash(line)
    }

    /// A session nobody speaks in for three minutes ends itself: a microphone that acts on what it hears is not left on by accident.
    func quietEnds() {
        spoken += 1
        let mine = spoken
        DispatchQueue.main.asyncAfter(deadline: .now() + 180) { [self] in
            guard hearing, spoken == mine else { return }
            if busy > 0 || muted { quietEnds() } else { hangUp("Stopped listening after three quiet minutes.") }
        }
    }

    /// What the overlay falls back to: nothing, or in a session the small "Listening" pill, so an open microphone is never unmarked.
    func rest() {
        guard hearing, !bar.isVisible else { return set(.idle) }
        hud.question("")
        hud.steps([], done: 0)
        hud.text(muted ? "Muted. Click the mic or press \(Hotkey.short(config.shortcut)) to talk" : "Listening")
        set(muted ? .muted : .listening)
    }

    // MARK: teaching

    @objc func teach() {
        if recorder.isRecording {
            _ = recorder.stop(spoken: "")
            return rest()
        }
        guard AXIsProcessTrusted() else { return allowAccessibility() }
        recorder.start()
        changes += 1
        hud.steps([], done: 0)
        hud.text("Watching. Do the task, then press \(Hotkey.label(config.shortcut)) and say its name.")
        set(.waiting)
    }

    func learned(_ spoken: String) {
        guard let recipe = recorder.stop(spoken: spoken) else { return show(.stopped, "Nothing was recorded.") }
        let pilot = pilot!
        work.async { pilot.recipes.save(recipe) }
        show(.idle, "Saved \(recipe.steps.count) steps as \"\(recipe.trigger)\".")
    }

    // MARK: menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        @discardableResult func add(_ title: String, _ action: Selector? = nil, to m: NSMenu = menu, checked: Bool = false, value: String? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            i.state = checked ? .on : .off
            i.representedObject = value
            m.addItem(i)
            return i
        }
        add("Type a request", #selector(openBar))
        add("Open Glide", #selector(openGlide))
        if hearing { add(muted ? "Unmute the microphone" : "Mute the microphone", #selector(toggleMute)) }
        add((hearing && !muted ? "Stop listening" : "Talk to Glide") + ": \(Hotkey.label(config.shortcut))", #selector(call))
        add("Listen for \"\(config.wakeName)\"", #selector(toggleWake), checked: config.wake)
        menu.addItem(.separator())

        let brain = NSMenu()
        brain.addItem(.sectionHeader(title: "Mode"))
        for (key, title) in [("local", "This Mac only"), ("auto", "This Mac, then the connected AI"), ("connected", "Connected AI only")] {
            add(title, #selector(pickBrain), to: brain, checked: config.brain == key, value: key)
        }
        brain.addItem(.sectionHeader(title: "Connected AI"))
        for (key, title) in [("", "None"), ("claude", status.claudePlan), ("chatgpt", status.chatgpt)] {
            add(title, #selector(pickConnect), to: brain, checked: config.connect == key, value: key)
        }
        brain.addItem(.sectionHeader(title: "Local model"))
        let offered = pilot.brain.models(at: config.localURL)
        if offered.isEmpty { add("LM Studio is not running", to: brain) }
        let planner = offered.isEmpty ? "" : pilot.brain.planner()
        for id in offered { add(id, #selector(pickModel), to: brain, checked: planner == id, value: id) }
        add("Thinks with").submenu = brain
        let safety = NSMenu()
        for (i, s) in App.switches.enumerated() { add(s.title, #selector(toggleSafety), to: safety, checked: config[keyPath: s.key]).tag = i }
        if !config.alwaysAllow.isEmpty {  // what was answered "Always allow": one click asks about each of them again
            safety.addItem(.separator())
            for key in config.alwaysAllow { add("Always allowed: \(key.replacingOccurrences(of: "@", with: " in "))", to: safety) }
            add("Ask about these again", #selector(forgetAlways), to: safety)
        }
        add("Safety").submenu = safety
        let connect = NSMenu()
        for (key, title) in [("claude", "Claude Code"), ("codex", "Codex"), ("other", "Other apps: copy the setting")] {
            add(title, #selector(connectTo), to: connect, value: key)
        }
        add("Claude Code with voice (opens Terminal)", #selector(startClaude), to: connect)
        add("Use Glide from another app").submenu = connect
        let hasKey = pilot.apiKey() != nil
        let key = NSMenu()
        add(hasKey ? "Change or remove the key" : "Add a key", #selector(setKey), to: key)
        key.addItem(.separator())
        for (id, name) in [("claude-opus-5-5", "Claude Opus 5.5"), ("claude-sonnet-5-5", "Claude Sonnet 5.5")] {
            let price = Claude.prices[id].map { String(format: ": $%g in, $%g out per million tokens", $0.in, $0.out) } ?? ""
            add(name + price, #selector(pickClaudeModel), to: key, checked: config.claudeModel == id, value: id)
        }
        add(hasKey ? "Claude API key: set" : "Claude API key: not set").submenu = key
        menu.addItem(.separator())

        // a permission is only mentioned while it is off
        let before = menu.items.count
        if !AXIsProcessTrusted() { add("Accessibility is off. Click to turn on", #selector(allowAccessibility)) }
        if AVCaptureDevice.authorizationStatus(for: .audio) != .authorized { add("Microphone is off. Click to turn on", #selector(allowMicrophone)) }
        if !CGPreflightScreenCaptureAccess() { add("Screen Recording is off (for looking at pictures and games). Click to turn on", #selector(allowScreen)) }
        if menu.items.count > before { menu.addItem(.separator()) }

        add(recorder.isRecording ? "Stop teaching" : "Teach a task", #selector(teach))
        menu.addItem(.separator())
        add("Quit Glide", #selector(quit))
    }

    /// Every line of the menu, built by the same code that runs when it is opened.
    func menuText() -> [String] {
        guard let menu = item.menu else { return [] }
        menuNeedsUpdate(menu)
        func lines(_ m: NSMenu, _ indent: String) -> [String] {
            m.items.filter { !$0.isSeparatorItem }.flatMap { i in
                [indent + (i.state == .on ? "(on) " : "") + i.title] + (i.submenu.map { lines($0, indent + "  ") } ?? [])
            }
        }
        return lines(menu, "")
    }

    func save() {
        config.save(configFile)
        let pilot = pilot!, config = config
        work.async { pilot.config = config }
    }

    @objc func pickBrain(_ sender: NSMenuItem) {
        config.brain = sender.representedObject as? String ?? "auto"
        save()
    }

    @objc func pickConnect(_ sender: NSMenuItem) {
        config.connect = sender.representedObject as? String ?? ""
        save()
    }

    @objc func pickModel(_ sender: NSMenuItem) {
        config.plannerModel = sender.representedObject as? String ?? config.plannerModel
        save()
    }

    @objc func pickClaudeModel(_ sender: NSMenuItem) {
        config.claudeModel = sender.representedObject as? String ?? config.claudeModel
        save()
    }

    /// The person pastes their own key here. It goes straight to the Keychain: Glide never shows it, logs it or writes it to a file.
    @objc func setKey() {
        let had = pilot.apiKey() != nil
        let alert = NSAlert()
        alert.messageText = "Claude API key"
        alert.informativeText = "Paste a key from platform.claude.com/keys/api-keys. It is kept in this Mac's Keychain and used only when a task needs Claude and no Claude Code session is listening. Anthropic bills those calls to your API account."
        let field = KeyField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        field.placeholderString = had ? "A key is saved. Paste a new one to replace it." : "sk-ant-..."
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        if had { alert.addButton(withTitle: "Remove Key") }
        alert.window.initialFirstResponder = field
        alert.window.level = .floating
        NSApp.activate(ignoringOtherApps: true)
        let answer = alert.runModal()
        let key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        // Save with an empty field changes nothing: Anthropic shows a key only once, so one is never dropped by accident.
        let remove = answer == .alertThirdButtonReturn
        guard remove || (answer == .alertFirstButtonReturn && !key.isEmpty) else { return }
        let ok = Claude.save(remove ? nil : key)
        log.write(["do": "api_key", "status": !ok ? "error" : remove ? "removed" : "saved"])
        status.hasKey = pilot.apiKey() != nil
        flash(!ok ? "The Keychain did not take that. The key is unchanged." : remove ? "The API key is removed." : "The API key is saved in your Keychain.")
    }

    static let switches: [(title: String, off: String, key: WritableKeyPath<Config, Bool>)] = [
        ("Ask before sending, deleting, paying or posting", "Glide will now send, delete, pay and post without asking.", \.askBeforeCommit),
        ("Ask before typing codes or passwords", "Glide will now type codes and passwords into messages without asking.", \.askBeforeSecrets),
        ("Never type into password fields", "Glide can now type into password fields.", \.blockPasswordFields),
        ("Ask before opening unfamiliar links", "Glide will now open any link without asking.", \.askBeforeLinks),
        ("App limits", "Glide can now read and act in every app, including the ones on the limits list.", \.appLimits),
        ("Stop when I use the mouse or keyboard", "Glide will now keep going while you use the mouse or keyboard.", \.stopOnTouch),
    ]

    @objc func toggleSafety(_ sender: NSMenuItem) { flipSafety(sender.tag) }

    @objc func forgetAlways() {
        config.alwaysAllow = []
        save()
        flash("Glide will ask before sending, posting and deleting again.")
    }

    @objc func toggleMute() {
        log.write(["do": muted ? "unmute" : "mute", "by": "menu"])
        mute(!muted)
    }

    func flipSafety(_ index: Int) {
        let s = App.switches[index]
        config[keyPath: s.key].toggle()
        save()
        log.write(["do": "safety", "switch": s.title, "on": config[keyPath: s.key]])
        flash(config[keyPath: s.key] ? "On: \(s.title)." : "Off. \(s.off)")
    }

    @objc func connectTo(_ sender: NSMenuItem) {
        let target = sender.representedObject as? String ?? "", binary = Bundle.main.executablePath ?? ""
        if target == "other" {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(Connect.snippet(binary: binary), forType: .string)
            return flash("Copied. Paste it into that app's MCP settings.")
        }
        let log = log!
        DispatchQueue.global().async {  // Claude Code's own command takes a second or two
            let line = Connect.to(target, binary: binary)
            log.write(["do": "connect", "to": target, "result": line])
            DispatchQueue.main.async { self.flash(line) }
        }
    }

    /// Opens the plugin's launcher in Terminal: the one Claude Code session that spoken requests are handed to.
    @objc func startClaude() {
        let script = support.appendingPathComponent("plugin/start.sh")
        guard FileManager.default.isExecutableFile(atPath: script.path) else { return flash("The Claude plugin is not installed. Run build.sh install.") }
        NSWorkspace.shared.open([script], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"), configuration: NSWorkspace.OpenConfiguration())
    }

    /// Loads the stronger speech model the settings ask for. The full-size one is slower to load and 4 GB to fetch the first
    /// time, so the small one is loaded first and serves until it is ready; if the full one cannot be had, the small one stays.
    func sharpen() async {
        do {
            if !voice.isSharp || !config.bestHearing { try await voice.prepareSharp() }
            if config.bestHearing { try await voice.prepareSharp(best: true) }
            // one read of silence now: measured, a model's first read takes 1.1 s and every later one 0.8 s
            _ = try? await voice.hear([Float](repeating: 0, count: 16_000), rate: 16_000, sharp: true)
            log.write(["do": "voice", "status": voice.isBest ? "full model" : "small model"])
        } catch {
            log.write(["do": "voice", "status": voice.isSharp ? "small model" : "quick model only", "detail": "\(error)"])
        }
    }

    func setBestHearing(_ on: Bool) {
        config.bestHearing = on
        save()
        Task { await sharpen() }
    }

    func setSpeak(_ on: Bool) {
        config.speak = on
        if !on { voice.stopSpeaking() }
        save()
    }

    // The three switches below are the owner's to flip: each only opens the system's own prompt or settings page.
    @objc func allowAccessibility() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    @objc func allowMicrophone() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
        } else {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
        }
    }

    @objc func allowScreen() { CGRequestScreenCaptureAccess() }

    func clearHistory() {
        pilot.history?.clear()
        refresh()
    }

    func showFile(_ name: String) { NSWorkspace.shared.activateFileViewerSelecting([support.appendingPathComponent(name)]) }

    @objc func quit() { NSApp.terminate(nil) }

}

/// A menu-bar app has no Edit menu, which is where Command-V comes from. Without this, a key could not be pasted in.
final class KeyField: NSSecureTextField {
    override func performKeyEquivalent(with event: NSEvent) -> Bool { editKey(event, in: self) || super.performKeyEquivalent(with: event) }
}
