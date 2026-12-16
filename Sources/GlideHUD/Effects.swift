import AppKit
import QuartzCore

/// The agent pointer and what it leaves on screen: click, typing, arrow annotations and the finish confetti.
/// Everything is scheduled inside Core Animation from the moment of the call, so no call ever waits.
extension Stage {
    /// The pointer's arrow with its tip at (0, 0), pointing up and to the left.
    static let arrowPath: CGPath = {
        let p = CGMutablePath()
        p.move(to: .zero)
        p.addLine(to: CGPoint(x: 21, y: -8))
        p.addLine(to: CGPoint(x: 10.5, y: -10.5))
        p.addLine(to: CGPoint(x: 8, y: -21))
        p.closeSubpath()
        return p
    }()

    /// A text caret (I-beam) centred on (0, 0), what the pointer becomes while Glide types.
    static let beamPath: CGPath = {
        let p = CGMutablePath()
        p.addLines(between: [(-5, 11), (5, 11), (5, 8.8), (1.1, 8.8), (1.1, -8.8), (5, -8.8), (5, -11), (-5, -11),
                             (-5, -8.8), (-1.1, -8.8), (-1.1, 8.8), (-5, 8.8)].map { CGPoint(x: $0.0, y: $0.1) })
        p.closeSubpath()
        return p
    }()

    // the press and glide feel: a gentle start and a soft landing, like a hand
    private var glideEase: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0.4, 0, 0.15, 1) }

    func makePointer() {
        root.addSublayer(marks)
        root.addSublayer(pointer)
        pointer.opacity = 0
        pointer.addSublayer(body)
        for l in [shade, arrow] { l.path = Stage.arrowPath; l.shadowPath = Stage.arrowPath }
        // a dark shadow so the arrow holds its shape on white, and a coloured glow for dark screens
        shade.fillColor = nil
        shade.shadowColor = NSColor.black.cgColor; shade.shadowOpacity = 0.55; shade.shadowRadius = 2.5
        shade.shadowOffset = CGSize(width: 0, height: -1.5)
        arrow.strokeColor = NSColor.white.cgColor; arrow.lineWidth = 1.6; arrow.lineJoin = .round
        arrow.shadowOpacity = 0.9; arrow.shadowRadius = 9; arrow.shadowOffset = .zero
        beam.path = Stage.beamPath; beam.shadowPath = Stage.beamPath
        beam.strokeColor = NSColor(white: 0, alpha: 0.55).cgColor; beam.lineWidth = 1; beam.lineJoin = .round
        beam.shadowOpacity = 0.9; beam.shadowRadius = 7; beam.shadowOffset = .zero; beam.opacity = 0
        for l in [shade, arrow, beam] { body.addSublayer(l) }
        pointer.addSublayer(tagBox); tagBox.addSublayer(tag)
        tagBox.backgroundColor = glass; tagBox.cornerRadius = 11; tagBox.cornerCurve = .continuous; tagBox.borderWidth = 1
        tagBox.shadowColor = NSColor.black.cgColor; tagBox.shadowOpacity = 0.35; tagBox.shadowRadius = 6
        tagBox.shadowOffset = CGSize(width: 0, height: -2)
        tag.font = tagFont; tag.fontSize = tagFont.pointSize; tag.truncationMode = .end
        tag.foregroundColor = NSColor(white: 1, alpha: 0.95).cgColor
    }

    private var orbCentre: CGPoint { pill.convert(orb.position, to: root) }

    func label(_ s: String) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let w = min(measure(s, tagFont), 240)
        tagBox.isHidden = s.isEmpty
        tagBox.bounds = CGRect(x: 0, y: 0, width: w + 20, height: 22)
        tagBox.shadowPath = CGPath(roundedRect: tagBox.bounds, cornerWidth: 11, cornerHeight: 11, transform: nil)
        tag.frame = CGRect(x: 10, y: 3, width: w + 1, height: 16)
        tag.string = s
        CATransaction.commit()
    }

    /// Glides the pointer to a target (layer space) and shows a click on it, or the typing look while text goes in.
    func act(on r: CGRect, label s: String, typing: Bool, reduce: Bool) {
        target = r
        layoutPill(duration: 0.25)  // steps aside if that is under it
        endTyping(reduce: reduce)
        label(s)
        let to = CGPoint(x: r.midX, y: r.midY)
        let hidden = pointer.opacity == 0
        // a first appearance comes out of the orb, so the pointer reads as Glide's own hand
        let from = hidden ? orbCentre : (pointer.presentation()?.position ?? pointer.position)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        pointer.position = to; pointer.opacity = 1
        if hidden { tagBox.frame.origin = Motion.tagOffset(tip: to, size: tagBox.frame.size, bounds: root.bounds) }
        CATransaction.commit()
        CATransaction.begin(); CATransaction.setAnimationDuration(0.18)  // the tag swings to whichever side fits
        tagBox.frame.origin = Motion.tagOffset(tip: to, size: tagBox.frame.size, bounds: root.bounds)
        CATransaction.commit()
        let t = reduce ? 0 : Motion.glideTime(from, to)
        if reduce {
            if hidden { appear(pointer, from: 1, duration: 0.15) }
        } else {
            glide(from, to, t, appear: hidden)
        }
        if typing { startTyping(r, delay: t, reduce: reduce) } else { click(r, tip: to, delay: t, reduce: reduce) }
    }

    private func appear(_ l: CALayer, from scale: CGFloat, duration: Double) {
        let grow = CABasicAnimation(keyPath: "transform.scale"); grow.fromValue = scale; grow.toValue = 1
        let show = CABasicAnimation(keyPath: "opacity"); show.fromValue = 0; show.toValue = 1
        let g = CAAnimationGroup(); g.animations = [grow, show]; g.duration = duration; g.timingFunction = ease
        l.add(g, forKey: "appear")
    }

    private func glide(_ from: CGPoint, _ to: CGPoint, _ t: Double, appear first: Bool) {
        let path = CGMutablePath()
        path.move(to: from); path.addQuadCurve(to: to, control: Motion.bow(from, to))
        let move = CAKeyframeAnimation(keyPath: "position")
        move.path = path; move.calculationMode = .paced; move.duration = t; move.timingFunction = glideEase
        pointer.add(move, forKey: "glide")
        if first { appear(pointer, from: 0.3, duration: min(t, 0.16)) }
        // a short fading tail along the same curve, at the same pace, so the eye can follow the move
        let tail = CAShapeLayer()
        tail.path = path; tail.fillColor = nil; tail.strokeColor = color.cgColor; tail.lineWidth = 3; tail.lineCap = .round
        let head = CABasicAnimation(keyPath: "strokeEnd"); head.fromValue = 0; head.toValue = 1; head.duration = t
        let end = CABasicAnimation(keyPath: "strokeStart"); end.fromValue = 0; end.toValue = 1
        end.beginTime = 0.05; end.duration = t; end.fillMode = .backwards
        for a in [head, end] { a.timingFunction = glideEase }
        let dim = CAKeyframeAnimation(keyPath: "opacity"); dim.values = [0.6, 0.6, 0]; dim.keyTimes = [0, 0.5, 1]
        dim.duration = t + 0.05
        once(tail, [head, end, dim], duration: t + 0.05, delay: 0)
    }

    private func click(_ r: CGRect, tip: CGPoint, delay: Double, reduce: Bool) {
        if r.width > 2, r.height > 2 { outline(r, delay: delay, hold: 0.5, reduce: reduce) }
        guard !reduce else { return }
        // the pointer presses in and springs back as the click lands
        let press = CAKeyframeAnimation(keyPath: "transform.scale")
        press.values = [1, 0.74, 1.08, 1]; press.keyTimes = [0, 0.3, 0.7, 1]; press.duration = 0.26
        press.beginTime = CACurrentMediaTime() + delay
        body.add(press, forKey: "press")
        // a ring and a soft flash spread from the tip
        let ring = CAShapeLayer()
        ring.path = CGPath(ellipseIn: CGRect(x: -12, y: -12, width: 24, height: 24), transform: nil)
        ring.position = tip; ring.fillColor = nil; ring.strokeColor = color.cgColor; ring.lineWidth = 2.5; ring.opacity = 0
        let grow = CABasicAnimation(keyPath: "transform.scale"); grow.fromValue = 0.4; grow.toValue = 2.6
        grow.timingFunction = CAMediaTimingFunction(controlPoints: 0.1, 0.8, 0.3, 1)
        let dim = CABasicAnimation(keyPath: "opacity"); dim.fromValue = 1; dim.toValue = 0
        once(ring, [grow, dim], duration: 0.5, delay: delay)
        let disc = CAShapeLayer()
        disc.path = ring.path; disc.position = tip; disc.fillColor = color.withAlphaComponent(0.45).cgColor; disc.opacity = 0
        let swell = CABasicAnimation(keyPath: "transform.scale"); swell.fromValue = 0.3; swell.toValue = 1.5
        let fadeOut = CABasicAnimation(keyPath: "opacity"); fadeOut.fromValue = 1; fadeOut.toValue = 0
        for a in [swell, fadeOut] { a.timingFunction = CAMediaTimingFunction(name: .easeOut) }
        once(disc, [swell, fadeOut], duration: 0.3, delay: delay)
    }

    /// A rounded frame round the target as the pointer lands: held for `hold` seconds then faded,
    /// or kept (hold nil) for as long as Glide types into it.
    @discardableResult
    private func outline(_ r: CGRect, delay: Double, hold: Double?, reduce: Bool) -> CALayer {
        let f = r.insetBy(dx: -4, dy: -4)
        let k = min(9, f.height / 2)
        let box = CAShapeLayer()
        box.frame = f
        let p = CGPath(roundedRect: box.bounds, cornerWidth: k, cornerHeight: k, transform: nil)
        box.path = p; box.fillColor = color.withAlphaComponent(0.1).cgColor
        box.strokeColor = color.cgColor; box.lineWidth = 2
        box.shadowPath = p.copy(strokingWithWidth: 2, lineCap: .round, lineJoin: .round, miterLimit: 1)
        box.shadowColor = color.cgColor; box.shadowOpacity = 0.9; box.shadowRadius = 6; box.shadowOffset = .zero
        let edge = CAShapeLayer()  // a thin dark line just outside, so the frame also reads on white
        edge.path = CGPath(roundedRect: box.bounds.insetBy(dx: -1.5, dy: -1.5), cornerWidth: k + 1.5, cornerHeight: k + 1.5, transform: nil)
        edge.fillColor = nil; edge.strokeColor = NSColor(white: 0, alpha: 0.3).cgColor; edge.lineWidth = 1
        box.addSublayer(edge)
        let lead = max(0, delay - 0.06)  // the frame lands just before the pointer does
        guard let hold else {
            marks.addSublayer(box)
            let show = CABasicAnimation(keyPath: "opacity"); show.fromValue = 0; show.toValue = 1
            let settle = CABasicAnimation(keyPath: "transform.scale"); settle.fromValue = reduce ? 1 : 1.1; settle.toValue = 1
            let g = CAAnimationGroup(); g.animations = [show, settle]; g.duration = 0.16; g.timingFunction = ease
            g.beginTime = CACurrentMediaTime() + lead; g.fillMode = .backwards
            box.add(g, forKey: "in")
            return box
        }
        let total = 0.14 + hold + 0.35
        box.opacity = 0
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0]; fade.keyTimes = [0, 0.14 / total, (0.14 + hold) / total, 1].map { NSNumber(value: $0) }
        let settle = CAKeyframeAnimation(keyPath: "transform.scale")
        settle.values = reduce ? [1, 1] : [1.12, 1, 1]; settle.keyTimes = reduce ? [0, 1] : [0, NSNumber(value: 0.14 / total), 1]
        once(box, [fade, settle], duration: total, delay: lead)
        return box
    }

    private func startTyping(_ r: CGRect, delay: Double, reduce: Bool) {
        let box = outline(r, delay: delay, hold: nil, reduce: reduce)
        field = box
        swap(toBeam: true, delay: delay)
        guard !reduce else { return }
        // a soft band of light sweeps along the field, left to right, like text being laid down
        let sheen = CAGradientLayer()
        sheen.frame = box.bounds
        let m = CAShapeLayer(); m.frame = sheen.bounds; m.path = (box as? CAShapeLayer)?.path; sheen.mask = m
        sheen.startPoint = CGPoint(x: 0, y: 0.5); sheen.endPoint = CGPoint(x: 1, y: 0.5)
        // the ends are the accent at zero alpha, not plain clear (black), which would blend to a grey smear
        sheen.colors = [color.withAlphaComponent(0), color.withAlphaComponent(0.35), NSColor(white: 1, alpha: 0.4),
                        color.withAlphaComponent(0.35), color.withAlphaComponent(0)].map(\.cgColor)
        sheen.locations = [0, 0, 0, 0, 0]
        let run = CABasicAnimation(keyPath: "locations")
        let band = 0.14 * min(1, 240 / max(box.bounds.width, 1))  // about the same width on screen in any field
        run.fromValue = [-4, -3, -2, -1, 0].map { $0 * band }
        run.toValue = [0, 1, 2, 3, 4].map { 1 + $0 * band }
        run.duration = 1.1; run.repeatCount = .infinity; run.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        run.beginTime = CACurrentMediaTime() + delay
        sheen.add(run, forKey: "run")
        box.insertSublayer(sheen, at: 0)
        // and the caret blinks
        let blink = CABasicAnimation(keyPath: "opacity")
        blink.fromValue = 1; blink.toValue = 0.3; blink.duration = 0.45; blink.autoreverses = true; blink.repeatCount = .infinity
        blink.beginTime = CACurrentMediaTime() + delay + 0.3
        beam.add(blink, forKey: "blink")
    }

    /// Crossfades arrow and caret when the pointer lands (or now).
    private func swap(toBeam: Bool, delay: Double) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for l in [arrow, shade] { l.opacity = toBeam ? 0 : 1 }
        beam.opacity = toBeam ? 1 : 0
        CATransaction.commit()
        for (l, show) in [(arrow, !toBeam), (shade, !toBeam), (beam, toBeam)] {
            let a = CABasicAnimation(keyPath: "opacity"); a.fromValue = show ? 0 : 1; a.toValue = show ? 1 : 0
            a.beginTime = CACurrentMediaTime() + delay; a.duration = 0.12; a.fillMode = .backwards
            l.add(a, forKey: "swap")
        }
    }

    /// Ends the typing look: the field's frame fades and the caret turns back into the arrow.
    func endTyping(reduce: Bool) {
        guard let box = field else { return }
        field = nil
        beam.removeAnimation(forKey: "blink")
        swap(toBeam: false, delay: 0)
        CATransaction.begin(); CATransaction.setAnimationDuration(0.25)
        CATransaction.setCompletionBlock { box.removeFromSuperlayer() }
        box.opacity = 0
        CATransaction.commit()
    }

    /// An arrow drawn from a short label to a target (layer space), held for `seconds`, then faded.
    /// With no label it is a circle drawn round the target instead, the way a marker would.
    func annotate(_ r: CGRect, label s: String, seconds: Double, reduce: Bool) {
        target = r
        layoutPill(duration: 0.25)
        let z = size, circle = s.isEmpty
        let font = NSFont.systemFont(ofSize: 13 * z, weight: .semibold)
        let w = min(measure(s, font), 280 * z)
        let c = Motion.callout(target: r, label: CGSize(width: w + 26 * z, height: 28 * z), bounds: root.bounds)
        let note = CALayer()
        note.frame = root.bounds; note.opacity = 0
        let box = CALayer()
        box.frame = c.label; box.backgroundColor = glass; box.cornerRadius = 14 * z; box.cornerCurve = .continuous
        box.borderWidth = 1; box.borderColor = color.withAlphaComponent(0.7).cgColor
        box.shadowColor = color.cgColor; box.shadowOpacity = 0.5; box.shadowRadius = 10; box.shadowOffset = .zero
        box.shadowPath = CGPath(roundedRect: box.bounds, cornerWidth: 14 * z, cornerHeight: 14 * z, transform: nil)
        let t = CATextLayer()
        t.frame = CGRect(x: 13 * z, y: 5 * z, width: w + 1, height: 18 * z); t.string = s; t.truncationMode = .end
        t.font = font; t.fontSize = font.pointSize; t.contentsScale = scale; t.foregroundColor = NSColor.white.cgColor
        box.addSublayer(t)
        let f = circle ? r.insetBy(dx: -max(12, r.width * 0.12), dy: -max(10, r.height * 0.3)) : r.insetBy(dx: -6, dy: -6), k = min(10, f.height / 2)
        let ring = CAShapeLayer()
        ring.path = circle ? CGPath(ellipseIn: f, transform: nil) : CGPath(roundedRect: f, cornerWidth: k, cornerHeight: k, transform: nil)
        // the arrow is a curve with an open head, the way a hand would draw it
        let bend = Motion.bow(c.from, c.to)
        let shaft = CGMutablePath(); shaft.move(to: c.from); shaft.addQuadCurve(to: c.to, control: bend)
        let d = CGPoint(x: c.to.x - bend.x, y: c.to.y - bend.y), len = max(hypot(d.x, d.y), 1)
        let head = CGMutablePath()
        for a in [0.5, -0.5] as [CGFloat] {
            let ux = d.x / len, uy = d.y / len
            head.move(to: CGPoint(x: c.to.x - 12 * z * (ux * cos(a) - uy * sin(a)), y: c.to.y - 12 * z * (ux * sin(a) + uy * cos(a))))
            head.addLine(to: c.to)
        }
        shaft.addPath(head)
        var strokes: [CAShapeLayer] = []
        let lines: [(CGPath, Double, Double)] = [(ring.path!, circle ? 9 : 7, 0.2), (ring.path!, circle ? 3 : 2, 1)] + (circle ? [] : [(shaft as CGPath, 8, 0.2), (shaft as CGPath, 2.5, 1)])
        for (path, width, alpha) in lines {
            let l = CAShapeLayer()
            l.path = path; l.fillColor = nil; l.lineWidth = width * z; l.lineCap = .round; l.lineJoin = .round
            l.strokeColor = color.withAlphaComponent(alpha).cgColor
            note.addSublayer(l); strokes.append(l)
        }
        if !circle { note.addSublayer(box) }
        if !reduce {
            for (i, l) in strokes.enumerated() {
                let draw = CABasicAnimation(keyPath: "strokeEnd"); draw.fromValue = 0; draw.toValue = 1
                draw.duration = 0.32; draw.timingFunction = ease
                draw.beginTime = CACurrentMediaTime() + (i < 2 ? 0.22 : 0.06); draw.fillMode = .backwards
                l.add(draw, forKey: "draw")
            }
            appear(box, from: 0.85, duration: 0.18)
        }
        let total = max(seconds, 1) + 0.5
        let life = CAKeyframeAnimation(keyPath: "opacity")
        life.values = [0, 1, 1, 0]; life.keyTimes = [0, 0.15 / total, (total - 0.4) / total, 1].map { NSNumber(value: $0) }
        once(note, [life], duration: total, delay: 0)
    }

    /// Confetti in the accent's tones, out of the orb and down under the pill, gone in about a second.
    func confetti(from p: CGPoint) {
        let tones = [color, NSColor.white, color.blended(withFraction: 0.5, of: .white) ?? color]
        let life = 1.15
        for piece in Motion.confetti(40) {
            let l = CALayer()
            l.bounds = CGRect(origin: .zero, size: piece.size); l.cornerRadius = min(piece.size.width, piece.size.height) / 2
            l.backgroundColor = tones[piece.tone].cgColor; l.position = p; l.opacity = 0
            let fly = CAKeyframeAnimation(keyPath: "position")
            fly.values = (0...12).map { NSValue(point: Motion.fall(p, angle: piece.angle, speed: piece.speed, t: CGFloat(life * Double($0) / 12))) }
            let spin = CABasicAnimation(keyPath: "transform.rotation.z"); spin.fromValue = 0; spin.toValue = piece.spin
            let fade = CAKeyframeAnimation(keyPath: "opacity"); fade.values = [0, 1, 1, 0]; fade.keyTimes = [0, 0.04, 0.6, 1]
            once(l, [fly, spin, fade], duration: life, delay: 0)
        }
    }

    /// Adds a throwaway layer that plays its animations once, `delay` seconds from now, then removes itself.
    /// Its own resting opacity is 0, so it is gone from the screen even before the removal runs.
    func once(_ l: CALayer, _ animations: [CAAnimation], duration: Double, delay: Double) {
        l.opacity = 0
        marks.addSublayer(l)
        let g = CAAnimationGroup(); g.animations = animations; g.duration = duration
        g.beginTime = CACurrentMediaTime() + delay; g.fillMode = .backwards
        CATransaction.begin()
        CATransaction.setCompletionBlock { l.removeFromSuperlayer() }
        l.add(g, forKey: "once")
        CATransaction.commit()
    }

    /// Static pointer placement for previews.
    func showPointer(at p: CGPoint, label s: String) {
        label(s)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        pointer.position = p; pointer.opacity = 1
        tagBox.frame.origin = Motion.tagOffset(tip: p, size: tagBox.frame.size, bounds: root.bounds)
        CATransaction.commit()
    }
}
