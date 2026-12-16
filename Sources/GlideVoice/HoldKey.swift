import AppKit

/// Push-to-talk on the RIGHT Option key (key code 61). The global monitor needs the Accessibility permission.
public final class HoldKey {
    private var monitors: [Any] = []
    private var isDown = false

    public init(onDown: @escaping () -> Void, onUp: @escaping () -> Void) {
        let handle: (NSEvent) -> Void = { [weak self] event in
            guard let self, event.keyCode == 61 else { return }
            // 0x40 is NX_DEVICERALTKEYMASK: right Option specifically, so a held left Option does not count.
            let down = event.modifierFlags.rawValue & 0x40 != 0
            guard down != self.isDown else { return }
            self.isDown = down
            down ? onDown() : onUp()
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: handle) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { handle($0); return $0 }) { monitors.append(local) }
    }

    deinit { monitors.forEach(NSEvent.removeMonitor) }
}
