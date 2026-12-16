import AppKit
import AVFoundation
import GlideCore
import GlideHUD
import GlideVoice

/// The menu-bar app: joins the voice, the overlay, the pilot and the local socket.
@MainActor
final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let support: URL
    let socketPath: String
    let configFile: URL
    var config: Config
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
    var shown = HUDState.idle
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
        agent.onTarget = { [unowned self] rect, label in DispatchQueue.main.async { self.hud.point(at: rect, label: label) } }
        let pilot = Pilot(agent: agent, brain: Brain(config: config), recipes: Recipes(file: support.appendingPathComponent("recipes.json")), log: log)
        pilot.onState = { [unowned self] state, text in DispatchQueue.main.async { self.show(state, text) } }
        pilot.onSteps = { [unowned self] lines, done in DispatchQueue.main.async { self.hud.steps(lines, done: done) } }
        pilot.say = { [unowned self] text in DispatchQueue.main.async { self.speak(text) } }
        // A test copy (GLIDE_HOME) never sees the real key, so a test can never spend the person's money.
        if ProcessInfo.processInfo.environment["GLIDE_HOME"] != nil { pilot.apiKey = { nil } }
        self.pilot = pilot

        let work = work, log = log!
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
                let reply = cmd == "next_request" ? pilot.poll() : work.sync { pilot.command(msg) }
                // what the menu's cost line is built from: the size of everything handed to Claude
                if ["screen", "run", "next_request"].contains(cmd), reply["status"] as? String != "none",
                   let size = try? JSONSerialization.data(withJSONObject: reply).count {
                    log.write(["do": "sent", "chars": size])
                }
                return reply
            }
        } catch {
            log.write(["do": "socket", "status": "error", "detail": error.localizedDescription])
        }

        item.button?.image = NSImage(systemSymbolName: "circle.circle", accessibilityDescription: "Glide")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu

        voice.onLevel = { [unowned self] level in self.hud.level(level) }
        // A test copy (GLIDE_HOME) stays deaf to the talk key: with the real Glide also running, both would act on the same words.
        if ProcessInfo.processInfo.environment["GLIDE_HOME"] == nil { armTalkKey() }
        Task {
            do {
                try await voice.prepare()  // the very first launch compiles the speech models, about 20 seconds, once
                voiceReady = true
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
    }

    // MARK: overlay

    func set(_ state: HUDState) {
        shown = state == .stopped ? .idle : state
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
        if !text.isEmpty { hud.text(text) }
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
            if shown == .idle { set(.waiting) }  // something must be on screen to show the reason on
            set(.stopped)
        case .idle:
            if text.isEmpty { return set(.idle) }
            if shown == .idle { set(.acting) }
            hide(after: 2.5)  // long enough to read the last line
        }
    }

    func flash(_ text: String) {
        changes += 1
        hud.steps([], done: 0)
        hud.text(text)
        if shown == .idle { set(.waiting) }
        hide(after: 2.5)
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
        log.write(["do": "asked", "what": ask.what, "allowed": r.yes, "held_keyboard": r.key])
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
        holdKey = HoldKey(onDown: { [unowned self] in self.talkDown() }, onUp: { [unowned self] in self.talkUp() })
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
            log.write(["do": "heard", "seconds": (heard.seconds * 10).rounded() / 10, "peak": (Double(heard.peak) * 1000).rounded() / 1000, "chars": text.count])
            if text.isEmpty {
                set(.idle)
                // peak under 0.01 is a microphone that sent silence, not speech that was misheard
                return flash(heard.peak < 0.01 ? "The microphone sent no sound. Check System Settings, Sound, Input."
                    : heard.seconds < 1 ? "That was too short. Keep Right Option held while you speak."
                    : "I did not catch that. Hold Right Option, speak, then let go.")
            }
            if recorder.isRecording { return learned(text) }
            show(.thinkingLocal, text)
            let pilot = pilot!
            work.async { _ = pilot.handle(text) }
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
        hud.text("Watching. Do the task, then hold Right Option and say its name.")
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
        add("Hold Right Option and speak")
        menu.addItem(.separator())

        let brain = NSMenu()
        for (key, title) in [("auto", "Auto: local first, Claude when needed"), ("local", "Local only: nothing leaves this Mac"), ("claude", "Claude only")] {
            add(title, #selector(pickBrain), to: brain, checked: config.brain == key, value: key)
        }
        add("Brain").submenu = brain

        let models = NSMenu()
        let offered = pilot.brain.models()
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

        add(AXIsProcessTrusted() ? "Accessibility: on" : "Accessibility: off. Click to turn on", AXIsProcessTrusted() ? nil : #selector(allowAccessibility))
        let mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        add(mic ? "Microphone: on" : "Microphone: off. Click to turn on", mic ? nil : #selector(allowMicrophone))
        let sight = CGPreflightScreenCaptureAccess()
        add(sight ? "Screen Recording: on" : "Screen Recording: off (only for finding things by sight)", sight ? nil : #selector(allowScreen))
        let today = log.today()
        let count = { (kind: String) in today.filter { $0["do"] as? String == kind }.count }
        let sent = today.filter { $0["do"] as? String == "sent" }.reduce(0) { $0 + ($1["chars"] as? Int ?? 0) }
        add("Today on this Mac, free: \(count("plan")) plans, \(count("recipe")) recipes replayed")
        // about 4 characters to a token; Claude Code's own fixed overhead is not visible from here
        let onKey = today.filter { $0["do"] as? String == "hand_off" && $0["to"] as? String == "api" }.count
        add("Today with Claude Code: \(count("hand_off") - onKey) tasks, about \(sent / 4000)k tokens of screen text")
        if hasKey || onKey > 0 { add(Claude.spent(today)) }
        add("Claude Code: \(pilot.claudeConnected ? "connected" : "not connected")")
        add("Memory free: \(freeGB()) of \(ProcessInfo.processInfo.physicalMemory >> 30) GB")
        menu.addItem(.separator())

        add(recorder.isRecording ? "Stop teaching" : "Teach a task", #selector(teach))
        add("Recipes (\(pilot.recipes.all.count))", #selector(reveal), value: "recipes.json")
        add("Settings file", #selector(reveal), value: "config.json")
        add("Activity log", #selector(reveal), value: "log")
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

    @objc func toggleSafety(_ sender: NSMenuItem) {
        let s = App.switches[sender.tag]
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

    @objc func reveal(_ sender: NSMenuItem) {
        NSWorkspace.shared.activateFileViewerSelecting([support.appendingPathComponent(sender.representedObject as? String ?? "")])
    }

    @objc func quit() { NSApp.terminate(nil) }

    /// Memory the Mac can hand out right now without pushing anything to disk, in whole GB.
    func freeGB() -> Int {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard ok == KERN_SUCCESS else { return 0 }
        let pages = UInt64(stats.free_count) + UInt64(stats.inactive_count) + UInt64(stats.purgeable_count)
        return Int((pages * UInt64(vm_kernel_page_size)) >> 30)  // the brackets matter: >> binds tighter than * in Swift
    }
}

/// A menu-bar app has no Edit menu, which is where Command-V comes from. Without this, a key could not be pasted in.
final class KeyField: NSSecureTextField {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let command = event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
        let action: Selector? = !command ? nil : event.charactersIgnoringModifiers == "v" ? #selector(NSText.paste(_:))
            : event.charactersIgnoringModifiers == "a" ? #selector(NSText.selectAll(_:)) : nil
        if let action, let editor = currentEditor() { return editor.tryToPerform(action, with: self) }
        return super.performKeyEquivalent(with: event)
    }
}
