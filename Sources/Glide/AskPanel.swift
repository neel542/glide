import AppKit

/// The question Glide asks before anything risky.
/// It takes the keyboard without bringing Glide to the front, so a Return meant for the app Glide is working in lands here and does nothing
/// (there it could send a message). Only a click on the yes button is a yes; Escape and No are a no.
/// A question about sending, posting or deleting has a third answer, "Always allow": yes, and never asked there again.
final class AskPanel: NSPanel {
    private let always = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private static weak var up: AskPanel?
    private var voiced: Bool?
    private var voicedAlways = false
    static var isUp: Bool { up != nil }
    /// An answer that was spoken. A modal wait can only be ended from outside by aborting it, so the answer travels on the panel.
    static func spoken(_ yes: Bool, always: Bool = false) {
        guard let up else { return }
        up.voiced = yes
        up.voicedAlways = yes && always
        // from a timer of the question's own run loop, as its time limit does: the one place a modal wait may be ended from outside
        RunLoop.main.add(Timer(timeInterval: 0, repeats: false) { _ in NSApp.abortModal() }, forMode: .common)
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { NSApp.stopModal(withCode: .cancel) }  // Escape
    @objc private func answer(_ sender: NSButton) { NSApp.stopModal(withCode: sender.tag == 1 ? .OK : sender.tag == 2 ? .continue : .cancel) }

    /// Shows the question and waits. Only a click on the yes button is a yes: Escape, No and no answer within `wait` seconds mean no,
    /// and Return does nothing, so a key meant for the app Glide is working in can never approve.
    /// `key` reports whether the question really held the keyboard, for the log.
    /// `forever`: what "Always allow" would stop asking about, in a line; nil for a question that is asked every time.
    static func ask(_ what: String, _ why: String, yes go: String, alwaysFor site: String?, forever: String? = nil,
                    wait: TimeInterval = 60) -> (yes: Bool, always: Bool, forever: Bool, key: Bool) {
        let p = make(what, why, yes: go, alwaysFor: site, forever: forever)
        p.center()
        p.makeKeyAndOrderFront(nil)

        var key = false
        // a timer cannot stop a modal wait, only abort it; either way the answer is no
        let giveUp = Timer(timeInterval: wait, repeats: false) { _ in NSApp.abortModal() }
        let look = Timer(timeInterval: 0.3, repeats: false) { _ in key = p.isKeyWindow }
        for t in [giveUp, look] { RunLoop.main.add(t, forMode: .common) }
        up = p
        let code = NSApp.runModal(for: p)
        up = nil
        giveUp.invalidate()
        look.invalidate()
        p.orderOut(nil)
        let said = p.voiced ?? (code == .OK || code == .continue)
        return (said, p.always.state == .on, said && forever != nil && (p.voicedAlways || code == .continue), key || p.isKeyWindow)
    }

    /// The question as a panel, laid out and not yet shown.
    static func make(_ what: String, _ why: String, yes go: String, alwaysFor site: String?, forever: String?) -> AskPanel {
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
        var buttons: [NSView] = [yes, no]
        if let forever {
            let note = NSTextField(wrappingLabelWithString: forever)
            note.font = .systemFont(ofSize: 11)
            note.textColor = .tertiaryLabelColor
            note.widthAnchor.constraint(equalToConstant: 380).isActive = true
            rows.append(note)
            let every = NSButton(title: "Always allow", target: p, action: #selector(answer(_:)))
            every.tag = 2
            every.controlSize = .large
            buttons.insert(every, at: 1)
        }
        rows.append(NSStackView(views: buttons))
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
        for label in [title, body] { label.widthAnchor.constraint(equalToConstant: 380).isActive = true }
        p.contentView = stack
        p.initialFirstResponder = no  // with keyboard navigation on, a stray Space must not land on the yes button
        p.setContentSize(stack.fittingSize)
        return p
    }
}
