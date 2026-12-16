import AppKit

/// Command-V, A, C and X for a text field whose window has no menu bar behind it (the type bar, the API key box).
func editKey(_ event: NSEvent, in field: NSTextField) -> Bool {
    guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, let editor = field.currentEditor() else { return false }
    let actions: [String: Selector] = [
        "v": #selector(NSText.paste(_:)), "a": #selector(NSText.selectAll(_:)), "c": #selector(NSText.copy(_:)), "x": #selector(NSText.cut(_:)),
    ]
    guard let action = actions[event.charactersIgnoringModifiers ?? ""] else { return false }
    return editor.tryToPerform(action, with: field)
}

final class BarField: NSTextField {
    override func performKeyEquivalent(with event: NSEvent) -> Bool { editKey(event, in: self) || super.performKeyEquivalent(with: event) }
}

/// The type bar: a glass box at the top of the screen for typing a request. It takes the keyboard without taking the front app's place,
/// so what is typed is about the app the person was already in. Return sends, Escape closes.
final class TypeBar: NSPanel, NSTextFieldDelegate {
    private let field = BarField()
    var onSend: (String) -> Void = { _ in }
    var onClose: () -> Void = {}

    convenience init() {
        let size = NSSize(width: 640, height: 54)
        self.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .darkAqua)

        let glass = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))  // the same dark glass as the overlay's pill
        glass.material = .hudWindow
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 18
        glass.layer?.cornerCurve = .continuous
        glass.layer?.masksToBounds = true
        glass.layer?.borderWidth = 1
        glass.layer?.borderColor = NSColor(white: 1, alpha: 0.14).cgColor

        let ring = NSView(frame: NSRect(x: 20, y: 18, width: 18, height: 18))  // the pill's orb, still
        ring.wantsLayer = true
        ring.layer?.cornerRadius = 9
        ring.layer?.borderWidth = 2
        ring.layer?.borderColor = NSColor(red: 0.25, green: 0.8, blue: 1, alpha: 1).cgColor

        field.frame = NSRect(x: 52, y: 14, width: size.width - 72, height: 26)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 18)
        field.textColor = .white
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = self
        glass.addSubview(ring)
        glass.addSubview(field)
        contentView = glass
    }

    override var canBecomeKey: Bool { true }

    /// The grey line shown while nothing is typed: what to do, or the words being heard.
    func hint(_ text: String) { field.placeholderString = text }

    func open(hint: String) {
        field.placeholderString = hint
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            setFrameOrigin(NSPoint(x: (screen.frame.midX - frame.width / 2).rounded(), y: screen.visibleFrame.maxY - frame.height - 12))
        }
        makeKeyAndOrderFront(nil)
        makeFirstResponder(field)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            field.stringValue = ""
            orderOut(nil)
            if !text.isEmpty { onSend(text) }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            orderOut(nil)
            onClose()
            return true
        default:
            return false
        }
    }
}
