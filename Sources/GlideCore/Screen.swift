import AppKit
import ApplicationServices

public struct Fail: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

public struct Element {
    public let ax: AXUIElement
    public let role: String  // "AX" dropped and lowercased: button, link, textfield
    public let label: String
    public let secure: Bool
    public let inWeb: Bool
    public let pressable: Bool
    /// For a browser tab that is in another window than the one read: that window.
    public var window: AXUIElement? = nil
}

func axCopy(_ e: AXUIElement, _ attribute: String) -> CFTypeRef? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(e, attribute as CFString, &v) == .success ? v : nil
}

func axPoint(_ v: Any) -> CGPoint? {
    var p = CGPoint.zero
    return CFGetTypeID(v as CFTypeRef) == AXValueGetTypeID() && AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
}

func axSize(_ v: Any) -> CGSize? {
    var s = CGSize.zero
    return CFGetTypeID(v as CFTypeRef) == AXValueGetTypeID() && AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
}

func axElement(_ v: CFTypeRef?) -> AXUIElement? {
    guard let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    return (v as! AXUIElement)
}

/// Reads the front window of an app as a short text list the planner can act on.
public final class Screen {
    public private(set) var pid: pid_t = 0
    public private(set) var appName = ""
    public private(set) var host: String?  // site shown in the app's first web page, if any
    public private(set) var elements: [String: Element] = [:]
    public init() {}

    public func clear() {
        pid = 0
        appName = ""
        host = nil
        elements = [:]
    }

    public static let inputs: Set<String> = ["textfield", "textarea", "searchfield", "combobox"]

    static func clip(_ s: String, _ most: Int = 80) -> String {
        String(s.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\"", with: "'").prefix(most))
    }

    /// One line per element: `e7 button "Star"`. A password field is marked and its contents are never shown.
    public static func line(ref: String, role: String, label: String, value: String?, secure: Bool = false, most: Int = 80) -> String {
        var s = "\(ref) \(role) \"\(clip(label, most))\""
        if secure { return s + " secure" }
        if let value, !value.isEmpty { s += " value \"\(clip(value))\"" }
        return s
    }

    /// The nearest labelled thing at or above an element: a click often lands on the text inside a button.
    static func describe(_ start: AXUIElement, wantPress: Bool) -> (role: String, label: String, secure: Bool, ax: AXUIElement)? {
        var el: AXUIElement? = start
        for _ in 0..<6 {
            guard let e = el else { return nil }
            let str = { (a: String) in (axCopy(e, a) as? String) ?? "" }
            var role = str(kAXRoleAttribute)
            if role.hasPrefix("AX") { role.removeFirst(2) }
            role = role.lowercased()
            let label = [str(kAXTitleAttribute), str(kAXDescriptionAttribute), role == "statictext" ? str(kAXValueAttribute) : "",
                         str(kAXPlaceholderValueAttribute), str(kAXHelpAttribute)].first { !$0.isEmpty } ?? ""
            var acts: CFArray?
            let pressable = AXUIElementCopyActionNames(e, &acts) == .success && ((acts as? [String]) ?? []).contains(kAXPressAction)
            if !label.isEmpty || inputs.contains(role), !wantPress || pressable || inputs.contains(role) {
                return (role, label, str(kAXSubroleAttribute) == "AXSecureTextField", e)
            }
            el = axElement(axCopy(e, kAXParentAttribute))
        }
        return nil
    }

    /// What that app has under a point on screen (top-left origin), if it says.
    /// Asked of the app itself, so Glide's own overlay is never the answer.
    static func describe(at p: CGPoint, pid: pid_t, wantPress: Bool) -> (role: String, label: String, secure: Bool, ax: AXUIElement)? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateApplication(pid), Float(p.x), Float(p.y), &hit) == .success, let hit else { return nil }
        return describe(hit, wantPress: wantPress)
    }

    /// The app whose window is on top at a point (top-left origin), looking through Glide's own overlay.
    /// Windows above the menu bar's level are skipped: those are other tools' overlays, which pass clicks through.
    static func owner(at p: CGPoint) -> pid_t? {
        // the system's own hit test. A list of window frames cannot answer this: invisible click-through windows
        // (Notification Centre keeps one over the whole screen) would look like they cover everything.
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &hit) == .success, let hit else { return nil }
        var pid: pid_t = 0
        return AXUIElementGetPid(hit, &pid) == .success ? pid : nil
    }

    /// After a step opened something: follow the app now in front. Ids from the screen read before it no longer mean anything.
    /// `site` is the host of a link that was just opened; without one the app is read once to learn which site it shows.
    func follow(site: String?) {
        elements = [:]
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        // the site really in front decides, not the one a link pointed at: a link can redirect to a site with stricter limits
        if AXIsProcessTrusted(), (try? snapshot()) != nil {
            elements = [:]
        } else {
            pid = front.processIdentifier
            appName = front.localizedName ?? ""
            host = nil
        }
        if host == nil { host = site }  // not readable yet (still loading): the site that was asked for
    }

    public static func running(_ name: String?) throws -> NSRunningApplication {
        let me = ProcessInfo.processInfo.processIdentifier
        if let name {
            // Glide itself is never a target, so the agent cannot press its own Allow button
            let match = NSWorkspace.shared.runningApplications.first {
                $0.processIdentifier != me && $0.localizedName?.caseInsensitiveCompare(name) == .orderedSame
            }
            guard let match else { throw Fail("\(name) is not running") }
            return match
        }
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != me else {
            throw Fail("no app is in front; name one with \"app\"")
        }
        return front
    }

    private static var seen = Set<pid_t>()
    private static let seenLock = NSLock()  // one list for every Screen, and two can read at once (the tests do)
    // One second per question to any app, set once for the whole process: a hung app must not stall a read for minutes.
    private static let patience: Void = { AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.0) }()

    /// `reading`: the request is a question about the page, so more of a long page is listed and its sentences are kept longer.
    /// `tabs`: list the browser's tabs beside the page. A window can hold ninety, half a second of reading for the planner on every step,
    /// so a request that does not speak of tabs goes without them.
    public func snapshot(app name: String? = nil, limit: Int = 200, reading: Bool = false, tabs: Bool = true) throws -> [String: Any] {
        guard AXIsProcessTrusted() else {
            throw Fail("Accessibility is off for Glide. Turn it on in System Settings, Privacy & Security, Accessibility.")
        }
        _ = Screen.patience
        let t0 = CFAbsoluteTimeGetCurrent()
        let target = try Screen.running(name)
        let who = target.localizedName ?? "the app"
        let root = AXUIElementCreateApplication(target.processIdentifier)
        // Chrome and Electron only build their page tree once an assistive client asks for it.
        AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        let first = Screen.seenLock.withLock { Screen.seen.insert(target.processIdentifier).inserted }

        let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute,
                     kAXPlaceholderValueAttribute, kAXHelpAttribute, kAXChildrenAttribute, kAXPositionAttribute, kAXSizeAttribute] as CFArray
        let room = reading ? limit : 80
        var more = false
        var parts: [(AXUIElement, String)] = []  // pieces of text gathered onto another piece's line, kept so the pointer can still find them
        var lines: [String] = []
        var found: [String: Element] = [:]
        var site: String?
        var title = ""
        var read: AXUIElement?, browser = false
        for attempt in 0..<3 {
            let window = axElement(axCopy(root, kAXFocusedWindowAttribute)) ?? axElement(axCopy(root, kAXMainWindowAttribute))
                ?? (axCopy(root, kAXWindowsAttribute) as? [AXUIElement])?.first
            guard let window else { throw Fail("\(who) has no open window") }
            read = window
            title = (axCopy(window, kAXTitleAttribute) as? String) ?? ""
            lines = []
            found = [:]
            var strip = Set<String>()  // the tabs listed so far, by place and name
            site = nil
            more = false
            parts = []
            let bounds = axFrame(window)
            var emptyPage = false
            var area: CGRect?  // the part of the window the web page shows in
            var controls = 0   // the browser's own buttons listed once the page has been read
            var stack: [(AXUIElement, Bool, Int, String)] = [(window, false, 0, "")]
            var runs: [Int: (line: Int, text: String)] = [:]  // for each parent, the line its words are gathered on
            var visited = 0
            // three seconds at most: a slow app gives a partial list, never a stuck Glide
            while let (el, web, parent, under) = stack.popLast(), lines.count < limit, visited < 12000, CFAbsoluteTimeGetCurrent() - t0 < 3 {
                visited += 1
                var raw: CFArray?
                let err = AXUIElementCopyMultipleAttributeValues(el, names, [], &raw)
                if err == .cannotComplete, visited == 1 { throw Fail("\(who) is not responding") }
                guard err == .success, let v = raw as? [Any], v.count == 10 else { continue }
                // On a web page, what is above the window has been scrolled past and what is below comes with a scroll. The planner reads
                // about 2,000 tokens a second (measured: a 200-line list 2.4 s, a 50-line one 1.0 s), so only what is on screen is listed,
                // and what is below fills the list up to `room`.
                // Chrome reports what is off screen as a sliver one point high on the page's top or bottom edge (measured: 1,569 of a
                // Wikipedia article's 1,809 links and pieces of text); a browser that gives the real place puts it beyond the edge.
                // A sliver on the top edge can also be a section that starts above and runs on down the screen, so nothing above is
                // skipped whole: it is only not listed itself. What starts below the bottom edge is below with all that is in it.
                var hidden = false
                if web, let edge = area ?? bounds, let p = axPoint(v[8]), let size = axSize(v[9]), size.width > 0, size.height > 0 {
                    hidden = p.y + size.height <= edge.minY + 1
                    if p.y >= edge.maxY - 1, lines.count >= room {
                        more = true
                        continue
                    }
                }
                let str = { (i: Int) in (v[i] as? String) ?? "" }
                var role = str(0)
                if role.hasPrefix("AX") { role.removeFirst(2) }
                role = role.lowercased()
                let kids = v[7] as? [AXUIElement] ?? []
                if role == "webarea" {
                    if site == nil { site = (axCopy(el, "AXURL") as? URL)?.host?.lowercased() }
                    if kids.isEmpty { emptyPage = true }
                    if area == nil, let p = axPoint(v[8]), let size = axSize(v[9]) { area = CGRect(origin: p, size: size) }
                }
                var named = under  // the nearest listed link or button above what is inside this element
                let secure = str(1) == "AXSecureTextField"
                let isInput = Screen.inputs.contains(role)
                let isText = role == "statictext"
                let label = [str(2), str(3), isText ? str(4) : "", str(5), str(6)].first { !$0.isEmpty } ?? ""
                if hidden {
                    more = true
                } else if !label.isEmpty || isInput {
                    var acts: CFArray?
                    let pressable = AXUIElementCopyActionNames(el, &acts) == .success && ((acts as? [String]) ?? []).contains(kAXPressAction)
                    // a named readout (a calculator's display, a status field) shows what it says, not only what it is called
                    let shown = isInput || (isText && str(4) != label)
                    // A web paragraph's words come in pieces, one between every two links: two thirds of a Wikipedia page's lines, ten letters
                    // each at the median. They are gathered on the first piece's line, so the list is shorter and a sentence reads whole.
                    let piece = web && isText && !shown
                    if pressable { named = label }
                    if isText, !under.isEmpty, under.localizedCaseInsensitiveContains(label) {
                        // the words of a link or button that is already listed under those words: not listed a second time
                    } else if piece, let run = runs[parent] {
                        let ref = "e\(run.line + 1)"
                        runs[parent] = (run.line, run.text + " " + label)
                        lines[run.line] = Screen.line(ref: ref, role: role, label: run.text + " " + label, value: nil, most: reading ? 300 : 40)
                        parts.append((el, ref))
                    } else if !web, area != nil, role == "radiobutton", !strip.insert("\(axPoint(v[8]).map { "\(Int($0.x)),\(Int($0.y))" } ?? "")|\(label)").inserted {
                        // In full screen Chrome keeps a second copy of its tab strip in the same place (measured: 20 tabs listed as 40).
                        // Each tab is listed once, or closing "both Wikipedia tabs" would be asked of four.
                    } else if !web, area != nil, !isInput, role == "radiobutton" ? !tabs : controls >= 25 {
                        // A browser's own bar can hold a hundred buttons (bookmarks, a close button for every tab). Beside a page it gets
                        // its tabs, its boxes and 25 of the rest: measured, a 20-tab window otherwise filled the list back up to its limit.
                        more = true
                    } else if pressable || isInput || (isText && (!piece || label.contains { $0.isLetter || $0.isNumber })) {
                        if !web, area != nil, !isInput, role != "radiobutton" { controls += 1 }
                        let ref = "e\(lines.count + 1)"
                        if piece { runs[parent] = (lines.count, label) }
                        found[ref] = Element(ax: el, role: role, label: label, secure: secure, inWeb: web, pressable: pressable)
                        // a task needs a paragraph's first words to know what it is beside; a question about the page needs the sentence
                        // and a browser's tabs, of which there can be eighty, are known by how their titles begin
                        let tab = !web && area != nil && role == "radiobutton"
                        // (the tab that is showing says so: without it "go back to Claude" cannot be told from being there already)
                        // A page's own radio buttons are listed as "radio": in a browser "radiobutton" means a tab, and the planner
                        // is told so (measured: the eight on a Wikipedia page were counted as eight more tabs).
                        lines.append(Screen.line(ref: ref, role: web && role == "radiobutton" ? "radio" : role, label: label, value: shown ? str(4) : tab && (v[4] as? NSNumber)?.intValue == 1 ? "in front" : nil, secure: secure, most: reading && web ? 300 : piece || tab ? 40 : 80))
                    }
                }
                let nowWeb = web || role == "webarea"
                // (a tab's own close button is not listed under it: close_tab presses it, and thirty buttons named Close say nothing)
                if web || role != "radiobutton" { for k in kids.reversed() { stack.append((k, nowWeb, visited, named)) } }
            }
            browser = area != nil
            // the first time an app is asked, its page tree takes a moment to appear: look again rather than report a bare toolbar
            guard first, attempt < 2, emptyPage || lines.count < 15, CFAbsoluteTimeGetCurrent() - t0 < 2 else { break }
            CFRunLoopRunInMode(.defaultMode, 0.4, false)
        }
        pid = target.processIdentifier
        appName = target.localizedName ?? ""
        host = site
        // A browser's other windows (a second profile, another desktop) hold tabs too. A tab asked for by name could not be found when
        // it was one window back (17 Dec 2026: "it is called Claude Duet"), so they are listed after this window's, when tabs are.
        if tabs, browser, let read {
            for other in Agent.windows(of: target.processIdentifier) where !CFEqual(other, read) {
                var strip = Set<String>()  // full screen keeps copies of the tab strip in the same place: each tab once
                for t in Agent.tabs(in: other) where !t.title.isEmpty && lines.count < limit + 40 {
                    guard strip.insert("\(axFrame(t.tab).map { "\(Int($0.minX)),\(Int($0.minY))" } ?? "")|\(t.title)").inserted else { continue }
                    let ref = "e\(lines.count + 1)"
                    found[ref] = Element(ax: t.tab, role: "radiobutton", label: t.title, secure: false, inWeb: false, pressable: true, window: other)
                    lines.append(Screen.line(ref: ref, role: "radiobutton", label: t.title, value: "in another window"))
                }
            }
        }
        // "this" and "that" mean what the pointer is on: the listed element under it, or the nearest listed thing it sits inside
        var pointer = ""
        var hit: AXUIElement?
        if let p = CGEvent(source: nil)?.location, AXUIElementCopyElementAtPosition(root, Float(p.x), Float(p.y), &hit) == .success {
            var el = hit
            for _ in 0..<8 where pointer.isEmpty {
                guard let e = el else { break }
                pointer = found.first { CFEqual($0.value.ax, e) }?.key ?? parts.first { CFEqual($0.0, e) }?.1 ?? ""
                el = axElement(axCopy(e, kAXParentAttribute))
            }
            // not in the list (past its limit on a long page, or a kind the list leaves out): added, so "this" always has an element
            if pointer.isEmpty, let hit, let d = Screen.describe(hit, wantPress: true), !d.label.isEmpty {
                pointer = "e\(lines.count + 1)"
                found[pointer] = Element(ax: d.ax, role: d.role, label: d.label, secure: d.secure, inWeb: site != nil, pressable: !Screen.inputs.contains(d.role))
                lines.append(Screen.line(ref: pointer, role: d.role, label: d.label, value: nil, secure: d.secure))
            }
        }
        if more { lines.append("(not everything is listed: pagedown or pageup brings up more of the page)") }
        elements = found
        return [
            "status": "ok", "app": appName, "site": site ?? "", "window": title, "pointer": pointer,
            "elements": lines.joined(separator: "\n"), "count": lines.count,
            "ms": Int((CFAbsoluteTimeGetCurrent() - t0) * 1000),
        ]
    }
}
