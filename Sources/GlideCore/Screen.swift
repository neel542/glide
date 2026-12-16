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
}

func axCopy(_ e: AXUIElement, _ attribute: String) -> CFTypeRef? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(e, attribute as CFString, &v) == .success ? v : nil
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

    static func clip(_ s: String) -> String {
        String(s.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\"", with: "'").prefix(80))
    }

    /// One line per element: `e7 button "Star"`. A password field is marked and its contents are never shown.
    public static func line(ref: String, role: String, label: String, value: String?, secure: Bool = false) -> String {
        var s = "\(ref) \(role) \"\(clip(label))\""
        if secure { return s + " secure" }
        if let value, !value.isEmpty { s += " value \"\(clip(value))\"" }
        return s
    }

    /// The nearest labelled thing at or above an element: a click often lands on the text inside a button.
    static func describe(_ start: AXUIElement, wantPress: Bool) -> (role: String, label: String, secure: Bool)? {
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
                return (role, label, str(kAXSubroleAttribute) == "AXSecureTextField")
            }
            el = axElement(axCopy(e, kAXParentAttribute))
        }
        return nil
    }

    /// What that app has under a point on screen (top-left origin), if it says.
    /// Asked of the app itself, so Glide's own overlay is never the answer.
    static func describe(at p: CGPoint, pid: pid_t, wantPress: Bool) -> (role: String, label: String, secure: Bool)? {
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

    public func snapshot(app name: String? = nil, limit: Int = 200) throws -> [String: Any] {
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
                     kAXPlaceholderValueAttribute, kAXHelpAttribute, kAXChildrenAttribute] as CFArray
        var lines: [String] = []
        var found: [String: Element] = [:]
        var site: String?
        var title = ""
        for attempt in 0..<3 {
            let window = axElement(axCopy(root, kAXFocusedWindowAttribute)) ?? axElement(axCopy(root, kAXMainWindowAttribute))
                ?? (axCopy(root, kAXWindowsAttribute) as? [AXUIElement])?.first
            guard let window else { throw Fail("\(who) has no open window") }
            title = (axCopy(window, kAXTitleAttribute) as? String) ?? ""
            lines = []
            found = [:]
            site = nil
            var emptyPage = false
            var stack: [(AXUIElement, Bool)] = [(window, false)]
            var visited = 0
            // three seconds at most: a slow app gives a partial list, never a stuck Glide
            while let (el, web) = stack.popLast(), lines.count < limit, visited < 4000, CFAbsoluteTimeGetCurrent() - t0 < 3 {
                visited += 1
                var raw: CFArray?
                let err = AXUIElementCopyMultipleAttributeValues(el, names, [], &raw)
                if err == .cannotComplete, visited == 1 { throw Fail("\(who) is not responding") }
                guard err == .success, let v = raw as? [Any], v.count == 8 else { continue }
                let str = { (i: Int) in (v[i] as? String) ?? "" }
                var role = str(0)
                if role.hasPrefix("AX") { role.removeFirst(2) }
                role = role.lowercased()
                let kids = v[7] as? [AXUIElement] ?? []
                if role == "webarea" {
                    if site == nil { site = (axCopy(el, "AXURL") as? URL)?.host?.lowercased() }
                    if kids.isEmpty { emptyPage = true }
                }
                let secure = str(1) == "AXSecureTextField"
                let isInput = Screen.inputs.contains(role)
                let isText = role == "statictext"
                let label = [str(2), str(3), isText ? str(4) : "", str(5), str(6)].first { !$0.isEmpty } ?? ""
                if !label.isEmpty || isInput {
                    var acts: CFArray?
                    let pressable = AXUIElementCopyActionNames(el, &acts) == .success && ((acts as? [String]) ?? []).contains(kAXPressAction)
                    if pressable || isInput || isText {
                        let ref = "e\(lines.count + 1)"
                        found[ref] = Element(ax: el, role: role, label: label, secure: secure, inWeb: web, pressable: pressable)
                        // a named readout (a calculator's display, a status field) shows what it says, not only what it is called
                        let shown = isInput || (isText && str(4) != label)
                        lines.append(Screen.line(ref: ref, role: role, label: label, value: shown ? str(4) : nil, secure: secure))
                    }
                }
                let nowWeb = web || role == "webarea"
                for k in kids.reversed() { stack.append((k, nowWeb)) }
            }
            // the first time an app is asked, its page tree takes a moment to appear: look again rather than report a bare toolbar
            guard first, attempt < 2, emptyPage || lines.count < 15, CFAbsoluteTimeGetCurrent() - t0 < 2 else { break }
            CFRunLoopRunInMode(.defaultMode, 0.4, false)
        }
        pid = target.processIdentifier
        appName = target.localizedName ?? ""
        host = site
        elements = found
        return [
            "status": "ok", "app": appName, "site": site ?? "", "window": title,
            "elements": lines.joined(separator: "\n"), "count": lines.count,
            "ms": Int((CFAbsoluteTimeGetCurrent() - t0) * 1000),
        ]
    }
}
