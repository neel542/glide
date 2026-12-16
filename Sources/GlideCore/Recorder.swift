import AppKit
import ApplicationServices

/// "Watch me": records what the person clicks and types as recipe steps, so the task can be replayed later with no model.
/// Needs the Accessibility permission. macOS itself hides keystrokes typed into password fields from this kind of listener.
public final class Recorder {
    public private(set) var steps: [[String: String]] = []
    private var monitors: [Any] = []
    private var typing: (role: String, label: String, text: String)?

    public init() {}

    public var isRecording: Bool { !monitors.isEmpty }

    public func start() {
        steps = []
        typing = nil
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .keyDown]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] e in self?.note(e) }) { monitors.append(m) }
    }

    /// Stops and returns the steps. `spoken` is what the person called the task; typed text found in it becomes a {slot}.
    public func stop(spoken: String) -> Recipe? {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        flush()
        guard !steps.isEmpty else { return nil }
        var trigger = spoken
        var n = 0
        for i in steps.indices {
            guard steps[i]["do"] == "type", let text = steps[i]["text"], text.count >= 3,
                  let r = trigger.range(of: text, options: .caseInsensitive) else { continue }
            n += 1
            trigger.replaceSubrange(r, with: "{text\(n)}")
            steps[i]["text"] = "{text\(n)}"
        }
        return Recipe(name: Recipes.tidy(spoken), trigger: Recipes.tidy(trigger), steps: steps)
    }

    private func flush() {
        if let t = typing, !t.text.isEmpty { steps.append(["do": "type", "role": t.role, "label": t.label, "text": t.text]) }
        typing = nil
    }

    private func note(_ e: NSEvent) {
        if e.type == .leftMouseDown {
            flush()
            // AppKit counts from the bottom-left of the main screen, the accessibility API from its top-left
            guard let screenHeight = NSScreen.screens.first?.frame.height else { return }
            let p = CGPoint(x: NSEvent.mouseLocation.x, y: screenHeight - NSEvent.mouseLocation.y)
            guard let app = Screen.owner(at: p), let d = Screen.describe(at: p, pid: app, wantPress: true), !d.label.isEmpty else { return }
            steps.append(["do": "click", "role": d.role, "label": d.label])
            return
        }
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        let named: [UInt16: String] = [36: "Return", 48: "Tab", 53: "Escape", 51: "Delete", 123: "Left", 124: "Right", 125: "Down", 126: "Up"]
        if !mods.isEmpty || named[e.keyCode] != nil {
            if e.keyCode == 51, typing != nil {  // backspace while typing just edits the text
                typing!.text = String(typing!.text.dropLast())
                return
            }
            flush()
            var chord: [String] = []
            if mods.contains(.command) { chord.append("cmd") }
            if mods.contains(.control) { chord.append("ctrl") }
            if mods.contains(.option) { chord.append("alt") }
            if e.modifierFlags.contains(.shift) { chord.append("shift") }
            guard let key = named[e.keyCode] ?? e.charactersIgnoringModifiers?.lowercased(), !key.isEmpty else { return }
            steps.append(["do": "key", "keys": (chord + [key]).joined(separator: "+")])
            return
        }
        guard let chars = e.characters, !chars.isEmpty else { return }
        if typing == nil {
            guard let focused = axElement(axCopy(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute)),
                  let d = Screen.describe(focused, wantPress: false), !d.secure else { return }
            typing = (d.role, d.label, "")
        }
        typing!.text += chars
    }
}
