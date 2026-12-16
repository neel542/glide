import CoreGraphics
import Foundation

/// The overlay's geometry and timing as plain functions, so they can be checked without drawing anything.
enum Motion {
    /// An Accessibility rect (top-left origin, measured from the primary screen's top edge) in the overlay's layer space (bottom-left origin).
    static func layerRect(_ r: CGRect, panel: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX - panel.minX, y: primaryHeight - r.maxY - panel.minY, width: r.width, height: r.height)
    }

    /// Seconds the pointer takes to travel: 0.12 for a hop, never past 0.26 across the screen.
    static func glideTime(_ from: CGPoint, _ to: CGPoint) -> Double {
        min(0.26, 0.12 + Double(hypot(to.x - from.x, to.y - from.y)) / 6000)
    }

    /// Control point of the glide's curve: a gentle bow, at most 60 pt off the straight line, like a hand swinging.
    static func bow(_ from: CGPoint, _ to: CGPoint) -> CGPoint {
        let dx = to.x - from.x, dy = to.y - from.y, d = hypot(dx, dy)
        guard d > 1 else { return from }
        let k = min(0.18 * d, 60) / d
        let side: CGFloat = dx >= 0 ? 1 : -1  // always bows upward on screen, so every move reads the same way
        return CGPoint(x: (from.x + to.x) / 2 - dy * k * side, y: (from.y + to.y) / 2 + dx * k * side)
    }

    /// Where the label tag sits from the pointer tip: below right, flipped left or above near the screen edge.
    static func tagOffset(tip: CGPoint, size: CGSize, bounds: CGRect) -> CGPoint {
        var x: CGFloat = 14, y: CGFloat = -26 - size.height
        if tip.x + x + size.width > bounds.maxX - 8 { x = -12 - size.width }
        if tip.y + y < bounds.minY + 8 { y = 12 }
        return CGPoint(x: x, y: y)
    }

    /// An annotation's label frame beside the target (above left first, then the other corners that fit),
    /// and its arrow, from the label's edge to where the line toward the target's centre meets the target's padded frame.
    static func callout(target t: CGRect, label size: CGSize, bounds: CGRect) -> (label: CGRect, from: CGPoint, to: CGPoint) {
        let room = bounds.insetBy(dx: 12, dy: 12)
        func frame(_ sx: CGFloat, _ sy: CGFloat) -> CGRect {
            CGRect(x: sx < 0 ? t.minX - 56 - size.width : t.maxX + 56,
                   y: sy > 0 ? t.maxY + 40 : t.minY - 40 - size.height, width: size.width, height: size.height)
        }
        let corners: [(CGFloat, CGFloat)] = [(-1, 1), (1, 1), (-1, -1), (1, -1)]
        let pick = corners.first { room.contains(frame($0.0, $0.1)) } ?? corners[0]
        var f = frame(pick.0, pick.1)
        f.origin.x = min(max(f.minX, room.minX), room.maxX - f.width)
        f.origin.y = min(max(f.minY, room.minY), room.maxY - f.height)
        let from = CGPoint(x: pick.0 < 0 ? f.maxX + 6 : f.minX - 6, y: f.midY)
        return (f, from, entry(from, into: t.insetBy(dx: -8, dy: -8)))
    }

    /// The first point on the segment from p to r's centre that touches r (p itself when it is already inside).
    static func entry(_ p: CGPoint, into r: CGRect) -> CGPoint {
        let c = CGPoint(x: r.midX, y: r.midY), dx = c.x - p.x, dy = c.y - p.y
        func span(_ lo: CGFloat, _ hi: CGFloat, _ p: CGFloat, _ d: CGFloat) -> (CGFloat, CGFloat) {
            guard abs(d) > 1e-6 else { return (lo...hi).contains(p) ? (-.infinity, .infinity) : (1, 0) }
            let a = (lo - p) / d, b = (hi - p) / d
            return (min(a, b), max(a, b))
        }
        let x = span(r.minX, r.maxX, p.x, dx), y = span(r.minY, r.maxY, p.y, dy)
        let u = min(max(max(x.0, y.0), 0), 1)
        return CGPoint(x: p.x + dx * u, y: p.y + dy * u)
    }

    /// Where a confetti piece is t seconds after leaving p at `speed` along `angle`, slowed by air and pulled down.
    static func fall(_ p: CGPoint, angle: CGFloat, speed: CGFloat, t: CGFloat, gravity: CGFloat = 1500, drag: CGFloat = 3.2) -> CGPoint {
        let e = (1 - exp(-drag * t)) / drag
        return CGPoint(x: p.x + cos(angle) * speed * e,
                       y: p.y + (sin(angle) * speed + gravity / drag) * e - gravity * t / drag)
    }

    /// A repeatable spread of confetti, fanned across the lower half: angle, speed, spin, size, colour index.
    static func confetti(_ n: Int, seed: UInt64 = 7) -> [(angle: CGFloat, speed: CGFloat, spin: CGFloat, size: CGSize, tone: Int)] {
        var s = seed
        func r() -> CGFloat {  // small LCG: the same burst every time, so the frames can be compared
            s = s &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat(s >> 33) / CGFloat(1 << 31)
        }
        return (0..<n).map { i in
            let a = -CGFloat.pi * (0.04 + 0.92 * (CGFloat(i) + r()) / CGFloat(n))  // fanned across the lower half
            let thin = r() < 0.6
            return (a, 300 + 520 * r(), (r() - 0.5) * 14, thin ? CGSize(width: 3.5, height: 10) : CGSize(width: 5.5, height: 5.5), Int(r() * 3))
        }
    }
}
