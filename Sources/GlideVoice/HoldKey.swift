import AppKit

/// The talk key, one right-hand modifier: hold it to speak, tap it to type. The global monitor needs the Accessibility permission.
public final class HoldKey {
    /// The keys that can be the talk key, with the key code and the device mask that mean the RIGHT one, so the left one never counts.
    public static let keys: [(name: String, code: UInt16, mask: UInt)] = [
        ("Right Option", 61, 0x40), ("Right Command", 54, 0x10), ("Right Control", 62, 0x2000),
    ]

    /// The key as keyboards print it: a Windows-style keyboard says Alt, and has a Windows key where Command is.
    public static func label(_ name: String) -> String {
        ["Right Option": "Right Option (Alt)", "Right Command": "Right Command (Windows key)"][name] ?? name
    }

    private var monitors: [Any] = []
    private var isDown = false
    private var talking = false  // the hold lasted long enough to count as speaking
    private var chord = false  // another key went down meanwhile: a shortcut or an accent, neither a tap nor talk
    private var press = 0

    public init(key: String = "Right Option", onDown: @escaping () -> Void, onUp: @escaping () -> Void, onTap: @escaping () -> Void = {}) {
        let key = HoldKey.keys.first { $0.name == key } ?? HoldKey.keys[0]
        let handle: (NSEvent) -> Void = { [weak self] event in
            guard let self else { return }
            if event.type == .keyDown { return self.chord = true }
            guard event.keyCode == key.code else { return }
            let down = event.modifierFlags.rawValue & key.mask != 0
            guard down != self.isDown else { return }
            self.isDown = down
            if down {
                (self.talking, self.chord) = (false, false)
                self.press += 1
                let mine = self.press
                // a tap is over within a fifth of a second, so the microphone only opens for a real hold
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                    guard let self, self.isDown, self.press == mine, !self.chord else { return }
                    self.talking = true
                    onDown()
                }
            } else if self.talking {
                onUp()
            } else if !self.chord {
                onTap()
            }
        }
        let events: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: handle) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: events, handler: { handle($0); return $0 }) { monitors.append(local) }
    }

    deinit { monitors.forEach(NSEvent.removeMonitor) }
}
