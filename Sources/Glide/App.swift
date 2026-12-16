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
    var holdKey: HoldKey?
    var pressure: DispatchSourceMemoryPressure?
    var voiceReady = false
    var listening = false
    @Published var shown = HUDState.idle  // what the overlay shows, which the window's ring follows
    @Published var last = ""  // the last line Glide showed, repeated in the window
    @Published var status = Status()
    @Published var typing = ""  // what is in the window's request box
    @Published var pane = "activity" { didSet { fit() } }  // which half of the window shows: what Glide did, or its settings
    var busy = 0  // requests being worked on or waiting their turn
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
        if !FileManager.default.fileExists(atPath: configFile.path) { config.save(configFile) }  // so there is a file to edit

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
            case "point":
                guard let rect else { return }
                self.hud.arrow(to: rect, label: label)
                self.arrowUntil = Date() + 4  // the overlay stays until the arrow has faded
            default: self.hud.point(at: rect, label: label)
            }
        } }
        let pilot = Pilot(agent: agent, brain: Brain(config: config), recipes: Recipes(file: support.appendingPathComponent("recipes.json")), log: log)
        pilot.onState = { [unowned self] state, text in DispatchQueue.main.async { self.show(state, text) } }
        pilot.onSteps = { [unowned self] lines, done in DispatchQueue.main.async {
            if done > 0 { self.hud.typingDone() }  // a step just ended: if it was typing, its mark goes
            self.hud.steps(lines, done: done)
        } }
        pilot.onDone = { [unowned self] in DispatchQueue.main.async { self.hud.finish() } }
        pilot.say = { [unowned self] text in DispatchQueue.main.async { self.speak(text) } }
        // A test copy (GLIDE_HOME) never sees the real key, so a test can never spend the person's money.
        if testCopy { pilot.apiKey = { nil } }
        pilot.history = History(file: support.appendingPathComponent("history.jsonl"))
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
                        let tiff = DispatchQueue.main.sync { MainActor.assumeIsolated { HUD.preview(.acting, text: text, steps: [], done: 0, size: CGSize(width: 900, height: 260)).tiffRepresentation } }
                        let ok = (try? tiff.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }?.write(to: URL(fileURLWithPath: png))) != nil
                        return ["status": ok ? "ok" : "error"]
                    }
                    return ["status": DispatchQueue.main.sync { MainActor.assumeIsolated { self.openWindow(png: png) } } ? "ok" : "error"]
                }
                if cmd == "bar" {  // opens the type bar, as a tap of the talk key does; with "png", draws it to that file without showing it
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
                if cmd == "hud" {  // is the overlay really on screen? The app's own answer, for checks
                    return DispatchQueue.main.sync { MainActor.assumeIsolated {
                        ["status": "ok", "hidden": NSApp.isHidden, "active": NSApp.isActive, "shown": "\(self.shown)"]
                    } }
                }
                if cmd == "wake" {  // is the wait for the name alive? Numbers only, never words
                    return DispatchQueue.main.sync { MainActor.assumeIsolated {
                        let w = self.voice.waiting
                        return ["status": "ok", "on": self.config.wake, "running": w.running, "blocks": w.blocks, "level": w.level, "room": w.room]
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

        item.button?.image = NSImage(systemSymbolName: "circle.circle", accessibilityDescription: "Glide")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        NSApp.mainMenu = mainMenu()

        voice.onLevel = { [unowned self] level in self.hud.level(level) }
        // A test copy (GLIDE_HOME) stays deaf to the talk key: with the real Glide also running, both would act on the same words.
        if !testCopy { armTalkKey() }
        Task {
            do {
                try await voice.prepare()  // the very first launch compiles the speech models, about 20 seconds, once
                voiceReady = true
                wait()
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
            DispatchQueue.main.async { MainActor.assumeIsolated { if self.status.models != models { self.status.models = models } } }
        }
    }

    /// The window is as tall as what it shows: the list gets room, the settings only their rows. Its top edge stays where it is.
    func fit() {
        guard let w = window else { return }
        var height: CGFloat = 640
        if pane == "settings" {
            // a section is a 47 point heading and 37 points a row
            let left = 94 + 37 * CGFloat(8 + (config.wake && !overheard.isEmpty ? 1 : 0) + (status.hasKey ? 1 : 0))
            let off = CGFloat([status.accessibility, status.microphone, status.sight].filter { !$0 }.count)
            height = 182 + max(left, 319 + (off > 0 ? 47 + 37 * off : 0))
        }
        var f = w.frame
        guard abs(f.height - height) > 1 else { return }
        f.origin.y += f.height - height
        f.size.height = height
        w.setFrame(f, display: true, animate: w.isVisible)
    }

    /// The one line at the top of the window: what Glide is doing, or what it needs before it can do anything.
    var headline: String {
        switch shown {
        case .listening: return "Listening"
        case .thinkingLocal: return "Thinking on this Mac"
        case .thinkingClaude: return "Asking Claude"
        case .acting: return "Working"
        case .waiting: return "Waiting for you"
        default: break
        }
        if !status.accessibility { return "Turn on Accessibility so Glide can click and type" }
        if status.models.isEmpty, config.brain != "claude" { return "Open LM Studio and load a model" }
        return "Tap \(HoldKey.label(config.talkKey)) to type, hold it to speak" + (config.wake ? ", or say \"\(config.wakeName)\"" : "")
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

    /// One request, however it arrived: spoken on the talk key, spoken after the name, or typed in the window.
    func ask(_ text: String) {
        armedUntil = .distantPast
        // A new request replaces the one in hand, and "stop" only ends it.
        // (an AI app driving Glide over the socket shows as acting or waiting with nothing of Glide's own running)
        if busy > 0 || [.thinkingClaude, .acting, .waiting].contains(shown) { pilot.cancel() }
        if Pilot.isStop(text) {
            let pilot = pilot!
            work.async { pilot.forgetQuestion() }
            return flash("Stopped.")
        }
        // Asked with Glide's own window in front: the request is about the app behind it, so that app comes back first.
        let back = NSApp.isActive
        if back {  // the window steps aside and the app behind it comes forward. Never NSApp.hide: that hides the overlay too.
            window?.orderOut(nil)
            if !(lastApp.map { !$0.isTerminated && $0.activate() } ?? false) { NSApp.deactivate() }
        }
        asked = text
        hud.question("")
        show(.thinkingLocal, text)
        let pilot = pilot!
        busy += 1
        work.asyncAfter(deadline: .now() + (back ? 0.4 : 0)) {
            let reply = pilot.handle(text)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self.busy -= 1
                if reply["status"] as? String == "ask_user", let question = reply["say"] as? String, self.config.wake { self.arm(question, for: 20) }
            } }
        }
    }

    lazy var bar: TypeBar = {
        let bar = TypeBar()
        bar.onSend = { [unowned self] text in
            self.log.write(["do": "heard", "by": "typing", "chars": text.count])
            self.ask(text)
        }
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
        guard !listening else { return }  // the talk key has the microphone; its release calls this again
        guard config.wake, voiceReady, !testCopy, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return voice.stopWaiting() }
        do {
            try voice.startWaiting { [unowned self] clip, rate in MainActor.assumeIsolated { self.heard(clip, rate) } }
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

    func setTalkKey(_ name: String) {
        config.talkKey = name
        save()
        if !testCopy { armTalkKey() }
    }

    /// Something was just said near the microphone. It is turned into text on this Mac, and dropped unless it starts with the name.
    func heard(_ clip: [Float], _ rate: Double) {
        let armed = Date() < armedUntil
        guard config.wake else { return }
        let busy = !(armed || shown == .idle)  // with a task, a question or a message: only "stop" gets through then
        Task {
            let text = ((try? await voice.transcribe(clip, rate: rate)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let request = text.isEmpty ? nil : armed ? text : Wake.command(in: text, name: config.wakeName)
            // While the window is open the person is setting this up: show what was heard, so a name the speech model spells
            // another way can be seen and fixed, and count it in the log (its length, never its words).
            if window?.isVisible == true {
                overheard = text
                log.write(["do": "overheard", "seconds": (Double(clip.count) / rate * 10).rounded() / 10, "chars": text.count, "name": request != nil])
            }
            guard let request, !busy || Pilot.isStop(request) else { return }
            log.write(["do": "heard", "by": "name", "chars": request.count])
            if request.isEmpty { return arm("Yes?", for: 8) }
            if recorder.isRecording { return learned(request) }
            ask(request)
        }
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
    }

    func hide(after seconds: Double) {
        let tag = changes
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [self] in
            if changes == tag { set(.idle) }
        }
    }

    func show(_ state: Pilot.State, _ text: String) {
        changes += 1
        if !text.isEmpty {
            hud.text(text)
            last = text
        }
        switch state {
        case .thinkingLocal:
            hud.steps([], done: 0)
            set(.thinkingLocal)
        case .thinkingClaude:
            set(.thinkingClaude)
            hide(after: 120)  // Claude never came back
        case .acting:
            set(.acting)
        case .stopped:
            hud.question(asked)
            if shown == .idle { set(.waiting) }  // something must be on screen to show the reason on
            set(.stopped)
        case .idle:
            if text.isEmpty { return set(.idle) }
            hud.question(asked)  // the answer reads apart from what was asked
            if shown == .idle { set(.acting) }
            hide(after: max(hud.readTime, arrowUntil.timeIntervalSinceNow))  // long enough to read the last line, or a whole written answer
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
        Task { try? await voice.speak(text) }
    }

    /// The pause before anything risky. Return, Escape and a minute without an answer all refuse.
    func confirm(_ ask: Ask) -> Bool {
        changes += 1
        let front = NSWorkspace.shared.frontmostApplication?.localizedName
        set(.waiting)
        hud.text("Waiting for your OK")
        speak("I need your OK.")
        let r = AskPanel.ask("Glide wants to: \(ask.what)", ask.why + (front.map { "\n\nIn: \($0)" } ?? ""), alwaysFor: ask.site)
        log.write(["do": "asked", "why": ask.why, "allowed": r.yes, "held_keyboard": r.key])  // the reason, not the words: those can be the secret itself
        if r.yes, r.always, let site = ask.site, !config.trustedHosts.contains(site) {
            config.trustedHosts.append(site)
            save()
        }
        if r.yes { set(.acting) }
        return r.yes
    }

    // MARK: voice

    /// The talk key only hears key presses once Accessibility is on, and a listener made before that stays deaf.
    /// So while it is off, look again every two seconds and make a fresh listener the moment it is turned on.
    func armTalkKey() {
        holdKey = HoldKey(key: config.talkKey, onDown: { [unowned self] in self.talkDown() }, onUp: { [unowned self] in self.talkUp() },
                          onTap: { [unowned self] in self.openBar() })
        if AXIsProcessTrusted() { return }
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [unowned self] timer in
            guard AXIsProcessTrusted() else { return }
            timer.invalidate()
            MainActor.assumeIsolated { self.armTalkKey() }
        }
    }

    func talkDown() {
        // every way the talk key can fail leaves a line in the log, so "nothing happened" can be explained afterwards
        func refuse(_ why: String, _ line: String) {
            log.write(["do": "heard", "status": why])
            flash(line)
        }
        guard voiceReady else { return refuse("loading", "Voice is still loading.") }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined: return AVCaptureDevice.requestAccess(for: .audio) { _ in }  // the person pressed the talk key, so this is the moment to ask
        default: return refuse("microphone off", "The microphone is off for Glide. Turn it on from the menu bar icon.")
        }
        voice.stopSpeaking()
        do { try voice.startListening() } catch { return refuse("no microphone: \(error)", "No microphone was found. Pick one in System Settings, Sound, Input.") }
        listening = true
        changes += 1
        hud.steps([], done: 0)
        hud.text(recorder.isRecording ? "Say what to call this task" : "Listening")
        set(.listening)
    }

    func talkUp() {
        guard listening else { return }
        listening = false
        Task {
            let text = ((try? await voice.stopListening()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let heard = voice.heard
            wait()  // the talk key had the microphone; go back to waiting for the name
            log.write(["do": "heard", "seconds": (heard.seconds * 10).rounded() / 10, "peak": (Double(heard.peak) * 1000).rounded() / 1000, "chars": text.count])
            if text.isEmpty {
                set(.idle)
                // peak under 0.01 is a microphone that sent silence, not speech that was misheard
                return flash(heard.peak < 0.01 ? "The microphone sent no sound. Check System Settings, Sound, Input."
                    : heard.seconds < 1 ? "That was too short. Keep \(HoldKey.label(config.talkKey)) held while you speak."
                    : "I did not catch that. Hold \(HoldKey.label(config.talkKey)), speak, then let go.")
            }
            if recorder.isRecording { return learned(text) }
            ask(text)
        }
    }

    // MARK: teaching

    @objc func teach() {
        if recorder.isRecording {
            _ = recorder.stop(spoken: "")
            return set(.idle)
        }
        guard AXIsProcessTrusted() else { return allowAccessibility() }
        recorder.start()
        changes += 1
        hud.steps([], done: 0)
        hud.text("Watching. Do the task, then hold \(HoldKey.label(config.talkKey)) and say its name.")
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
        add("Tap \(HoldKey.label(config.talkKey)) to type, hold it to speak")
        add("Listen for \"\(config.wakeName)\"", #selector(toggleWake), checked: config.wake)
        menu.addItem(.separator())

        let brain = NSMenu()
        for (key, title) in [("auto", "Auto: local first, Claude when needed"), ("local", "Local only: nothing leaves this Mac"), ("claude", "Claude only")] {
            add(title, #selector(pickBrain), to: brain, checked: config.brain == key, value: key)
        }
        add("Brain").submenu = brain

        let models = NSMenu()
        let offered = pilot.brain.models(at: config.localURL)
        if offered.isEmpty { add("LM Studio is not running", to: models) }
        for id in offered { add(id, #selector(pickModel), to: models, checked: config.plannerModel == id, value: id) }
        add("Local model").submenu = models
        add("Speak replies", #selector(toggleSpeak), checked: config.speak)
        let safety = NSMenu()
        for (i, s) in App.switches.enumerated() { add(s.title, #selector(toggleSafety), to: safety, checked: config[keyPath: s.key]).tag = i }
        add("Safety").submenu = safety
        let connect = NSMenu()
        for (key, title) in [("claude", "Claude Code"), ("codex", "Codex"), ("other", "Other apps: copy the setting")] {
            add(title, #selector(connectTo), to: connect, value: key)
        }
        add("Claude Code with voice (opens Terminal)", #selector(startClaude), to: connect)
        add("Connect to an AI app").submenu = connect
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
        add("Recipes (\(pilot.recipes.all.count))", #selector(reveal), value: "recipes.json")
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
        ("Ask before typing codes or passwords into messages", "Glide will now type codes and passwords into messages without asking.", \.askBeforeSecrets),
        ("Never type into password fields", "Glide can now type into password fields.", \.blockPasswordFields),
        ("Ask before opening unfamiliar links", "Glide will now open any link without asking.", \.askBeforeLinks),
        ("App limits (view-only and blocked apps)", "Glide can now read and act in every app, including the ones on the limits list.", \.appLimits),
        ("Stop when I use the mouse or keyboard", "Glide will now keep going while you use the mouse or keyboard.", \.stopOnTouch),
    ]

    @objc func toggleSafety(_ sender: NSMenuItem) { flipSafety(sender.tag) }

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

    @objc func toggleSpeak() {
        config.speak.toggle()
        if !config.speak { voice.stopSpeaking() }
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

    @objc func reveal(_ sender: NSMenuItem) { showFile(sender.representedObject as? String ?? "") }

    func showFile(_ name: String) { NSWorkspace.shared.activateFileViewerSelecting([support.appendingPathComponent(name)]) }

    @objc func quit() { NSApp.terminate(nil) }

}

/// A menu-bar app has no Edit menu, which is where Command-V comes from. Without this, a key could not be pasted in.
final class KeyField: NSSecureTextField {
    override func performKeyEquivalent(with event: NSEvent) -> Bool { editKey(event, in: self) || super.performKeyEquivalent(with: event) }
}
