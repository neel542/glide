import AppKit

public enum HUDState { case idle, listening, muted, thinkingLocal, thinkingClaude, acting, waiting, stopped }

/// The one button on the pill: stop while a task runs, the microphone while Glide listens, red while it is muted.
public enum PillButton { case stop, mic, muted }

/// Click-through overlay on the main screen: edge glow, top-centre pill, agent pointer and its marks.
@MainActor public final class HUD {
    // live: the blur sits under the pill, so the pill fill is a light dark tint on top of it
    private let stage = Stage(pillFill: NSColor(white: 0, alpha: 0.35).cgColor)
    private var panel: NSPanel?
    private let blur = NSVisualEffectView()
    private var state = HUDState.idle
    private var generation = 0

    public init() {
        stage.onPill = { [weak self] frame, duration in self?.movePill(frame, duration) }
    }

    /// How large the pill, the pointer and the marks are drawn: 1 is the smallest.
    public var size: CGFloat {
        get { stage.size }
        set { stage.setSize(newValue) }
    }

    /// The colour Glide writes in, or nil for the usual white.
    public var ink: NSColor? {
        get { stage.ink }
        set { stage.ink = newValue }
    }

    /// Called when the pill's button is clicked. The button sits at the pill's right end while there is one to show,
    /// and is the one part of the overlay that takes a click: everything else lets clicks through to the app below.
    public var onButton: ((PillButton) -> Void)?
    public var button: PillButton? {
        didSet {
            guard button != oldValue else { return }
            stage.keyRoom = button == .muted ? 34 : 26
            stage.stoppable = button != nil
            placeStop()
        }
    }
    private var stopPanel: NSPanel?
    private var pillFrame = CGRect.zero

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    public func set(_ new: HUDState) {
        let wasHidden = state == .idle || state == .stopped
        state = new
        generation += 1
        switch new {
        case .idle:
            hide(after: 0)
        case .stopped:
            stopPanel?.orderOut(nil)
            guard panel?.isVisible == true else { return } // nothing on screen to stop
            stage.apply(.stopped, activate: false, reduce: reduceMotion)
            hide(after: stage.hasText ? stage.readTime : 0.35) // a reason on screen stays long enough to read
        default:
            if wasHidden { show() }
            stage.apply(new, activate: wasHidden, reduce: reduceMotion)
        }
        placeStop()
    }

    /// How long the text now showing should stay up so it can be read.
    public var readTime: Double { stage.readTime }

    /// `written`: the line is Glide's answer or its last word on a task, so it is drawn large.
    public func text(_ line: String, written: Bool = false) { stage.set(text: line, animated: panel?.isVisible == true, written: written) }

    public func steps(_ lines: [String], done: Int) { stage.set(steps: lines, done: done, animated: panel?.isVisible == true) }

    public func level(_ value: Float) {
        guard state == .listening else { return }
        stage.level(CGFloat(min(max(value, 0), 1)))
    }

    /// The agent is about to click this element (Accessibility frame, top-left origin): the pointer glides there,
    /// presses, and the element's frame lights up briefly. Returns at once; the click itself is never held up.
    public func point(at rect: CGRect?, label: String) { act(rect, label, typing: false) }

    /// The agent is about to type into this field: the pointer glides there and becomes a blinking caret,
    /// and the field stays outlined with a sweep of light until `typingDone()`, the next point or a state change.
    public func typing(in rect: CGRect?, label: String) { act(rect, label, typing: true) }

    /// The text is in: the field's outline fades and the caret turns back into the arrow.
    public func typingDone() { stage.endTyping(reduce: reduceMotion) }

    /// Draws an arrow from a short label to this element (Accessibility frame), for showing the person where something is.
    /// It stays `seconds`, then fades by itself.
    public func arrow(to rect: CGRect, label: String, seconds: Double = 4) {
        guard let r = layerRect(rect) else { return }
        stage.annotate(r, label: label, seconds: seconds, reduce: reduceMotion)
    }

    /// Draws a circle round this element (Accessibility frame), to mark it. It stays `seconds`, then fades by itself.
    public func circle(_ rect: CGRect, seconds: Double = 4) {
        guard let r = layerRect(rect) else { return }
        stage.annotate(r, label: "", seconds: seconds, reduce: reduceMotion)
    }

    /// A task finished well: a check mark in the orb and one sweep of the edge. `confetti` adds the burst, kept for the few
    /// moments that earn it, so it stays a celebration.
    public func finish(confetti: Bool = false) {
        guard panel?.isVisible == true else { return }
        stage.finish(reduce: reduceMotion, confetti: confetti)
    }

    /// The request, shown small and dim above the answer, so question and answer read apart. Empty removes it.
    public func question(_ text: String) { stage.set(question: text, animated: panel?.isVisible == true) }

    private func act(_ rect: CGRect?, _ label: String, typing: Bool) {
        // shortcut: the pointer lives on the overlay's screen only; targets on another display are not drawn.
        guard let rect, let r = layerRect(rect) else { return stage.label(label) }
        stage.act(on: r, label: label, typing: typing, reduce: reduceMotion)
    }

    /// An Accessibility frame in the overlay's layer space, or nil while the overlay is not on screen.
    private func layerRect(_ rect: CGRect) -> CGRect? {
        guard let panel, panel.isVisible, let primary = NSScreen.screens.first else { return nil }
        return Motion.layerRect(rect, panel: panel.frame, primaryHeight: primary.frame.height)
    }

    /// Renders the HUD for a state offscreen (no window shown), for visual review.
    public static func preview(_ state: HUDState, text: String, steps: [String], done: Int, size: CGSize, button: PillButton? = nil, factor: CGFloat = 1) -> NSImage {
        // shortcut: no window means no behind-window blur, so the pill gets a near-opaque fill standing in for blur plus tint.
        let s = Stage(pillFill: NSColor(srgbRed: 0.07, green: 0.08, blue: 0.10, alpha: 0.9).cgColor)
        let scale: CGFloat = 2
        var pill = CGRect.zero
        s.onPill = { frame, _ in pill = frame }
        s.resize(size, scale: scale)
        s.setSize(factor)
        s.keyRoom = button == .muted ? 34 : 26
        s.stoppable = button != nil
        s.set(text: text, animated: false)
        s.set(steps: steps, done: done, animated: false)
        if state != .idle { s.apply(state, activate: true, reduce: true) }
        if state == .acting { s.showPointer(at: CGPoint(x: size.width * 0.62, y: size.height * 0.42), label: "Send") }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        if let ctx = NSGraphicsContext(bitmapImageRep: rep)?.cgContext {
            ctx.scaleBy(x: scale, y: scale)
            s.root.render(in: ctx)
            if let button {  // the pill's button, where its own small window puts it
                let key = PillKey(frame: HUD.keyFrame(pill: pill, size: factor, kind: button))
                key.kind = button
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                ctx.translateBy(x: key.frame.minX, y: key.frame.minY)
                key.draw(key.bounds)
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }

    // MARK: window

    private func show() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let panel = self.panel ?? makePanel()
        panel.setFrame(screen.frame, display: false)
        stage.topInset = max(screen.safeAreaInsets.top, screen.frame.maxY - screen.visibleFrame.maxY) + 10
        stage.resize(screen.frame.size, scale: screen.backingScaleFactor)
        // the pill pops in from a little smaller, so the blur under it fades in rather than standing there at full size first
        blur.alphaValue = reduceMotion ? 1 : 0
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.3
            blur.animator().alphaValue = 1
        }
        panel.orderFrontRegardless()
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
        p.ignoresMouseEvents = true; p.isReleasedWhenClosed = false; p.hidesOnDeactivate = false
        p.level = .screenSaver
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.animationBehavior = .none
        let content = NSView()
        blur.material = .hudWindow; blur.blendingMode = .behindWindow; blur.state = .active
        blur.appearance = NSAppearance(named: .darkAqua)
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 22; blur.layer?.masksToBounds = true
        let host = NSView()
        host.layer = stage.root; host.wantsLayer = true // layer-hosting: AppKit leaves the tree alone
        host.autoresizingMask = [.width, .height]
        content.addSubview(blur); content.addSubview(host)
        p.contentView = content
        host.frame = content.bounds
        panel = p
        return p
    }

    // shortcut: the blur animates through AppKit and the pill layer through Core Animation, same curve and duration but not frame-locked; merge them if a seam shows live.
    private func movePill(_ frame: CGRect, _ duration: Double) {
        pillFrame = frame
        placeStop()
        blur.layer?.cornerRadius = 22 * stage.size
        guard duration > 0 else { blur.frame = frame; return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.7, 0.2, 1)
            blur.animator().frame = frame
        }
    }

    /// The stop button, level with the pill's first line. Its own small window, so the overlay itself can stay click-through.
    private func placeStop() {
        guard let button, let panel, panel.isVisible, state != .idle, state != .stopped else { stopPanel?.orderOut(nil); return }
        let p = stopPanel ?? makeStop()
        (p.contentView as? PillKey)?.kind = button
        p.setFrame(HUD.keyFrame(pill: pillFrame, size: stage.size, kind: button).offsetBy(dx: panel.frame.minX, dy: panel.frame.minY), display: true)
        p.orderFrontRegardless()
    }

    /// Where the button sits on the pill. Muted, it is the one thing to find and click, so it is drawn larger.
    static func keyFrame(pill: CGRect, size: CGFloat, kind: PillButton) -> CGRect {
        let side = (kind == .muted ? 30 : 22) * size
        return CGRect(x: pill.maxX - 11 * size - side + (kind == .muted ? 4 * size : 0), y: pill.maxY - 22 * size - side / 2, width: side, height: side)
    }

    private func makeStop() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
        p.isReleasedWhenClosed = false; p.hidesOnDeactivate = false; p.becomesKeyOnlyIfNeeded = true
        p.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.animationBehavior = .none
        let key = PillKey()
        key.onPress = { [weak self] kind in self?.onButton?(kind) }
        p.contentView = key
        stopPanel = p
        return p
    }

    private func hide(after delay: Double) {
        guard panel?.isVisible == true else { return stage.reset() }
        let g = generation
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, self.generation == g else { return }
            self.stage.fadeOut(duration: 0.25)
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; self.blur.animator().alphaValue = 0 }, completionHandler: nil)
            try? await Task.sleep(for: .seconds(0.3))
            guard self.generation == g else { return }
            self.panel?.orderOut(nil)
            self.stopPanel?.orderOut(nil)
            self.stage.reset()
            if self.state == .stopped { self.state = .idle }
        }
    }
}

/// The pill's button. Stop is a white disc with a dark square, the microphone a white disc with a dark microphone,
/// muted a red disc with a struck-out microphone. A click lands without Glide coming to the front or taking the keyboard.
private final class PillKey: NSView {
    var onPress: ((PillButton) -> Void)?
    var kind = PillButton.stop { didSet { needsDisplay = true } }

    override func draw(_ dirty: NSRect) {
        (kind == .muted ? NSColor(srgbRed: 1, green: 0.27, blue: 0.23, alpha: 1) : NSColor(white: 1, alpha: 0.95)).setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)).fill()
        let ink = kind == .muted ? NSColor.white : NSColor(white: 0.1, alpha: 1)
        guard kind != .stop else {
            ink.setFill()
            let s = bounds.width * 0.36
            return NSBezierPath(roundedRect: CGRect(x: bounds.midX - s / 2, y: bounds.midY - s / 2, width: s, height: s), xRadius: s * 0.22, yRadius: s * 0.22).fill()
        }
        let look = NSImage.SymbolConfiguration(pointSize: bounds.width * 0.5, weight: .semibold).applying(.init(paletteColors: [ink]))
        guard let mic = NSImage(systemSymbolName: kind == .muted ? "mic.slash.fill" : "mic.fill", accessibilityDescription: nil)?.withSymbolConfiguration(look) else { return }
        mic.draw(in: CGRect(x: bounds.midX - mic.size.width / 2, y: bounds.midY - mic.size.height / 2, width: mic.size.width, height: mic.size.height))
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onPress?(kind) }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { kind == .stop ? "Stop" : kind == .mic ? "Mute" : "Unmute" }
    override func accessibilityPerformPress() -> Bool { onPress?(kind); return true }
}
