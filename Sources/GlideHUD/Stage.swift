import AppKit
import QuartzCore

extension HUDState {
    var tint: NSColor {
        switch self {
        case .idle, .listening, .thinkingLocal, .acting: NSColor(srgbRed: 0.25, green: 0.86, blue: 1.00, alpha: 1) // cyan: local
        case .thinkingClaude: NSColor(srgbRed: 0.64, green: 0.50, blue: 1.00, alpha: 1) // violet: credits in use
        case .waiting: NSColor(srgbRed: 1.00, green: 0.72, blue: 0.28, alpha: 1) // amber: needs the owner's OK
        case .stopped: NSColor(srgbRed: 1.00, green: 0.32, blue: 0.30, alpha: 1)
        }
    }
}

/// Every HUD visual as plain Core Animation layers, so one tree runs live and renders offscreen for previews.
@MainActor final class Stage {
    let root = CALayer()
    var topInset: CGFloat = 34
    var onPill: ((CGRect, Double) -> Void)?

    private let glow = CALayer(), line = CAShapeLayer(), bloom = CAShapeLayer()
    private let arms = [CAShapeLayer(), CAShapeLayer()]
    private let pill = CALayer(), orb = CALayer(), core = CAShapeLayer()
    private let arcs = [CAShapeLayer(), CAShapeLayer(), CAShapeLayer()]
    private let title = CATextLayer(), list = CALayer()
    private let cursor = CALayer(), ring = CAShapeLayer(), dot = CAShapeLayer()
    private let tagBox = CALayer(), tag = CATextLayer()
    private var color = HUDState.listening.tint
    private var text = "", steps: [String] = [], done = 0
    private var scale: CGFloat = 2
    private let titleFont = NSFont.systemFont(ofSize: 14, weight: .medium)
    private let stepFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private let tagFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    private let ease = CAMediaTimingFunction(controlPoints: 0.2, 0.7, 0.2, 1)

    init(pillFill: CGColor) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        root.opacity = 0
        root.addSublayer(glow)
        for l in [bloom, line] { glow.addSublayer(l); l.fillColor = nil; l.shadowOffset = .zero; l.shadowOpacity = 1 }
        line.lineWidth = 1.5; line.shadowRadius = 3
        bloom.lineWidth = 4; bloom.shadowRadius = 28; bloom.opacity = 0.8
        for a in arms {
            root.addSublayer(a)
            a.fillColor = nil; a.lineWidth = 2.5; a.lineCap = .round; a.strokeEnd = 0
            a.strokeColor = NSColor.white.cgColor; a.shadowColor = NSColor.white.cgColor
            a.shadowOpacity = 1; a.shadowRadius = 8; a.shadowOffset = .zero
        }

        root.addSublayer(pill)
        pill.backgroundColor = pillFill
        pill.cornerRadius = 22 // circular curve keeps the 44 pt orb-only state a true circle
        pill.shadowColor = NSColor.black.cgColor; pill.shadowOpacity = 0.28
        pill.shadowRadius = 14; pill.shadowOffset = CGSize(width: 0, height: -4)
        pill.addSublayer(orb); pill.addSublayer(title); pill.addSublayer(list)

        orb.bounds = CGRect(x: 0, y: 0, width: 28, height: 28)
        let c = CGPoint(x: 14, y: 14)
        // radius, start angle, segments (sweep each), width, alpha: three thin rings, innermost brightest
        let specs: [(CGFloat, CGFloat, [CGFloat], CGFloat, Float)] = [
            (6, 0.3, [1.55 * .pi], 1.3, 1), (9.5, 2.2, [1.05 * .pi], 1, 0.75), (12.5, 1.0, [0.45 * .pi, 0.45 * .pi], 0.8, 0.5),
        ]
        for (arc, s) in zip(arcs, specs) {
            let p = CGMutablePath()
            let gap = (2 * .pi) / CGFloat(s.2.count)
            for (i, sweep) in s.2.enumerated() {
                let a0 = s.1 + gap * CGFloat(i)
                p.move(to: CGPoint(x: c.x + s.0 * cos(a0), y: c.y + s.0 * sin(a0)))
                p.addArc(center: c, radius: s.0, startAngle: a0, endAngle: a0 + sweep, clockwise: false)
            }
            arc.frame = orb.bounds; arc.path = p; arc.fillColor = nil
            arc.lineWidth = s.3; arc.lineCap = .round; arc.opacity = s.4
            orb.addSublayer(arc)
        }
        core.frame = orb.bounds
        core.path = CGPath(ellipseIn: CGRect(x: 11.4, y: 11.4, width: 5.2, height: 5.2), transform: nil)
        core.shadowOpacity = 1; core.shadowRadius = 4; core.shadowOffset = .zero
        orb.addSublayer(core)

        title.font = titleFont; title.fontSize = titleFont.pointSize
        title.foregroundColor = NSColor(white: 1, alpha: 0.95).cgColor
        title.truncationMode = .end
        title.isWrapped = true  // a written answer takes the lines it needs

        root.addSublayer(cursor)
        cursor.bounds = CGRect(x: 0, y: 0, width: 24, height: 24); cursor.opacity = 0
        ring.path = CGPath(ellipseIn: CGRect(x: 3, y: 3, width: 18, height: 18), transform: nil); ring.lineWidth = 1.5
        dot.path = CGPath(ellipseIn: CGRect(x: 9.5, y: 9.5, width: 5, height: 5), transform: nil)
        for l in [ring, dot] { l.frame = cursor.bounds; cursor.addSublayer(l) }
        cursor.shadowOpacity = 0.9; cursor.shadowRadius = 6; cursor.shadowOffset = .zero
        cursor.addSublayer(tagBox); tagBox.addSublayer(tag)
        tagBox.backgroundColor = pillFill; tagBox.cornerRadius = 9; tagBox.cornerCurve = .continuous
        tagBox.borderWidth = 0.5
        tag.font = tagFont; tag.fontSize = tagFont.pointSize
        tag.foregroundColor = NSColor(white: 1, alpha: 0.92).cgColor
        CATransaction.commit()
        recolor()
    }

    // MARK: geometry

    func resize(_ size: CGSize, scale: CGFloat) {
        self.scale = scale
        CATransaction.begin(); CATransaction.setDisableActions(true)
        root.frame = CGRect(origin: .zero, size: size)
        for t in [title, tag] { t.contentsScale = scale }
        let r = root.bounds.insetBy(dx: 1, dy: 1), k: CGFloat = 12 // close to the rounded corners of Mac displays
        let loop = CGPath(roundedRect: r, cornerWidth: k, cornerHeight: k, transform: nil)
        for l in [line, bloom] {
            l.frame = root.bounds; l.path = loop
            l.shadowPath = loop.copy(strokingWithWidth: l.lineWidth, lineCap: .round, lineJoin: .round, miterLimit: 1)
        }
        // two highlight arms run from top centre (where the pill sits) down each side and meet at bottom centre
        for (a, x) in zip(arms, [r.maxX, r.minX]) {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: r.midX, y: r.maxY))
            p.addArc(tangent1End: CGPoint(x: x, y: r.maxY), tangent2End: CGPoint(x: x, y: r.minY), radius: k)
            p.addArc(tangent1End: CGPoint(x: x, y: r.minY), tangent2End: CGPoint(x: r.midX, y: r.minY), radius: k)
            p.addLine(to: CGPoint(x: r.midX, y: r.minY))
            a.frame = root.bounds; a.path = p
        }
        CATransaction.commit()
        layoutPill(duration: 0)
    }

    private func measure(_ s: String, _ f: NSFont) -> CGFloat {
        ceil((s as NSString).size(withAttributes: [.font: f]).width)
    }

    /// (0 done, 1 current, 2 pending, text). At most five rows, kept around the current step.
    // shortcut: steps outside the five-row window are not shown or counted, add a "+N" row if plans get long.
    private func rows() -> [(Int, String)] {
        let lo = max(0, min(done - 2, steps.count - 5))
        return steps.indices.dropFirst(lo).prefix(5).map { ($0 < done ? 0 : $0 == done ? 1 : 2, steps[$0]) }
    }

    private func layoutPill(duration: Double) {
        let rs = rows()
        var w: CGFloat = 44, h: CGFloat = 44
        var th: CGFloat = 18  // how tall the text is: one line, or up to eight when an answer wraps
        if !text.isEmpty || !rs.isEmpty {
            let tw = max(measure(text, titleFont), rs.map { 18 + measure($0.1, stepFont) }.max() ?? 0)
            w = min(max(tw + 44 + 20, 200), 560)
            let box = (text as NSString).boundingRect(with: CGSize(width: w - 64, height: 1000), options: .usesLineFragmentOrigin, attributes: [.font: titleFont])
            th = min(max(18, ceil(box.height) + 1), 8 * 18)
            h += th - 18
            if !rs.isEmpty { h += CGFloat(rs.count) * 18 + 6 }
        }
        let f = CGRect(x: ((root.bounds.width - w) / 2).rounded(), y: root.bounds.height - topInset - h, width: w, height: h)

        CATransaction.begin()
        CATransaction.setDisableActions(duration == 0)
        CATransaction.setAnimationDuration(duration); CATransaction.setAnimationTimingFunction(ease)
        pill.frame = f
        pill.shadowPath = CGPath(roundedRect: pill.bounds, cornerWidth: 22, cornerHeight: 22, transform: nil)
        orb.position = CGPoint(x: 22, y: h - 22)
        title.frame = CGRect(x: 44, y: h - 13 - th, width: w - 64, height: th)
        title.string = text
        list.frame = CGRect(x: 44, y: 0, width: w - 64, height: h - 22 - th)
        list.sublayers = nil
        for (i, r) in rs.enumerated() {
            let y = h - 22 - th - CGFloat(i + 1) * 18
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
            t.font = stepFont; t.fontSize = stepFont.pointSize; t.contentsScale = scale; t.truncationMode = .end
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

    func set(text: String, animated: Bool) { self.text = text; layoutPill(duration: animated ? 0.2 : 0) }

    func set(steps: [String], done: Int, animated: Bool) {
        self.steps = steps; self.done = max(0, done); layoutPill(duration: animated ? 0.2 : 0)
    }

    private func recolor() {
        let c = color.cgColor
        for l in [line, bloom] { l.strokeColor = c; l.shadowColor = c }
        for a in arcs { a.strokeColor = c }
        core.fillColor = c; core.shadowColor = c
        pill.borderWidth = 0.5; pill.borderColor = color.withAlphaComponent(0.4).cgColor
        ring.strokeColor = c; ring.fillColor = color.withAlphaComponent(0.14).cgColor
        dot.fillColor = c; cursor.shadowColor = c
        tagBox.borderColor = color.withAlphaComponent(0.4).cgColor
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
        layoutPill(duration: 0) // step icons carry the colour
        if activate { fade(root, to: 1, duration: 0.2) }
        if state == .stopped { return flash() }
        guard activate, !reduce else { return }
        let now = CACurrentMediaTime()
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
        let breathe = CABasicAnimation(keyPath: "opacity")
        breathe.fromValue = 1; breathe.toValue = 0.55; breathe.duration = 2.4
        breathe.autoreverses = true; breathe.repeatCount = .infinity
        breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        breathe.beginTime = now + 0.5; breathe.fillMode = .backwards
        glow.add(breathe, forKey: "breathe")
        for (arc, period) in zip(arcs, [2.8, -4.6, 9.0]) {
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.byValue = period > 0 ? -2 * Double.pi : 2 * Double.pi
            spin.duration = abs(period); spin.repeatCount = .infinity
            arc.add(spin, forKey: "spin")
        }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1; pulse.toValue = 0.5; pulse.duration = 1.2
        pulse.autoreverses = true; pulse.repeatCount = .infinity
        core.add(pulse, forKey: "pulse")
    }

    private func flash() {
        glow.removeAnimation(forKey: "breathe")
        let k = CAKeyframeAnimation(keyPath: "opacity")
        k.values = [1, 0.35, 1]; k.keyTimes = [0, 0.4, 1]; k.duration = 0.35
        glow.add(k, forKey: "flash")
    }

    func level(_ v: CGFloat) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.08); CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .linear))
        bloom.opacity = Float(0.8 + 0.2 * v); bloom.shadowRadius = 28 + 24 * v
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
        for l in [glow, core, cursor] + arms + arcs { l.removeAllAnimations() }
        root.opacity = 0; cursor.opacity = 0; bloom.opacity = 0.8; bloom.shadowRadius = 28; core.setAffineTransform(.identity)
        text = ""; steps = []; done = 0
        CATransaction.commit()
        layoutPill(duration: 0)
    }

    // MARK: agent cursor

    func label(_ s: String) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let w = measure(s, tagFont)
        tagBox.isHidden = s.isEmpty
        tagBox.frame = CGRect(x: 26, y: 3, width: w + 16, height: 18)
        tag.frame = CGRect(x: 8, y: 1, width: w + 1, height: 16)
        tag.string = s
        CATransaction.commit()
    }

    /// p is in root-layer coordinates (bottom-left origin).
    func point(to p: CGPoint, label s: String, reduce: Bool) {
        label(s)
        let wasHidden = cursor.opacity == 0
        let from = cursor.presentation()?.position ?? cursor.position
        CATransaction.begin(); CATransaction.setDisableActions(true)
        cursor.position = p
        CATransaction.commit()
        if wasHidden || reduce {
            let f = CABasicAnimation(keyPath: "opacity"); f.fromValue = 0; f.duration = 0.15
            cursor.add(f, forKey: "fade")
            fade(cursor, to: 1, duration: 0)
            if reduce { return }
        } else {
            let s = CASpringAnimation(perceptualDuration: 0.1, bounce: 0.15)
            s.keyPath = "position"; s.fromValue = NSValue(point: from); s.toValue = NSValue(point: p)
            s.duration = s.settlingDuration
            cursor.add(s, forKey: "glide")
        }
        let r = CAShapeLayer()
        r.path = CGPath(ellipseIn: CGRect(x: -9, y: -9, width: 18, height: 18), transform: nil)
        r.fillColor = nil; r.strokeColor = color.cgColor; r.lineWidth = 1.2; r.position = p; r.opacity = 0
        root.insertSublayer(r, below: cursor)
        let grow = CABasicAnimation(keyPath: "transform.scale"); grow.fromValue = 1; grow.toValue = 3.2
        let dim = CABasicAnimation(keyPath: "opacity"); dim.fromValue = 0.8; dim.toValue = 0
        let g = CAAnimationGroup(); g.animations = [grow, dim]; g.duration = 0.5; g.timingFunction = ease
        g.beginTime = CACurrentMediaTime() + (wasHidden ? 0 : 0.1); g.fillMode = .backwards
        CATransaction.begin()
        CATransaction.setCompletionBlock { r.removeFromSuperlayer() }
        r.add(g, forKey: "ripple")
        CATransaction.commit()
    }

    /// Static cursor placement for previews.
    func showCursor(at p: CGPoint, label s: String) {
        label(s)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        cursor.position = p; cursor.opacity = 1
        CATransaction.commit()
    }
}
