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
    /// Where the step lands: the site in a browser, else the app.
    public var place: String? = nil

    /// What an "Always allow" answer covers: "send@web.whatsapp.com". Only the questions about sending, posting and deleting can be
    /// answered that way. A code or a password in a message, a command about to run and a Mac protection are asked about every time.
    public var always: String? {
        guard let place, !place.isEmpty, ["send", "submit", "delete", "remove", "erase", "discard", "post", "publish"].contains(verb),
              why.hasPrefix("This looks like it sends") || why.contains("send the message") || why.contains("sends the message") || why.contains("can delete")
        else { return nil }
        return "\(verb)@\(place.lowercased())"
    }

    /// What a yes lets happen, in one word: the question is "Send it?" and its one button "Yes, send it".
    public var verb: String {
        if why.contains("send the message") { return "send" }
        if why.contains("runs what") { return "run" }
        if what.hasPrefix("Type") || what.hasPrefix("Paste") { return "type" }  // the words being typed are not what the step does
        if what.hasPrefix("Open") { return "open" }  // a link is opened, whatever words its address holds: paypal.com is not "pay"
        let t = what.lowercased()
        return ["send", "submit", "delete", "remove", "erase", "discard", "post", "publish"].first {
            t.range(of: "\\b\($0)(s|d|ed|ing)?\\b", options: .regularExpression) != nil
        } ?? "do"
    }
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
    func settle(first: Double = 0.2, quiet: Double = 0.05, limit: Double = 1.5) -> [String: Any] {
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
    /// The request in hand, in the person's words: a site they named themselves is not a link taken from the screen.
    public var said = ""
    /// The second look: does this request ask for this site? Asked only about a site nobody named and nobody trusts, and only while
    /// the question to the person is switched off. Whoever answers sees the request and the address, never the screen.
    public var review: ((_ request: String, _ host: String) -> Bool)?

    /// The sites this step would open that are neither trusted nor named in the request.
    public static func strangers(_ a: [String: Any], config: Config, request: String) -> [String] {
        let links = a["do"] as? String == "open_url" ? [a["url"] as? String ?? ""] : a["do"] as? String == "open_tiled" ? urls(a["urls"] as? String ?? "").map(\.absoluteString) : []
        return links.compactMap { link in
            if case .confirm = Guard.openURL(link, trusted: Config.knownSites + config.trustedHosts, named: request) { return URL(string: link)?.host?.lowercased() }
            return nil
        }
    }
    let log: Log
    let confirm: (Ask) -> Bool
    /// Seconds since the human last pressed a key, clicked or scrolled. Counts real hardware only.
    public var idle: () -> Double = {
        [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]
            .map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? .infinity
    }
    /// Finds a described thing by sight when it is not in the element list. Set once vision is available.
    public var locate: ((String) throws -> CGPoint)?
    /// Called just before a step acts, with where it will act (screen points), what on, and the kind of step: click, type or point. For the overlay.
    public var onTarget: ((CGRect?, String, String) -> Void)?
    public var onResult: (([String: Any]) -> Void)?
    private var since = CFAbsoluteTimeGetCurrent()
    private var lastMoves: [[Int32]] = []  // what Accessibility answered when windows were last tiled
    private var fullScreenLeft: [AXUIElement] = []  // the browser windows that tiling took out of full screen
    private var spot: (id: String, at: CGPoint)?  // where the last click on a listed thing landed, until the screen is read again
    private var moved = false  // a step just opened an app or a link, so the screen that was read is no longer the one in front
    private var switched = false  // a step just chose another tab, so the ids that were read belong to a page that is no longer showing
    private var movedSite: String?
    private var picture: Data?  // what a "look" step saw, for the next plan only
    /// True while the steps come from an AI app over the socket: it can open files, so it gets no screenshot of an app the settings keep on this Mac.
    public var remote = false
    private let stopLock = NSLock()
    private var stopNow = false
    /// Set from any thread to end the task in hand before its next step.
    public var cancelled: Bool {
        get { stopLock.lock(); defer { stopLock.unlock() }; return stopNow }
        set { stopLock.lock(); stopNow = newValue; stopLock.unlock() }
    }

    /// The picture a "look" step took, handed over once.
    public func takePicture() -> Data? {
        defer { picture = nil }
        return picture
    }

    public init(config: Config, log: Log, confirm: @escaping (Ask) -> Bool) {
        self.config = config
        self.log = log
        self.confirm = confirm
    }

    /// The request in hand is a question about what is on screen: it is given more of a long page, and longer sentences, than a task is.
    public var reading = false
    /// The request in hand speaks of tabs, so the browser's tabs are listed beside the page.
    public var tabs = true
    /// What Glide last answered, so a bare "yes" to its own "typed, not sent yet" is the order to send.
    public var before = ""
    /// Clicks on listed things that follow one another in a plan go as real clicks with no wait in between (`rushing`: another follows).
    /// Measured on a counting window: a press through accessibility plays the button's own animation, a tenth of a second each.
    private var chained = false, rushing = false
    private var lastFast = 0.0
    /// The pause between the clicks of a burst. Measured on this Mac with a counting window: 300 of 300 clicks registered at every gap
    /// tried, down to half a millisecond. One millisecond leaves a browser room to keep up. The rate reached is in the README.
    static let clickGap: useconds_t = 1000

    /// For tests: the screen to plan against, in place of whatever app is in front of the person running them.
    public var fixed: [String: Any]?

    public func read(app: String? = nil) -> [String: Any] {
        if let fixed { return fixed }
        spot = nil
        moved = false
        do {
            if let app, config.level(app: app, host: nil) == "blocked" { throw Fail("\(app) is blocked in Glide's settings") }
            var r = try screen.snapshot(app: app, reading: reading, tabs: tabs)
            if !CGPreflightScreenCaptureAccess() { r["sight"] = false }  // Screen Recording is off: the planner is told, so it does not plan a look that cannot work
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
        switched = false
        let listed = { (a: [String: Any]) in a["do"] as? String == "click" && a["id"] != nil }
        for (i, a) in actions.enumerated() {
            // "go to the chat tab and type this there": the box to type in is on a page nobody has read yet. The plan ends here, as far as
            // it got, and the planner goes on from the new page. (A hidden tab's box would take the text and show nothing.)
            if switched, a["id"] != nil, a["do"] as? String != "close_tab" { return ["status": "done", "results": results, "partial": true] }
            rushing = listed(a) && i + 1 < actions.count && listed(actions[i + 1])
            chained = listed(a) && (rushing || (i > 0 && listed(actions[i - 1])))
            var r: [String: Any] = ["do": a["do"] as? String ?? "?", "app": screen.appName]
            let t0 = CFAbsoluteTimeGetCurrent()
            if cancelled {
                status = "cancelled"
                r["detail"] = "a new request took over"
            } else if config.stopOnTouch, idle() <= t0 - since {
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
                             app: String?, host: String?, config: Config, request: String = "") -> Verdict {
        var v: Verdict
        // a check that a person is there is theirs, whichever way a step would answer it: a click, a key on the box, typing the letters
        if Guard.humanCheck(element?.label ?? a["target"] as? String ?? "") {
            return .deny("This page wants to check that you are a person. That part is yours: do it, then tell me to carry on.")
        }
        let kind = a["do"] as? String
        // nor does Glide buy or pay, by a click or by Return or Space on the control: that one is always the person's own
        if kind == "click" || kind == "burst" || (kind == "key" && [36, 76, 49].contains(Keys.parse(a["keys"] as? String ?? "")?.code ?? 0)),
           Guard.buys(role: element?.role ?? "", label: element?.label ?? a["target"] as? String ?? "")
            || Guard.buys(role: "", label: a["target"] as? String ?? "") {  // and as the planner described it: "Pay button" over a bare "₹6,699"
            return .deny("Glide does not buy or pay for things. That last click is yours.")
        }
        switch kind {
        case "click", "burst":
            let label = element?.label ?? (a["target"] as? String ?? "")
            v = config.askBeforeCommit ? Guard.click(role: element?.role ?? "", label: label) : .allow
            if config.askBeforeCommit, v == .allow, app == "System Settings" { v = Guard.protection(label: label) }
            // one yes cannot stand for many sends, deletes or payments
            if a["do"] as? String == "burst", v != .allow { return .deny("\"\(label)\" sends, deletes or pays, so it is not clicked many times over. Ask for it once.") }
        case "window", "close_tab":
            v = .allow  // moving a window changes nothing inside it; an app set to view-only is still left alone, by the check below
        case "type", "add", "paste":
            let text = a["text"] as? String ?? "", role = element?.role ?? ""
            v = Guard.type(text: text, role: role, secure: config.blockPasswordFields && (element?.secure ?? false))
            if case .confirm = v, !config.askBeforeSecrets { v = .allow }
            // a pasted line break runs the line in a terminal, as Return does (typed text has its line breaks turned to spaces)
            if config.askBeforeCommit, v == .allow, a["do"] as? String == "paste", text.contains(where: \.isNewline), let app, Config.runsCode(app) {
                v = .confirm("In \(app) this runs what was pasted.")
            }
        case "key":
            // in chat and mail apps Return sends from any box, so it is judged like Return in a message box
            // (a search field is the one box there that only searches)
            // (and a box named for searching is one whatever kind of box the page built it from: Google's is a text area)
            let searching = focusedRole == "searchfield" || element?.label.contains(#/(?i)\bsearch\b/#) == true
            let role = searching ? "searchfield" : config.returnSends(app: app ?? "", host: host) ? "textarea" : focusedRole
            v = config.askBeforeCommit ? Guard.key(chord: a["keys"] as? String ?? "", focusedRole: role) : .allow
            // Return or Space on a button that has the focus presses it: judged as the click it is ("tab" to Send, then Space)
            if config.askBeforeCommit, v == .allow, let el = element, ["button", "link", "menuitem"].contains(el.role),
               let k = Keys.parse(a["keys"] as? String ?? ""), [36, 76, 49].contains(k.code) {
                v = Guard.click(role: el.role, label: el.label)
            }
            // shortcut: Mail's cmd+shift+d is the one send key known that is not Return; add an app's own here when another turns up
            if config.askBeforeCommit, app == "Mail", let k = Keys.parse(a["keys"] as? String ?? ""), k.code == Keys.parse("d")?.code,
               k.flags.contains([.maskCommand, .maskShift]) {
                v = .confirm("In Mail this shortcut sends the message.")
            }
            // with the app limits off a terminal is open to Glide, and Return there runs what was typed: asked about like a send.
            // Keypad Enter does the same, and so do control+m, control+j and control+o in a shell.
            if config.askBeforeCommit, let app, Config.runsCode(app), let k = Keys.parse(a["keys"] as? String ?? ""),
               [36, 76].contains(k.code) || (k.flags.contains(.maskControl) && [46, 38, 31].contains(k.code)) {
                v = .confirm("In \(app) this runs what was typed.")
            }
        case "open_url":
            v = Guard.openURL(a["url"] as? String ?? "", trusted: Config.knownSites + config.trustedHosts, named: request)
            if case .confirm = v, !config.askBeforeLinks { v = .allow }
            return v
        case "open_tiled":  // every page is judged as its own link: one refusal refuses them all, and the unfamiliar ones are asked about together
            var unknown: [String] = []
            for u in urls(a["urls"] as? String ?? "") {
                switch Guard.openURL(u.absoluteString, trusted: Config.knownSites + config.trustedHosts, named: request) {
                case .deny(let why): return .deny(why)
                case .confirm: unknown.append(u.host ?? "")
                case .allow: break
                }
            }
            if unknown.isEmpty || !config.askBeforeLinks { return .allow }
            return .confirm("\(unknown.joined(separator: ", ")) \(unknown.count == 1 ? "is" : "are") not on your trusted sites. A link taken from the screen can be a trap.")
        case "open_app":  // opening an app to look at it is fine; one the settings keep unread is not opened at all
            let name = a["name"] as? String ?? ""
            return config.level(app: name, host: nil) == "blocked" ? .deny("\(name) is blocked in Glide's settings") : .allow
        case "look", "screenshot":  // a picture shows everything on it, so none is taken of what the settings keep unread
            guard let app, config.level(app: app, host: host) == "blocked" else { return .allow }
            return .deny("\(host ?? app) is blocked in Glide's settings")
        default: return .allow
        }
        if let app {
            let level = config.level(app: app, host: host)
            if level == "look" || level == "blocked" { return .deny("\(host ?? app) is view-only in Glide's settings") }
            if level == "ask", v == .allow { v = .confirm("\(host ?? app) is set to always ask first.") }
        }
        return v
    }

    /// The request is only the order to do this ("send it", "okay, delete that now"), so asking "Send it?" would ask for what was just said.
    static func orders(_ request: String, _ verb: String, after before: String = "") -> Bool {
        let stems = ["send": "sen[dt]", "post": "post", "delete": "delet", "submit": "submit", "run": "run"]
        guard let stem = stems[verb] else { return false }
        let t = request.lowercased().split { !$0.isLetter }.joined(separator: " ")
        // a bare "yes" right after Glide's own "typed, not sent yet: say when" is that order too, and is not asked about again
        if Pilot.answer(request) == true, t.split(separator: " ").count <= 4,
           before.range(of: "\\b\(stem)", options: [.regularExpression, .caseInsensitive]) != nil { return true }
        let line = "((ok|okay|yes|yeah|now|please|just|go ahead and) )*\(verb)( (it|this|that|the (message|email|mail|reply|post|form|command)))?( (now|please|already))*"
        return t.range(of: "^\(line)$", options: .regularExpression) != nil
    }

    /// A planner sometimes closes a tab the long way round: it clicks the tab, then presses cmd+w. Written as the one step that closes
    /// that very tab, nothing depends on the click having landed first, and no other tab comes to the front on the way.
    /// And asked to go back to a page, it sometimes presses cmd+shift+t before clicking the page's tab (17 Dec 2026, twice in one
    /// session). That key reopens the last tab that was closed, which nobody asked for when the plan itself goes to a tab that is open.
    public static func tidy(_ actions: [[String: Any]], isTab: (String) -> Bool) -> [[String: Any]] {
        var out: [[String: Any]] = [], i = 0
        let w = Keys.parse("cmd+w"), reopen = Keys.parse("cmd+shift+t")
        let goesToTab = actions.contains { $0["do"] as? String == "click" && ($0["id"] as? String).map(isTab) == true }
        while i < actions.count {
            let a = actions[i]
            if goesToTab, a["do"] as? String == "key", let k = Keys.parse(a["keys"] as? String ?? ""), let reopen, k.code == reopen.code, k.flags == reopen.flags {
                i += 1
                continue
            }
            if a["do"] as? String == "click", let id = a["id"] as? String, isTab(id), i + 1 < actions.count, actions[i + 1]["do"] as? String == "key",
               let k = Keys.parse(actions[i + 1]["keys"] as? String ?? ""), let w, k.code == w.code, k.flags == w.flags {
                out.append(["do": "close_tab", "id": id])
                i += 2
            } else {
                out.append(a)
                i += 1
            }
        }
        return out
    }

    /// A question the person has answered already: the request is itself the order ("Send it."), or they said "Always allow"
    /// for this kind of step in this place.
    static func answered(_ why: String, what: String, place: String?, request: String, before: String, config: Config) -> Bool {
        let ask = Ask(what: what, why: why, site: nil, place: place)
        return orders(request, ask.verb, after: before) || ask.always.map(config.alwaysAllow.contains) ?? false
    }

    /// `unknown` marks a click found by sight with nothing readable under it.
    private func gate(_ a: [String: Any], _ what: String, element: (role: String, label: String, secure: Bool)? = nil,
                      focusedRole: String? = nil, app: String?, host: String?, unknown: Bool = false) throws -> Verdict {
        var v = Agent.judge(a, element: element, focusedRole: focusedRole, app: app, host: host, config: config, request: said)
        // "Send it." is the yes: a request that is nothing but the order for this very step is not asked about a second time
        let place = host ?? app
        // except when an AI app drives: its request text is its own, and a page it read can have put "send it" there (Always allow still counts)
        if case .confirm(let why) = v, Agent.answered(why, what: what, place: place, request: remote ? "" : said, before: before, config: config) { v = .allow }
        if unknown, v == .allow, config.askBeforeCommit { v = .confirm("Glide found this by sight and cannot tell what the click will do.") }
        // With the question to the person off, a link nobody named is still not opened blind. A refusal is told to the planner as a step
        // that failed, so it reaches the goal another way (a search, the site's own menu) instead of stopping.
        if v == .allow, !config.askBeforeLinks, let review {
            for host in Agent.strangers(a, config: config, request: said) where !review(said, host) {
                throw Fail("\(host) is not a site this request asks for, so it was not opened")
            }
        }
        switch v {
        case .allow: break
        case .deny(let why): throw Stop(status: "denied", detail: why)
        case .confirm(let why):
            try ask(what, why, site: a["do"] as? String == "open_url" ? URL(string: a["url"] as? String ?? "")?.host?.lowercased() : nil, place: place)
        }
        return v
    }

    private func ask(_ what: String, _ why: String, site: String? = nil, place: String? = nil) throws {
        let yes = confirm(Ask(what: what, why: why, site: site, place: place))
        since = CFAbsoluteTimeGetCurrent()  // answering the prompt is not an interruption
        if !yes {  // said as what did not happen, so it reads as an answer and not as the question again
            let not = ["send": "Not sent. It stays as typed: say \"send it\" when you want it sent.", "delete": "Not deleted.", "remove": "Not removed.",
                       "post": "Not posted.", "publish": "Not published.", "submit": "Not submitted.", "run": "Not run.", "open": "Not opened.", "type": "Not typed."]
            throw Stop(status: "declined", detail: not[Ask(what: what, why: why, site: site).verb] ?? "Okay, left as it was.")
        }
    }

    /// Before a real mouse click lands: the point must be on the app that was read, and whatever is really there passes the commit check too.
    /// What a real click at `p` would land on right now, or nil when another app's window is on top there.
    private func hit(_ p: CGPoint) -> AXUIElement? {
        var hit: AXUIElement?, pid: pid_t = 0
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &hit) == .success, let hit,
              AXUIElementGetPid(hit, &pid) == .success, pid == screen.pid else { return nil }
        return hit
    }

    private func checkPoint(_ p: CGPoint, intended: String, kind: String = "click") throws {
        guard screen.pid != 0, Screen.owner(at: p) == screen.pid else {
            throw Fail("\"\(intended)\" is covered or off screen; read the screen again")
        }
        // something else under the point is judged as this very step: a Buy button or a check that a person is there is refused,
        // whatever the switches say, and a burst is not aimed at anything a single click would be asked about
        guard let under = Screen.describe(at: p, pid: screen.pid, wantPress: false), under.label != intended else { return }
        switch Agent.judge(["do": kind], element: (under.role, under.label, under.secure), focusedRole: nil, app: nil, host: nil, config: config) {
        case .allow: break
        case .deny(let why):
            // plain words there mean the click missed what was meant ("Pay me back" in a chat's last line): aimed again, not refused.
            // Nothing is clicked either way, and the same words clicked by their own id are judged as themselves.
            if under.role == "statictext" { throw Fail("the click would land on \"\(under.label)\", not on \"\(intended)\"; click \"\(intended)\" by its own id") }
            throw Stop(status: "denied", detail: why)
        case .confirm(let why):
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
    private func focus() -> AXUIElement? { axElement(axCopy(AXUIElementCreateApplication(screen.pid), kAXFocusedUIElementAttribute)) }

    /// The click put the cursor in a text box it was not in before: the box inside or beside the listed one (a search field's real input).
    private func movedToABox(from was: AXUIElement?) -> Bool {
        guard let now = focus(), was.map({ !CFEqual($0, now) }) ?? true, var role = axCopy(now, kAXRoleAttribute) as? String else { return false }
        // the typing was judged for the box that was asked for: a password box that took the cursor instead gets none of it
        if config.blockPasswordFields, axCopy(now, kAXSubroleAttribute) as? String == "AXSecureTextField" { return false }
        if role.hasPrefix("AX") { role.removeFirst(2) }
        return Screen.inputs.contains(role.lowercased())
    }

    private func hasCursor(_ el: Element) -> Bool {
        var e = focus()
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
        // A page that redrew itself since it was read (a game, a feed) leaves the element behind. The one thing of the same kind and
        // name is found again, in a reading of its own so the ids the rest of the plan points at keep their meaning.
        if axFrame(el.ax) == nil {
            let again = Screen()
            _ = try? again.snapshot(app: screen.appName, reading: reading, tabs: tabs)
            let same = again.elements.values.filter { $0.role == el.role && $0.label == el.label }
            if same.count == 1 { return same[0] }
        }
        return el
    }

    public var trusted: Bool { AXIsProcessTrusted() }

    // MARK: windows and tabs

    static func urls(_ list: String) -> [URL] {
        list.split { $0 == " " || $0 == "\n" || $0 == "," }.compactMap { part in
            URL(string: part.contains("://") ? String(part) : "https://" + part).flatMap { ($0.host ?? "").contains(".") ? $0 : nil }  // a word is not an address
        }
    }

    /// Equal tiles for `count` windows inside `area`: up to three side by side, more in rows (four make two by two).
    static func grid(_ count: Int, in area: CGRect) -> [CGRect] {
        let cols = count <= 3 ? max(count, 1) : Int(Double(count).squareRoot().rounded(.up))
        let rows = Int((Double(count) / Double(cols)).rounded(.up))
        let w = (area.width / CGFloat(cols)).rounded(.down), h = (area.height / CGFloat(max(rows, 1))).rounded(.down)
        return (0..<count).map { CGRect(x: area.minX + CGFloat($0 % cols) * w, y: area.minY + CGFloat($0 / cols) * h, width: w, height: h) }
    }

    /// The main screen without the menu bar and the Dock, measured the way Accessibility measures: from the top-left of the first screen.
    static func desk() -> CGRect {
        let read = { () -> CGRect in
            guard let screen = NSScreen.main ?? NSScreen.screens.first, let first = NSScreen.screens.first else { return .zero }
            let v = screen.visibleFrame
            return CGRect(x: v.minX, y: first.frame.height - v.maxY, width: v.width, height: v.height)
        }
        return Thread.isMainThread ? read() : DispatchQueue.main.sync(execute: read)
    }

    /// Takes a window out of full screen and waits for the animation. True when it was full screen.
    static func leaveFullScreen(_ window: AXUIElement) -> Bool {
        guard (axCopy(window, "AXFullScreen") as? Bool) == true else { return false }
        AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanFalse)
        let t0 = CFAbsoluteTimeGetCurrent()
        while (axCopy(window, "AXFullScreen") as? Bool) == true, CFAbsoluteTimeGetCurrent() - t0 < 3 { CFRunLoopRunInMode(.defaultMode, 0.1, false) }
        CFRunLoopRunInMode(.defaultMode, 0.6, false)  // the window is still sliding into place when the flag has already changed
        return true
    }

    static func windows(of pid: pid_t) -> [AXUIElement] {
        ((axCopy(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as? [AXUIElement]) ?? []).filter {
            axCopy($0, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole
        }
    }

    /// Close enough to count as the same place: windows land a point or two off what was asked.
    static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 8 && abs(a.minY - b.minY) < 8 && abs(a.width - b.width) < 8 && abs(a.height - b.height) < 8
    }

    /// Moves and sizes a window. Returns what Accessibility answered to each step (0 is success), for the tile check.
    @discardableResult static func move(_ window: AXUIElement, to frame: CGRect) -> [Int32] {
        var p = frame.origin, s = frame.size
        guard let point = AXValueCreate(.cgPoint, &p), let size = AXValueCreate(.cgSize, &s) else { return [-1] }
        // Size, position, size. Small first, so the window fits where it is sent: one that would hang off the screen there is resized by the
        // system a moment later, over the size it was just given (measured: a bottom tile came out 92 points too tall). The second size is for a
        // window that could not grow to full height where it started.
        return [(kAXSizeAttribute, size), (kAXPositionAttribute, point), (kAXSizeAttribute, size)].map {
            AXUIElementSetAttributeValue(window, $0.0 as CFString, $0.1).rawValue
        }
    }

    /// Opens each page in its own browser window and lays the windows out as equal tiles. Returns the windows, in the order of the pages.
    // shortcut: Chromium browsers only (Chrome, Edge, Brave, Vivaldi, Opera), the ones that take --new-window; Safari and Firefox need their own way in
    func openTiled(_ pages: [URL]) throws -> [AXUIElement] {
        try needTrust()
        guard let browser = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!), let id = Bundle(url: browser)?.bundleIdentifier,
              ["chrome", "chromium", "brave", "edgemac", "vivaldi", "opera"].contains(where: id.lowercased().contains) else {
            throw Fail("pages side by side in their own windows work in Chrome, Edge and Brave, and this Mac's default browser is another one")
        }
        func open() -> [AXUIElement] {
            NSRunningApplication.runningApplications(withBundleIdentifier: id).first.map { Agent.windows(of: $0.processIdentifier) } ?? []
        }
        // A new window copies the full screen of the window in front, and a full-screen window cannot be moved (measured: the move is refused).
        // So the browser's own window leaves full screen first, and any new one that still arrives full screen does the same.
        fullScreenLeft = open().filter(Agent.leaveFullScreen)
        var mine: [AXUIElement] = []
        for page in pages {
            let seen = open()
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-n", "-a", browser.path, "--args", "--new-window", page.absoluteString]
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            // each window is waited for before the next is asked for, so the tiles come in the order of the pages
            let t0 = CFAbsoluteTimeGetCurrent()
            var new: AXUIElement?
            while new == nil, CFAbsoluteTimeGetCurrent() - t0 < 6 {
                CFRunLoopRunInMode(.defaultMode, 0.05, false)
                new = open().first { w in !seen.contains { CFEqual($0, w) } }
            }
            guard let new else { throw Fail("the browser did not open a window for \(page.host ?? "a page")") }
            _ = Agent.leaveFullScreen(new)
            mine.append(new)
        }
        // Chrome answers "done" to a new size and ignores it while an assistive app has its "enhanced user interface" on (measured),
        // and Glide turns that on to read web pages. So it goes off for the move; the next read of the screen turns it on again.
        // (measured twice: with it on, position, size, position left the size as it was; with it off the same three calls landed at once)
        var pid: pid_t = 0
        if let first = mine.first, AXUIElementGetPid(first, &pid) == .success {
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
        }
        let cells = Agent.grid(mine.count, in: Agent.desk())
        lastMoves = zip(mine, cells).map { Agent.move($0, to: $1) }
        // a browser goes on arranging a window it has just made, so each tile is looked at a moment later and put back if it drifted
        for _ in 0..<3 {
            CFRunLoopRunInMode(.defaultMode, 0.15, false)
            let drifted = zip(mine, cells).filter { w, cell in axFrame(w).map { !Agent.near($0, cell) } ?? false }
            if drifted.isEmpty { break }
            for (w, cell) in drifted { Agent.move(w, to: cell) }
        }
        NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.activate()
        since = CFAbsoluteTimeGetCurrent()  // the new windows are Glide's doing, not the person taking over
        return mine
    }

    /// A check of the one part of tiling that depends on the browser: two blank pages are opened side by side, measured, and closed again.
    public func tileCheck() -> [String: Any] {
        let front = NSWorkspace.shared.frontmostApplication  // the person's app gets its place back afterwards
        defer { front?.activate() }
        do {
            let windows = try openTiled([URL(string: "about:blank")!, URL(string: "about:blank")!])
            CFRunLoopRunInMode(.defaultMode, 0.5, false)
            let want = Agent.grid(2, in: Agent.desk()), got = windows.map { axFrame($0) ?? .zero }
            let ok = zip(want, got).allSatisfy(Agent.near)
            for w in windows { if let close = axElement(axCopy(w, kAXCloseButtonAttribute)) { AXUIElementPerformAction(close, kAXPressAction as CFString) } }
            for w in fullScreenLeft { AXUIElementSetAttributeValue(w, "AXFullScreen" as CFString, kCFBooleanTrue) }  // a check leaves things as it found them
            return ["status": ok ? "ok" : "error", "want": want.map { "\($0)" }, "got": got.map { "\($0)" }, "answers": lastMoves, "left_full_screen": fullScreenLeft.count]
        } catch {
            return ["status": "error", "detail": "\(error)"]
        }
    }

    /// "whatsapp" for web.whatsapp.com, "wikipedia" for en.wikipedia.org, "bbc" for www.bbc.co.uk.
    static func siteName(_ host: String) -> String {
        let labels = host.lowercased().split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return labels.first ?? "" }
        let twoPart = labels.count >= 3 && labels[labels.count - 1].count == 2 && labels[labels.count - 2].count <= 3  // co.uk, com.au
        return labels[labels.count - (twoPart ? 3 : 2)]
    }

    /// Does this tab title name the site? "WhatsApp", "(2) WhatsApp" and "MrBeast - Wikipedia" do; "whatsapp download - Google Search" names Google.
    static func tab(_ title: String, names site: String) -> Bool {
        var t = title.lowercased().trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("("), let end = t.firstIndex(of: ")") { t = t[t.index(after: end)...].trimmingCharacters(in: .whitespaces) }  // "(2) " unread
        if t == site { return true }
        // the dashes and dots sites put between a page's name and their own, written as code points
        return [" - ", " | ", " \u{2013} ", " \u{2014} ", " \u{00B7} ", " \u{2022} "].contains { t.hasSuffix($0 + site) || t.hasPrefix(site + $0) }
    }

    /// A tab the default browser already has on this site, so "go to WhatsApp" lands on the open one instead of a second copy.
    // shortcut: found by the tab's title, since a background tab's address cannot be read; a tab whose title does not carry the site's name is not found and the link opens as usual
    static func openTab(for url: URL) -> (tab: AXUIElement, window: AXUIElement, app: NSRunningApplication)? {
        guard let host = url.host, let browser = NSWorkspace.shared.urlForApplication(toOpen: url), let id = Bundle(url: browser)?.bundleIdentifier,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first,
              let found = openTab(named: siteName(host), in: app) else { return nil }
        return (found.tab, found.window, app)
    }

    /// "Go to WhatsApp", said in the browser with WhatsApp open in one of its tabs: that tab comes to the front, with no model asked
    /// and no second copy of the site. Returns the tab's title, or nil when the app in front is not the browser or no tab carries the name.
    public func goToTab(_ name: String) -> String? {
        guard AXIsProcessTrusted(), let front = NSWorkspace.shared.frontmostApplication,
              let browser = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!),
              front.bundleURL?.standardizedFileURL == browser.standardizedFileURL,
              !["look", "blocked"].contains(config.level(app: front.localizedName ?? "", host: nil)),
              let found = Agent.openTab(named: name.lowercased(), in: front) else { return nil }
        AXUIElementPerformAction(found.window, kAXRaiseAction as CFString)
        // (a press that opens something can report a timeout although it landed)
        guard [.success, .cannotComplete].contains(AXUIElementPerformAction(found.tab, kAXPressAction as CFString)) else { return nil }
        moved = true
        return found.title
    }

    static func openTab(named site: String, in app: NSRunningApplication) -> (tab: AXUIElement, window: AXUIElement, title: String)? {
        for window in windows(of: app.processIdentifier) {
            if let found = tabs(in: window).first(where: { tab($0.title, names: site) }) { return (found.tab, window, found.title) }
        }
        return nil
    }

    /// Text as the question before a step shows it: enough of it that what is being agreed to can be read (a code at the end of a
    /// long reply, the second line of a paste), and how many lines it has.
    static func shown(_ text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline).count
        return (text.count > 400 ? text.prefix(400) + "…" : text) + (lines > 1 ? " (\(lines) lines)" : "")
    }

    /// The tabs of one browser window, read from the browser's own frame.
    static func tabs(in window: AXUIElement) -> [(tab: AXUIElement, title: String)] {
        var found: [(tab: AXUIElement, title: String)] = [], queue = [(window, 0)], looked = 0
        while !queue.isEmpty, looked < 600 {
            let (e, depth) = queue.removeFirst()
            looked += 1
            let role = axCopy(e, kAXRoleAttribute) as? String ?? ""
            if role == "AXWebArea" { continue }  // the page itself is not searched, only the browser's own frame
            if role == kAXRadioButtonRole || role == "AXTab" {
                found.append((e, axCopy(e, kAXTitleAttribute) as? String ?? axCopy(e, kAXDescriptionAttribute) as? String ?? ""))
            } else if depth < 7 {
                queue += ((axCopy(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []).map { ($0, depth + 1) }
            }
        }
        return found
    }

    /// The installed app a spoken name means: "Chrome" is Google Chrome, "the calculator app" is Calculator.
    /// An exact name wins. Otherwise the shortest app name that has every asked word, or the longest app name found inside what was asked.
    static func app(named asked: String, among installed: [String]) -> String? {
        func words(_ s: String) -> [String] { s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        if let exact = installed.first(where: { $0.caseInsensitiveCompare(asked) == .orderedSame }) { return exact }
        let want = words(asked).filter { !["the", "my", "app", "application", "browser"].contains($0) }
        if want.isEmpty { return nil }
        if let has = installed.filter({ want.allSatisfy(words($0).contains) }).min(by: { $0.count < $1.count }) { return has }
        return installed.filter { !words($0).isEmpty && words($0).allSatisfy(want.contains) }.max { $0.count < $1.count }
    }

    static func installedApps() -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities", home + "/Applications"]
            .flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }
            .filter { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) }
    }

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
        case "click", "burst":
            try needTrust()
            if a["id"] == nil, let what = a["target"] as? String {  // described, not listed: find it by sight
                guard let locate else { throw Fail("click needs \"id\"") }
                let p = try locate(what)
                let owner = Screen.owner(at: p)
                guard screen.pid != 0, owner == screen.pid else {
                    let other = owner.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName } ?? "nothing"
                    throw Fail("that spot is on \(other), not on the app Glide last read; read the screen again")
                }
                // judged by what is really under the point and by how it was described: a risky word in either one asks first
                let under = Screen.describe(at: p, pid: screen.pid, wantPress: false)
                let judged = (role: under?.role ?? "", label: [under?.label ?? "", what].joined(separator: " "), secure: under?.secure ?? false)
                if try gate(a, "Click \(under.map { "\"\($0.label)\"" } ?? what)", element: judged, app: screen.appName, host: screen.host, unknown: under == nil) != .allow {
                    try stillThere(p, under?.label)
                }
                onTarget?(CGRect(origin: p, size: .zero), what, "click")
                return clickAt(p, pid: screen.pid).merging(["label": what, "tier": "vision"]) { $1 }
            }
            let el = try element(a)
            _ = try gate(a, "Click \"\(el.label)\"", element: (el.role, el.label, el.secure), app: screen.appName, host: screen.host)
            if let window = el.window {  // a tab in another of the browser's windows: that window comes forward with the tab showing
                let w = Watch(screen.pid)
                AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                AXUIElementPerformAction(el.ax, kAXPressAction as CFString)
                moved = true
                return w.settle().merging(["label": el.label, "role": "tab", "tier": "ax"]) { $1 }
            }
            let frame = axFrame(el.ax)
            // "click Start, then click it many times": the first click made the page swap its start button for the click area, so the
            // thing itself is gone, but the place is the same. Each click of the burst is still judged by what is under it.
            let id = a["id"] as? String ?? ""
            let centre = frame.map { CGPoint(x: $0.midX, y: $0.midY) } ?? (spot?.id == id ? spot?.at : nil)
            if let centre { spot = (id, centre) }
            onTarget?(frame, el.label, "click")
            if el.role == "radiobutton", !el.inWeb { switched = true }
            let w = Watch(screen.pid)
            let t0 = CFAbsoluteTimeGetCurrent()
            var r: [String: Any] = ["label": el.label, "role": el.role, "tier": "ax"]
            if a["do"] as? String == "burst" {
                // Many clicks on one thing (a click-speed test, a counter): real clicks, one wait at the end. The pointer is held on the spot meanwhile.
                // Every click is looked at first, as a single click is. The first clicks may change what is under the pointer (a test's
                // start button gives way to its click area). After that a change means the test is over and its result is up, so the
                // clicking ends there and the result stays. It also ends when the person touches the keyboard or mouse, on "stop",
                // Escape twice or a new request. Measured on a click-speed site: 3,000 clicks counted in its 5 seconds (18 Dec 2026).
                let times = min(max(Int(a["times"] as? String ?? "") ?? a["times"] as? Int ?? 1, 1), 20_000)
                guard let p = centre else { throw Fail("could not press \"\(el.label)\"; read the screen again") }
                try checkPoint(p, intended: el.label, kind: "burst")
                NSRunningApplication(processIdentifier: screen.pid)?.activate()
                CFRunLoopRunInMode(.defaultMode, 0.05, false)
                // A click test's start button turns into its click area, and a counter changes its number: those are clicked on.
                // What a single click would be asked about or refused (a send, a delete, a purchase, a human check) is not.
                let harmless = { [config] (e: AXUIElement) -> Bool in
                    guard let d = Screen.describe(e, wantPress: false) else { return true }  // a bare area of the page with no name
                    return !Guard.humanCheck(d.label) && !Guard.buys(role: d.role, label: d.label)
                        && (!config.askBeforeCommit || Guard.click(role: d.role, label: d.label) == .allow)
                }
                // the same thing: the same element, or one of the same kind and name with only its digits changed (a counter on it)
                let name = { (e: AXUIElement) in Screen.describe(e, wantPress: false).map { $0.role + " " + $0.label.filter { !$0.isNumber } } }
                guard var last = hit(p) else { throw Fail("\"\(el.label)\" is covered or off screen; read the screen again") }
                let b0 = CFAbsoluteTimeGetCurrent()
                var done = 0, ended: Error?
                while done < times, !cancelled {
                    guard let now = hit(p) else { break }  // another app's window came over it
                    if !CFEqual(now, last), name(now) != name(last) {
                        if done > 3 { break }
                        guard harmless(now) else {
                            ended = Fail("something that is not for clicking many times came under the pointer after \(done) clicks, so the clicking stopped")
                            break
                        }
                    }
                    last = now
                    // Glide's own clicks press no key and move no mouse, so either of those in this burst's time is the person
                    if config.stopOnTouch, done % 50 == 49, [CGEventType.keyDown, .scrollWheel, .mouseMoved].contains(where: {
                        CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) < CFAbsoluteTimeGetCurrent() - b0 - 0.05 }) {
                        ended = Stop(status: "interrupted", detail: "you used the mouse or keyboard, so Glide stopped after \(done) clicks")
                        break
                    }
                    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
                    }
                    done += 1
                    usleep(Agent.clickGap)
                }
                since = CFAbsoluteTimeGetCurrent()  // our own clicks are not the human
                if let ended { throw ended }
                r["times"] = done
                r["per_second"] = Int(Double(done) / max(CFAbsoluteTimeGetCurrent() - b0, 0.001))
                return r.merging(w.settle()) { $1 }
            }
            // One of several clicks in a row, on something that is on screen with nothing over it: a real click, which the app takes at once.
            if chained, let frame, case let p = CGPoint(x: frame.midX, y: frame.midY), Screen.owner(at: p) == screen.pid,
               Screen.describe(at: p, pid: screen.pid, wantPress: false)?.label == el.label {
                // an app that is not in front yet would take the first click as the one that brings it forward, and lose it
                if NSWorkspace.shared.frontmostApplication?.processIdentifier != screen.pid {
                    NSRunningApplication(processIdentifier: screen.pid)?.activate()
                    _ = until(0.5) { NSWorkspace.shared.frontmostApplication?.processIdentifier == screen.pid }
                    CFRunLoopRunInMode(.defaultMode, 0.1, false)
                }
                for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
                }
                usleep(Agent.clickGap)
                lastFast = CFAbsoluteTimeGetCurrent()
                since = lastFast  // our own click is not the human
                r["tier"] = "fast"
                // with another click to follow, only long enough for what this one opened (a menu, a popover) to be there when the next is checked
                return r.merging(rushing ? w.settle(first: 0.03, quiet: 0.02, limit: 0.3) : w.settle()) { $1 }
            }
            if el.pressable {
                // real clicks sent a moment ago are still on their way to the app: a press through accessibility must not overtake them
                if CFAbsoluteTimeGetCurrent() - lastFast < 0.05 { CFRunLoopRunInMode(.defaultMode, 0.05, false) }
                let pressed = AXUIElementPerformAction(el.ax, kAXPressAction as CFString)
                // a press that opens a dialog can report a timeout although it landed, and a second click would then hit whatever came up
                if pressed == .success || pressed == .cannotComplete {
                    r["act_ms"] = (CFAbsoluteTimeGetCurrent() - t0) * 1000
                    return rushing ? r : r.merging(w.settle()) { $1 }
                }
            }
            // no press action (most text fields, many web items): a real click, after checking what it will land on
            if AXUIElementPerformAction(el.ax, "AXScrollToVisible" as CFString) == .success {
                CFRunLoopRunInMode(.defaultMode, 0.1, false)
                // a page takes a moment to scroll there: the click waits until the thing's middle is on the app's own window
                _ = until(0.6) { axFrame(el.ax).map { Screen.owner(at: CGPoint(x: $0.midX, y: $0.midY)) == screen.pid } ?? false }
            }
            guard let spot = axFrame(el.ax) else { throw Fail("could not press \"\(el.label)\"; read the screen again") }
            let p = CGPoint(x: spot.midX, y: spot.midY)
            try checkPoint(p, intended: el.label)
            return r.merging(clickAt(p, pid: screen.pid)) { $1 }

        case "type", "add":
            try needTrust()
            guard let text = a["text"] as? String else { throw Fail("type needs \"text\"") }
            let el = try element(a)
            let verdict = try gate(a, "Type \"\(Agent.shown(text))\" into \"\(el.label)\"", element: (el.role, el.label, el.secure), app: screen.appName, host: screen.host)
            onTarget?(axFrame(el.ax), el.label, "type")
            let w = Watch(screen.pid)
            AXUIElementSetAttributeValue(el.ax, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            // "add" goes after what the box holds, with a space between: the next thing dictated must not wipe the one before
            // (17 Dec 2026: three parts of one message, each typed over the last)
            let held = kind == "add" ? (axCopy(el.ax, kAXValueAttribute) as? String ?? "") : ""
            let lead = held.isEmpty || held.last?.isWhitespace == true ? "" : " "
            // web pages only notice real keystrokes; native fields take the value directly, which is faster
            if el.inWeb || AXUIElementSetAttributeValue(el.ax, kAXValueAttribute as CFString, (held + lead + text) as CFString) != .success {
                // browsers move the cursor a moment after being asked; if it never arrives, click into the field
                if !until(0.5, { hasCursor(el) }) {
                    guard let spot = axFrame(el.ax) else { throw Fail("could not put the cursor in \"\(el.label)\"") }
                    let p = CGPoint(x: spot.midX, y: spot.midY)
                    try checkPoint(p, intended: el.label)
                    let was = focus()
                    _ = clickAt(p, pid: screen.pid)
                    guard until(0.5, { hasCursor(el) || movedToABox(from: was) }) else { throw Fail("could not put the cursor in \"\(el.label)\"") }
                }
                // "type" selects all, so typing replaces like the direct path does; "add" puts the cursor after the last word instead
                for keys in kind == "add" ? ["cmd+down", "cmd+right"] : ["cmd+a"] {
                    if let k = Keys.parse(keys) { chord(k.code, k.flags, pid: screen.pid) }
                }
                // shortcut: a line break typed as a key would press Return, which sends in chat boxes, so it becomes a space; multi-line typing into web pages needs its own send-safe path
                keystrokes(String((lead + text).map { $0.isNewline ? " " : $0 }), pid: screen.pid)
            }
            // text the safety rules questioned stays out of the log
            // The log gets how much was typed, never the words: a dictated message or a password said aloud does not sit in a file for
            // a month. Text the safety rules questioned is marked, so the Activity list and a saved route leave it out too.
            return w.settle().merging(["label": el.label, "role": el.role, "tier": "ax"]) { $1 }.merging(verdict == .allow ? ["chars": text.count] : ["text": "[withheld]"]) { $1 }

        case "key":
            try needTrust()
            guard let keys = a["keys"] as? String, let (code, flags) = Keys.parse(keys) else {
                throw Fail("unknown keys \(a["keys"] ?? "nil")")
            }
            // In a browser cmd+shift+w closes the whole window. A planner reached for it to close two tabs (16 Dec 2026) and every tab went.
            // It is told so and plans again; asked for the window itself, it goes through.
            if screen.host != nil, let all = Keys.parse("cmd+shift+w"), code == all.code, flags == all.flags,
               said.range(of: #"\bwindows?\b"#, options: [.regularExpression, .caseInsensitive]) == nil {
                throw Fail("cmd+shift+w closes the whole window with every tab in it, and the user did not ask for the window. Close tabs with close_tab and each tab's id")
            }
            let app = try target()
            let pid = app.processIdentifier
            let focused = axElement(axCopy(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute))
            // the same role names the screen list uses, so a search field is known as one
            let role = focused.flatMap { Screen.describe($0, wantPress: false)?.role } ?? focused.flatMap { axCopy($0, kAXRoleAttribute) as? String }.map { String($0.dropFirst(2)).lowercased() }
            let on = focused.flatMap { Screen.describe($0, wantPress: false) }.map { (role: $0.role, label: $0.label, secure: $0.secure) }
            // Return in a one-line box of a web form submits the form, which presses its main button. On a page that shows a buy or pay
            // control that could be the purchase, so the button meant is clicked instead, and that click is judged.
            if [36, 76].contains(code), pid == screen.pid, screen.host != nil, role == "textfield", on?.label.contains(#/(?i)\bsearch\b/#) != true,
               screen.elements.values.contains(where: { $0.role == "button" && Guard.buys(role: $0.role, label: $0.label) }) {  // only a button submits a form
                throw Fail("Return in this box would submit the form, and this page has a buy or pay button. Click the button you mean instead")
            }
            _ = try gate(a, "Press \(keys)", element: on, focusedRole: role, app: app.localizedName ?? "", host: pid == screen.pid ? screen.host : nil)
            let w = Watch(pid)
            chord(code, flags, pid: pid)
            return w.settle().merging(["keys": keys]) { $1 }

        case "open_url":
            guard let url = a["url"] as? String else { throw Fail("open_url needs \"url\"") }
            _ = try gate(a, "Open \(url)", app: nil, host: nil)
            // "go to WhatsApp" with WhatsApp already open in the browser means that tab, not a second copy of the site
            if let u = URL(string: url), u.path.count <= 1, u.query == nil, u.fragment == nil, let found = Agent.openTab(for: u) {
                let r = launch(["url": url, "tab": "already open"]) {
                    AXUIElementPerformAction(found.window, kAXRaiseAction as CFString)
                    AXUIElementPerformAction(found.tab, kAXPressAction as CFString)
                    found.app.activate()
                }
                (moved, movedSite) = (true, u.host?.lowercased())
                return r
            }
            let r = launch(["url": url]) { NSWorkspace.shared.open(URL(string: url)!) }
            (moved, movedSite) = (true, URL(string: url)?.host?.lowercased())
            return r

        case "open_app":
            // the name goes to the system's app lookup, never a path, so a plan cannot launch an arbitrary file
            guard let asked = a["name"] as? String, !asked.contains("/") else { throw Fail("open_app needs an app \"name\"") }
            let name = Agent.app(named: asked, among: Agent.installedApps()) ?? asked
            _ = try gate(a.merging(["name": name]) { $1 }, "Open \(name)", app: nil, host: nil)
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
            guard found else { throw Fail("\(asked) is not installed on this Mac") }
            (moved, movedSite) = (true, nil)
            return r

        case "open_tiled":
            let pages = Agent.urls(a["urls"] as? String ?? "")
            guard (2...6).contains(pages.count) else { throw Fail("open_tiled needs two to six urls, separated by spaces") }
            _ = try gate(a, "Open \(pages.count) pages side by side", app: nil, host: nil)
            _ = try openTiled(pages)
            (moved, movedSite) = (true, nil)
            return ["pages": pages.count]

        case "paste":
            try needTrust()
            guard let text = a["text"] as? String else { throw Fail("paste needs \"text\"") }
            let app = try target()
            let pid = app.processIdentifier
            let under = axElement(axCopy(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute)).flatMap { Screen.describe($0, wantPress: false) }
            let verdict = try gate(a, "Paste \"\(Agent.shown(text))\"", element: under.map { ($0.role, $0.label, $0.secure) }, app: app.localizedName ?? "", host: pid == screen.pid ? screen.host : nil)
            // Pasting never presses Return, so rows and lines go in without sending anything.
            // shortcut: only plain text on the clipboard is put back afterwards, keep every type once someone loses a copied picture this way
            let board = NSPasteboard.general
            let kept = board.string(forType: .string)
            board.clearContents()
            board.setString(text, forType: .string)
            // the markers clipboard managers agree on (nspasteboard.org): passing through, not to be kept in their history
            for marker in ["org.nspasteboard.TransientType", "org.nspasteboard.ConcealedType"] { board.setString("", forType: .init(marker)) }
            let w = Watch(pid)
            let t0 = CFAbsoluteTimeGetCurrent()
            if let v = Keys.parse("cmd+v") { chord(v.code, v.flags, pid: pid) }
            let r = w.settle()
            // A busy page gets to the keystroke late. Put back sooner, the person's own clipboard would be what gets pasted.
            CFRunLoopRunInMode(.defaultMode, max(0, 0.5 - (CFAbsoluteTimeGetCurrent() - t0)), false)
            board.clearContents()
            if let kept { board.setString(kept, forType: .string) }
            return r.merging(verdict == .allow ? ["chars": text.count] : ["text": "[withheld]"]) { $1 }

        case "close_tab":  // one tab of the browser, by its own close button: no other tab comes forward and the window stays
            try needTrust()
            let el = try element(a)
            guard el.role == "radiobutton", !el.inWeb else { throw Fail("\(a["id"] ?? "that") is not a browser tab: the tabs are the radiobutton lines of the browser's own bar") }
            let app = try target()
            _ = try gate(a, "Close the tab \(el.label)", app: app.localizedName ?? "", host: nil)
            let w = Watch(app.processIdentifier)
            let own = ((axCopy(el.ax, kAXChildrenAttribute) as? [AXUIElement]) ?? []).first { axCopy($0, kAXRoleAttribute) as? String == kAXButtonRole }
            if let own {
                AXUIElementPerformAction(own, kAXPressAction as CFString)
            } else if let w4 = Keys.parse("cmd+w") {  // a browser whose tabs carry no close button: the tab is chosen, then closed with the key
                AXUIElementPerformAction(el.ax, kAXPressAction as CFString)
                usleep(150_000)
                chord(w4.code, w4.flags, pid: app.processIdentifier)
            }
            return w.settle().merging(["label": el.label, "role": "tab", "tier": "ax"]) { $1 }

        case "window":
            try needTrust()
            let app = try target()
            let pid = app.processIdentifier, name = app.localizedName ?? "the app in front"
            guard let to = a["to"] as? String else { throw Fail("window needs \"to\"") }
            _ = try gate(a, "Change the \(name) window", app: name, host: pid == screen.pid ? screen.host : nil)
            if to == "hide_others" {
                // Glide itself stays: hiding it would hide the overlay too
                let keep = [pid, ProcessInfo.processInfo.processIdentifier]
                for other in NSWorkspace.shared.runningApplications where other.activationPolicy == .regular && !keep.contains(other.processIdentifier) { other.hide() }
                return ["to": to]
            }
            guard let window = axElement(axCopy(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute)) ?? Agent.windows(of: pid).first else {
                throw Fail("\(name) has no window open")
            }
            let w = Watch(pid)
            let answer: AXError
            switch to {
            case "full_screen", "leave_full_screen":
                answer = AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, to == "full_screen" ? kCFBooleanTrue : kCFBooleanFalse)
            case "minimize":
                answer = AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
            case "close":
                guard let close = axElement(axCopy(window, kAXCloseButtonAttribute)) else { throw Fail("that window has no close button") }
                answer = AXUIElementPerformAction(close, kAXPressAction as CFString)
            default:
                throw Fail("window \"to\" is one of full_screen, leave_full_screen, minimize, close, hide_others")
            }
            guard answer == .success else { throw Fail("the \(name) window did not take that") }
            return w.settle(first: 0.8).merging(["to": to]) { $1 }

        case "point":
            // nothing is touched: the overlay draws an arrow to the element, so the person sees where it is
            let el = try element(a)
            onTarget?(axFrame(el.ax), a["text"] as? String ?? el.label, "point")
            return ["label": el.label, "role": el.role]

        case "circle":  // nothing is touched here either: a circle is drawn round the element
            let el = try element(a)
            onTarget?(axFrame(el.ax), "", "circle")
            return ["label": el.label, "role": el.role]

        case "note":
            // nothing happens on screen: the text rides along in what was done, so the planner still has it on the next screen
            return ["chars": (a["text"] as? String ?? "").count]

        case "look", "screenshot":
            // shortcut: judged by the app in front; a private window showing behind it is still in the picture, hide those apps first if that matters
            let front = NSWorkspace.shared.frontmostApplication
            let app = front?.localizedName ?? screen.appName, host = front?.processIdentifier == screen.pid ? screen.host : nil
            let saving = a["do"] as? String == "screenshot"
            _ = try gate(a, saving ? "Save a screenshot" : "Look at the screen", app: app, host: host)
            guard saving else {
                picture = try Shot.main().png
                return ["tier": "vision"]
            }
            if remote, config.level(app: app, host: host) == "look" {
                throw Stop(status: "denied", detail: "the app in front is kept on this Mac by Glide's settings")
            }
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: ".")
            let file = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0].appendingPathComponent("Glide \(stamp).png")
            try Shot.main(full: true).png.write(to: file)
            return ["file": file.lastPathComponent]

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
        let running = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
        open()
        let t0 = CFAbsoluteTimeGetCurrent()
        while CFAbsoluteTimeGetCurrent() - t0 < 2, front() == before, w?.last == nil {
            CFRunLoopRunInMode(.defaultMode, 0.02, false)
        }
        var r = info
        if let now = front(), now != before, now != me {
            r.merge(Watch(now).settle(first: running.contains(now) ? 0.15 : 1.0)) { $1 }  // an app that was already open is there at once; a launch needs its second
        } else if let w {
            r.merge(w.settle()) { $1 }
        }
        return r
    }
}
