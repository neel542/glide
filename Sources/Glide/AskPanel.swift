import AppKit

/// The question Glide asks before anything risky.
/// It takes the keyboard without bringing Glide to the front, so Return and Escape answer the question
/// instead of landing in the app Glide is working in (where Return could send a message).
final class AskPanel: NSPanel {
    private let always = NSButton(checkboxWithTitle: "", target: nil, action: nil)

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { NSApp.stopModal(withCode: .cancel) }  // Escape
    @objc private func answer(_ sender: NSButton) { NSApp.stopModal(withCode: sender.tag == 1 ? .OK : .cancel) }

    /// Shows the question and waits. Only a click on the yes button is a yes: Escape, No and no answer within `wait` seconds mean no,
    /// and Return does nothing, so a key meant for the app Glide is working in can never approve.
    /// `key` reports whether the question really held the keyboard, for the log.
    static func ask(_ what: String, _ why: String, yes go: String, alwaysFor site: String?, wait: TimeInterval = 60) -> (yes: Bool, always: Bool, key: Bool) {
        let p = AskPanel(contentRect: .zero, styleMask: [.titled, .nonactivatingPanel, .utilityWindow, .hudWindow], backing: .buffered, defer: false)
        p.title = "Glide"
        p.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)  // above Glide's own overlay
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false

        let title = NSTextField(wrappingLabelWithString: what)
        title.font = .boldSystemFont(ofSize: 14)
        let body = NSTextField(wrappingLabelWithString: why)
        body.textColor = .secondaryLabelColor
        let no = NSButton(title: "No", target: p, action: #selector(answer(_:)))
        let yes = NSButton(title: go, target: p, action: #selector(answer(_:)))
        yes.tag = 1
        yes.controlSize = .large
        yes.bezelColor = .controlAccentColor
        var rows: [NSView] = [title, body]
        if let site {
            p.always.title = "Always allow links to \(site)"
            rows.append(p.always)
        }
        rows.append(NSStackView(views: [yes, no]))
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
        for label in [title, body] { label.widthAnchor.constraint(equalToConstant: 380).isActive = true }
        p.contentView = stack
        p.initialFirstResponder = no  // with keyboard navigation on, a stray Space must not land on the yes button
        p.setContentSize(stack.fittingSize)
        p.center()
        p.makeKeyAndOrderFront(nil)

        var key = false
        // a timer cannot stop a modal wait, only abort it; either way the answer is no
        let giveUp = Timer(timeInterval: wait, repeats: false) { _ in NSApp.abortModal() }
        let look = Timer(timeInterval: 0.3, repeats: false) { _ in key = p.isKeyWindow }
        for t in [giveUp, look] { RunLoop.main.add(t, forMode: .common) }
        let code = NSApp.runModal(for: p)
        giveUp.invalidate()
        look.invalidate()
        p.orderOut(nil)
        return (code == .OK, p.always.state == .on, key || p.isKeyWindow)
    }
}
