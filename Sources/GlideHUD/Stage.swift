import AppKit
import QuartzCore

extension HUDState {
    var tint: NSColor {
        switch self {
        case .idle, .listening, .thinkingLocal, .acting: NSColor(srgbRed: 0.25, green: 0.86, blue: 1.00, alpha: 1) // cyan: local
        case .thinkingClaude: NSColor(srgbRed: 0.64, green: 0.50, blue: 1.00, alpha: 1) // violet: credits in use
        case .waiting: NSColor(srgbRed: 1.00, green: 0.72, blue: 0.28, alpha: 1) // amber: needs the owner's OK
        case .stopped, .muted: NSColor(srgbRed: 1.00, green: 0.32, blue: 0.30, alpha: 1)
        }
    }
}

/// Every HUD visual as plain Core Animation layers, so one tree runs live and renders offscreen for previews.
/// The pointer, click, typing, annotation and finish effects are in Effects.swift.
@MainActor final class Stage {
    let root = CALayer()
    var topInset: CGFloat = 34
    var target: CGRect?  // what the pointer or a mark is on now, in the layer's own space
    private var low = false
    var onPill: ((CGRect, Double) -> Void)?

    private let glow = CALayer(), line = CAShapeLayer(), bloom = CAShapeLayer()
    private let arms = [CAShapeLayer(), CAShapeLayer()]
    private let orbit = CALayer()  // two comets running round the screen edge while Glide acts
    private let comets = (0..<6).map { _ in CAShapeLayer() }
    let pill = CALayer(), orb = CALayer()
    private let core = CAShapeLayer(), check = CAShapeLayer()
    private let arcs = [CAShapeLayer(), CAShapeLayer(), CAShapeLayer()]
    private let arcAlpha: [Float] = [1, 0.75, 0.5]
    private let waves = [CAShapeLayer(), CAShapeLayer()]  // sound rings while listening
    private let ask = CATextLayer(), title = CATextLayer(), list = CALayer()
    let marks = CALayer()  // short-lived click, typing, arrow and confetti layers, under the pointer
    let pointer = CALayer(), body = CALayer(), shade = CAShapeLayer(), arrow = CAShapeLayer(), beam = CAShapeLayer()
    let tagBox = CALayer(), tag = CATextLayer()
    var field: CALayer?  // the typing look, while Glide types into a field
    private(set) var color = HUDState.listening.tint
    private var text = "", question = "", steps: [String] = [], done = 0
    private(set) var scale: CGFloat = 2
    /// How much larger than its own layout the pill, the pointer and the marks are drawn. 1 is the size they were designed at.
    private(set) var size: CGFloat = 1
    /// A task is running, so the pill keeps its right end free for the stop button.
    var stoppable = false { didSet { if stoppable != oldValue { layoutPill(duration: 0.2) } } }
    var keyRoom: CGFloat = 26 { didSet { if keyRoom != oldValue, stoppable { layoutPill(duration: 0.2) } } }  // the muted button is larger
    /// The colour of the written line, when the person asked for one ("write that in red"). Nil is the usual white.
    var ink: NSColor? { didSet { title.foregroundColor = (ink ?? NSColor(white: 1, alpha: 0.95)).cgColor } }
    private let plainFont = NSFont.systemFont(ofSize: 14, weight: .medium), bigFont = NSFont.systemFont(ofSize: 20, weight: .semibold)
    /// What Glide says to the person at the end is written large. What it is doing stays small.
    private var written = false
    private var titleFont: NSFont { written ? bigFont : plainFont }
    private let askFont = NSFont.systemFont(ofSize: 11.5, weight: .regular)
    private let stepFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    let tagFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    let ease = CAMediaTimingFunction(controlPoints: 0.2, 0.7, 0.2, 1)
    // the tag and labels float over any app with no blur under them, so they are nearly opaque
    let glass = NSColor(srgbRed: 0.05, green: 0.07, blue: 0.09, alpha: 0.92).cgColor

    init(pillFill: CGColor) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        root.opacity = 0
        root.addSublayer(glow)
        for l in [bloom, line] { glow.addSublayer(l); l.fillColor = nil; l.shadowOffset = .zero; l.shadowOpacity = 1 }
        line.lineWidth = 1.5; line.shadowRadius = 3
        // the bloom draws nothing itself: its shadow, cast from a wide band along the edge, is a soft glow about 50 pt deep
        // (a thin line blurred that far spread to almost nothing, which is why the glow used to be hard to see)
        bloom.shadowRadius = 18; bloom.shadowOpacity = 0.85
        root.addSublayer(orbit)
        orbit.opacity = 0
        for (i, c) in comets.enumerated() {
            orbit.addSublayer(c)
            c.fillColor = nil; c.lineCap = .round; c.strokeStart = 0; c.strokeEnd = 0
            c.lineWidth = [24, 12, 4][i % 3]; c.opacity = [0.16, 0.4, 1][i % 3]
        }
        for a in arms {
            root.addSublayer(a)
            a.fillColor = nil; a.lineWidth = 2.5; a.lineCap = .round; a.strokeEnd = 0
            a.strokeColor = NSColor.white.cgColor; a.shadowColor = NSColor.white.cgColor
            a.shadowOpacity = 1; a.shadowRadius = 8; a.shadowOffset = .zero
        }

        root.addSublayer(pill)
        pill.backgroundColor = pillFill
        pill.cornerRadius = 22 // circular curve keeps the 44 pt orb-only state a true circle
        pill.anchorPoint = CGPoint(x: 0.5, y: 1) // it hangs from its top centre, so a larger size grows downwards and to both sides
        pill.shadowColor = NSColor.black.cgColor; pill.shadowOpacity = 0.28
        pill.shadowRadius = 14; pill.shadowOffset = CGSize(width: 0, height: -4)
        for l in [orb, ask, title, list] { pill.addSublayer(l) }

        orb.bounds = CGRect(x: 0, y: 0, width: 28, height: 28)
        let c = CGPoint(x: 14, y: 14)
        // radius, start angle, segments (sweep each), width: three thin rings, innermost brightest
        let specs: [(CGFloat, CGFloat, [CGFloat], CGFloat)] = [
            (6, 0.3, [1.55 * .pi], 1.3), (9.5, 2.2, [1.05 * .pi], 1), (12.5, 1.0, [0.45 * .pi, 0.45 * .pi], 0.8),
        ]
        for (i, (arc, s)) in zip(arcs, specs).enumerated() {
            let p = CGMutablePath()
            let gap = (2 * .pi) / CGFloat(s.2.count)
            for (j, sweep) in s.2.enumerated() {
                let a0 = s.1 + gap * CGFloat(j)
                p.move(to: CGPoint(x: c.x + s.0 * cos(a0), y: c.y + s.0 * sin(a0)))
                p.addArc(center: c, radius: s.0, startAngle: a0, endAngle: a0 + sweep, clockwise: false)
            }
            arc.frame = orb.bounds; arc.path = p; arc.fillColor = nil
            arc.lineWidth = s.3; arc.lineCap = .round; arc.opacity = arcAlpha[i]
            orb.addSublayer(arc)
        }
        for w in waves {
            w.frame = orb.bounds; w.fillColor = nil; w.lineWidth = 1.2; w.opacity = 0
            w.path = CGPath(ellipseIn: CGRect(x: 8, y: 8, width: 12, height: 12), transform: nil)
            orb.addSublayer(w)
        }
        core.frame = orb.bounds
        core.path = CGPath(ellipseIn: CGRect(x: 11.4, y: 11.4, width: 5.2, height: 5.2), transform: nil)
        core.shadowOpacity = 1; core.shadowRadius = 4; core.shadowOffset = .zero
        orb.addSublayer(core)
        let tick = CGMutablePath()
        tick.move(to: CGPoint(x: 8, y: 14.5)); tick.addLine(to: CGPoint(x: 12.2, y: 10.2)); tick.addLine(to: CGPoint(x: 20, y: 18.5))
        check.frame = orb.bounds; check.path = tick; check.fillColor = nil
        check.lineWidth = 2.4; check.lineCap = .round; check.lineJoin = .round; check.strokeEnd = 0
        check.shadowOpacity = 0.9; check.shadowRadius = 4; check.shadowOffset = .zero
        orb.addSublayer(check)

        ask.font = askFont; ask.fontSize = askFont.pointSize
        ask.foregroundColor = NSColor(white: 1, alpha: 0.5).cgColor
        ask.truncationMode = .end
        title.font = titleFont; title.fontSize = titleFont.pointSize
        title.foregroundColor = NSColor(white: 1, alpha: 0.95).cgColor
        title.truncationMode = .end
        title.isWrapped = true  // a written answer takes the lines it needs
        title.contentsGravity = .topLeft  // while the pill grows the text stays put instead of stretching
        makePointer()
        CATransaction.commit()
        recolor()
    }

    // MARK: geometry

    func resize(_ size: CGSize, scale: CGFloat) {
        self.scale = scale
        CATransaction.begin(); CATransaction.setDisableActions(true)
        root.frame = CGRect(origin: .zero, size: size)
        for t in [ask, title, tag] { t.contentsScale = scale * self.size }
        let r = root.bounds.insetBy(dx: 1, dy: 1), k: CGFloat = 12 // close to the rounded corners of Mac displays
        let loop = CGPath(roundedRect: r, cornerWidth: k, cornerHeight: k, transform: nil)
        line.frame = root.bounds; line.path = loop
        line.shadowPath = loop.copy(strokingWithWidth: line.lineWidth, lineCap: .round, lineJoin: .round, miterLimit: 1)
        bloom.frame = root.bounds
        bloom.shadowPath = loop.copy(strokingWithWidth: 30, lineCap: .round, lineJoin: .round, miterLimit: 1)
        // two highlight arms run from top centre (where the pill sits) down each side and meet at bottom centre
        for (a, x) in zip(arms, [r.maxX, r.minX]) {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: r.midX, y: r.maxY))
            p.addArc(tangent1End: CGPoint(x: x, y: r.maxY), tangent2End: CGPoint(x: x, y: r.minY), radius: k)
            p.addArc(tangent1End: CGPoint(x: x, y: r.minY), tangent2End: CGPoint(x: r.midX, y: r.minY), radius: k)
            p.addLine(to: CGPoint(x: r.midX, y: r.minY))
            a.frame = root.bounds; a.path = p
        }
        // the comets run just inside the edge, on its loop drawn twice, so a tail can cross the loop's start without a gap
        let e = root.bounds.insetBy(dx: 3, dy: 3), lap = CGMutablePath()
        lap.move(to: CGPoint(x: e.midX, y: e.maxY))
        for (a, b) in [((e.maxX, e.maxY), (e.maxX, e.minY)), ((e.maxX, e.minY), (e.minX, e.minY)),
                       ((e.minX, e.minY), (e.minX, e.maxY)), ((e.minX, e.maxY), (e.maxX, e.maxY))] {
            lap.addArc(tangent1End: CGPoint(x: a.0, y: a.1), tangent2End: CGPoint(x: b.0, y: b.1), radius: k - 2)
        }
        lap.closeSubpath()
        let twice = CGMutablePath(); twice.addPath(lap); twice.addPath(lap)
        orbit.frame = root.bounds
        for c in comets { c.frame = root.bounds; c.path = twice }
        marks.frame = root.bounds
        CATransaction.commit()
        layoutPill(duration: 0)
    }

    /// Draws the pill, the pointer with its tag, and the marks this many times larger.
    func setSize(_ k: CGFloat) {
        size = k
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for t in [ask, title, tag] { t.contentsScale = scale * self.size }
        let p = (1 + size) / 2  // the pointer and its tag grow half as much: they sit on the thing they point at
        body.setAffineTransform(CGAffineTransform(scaleX: p, y: p))
        tagBox.setAffineTransform(CGAffineTransform(scaleX: p, y: p))
        CATransaction.commit()
        layoutPill(duration: 0)
    }

    func measure(_ s: String, _ f: NSFont) -> CGFloat {
        ceil((s as NSString).size(withAttributes: [.font: f]).width)
    }

    /// (0 done, 1 current, 2 pending, text). At most five rows, kept around the current step.
    // shortcut: steps outside the five-row window are not shown or counted, add a "+N" row if plans get long.
    private func rows() -> [(Int, String)] {
        let lo = max(0, min(done - 2, steps.count - 5))
        return steps.indices.dropFirst(lo).prefix(5).map { ($0 < done ? 0 : $0 == done ? 1 : 2, steps[$0]) }
    }

    private var lineHeight: CGFloat { ceil(titleFont.ascender - titleFont.descender + titleFont.leading) }

    /// Height of the title text at this width: one line up to eight.
    private func textHeight(width: CGFloat) -> CGFloat {
        let box = (text as NSString).boundingRect(with: CGSize(width: width, height: 1000), options: .usesLineFragmentOrigin, attributes: [.font: titleFont])
        return min(max(18, ceil(box.height) + 1), 8 * lineHeight + 1)
    }

    func layoutPill(duration: Double) {
        let rs = rows()
        let pad: CGFloat = stoppable ? keyRoom : 0  // room at the right end for the stop button, which the window draws
        var w: CGFloat = 44 + pad, h: CGFloat = 44
        var th: CGFloat = 18
        let qh: CGFloat = question.isEmpty ? 0 : 17  // the question, small and dim, above the answer
        if !text.isEmpty || !rs.isEmpty || qh > 0 {
            let tw = max(measure(text, titleFont), measure(question, askFont), rs.map { 18 + measure($0.1, stepFont) }.max() ?? 0)
            w = min(max(tw + 44 + 20 + pad, 200), written ? 680 : 560, max(200, (root.bounds.width - 80) / size))
            th = textHeight(width: w - 64 - pad)
            h = 26 + qh + th + (rs.isEmpty ? 0 : CGFloat(rs.count) * 18 + 6)
        }
        // laid out at its own size and drawn `size` times larger: `f` is where it shows, for the blur under it
        var top = CGPoint(x: (root.bounds.width / 2).rounded(), y: root.bounds.height - topInset)
        let half = (w * size / 2).rounded()
        var f = CGRect(x: top.x - half, y: top.y - h * size, width: half * 2, height: h * size)
        // What Glide points at or works on lies where the pill would sit: the pill goes to the bottom of the screen, and stays there
        // until Glide rests, so the thing shown is never under the words about it.
        if let target, f.insetBy(dx: -24, dy: -24).intersects(target) { low = true }
        if low {
            top.y = topInset + h * size
            f.origin.y = topInset
        }
        let below = h - 13 - qh - th  // where the title ends and the steps begin

        CATransaction.begin()
        CATransaction.setDisableActions(duration == 0)
        CATransaction.setAnimationDuration(duration); CATransaction.setAnimationTimingFunction(ease)
        pill.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        pill.position = top
        pill.setAffineTransform(CGAffineTransform(scaleX: size, y: size))
        pill.shadowPath = CGPath(roundedRect: pill.bounds, cornerWidth: 22, cornerHeight: 22, transform: nil)
        orb.position = CGPoint(x: 22, y: h - 22)
        ask.frame = CGRect(x: 44, y: h - 12 - 15, width: w - 64 - pad, height: 15)
        ask.string = question
        title.font = titleFont; title.fontSize = titleFont.pointSize
        title.frame = CGRect(x: 44, y: below, width: w - 64 - pad, height: th)
        title.string = text
        title.mask?.frame = title.bounds
        list.frame = CGRect(x: 44, y: 0, width: w - 64 - pad, height: below)
        list.sublayers = nil
        for (i, r) in rs.enumerated() {
            let y = below - 9 - CGFloat(i + 1) * 18
            let icon = CAShapeLayer()
            icon.frame = CGRect(x: 0, y: y + 4, width: 10, height: 10)
            switch r.0 {
            case 0:
                let p = CGMutablePath()
                p.move(to: CGPoint(x: 1, y: 5)); p.addLine(to: CGPoint(x: 4, y: 2)); p.addLine(to: CGPoint(x: 9, y: 8))
                icon.path = p; icon.fillColor = nil; icon.lineWidth = 1.4; icon.lineCap = .round; icon.lineJoin = .round
                icon.strokeColor = color.withAlphaComponent(0.8).cgColor
            case 1:
                icon.path = CGPath(ellipseIn: CGRect(x: 2, y: 2, width: 6, height: 6), transform: nil)
                icon.fillColor = color.cgColor
                icon.shadowColor = color.cgColor; icon.shadowOpacity = 1; icon.shadowRadius = 3; icon.shadowOffset = .zero
            default:
                icon.path = CGPath(ellipseIn: CGRect(x: 2.5, y: 2.5, width: 5, height: 5), transform: nil)
                icon.fillColor = nil; icon.lineWidth = 1; icon.strokeColor = NSColor(white: 1, alpha: 0.3).cgColor
            }
            let t = CATextLayer()
            t.frame = CGRect(x: 18, y: y + 1, width: w - 82, height: 16)
            t.font = stepFont; t.fontSize = stepFont.pointSize; t.contentsScale = scale * size; t.truncationMode = .end
            t.foregroundColor = NSColor(white: 1, alpha: [0.45, 0.95, 0.55][r.0]).cgColor
            t.string = r.1
            list.addSublayer(icon); list.addSublayer(t)
        }
        CATransaction.commit()
        onPill?(f, duration)
    }

    // MARK: content

    var hasText: Bool { !text.isEmpty }
    /// Seconds the text needs to be read: 2.5 for a word or two, up to 15 for a long answer.
    var readTime: Double { max(2.5, min(15, Double(text.count) / 14)) }

    func set(text new: String, animated: Bool, written: Bool = false) {
        let changed = new != text
        self.written = written
        text = new
        layoutPill(duration: animated ? 0.2 : 0)
        title.mask = nil
        guard animated, changed, !new.isEmpty else { return }
        // new words rise into place; a long answer is also uncovered top to bottom, like it is being written
        let rise = CABasicAnimation(keyPath: "transform.translation.y"); rise.fromValue = -5; rise.toValue = 0
        let show = CABasicAnimation(keyPath: "opacity"); show.fromValue = 0; show.toValue = 1
        let g = CAAnimationGroup(); g.animations = [rise, show]; g.duration = 0.2; g.timingFunction = ease
        title.add(g, forKey: "reveal")
        let lines = Int((title.bounds.height / lineHeight).rounded())
        guard lines > 1 else { return }
        let wipe = CAGradientLayer()
        wipe.frame = title.bounds
        wipe.colors = [NSColor.black.cgColor, NSColor.clear.cgColor]
        wipe.startPoint = CGPoint(x: 0.5, y: 1); wipe.endPoint = CGPoint(x: 0.5, y: 0)  // top to bottom
        wipe.locations = [1, 1.15]  // at rest everything shows
        let down = CABasicAnimation(keyPath: "locations")
        down.fromValue = [-0.15, 0]; down.toValue = [1, 1.15]
        down.duration = 0.1 + 0.045 * Double(lines)
        down.timingFunction = CAMediaTimingFunction(name: .easeOut)
        wipe.add(down, forKey: "wipe")
        title.mask = wipe
    }

    /// The request, shown small above the answer so question and answer read apart. Empty removes it.
    func set(question new: String, animated: Bool) { question = new; layoutPill(duration: animated ? 0.2 : 0) }

    func set(steps: [String], done: Int, animated: Bool) {
        self.steps = steps; self.done = max(0, done); layoutPill(duration: animated ? 0.2 : 0)
    }

    private func recolor() {
        let c = color.cgColor
        line.strokeColor = c
        for l in [line, bloom] { l.shadowColor = c }
        let bright = (color.blended(withFraction: 0.65, of: .white) ?? color).cgColor
        for (i, l) in comets.enumerated() { l.strokeColor = i % 3 == 2 ? bright : c }
        for a in arcs + waves { a.strokeColor = c }
        core.fillColor = c; core.shadowColor = c
        check.strokeColor = c; check.shadowColor = c
        pill.borderWidth = 0.5; pill.borderColor = color.withAlphaComponent(0.4).cgColor
        arrow.fillColor = c; arrow.shadowColor = c
        beam.fillColor = c; beam.shadowColor = c
        tagBox.borderColor = color.withAlphaComponent(0.55).cgColor
    }

    // MARK: state

    /// activate: first appearance after being hidden, which fades in and sweeps the edge once.
    func apply(_ state: HUDState, activate: Bool, reduce: Bool) {
        color = state.tint
        CATransaction.begin()
        CATransaction.setDisableActions(activate)
        CATransaction.setAnimationDuration(0.3)
        recolor()
        CATransaction.commit()
        if [.idle, .listening, .muted].contains(state) { (target, low) = (nil, false) }  // resting: back to its own place
        layoutPill(duration: 0) // step icons carry the colour
        if activate { fade(root, to: 1, duration: 0.2) }
        if state != .acting { endTyping(reduce: reduce) }
        motion(state, reduce: reduce)
        if state == .stopped { return flash() }
        if activate, !reduce {
            sweep()
            // it pops onto the screen: a little small at first, then springs to its size
            let pop = CASpringAnimation(keyPath: "transform.scale")
            pop.fromValue = 0.8 * size; pop.toValue = size
            pop.damping = 13; pop.stiffness = 240
            pop.duration = pop.settlingDuration
            pill.add(pop, forKey: "pop")
        }
    }

    /// Each state moves differently, so it reads at a glance without the colour or the words:
    /// listening rings out from the orb and swells with the voice, thinking spins and breathes slowly,
    /// acting sends two comets round the screen edge, waiting pulses like a call for attention.
    private func motion(_ state: HUDState, reduce: Bool) {
        calm(glow, "breathe"); calm(core, "pulse")
        CATransaction.begin(); CATransaction.setAnimationDuration(0.35)
        orbit.opacity = state == .acting && !reduce ? 1 : 0
        for (a, alpha) in zip(arcs, arcAlpha) { a.opacity = state == .listening || state == .muted ? 0 : alpha }
        core.opacity = 1; check.opacity = 0
        glow.opacity = state == .muted ? 0 : state == .listening ? 0.35 : 1  // listening can last for minutes: the pill carries it, the edge stays faint. Muted, the edge is dark: Glide is resting
        CATransaction.commit()
        let listening = state == .listening && !reduce
        for (i, w) in waves.enumerated() {
            guard listening else { w.removeAllAnimations(); continue }
            guard w.animation(forKey: "ring") == nil else { continue }
            let grow = CABasicAnimation(keyPath: "transform.scale"); grow.fromValue = 0.6; grow.toValue = 2.2
            let dim = CABasicAnimation(keyPath: "opacity"); dim.fromValue = 0.9; dim.toValue = 0
            let g = CAAnimationGroup(); g.animations = [grow, dim]; g.duration = 1.4; g.repeatCount = .infinity
            g.timingFunction = CAMediaTimingFunction(name: .easeOut); g.timeOffset = Double(i) * 0.7
            w.add(g, forKey: "ring")
        }
        let spinning = [.thinkingLocal, .thinkingClaude, .acting].contains(state) && !reduce
        for (arc, period) in zip(arcs, [2.8, -4.6, 9.0]) {
            guard spinning else { arc.removeAnimation(forKey: "spin"); continue }
            guard arc.animation(forKey: "spin") == nil else { continue }
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.byValue = period > 0 ? -2 * Double.pi : 2 * Double.pi
            spin.duration = abs(period); spin.repeatCount = .infinity
            arc.add(spin, forKey: "spin")
        }
        if state == .acting, !reduce, comets[0].animation(forKey: "run") == nil {
            for (i, c) in comets.enumerated() {
                let lag = [0.11, 0.055, 0.022][i % 3]  // tail length as a share of one lap: wide and faint, then narrow and bright
                let s = CABasicAnimation(keyPath: "strokeStart"); s.fromValue = (1 - lag) / 2; s.toValue = (2 - lag) / 2
                let e = CABasicAnimation(keyPath: "strokeEnd"); e.fromValue = 0.5; e.toValue = 1
                let g = CAAnimationGroup(); g.animations = [s, e]; g.duration = 3.6; g.repeatCount = .infinity
                g.timeOffset = i < 3 ? 0 : 1.8  // the second comet starts half a lap away, at the bottom
                c.add(g, forKey: "run")
            }
        }
        guard !reduce else { return }
        let breath: (low: Float, period: Double)? = switch state {
        case .thinkingLocal, .thinkingClaude: (0.5, 2.4)
        case .waiting: (0.3, 0.9)
        default: nil
        }
        if let breath {
            let breathe = CABasicAnimation(keyPath: "opacity")
            breathe.fromValue = 1; breathe.toValue = breath.low; breathe.duration = breath.period
            breathe.autoreverses = true; breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            glow.add(breathe, forKey: "breathe")
        }
        if state != .listening {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1; pulse.toValue = 0.45; pulse.duration = state == .waiting ? 0.9 : 1.2
            pulse.autoreverses = true; pulse.repeatCount = .infinity
            core.add(pulse, forKey: "pulse")
        }
    }

    /// Takes a looping animation off without a jump: the layer eases back to its resting value.
    private func calm(_ l: CALayer, _ key: String) {
        guard l.animation(forKey: key) != nil else { return }
        let now = l.presentation()?.opacity ?? l.opacity
        l.removeAnimation(forKey: key)
        let a = CABasicAnimation(keyPath: "opacity"); a.fromValue = now; a.duration = 0.3
        l.add(a, forKey: "calm")
    }

    /// Two bright arms run from the pill down both sides of the screen and meet at the bottom.
    private func sweep() {
        for a in arms {
            let end = CABasicAnimation(keyPath: "strokeEnd"); end.fromValue = 0; end.toValue = 1; end.duration = 0.4
            let start = CABasicAnimation(keyPath: "strokeStart"); start.fromValue = 0; start.toValue = 1
            start.beginTime = 0.12; start.duration = 0.4
            let out = CABasicAnimation(keyPath: "opacity"); out.fromValue = 1; out.toValue = 0
            out.beginTime = 0.3; out.duration = 0.22
            for x in [end, start] { x.timingFunction = ease }
            let g = CAAnimationGroup(); g.animations = [end, start, out]; g.duration = 0.52
            a.add(g, forKey: "sweep")
        }
    }

    private func flash() {
        glow.removeAnimation(forKey: "breathe")
        let k = CAKeyframeAnimation(keyPath: "opacity")
        k.values = [1, 0.35, 1]; k.keyTimes = [0, 0.4, 1]; k.duration = 0.35
        glow.add(k, forKey: "flash")
    }

    /// A finished task: the orb's rings give way to a drawn check mark and the edge sweeps once. With `confetti`, some falls from the orb.
    func finish(reduce: Bool, confetti burst: Bool) {
        endTyping(reduce: reduce)
        for a in arcs { a.removeAnimation(forKey: "spin") }
        CATransaction.begin(); CATransaction.setAnimationDuration(0.18)
        for a in arcs + waves { a.opacity = 0 }
        core.opacity = 0; orbit.opacity = 0; check.opacity = 1
        CATransaction.commit()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        check.strokeEnd = 1
        CATransaction.commit()
        let draw = CABasicAnimation(keyPath: "strokeEnd"); draw.fromValue = 0; draw.toValue = 1
        draw.duration = reduce ? 0 : 0.3; draw.timingFunction = ease
        check.add(draw, forKey: "draw")
        if reduce { return }
        calm(glow, "breathe")
        sweep()
        if burst { confetti(from: pill.convert(orb.position, to: root)) }
    }

    func level(_ v: CGFloat) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.08); CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .linear))
        bloom.opacity = Float(0.8 + 0.2 * v); bloom.shadowRadius = 18 + 16 * v
        core.setAffineTransform(CGAffineTransform(scaleX: 1 + 0.7 * v, y: 1 + 0.7 * v))
        CATransaction.commit()
    }

    func fade(_ l: CALayer, to o: Float, duration: Double) {
        CATransaction.begin(); CATransaction.setAnimationDuration(duration)
        l.opacity = o
        CATransaction.commit()
    }

    func fadeOut(duration: Double) { fade(root, to: 0, duration: duration) }

    /// Back to a blank, hidden tree once the window is gone.
    func reset() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for l in [glow, core, check, pointer, body, arrow, shade, beam] + arms + arcs + waves + comets { l.removeAllAnimations() }
        marks.sublayers = nil; field = nil
        root.opacity = 0; pointer.opacity = 0; orbit.opacity = 0; check.opacity = 0; core.opacity = 1
        arrow.opacity = 1; shade.opacity = 1; beam.opacity = 0
        for (a, alpha) in zip(arcs, arcAlpha) { a.opacity = alpha }
        bloom.opacity = 1; bloom.shadowRadius = 18; core.setAffineTransform(.identity)
        text = ""; question = ""; steps = []; done = 0; title.mask = nil; written = false
        CATransaction.commit()
        layoutPill(duration: 0)
    }
}
