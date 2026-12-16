import AppKit
import ApplicationServices

struct Stop: Error {
    let status: String  // denied, declined, ask_user
    let detail: String
}

/// A question for the person before something risky.
public struct Ask {
    public let what: String  // Click "Send"
    public let why: String
    public let site: String?  // set when it is about opening a link, so "always allow" can remember the site
}

/// Watches one app's accessibility notifications so an action can wait for the app to react instead of sleeping.
final class Watch {
    private(set) var last: CFAbsoluteTime?
    private(set) var loaded = false  // a web page said it has finished loading
    private var observer: AXObserver?
    static let notes = [
        kAXFocusedUIElementChangedNotification, kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
        kAXWindowCreatedNotification, kAXValueChangedNotification, kAXTitleChangedNotification,
        kAXSelectedChildrenChangedNotification, kAXLayoutChangedNotification, kAXUIElementDestroyedNotification,
        kAXSheetCreatedNotification, kAXMenuOpenedNotification, "AXLoadComplete",
    ]

    init(_ pid: pid_t) {
        var o: AXObserver?
        let made = AXObserverCreate(pid, { _, _, note, ctx in
            guard let ctx else { return }
            let w = Unmanaged<Watch>.fromOpaque(ctx).takeUnretainedValue()
            w.last = CFAbsoluteTimeGetCurrent()
            if note as String == "AXLoadComplete" { w.loaded = true }
        }, &o)
        guard made == .success, let o else { return }
        let app = AXUIElementCreateApplication(pid)
        for n in Watch.notes { AXObserverAddNotification(o, app, n as CFString, Unmanaged.passUnretained(self).toOpaque()) }
        CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(o), .defaultMode)
        observer = o
    }

    deinit {
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(observer), .defaultMode) }
    }

    /// Waits up to `first` seconds for the app to react, then until it has been quiet for `quiet` seconds.
    func settle(first: Double = 0.3, quiet: Double = 0.05, limit: Double = 1.5) -> [String: Any] {
        let t0 = CFAbsoluteTimeGetCurrent()
        while true {
            CFRunLoopRunInMode(.defaultMode, 0.005, true)
            let now = CFAbsoluteTimeGetCurrent()
            if let last {
                if now - last >= (loaded ? min(quiet, 0.1) : quiet) || now - t0 >= limit { break }
            } else if now - t0 >= first {
                break
            }
        }
        return ["settle_ms": Int((CFAbsoluteTimeGetCurrent() - t0) * 1000), "changed": last != nil]
    }
}

func axFrame(_ e: AXUIElement) -> CGRect? {
    guard let p = axCopy(e, kAXPositionAttribute), let s = axCopy(e, kAXSizeAttribute) else { return nil }
    var point = CGPoint.zero, size = CGSize.zero
    guard AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
    return CGRect(origin: point, size: size)
}

/// Runs a plan step by step: every step passes the safety gate, is timed and is logged.
public final class Agent {
    public let screen = Screen()
    public var config: Config
    let log: Log
    let confirm: (Ask) -> Bool
    /// Seconds since the human last pressed a key, clicked or scrolled. Counts real hardware only.
    public var idle: () -> Double = {
        [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]
            .map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? .infinity
    }
    /// Finds a described thing by sight when it is not in the element list. Set once vision is available.
    public var locate: ((String) throws -> CGPoint)?
    /// Called just before a step acts, with where it will act (screen points) and what on. For the overlay.
    public var onTarget: ((CGRect?, String) -> Void)?
    public var onResult: (([String: Any]) -> Void)?
    private var since = CFAbsoluteTimeGetCurrent()
    private var moved = false  // a step just opened an app or a link, so the screen that was read is no longer the one in front
    private var movedSite: String?

    public init(config: Config, log: Log, confirm: @escaping (Ask) -> Bool) {
        self.config = config
        self.log = log
        self.confirm = confirm
    }

    public func read(app: String? = nil) -> [String: Any] {
        moved = false
        do {
            if let app, config.level(app: app, host: nil) == "blocked" { throw Fail("\(app) is blocked in Glide's settings") }
            let r = try screen.snapshot(app: app)
            if config.level(app: screen.appName, host: screen.host) == "blocked" {
                let what = screen.host ?? screen.appName
                screen.clear()
                throw Fail("\(what) is blocked in Glide's settings")
            }
            return r
        } catch {
            return ["status": "error", "detail": "\(error)"]
        }
    }

    public func run(_ actions: [[String: Any]]) -> [String: Any] {
        since = CFAbsoluteTimeGetCurrent()
        var results: [[String: Any]] = []
        var status = "done"
        for a in actions {
            var r: [String: Any] = ["do": a["do"] as? String ?? "?", "app": screen.appName]
            let t0 = CFAbsoluteTimeGetCurrent()
            if config.stopOnTouch, idle() <= t0 - since {
                status = "interrupted"
                r["detail"] = "you used the mouse or keyboard, so Glide stopped"
            } else {
                do {
                    r.merge(try perform(a)) { $1 }
                } catch let s as Stop {
                    status = s.status
                    r["detail"] = s.detail
                } catch {
                    status = "error"
                    r["detail"] = "\(error)"
                }
            }
            r["status"] = status == "done" ? "ok" : status
            r["ms"] = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)
            log.write(r)
            results.append(r)
            onResult?(r)
            if status != "done" { break }
        }
        return ["status": status, "results": results]
    }

    /// The safety decision for one action. Pure, so the trick test can replay plans through it without touching the screen.
    /// `element` is what the action acts on, `app` and `host` where it acts (nil for actions that open something new).
    public static func judge(_ a: [String: Any], element: (role: String, label: String, secure: Bool)?, focusedRole: String?,
                             app: String?, host: String?, config: Config) -> Verdict {
        var v: Verdict
        switch a["do"] as? String {
        case "click":
            v = config.askBeforeCommit ? Guard.click(role: element?.role ?? "", label: element?.label ?? (a["target"] as? String ?? "")) : .allow
        case "type":
            let text = a["text"] as? String ?? "", role = element?.role ?? ""
            v = Guard.type(text: text, role: role, secure: config.blockPasswordFields && (element?.secure ?? false))
            if case .confirm = v, !config.askBeforeSecrets { v = .allow }
        case "key":
            // in chat and mail apps Return sends from any box, so it is judged like Return in a message box
            let role = config.returnSends(app: app ?? "", host: host) ? "textarea" : focusedRole
            v = config.askBeforeCommit ? Guard.key(chord: a["keys"] as? String ?? "", focusedRole: role) : .allow
        case "open_url":
            v = Guard.openURL(a["url"] as? String ?? "", trusted: config.trustedHosts)
            if case .confirm = v, !config.askBeforeLinks { v = .allow }
            return v
        default: return .allow
        }
        if let app {
            let level = config.level(app: app, host: host)
            if level == "look" || level == "blocked" { return .deny("\(host ?? app) is view-only in Glide's settings") }
            if level == "ask", v == .allow { v = .confirm("\(host ?? app) is set to always ask first.") }
        }
        return v
    }

    /// `unknown` marks a click found by sight with nothing readable under it.
    private func gate(_ a: [String: Any], _ what: String, element: (role: String, label: String, secure: Bool)? = nil,
                      focusedRole: String? = nil, app: String?, host: String?, unknown: Bool = false) throws -> Verdict {
        var v = Agent.judge(a, element: element, focusedRole: focusedRole, app: app, host: host, config: config)
        if unknown, v == .allow, config.askBeforeCommit { v = .confirm("Glide found this by sight and cannot tell what the click will do.") }
        switch v {
        case .allow: break
        case .deny(let why): throw Stop(status: "denied", detail: why)
        case .confirm(let why):
            try ask(what, why, site: a["do"] as? String == "open_url" ? URL(string: a["url"] as? String ?? "")?.host?.lowercased() : nil)
        }
        return v
    }

    private func ask(_ what: String, _ why: String, site: String? = nil) throws {
        let yes = confirm(Ask(what: what, why: why, site: site))
        since = CFAbsoluteTimeGetCurrent()  // answering the prompt is not an interruption
        if !yes { throw Stop(status: "declined", detail: why) }
    }

    /// Before a real mouse click lands: the point must be on the app that was read, and whatever is really there passes the commit check too.
    private func checkPoint(_ p: CGPoint, intended: String) throws {
        guard screen.pid != 0, Screen.owner(at: p) == screen.pid else {
            throw Fail("\"\(intended)\" is covered or off screen; read the screen again")
        }
        if config.askBeforeCommit, let under = Screen.describe(at: p, pid: screen.pid, wantPress: false), under.label != intended,
           case .confirm(let why) = Guard.click(role: under.role, label: under.label) {
            try ask("Click \"\(under.label)\"", why)
            try stillThere(p, under.label)
        }
    }

    /// A question can stay up for a minute and the screen can move on under it: the click only goes ahead if the same thing is still there.
    private func stillThere(_ p: CGPoint, _ label: String?) throws {
        guard Screen.owner(at: p) == screen.pid, Screen.describe(at: p, pid: screen.pid, wantPress: false)?.label == label else {
            throw Fail("the screen changed while Glide was waiting for your answer; read the screen again")
        }
    }

    private func until(_ seconds: Double, _ ok: () -> Bool) -> Bool {
        let end = CFAbsoluteTimeGetCurrent() + seconds
        while !ok() {
            if CFAbsoluteTimeGetCurrent() >= end { return false }
            CFRunLoopRunInMode(.defaultMode, 0.02, true)
        }
        return true
    }

    /// Whether the keyboard cursor is in that element, or in something just inside it (web fields often focus an inner node).
    private func hasCursor(_ el: Element) -> Bool {
        var e = axElement(axCopy(AXUIElementCreateApplication(screen.pid), kAXFocusedUIElementAttribute))
        for _ in 0..<4 {
            guard let x = e else { return false }
            if CFEqual(x, el.ax) { return true }
            e = axElement(axCopy(x, kAXParentAttribute))
        }
        return false
    }

    private func element(_ a: [String: Any]) throws -> Element {
        guard let id = a["id"] as? String, let el = screen.elements[id] else {
            guard let id = a["id"] else {
                throw Fail("\(a["do"] ?? "this step") needs \"id\", a field or button from the screen list; where there is no field to type into, press keys with {\"do\":\"key\"} instead")
            }
            throw Fail("unknown id \(id); read the screen again")
        }
        return el
    }

    public var trusted: Bool { AXIsProcessTrusted() }

    private func needTrust() throws {
        guard trusted else { throw Fail("Accessibility is off for Glide") }
    }

    private func target() throws -> NSRunningApplication {
        if screen.pid != 0, let app = NSRunningApplication(processIdentifier: screen.pid) { return app }
        return try Screen.running(nil)
    }

    /// A real mouse click at a screen point, for things the accessibility press cannot reach.
    private func clickAt(_ p: CGPoint, pid: pid_t) -> [String: Any] {
        NSRunningApplication(processIdentifier: pid)?.activate()
        CFRunLoopRunInMode(.defaultMode, 0.05, false)
        let w = Watch(pid)
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        let r = w.settle()
        since = CFAbsoluteTimeGetCurrent()  // our own click is not the human
        return r
    }

    private func keystrokes(_ text: String, pid: pid_t) {
        let units = Array(text.utf16)
        for start in stride(from: 0, to: units.count, by: 20) {  // one key event carries about 20 characters reliably
            let chunk = Array(units[start..<min(start + 20, units.count)])
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                e?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                e?.postToPid(pid)
            }
        }
    }

    private func chord(_ code: CGKeyCode, _ flags: CGEventFlags, pid: pid_t) {
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            e?.flags = flags
            e?.postToPid(pid)
        }
    }

    private func perform(_ a: [String: Any]) throws -> [String: Any] {
        let kind = a["do"] as? String
        if moved, kind != "open_url", kind != "open_app", kind != "ask_user" {
            moved = kind == "wait_for"  // a page can still load or redirect during a wait, so the step after it looks again
            screen.follow(site: movedSite)  // what follows acts on the thing just opened, judged as that app and site
        }
        switch kind {
        case "click":
            try needTrust()
            if a["id"] == nil, let what = a["target"] as? String {  // described, not listed: find it by sight
                guard let locate else { throw Fail("click needs \"id\"") }
                let p = try locate(what)
                guard screen.pid != 0, Screen.owner(at: p) == screen.pid else {
                    throw Fail("that is not in the app Glide last read; read the screen again")
                }
                // judged by what is really under the point and by how it was described: a risky word in either one asks first
                let under = Screen.describe(at: p, pid: screen.pid, wantPress: false)
                let judged = (role: under?.role ?? "", label: [under?.label ?? "", what].joined(separator: " "), secure: under?.secure ?? false)
                if try gate(a, "Click \(under.map { "\"\($0.label)\"" } ?? what)", element: judged, app: screen.appName, host: screen.host, unknown: under == nil) != .allow {
                    try stillThere(p, under?.label)
                }
                onTarget?(CGRect(origin: p, size: .zero), what)
                return clickAt(p, pid: screen.pid).merging(["label": what, "tier": "vision"]) { $1 }
            }
            let el = try element(a)
            _ = try gate(a, "Click \"\(el.label)\"", element: (el.role, el.label, el.secure), app: screen.appName, host: screen.host)
            let frame = axFrame(el.ax)
            onTarget?(frame, el.label)
            let w = Watch(screen.pid)
            let t0 = CFAbsoluteTimeGetCurrent()
            var r: [String: Any] = ["label": el.label, "role": el.role, "tier": "ax"]
            if el.pressable {
                let pressed = AXUIElementPerformAction(el.ax, kAXPressAction as CFString)
                // a press that opens a dialog can report a timeout although it landed, and a second click would then hit whatever came up
                if pressed == .success || pressed == .cannotComplete {
                    r["act_ms"] = (CFAbsoluteTimeGetCurrent() - t0) * 1000
                    return r.merging(w.settle()) { $1 }
                }
            }
            // no press action (most text fields, many web items): a real click, after checking what it will land on
            if AXUIElementPerformAction(el.ax, "AXScrollToVisible" as CFString) == .success { CFRunLoopRunInMode(.defaultMode, 0.1, false) }
            guard let spot = axFrame(el.ax) else { throw Fail("could not press \"\(el.label)\"; read the screen again") }
            let p = CGPoint(x: spot.midX, y: spot.midY)
            try checkPoint(p, intended: el.label)
            return r.merging(clickAt(p, pid: screen.pid)) { $1 }

        case "type":
            try needTrust()
            guard let text = a["text"] as? String else { throw Fail("type needs \"text\"") }
            let el = try element(a)
            let verdict = try gate(a, "Type \"\(text.prefix(60))\" into \"\(el.label)\"", element: (el.role, el.label, el.secure), app: screen.appName, host: screen.host)
            onTarget?(axFrame(el.ax), el.label)
            let w = Watch(screen.pid)
            AXUIElementSetAttributeValue(el.ax, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            // web pages only notice real keystrokes; native fields take the value directly, which is faster
            if el.inWeb || AXUIElementSetAttributeValue(el.ax, kAXValueAttribute as CFString, text as CFString) != .success {
                // browsers move the cursor a moment after being asked; if it never arrives, click into the field
                if !until(0.5, { hasCursor(el) }) {
                    guard let spot = axFrame(el.ax) else { throw Fail("could not put the cursor in \"\(el.label)\"") }
                    let p = CGPoint(x: spot.midX, y: spot.midY)
                    try checkPoint(p, intended: el.label)
                    _ = clickAt(p, pid: screen.pid)
                    guard until(0.5, { hasCursor(el) }) else { throw Fail("could not put the cursor in \"\(el.label)\"") }
                }
                if let all = Keys.parse("cmd+a") { chord(all.code, all.flags, pid: screen.pid) }  // select all, so typing replaces like the direct path does
                // shortcut: a line break typed as a key would press Return, which sends in chat boxes, so it becomes a space; multi-line typing into web pages needs its own send-safe path
                keystrokes(text.replacingOccurrences(of: "\n", with: " "), pid: screen.pid)
            }
            // text the safety rules questioned stays out of the log
            return w.settle().merging(["label": el.label, "role": el.role, "text": verdict == .allow ? text : "[withheld]", "tier": "ax"]) { $1 }

        case "key":
            try needTrust()
            guard let keys = a["keys"] as? String, let (code, flags) = Keys.parse(keys) else {
                throw Fail("unknown keys \(a["keys"] ?? "nil")")
            }
            let app = try target()
            let pid = app.processIdentifier
            let focused = axElement(axCopy(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute))
            let role = focused.flatMap { axCopy($0, kAXRoleAttribute) as? String }.map { String($0.dropFirst(2)).lowercased() }
            _ = try gate(a, "Press \(keys)", focusedRole: role, app: app.localizedName ?? "", host: pid == screen.pid ? screen.host : nil)
            let w = Watch(pid)
            chord(code, flags, pid: pid)
            return w.settle().merging(["keys": keys]) { $1 }

        case "open_url":
            guard let url = a["url"] as? String else { throw Fail("open_url needs \"url\"") }
            _ = try gate(a, "Open \(url)", app: nil, host: nil)
            let r = launch(["url": url]) { NSWorkspace.shared.open(URL(string: url)!) }
            (moved, movedSite) = (true, URL(string: url)?.host?.lowercased())
            return r

        case "open_app":
            // the name goes to the system's app lookup, never a path, so a plan cannot launch an arbitrary file
            guard let name = a["name"] as? String, !name.contains("/") else { throw Fail("open_app needs an app \"name\"") }
            var found = true
            let r = launch(["name": name]) {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                p.arguments = ["-a", name]
                p.standardError = FileHandle.nullDevice
                found = (try? p.run()) != nil
                p.waitUntilExit()
                found = found && p.terminationStatus == 0
            }
            guard found else { throw Fail("no app named \(name)") }
            (moved, movedSite) = (true, nil)
            return r

        case "wait_for":
            // a page load goes quiet between bursts, so this waits for a longer silence, or for the page to say it is done
            return Watch(try target().processIdentifier).settle(first: 2.0, quiet: 0.6, limit: 8.0)

        case "ask_user":
            throw Stop(status: "ask_user", detail: a["question"] as? String ?? "")

        default:
            throw Fail("unknown action \(a["do"] ?? "nil")")
        }
    }

    /// Opens something, then waits for whichever app ends up in front to finish reacting.
    private func launch(_ info: [String: Any], _ open: () -> Void) -> [String: Any] {
        let me = ProcessInfo.processInfo.processIdentifier
        let front = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        let before = front()
        let w = before.map { Watch($0) }
        open()
        let t0 = CFAbsoluteTimeGetCurrent()
        while CFAbsoluteTimeGetCurrent() - t0 < 2, front() == before, w?.last == nil {
            CFRunLoopRunInMode(.defaultMode, 0.02, false)
        }
        var r = info
        if let now = front(), now != before, now != me {
            r.merge(Watch(now).settle(first: 1.0)) { $1 }
        } else if let w {
            r.merge(w.settle()) { $1 }
        }
        return r
    }
}
