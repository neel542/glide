import AppKit
import Metal
import QuartzCore

// Offscreen review of the overlay, run by tools/hud.sh. CALayer.render(in:) ignores animations, so frames are drawn with
// CARenderer into a Metal texture at chosen times: what Core Animation would put on screen at that moment.
// Two rules learned the hard way: the renderer must be attached before any animation is added, and frames must go
// forward in time, because it drops an animation once it has drawn past its end.

let args = Array(CommandLine.arguments.dropFirst())
let out = URL(fileURLWithPath: args.count > 1 ? args[1] : "build/hud", isDirectory: true)
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

/// A fake desktop with the overlay on top, and a camera that photographs it at a time after `mark()`.
@MainActor final class Film {
    nonisolated static let size = CGSize(width: 1512, height: 982)  // a 14 inch MacBook Pro in points
    let stage = Stage(pillFill: NSColor(srgbRed: 0.07, green: 0.08, blue: 0.10, alpha: 0.9).cgColor)
    private let host = CALayer(), world = CALayer()
    private let device = MTLCreateSystemDefaultDevice()!
    private let queue: MTLCommandQueue
    private let texture: MTLTexture
    private let renderer: CARenderer
    private var t0 = CACurrentMediaTime()
    private var drawn = CACurrentMediaTime()  // the latest moment already drawn; real time must pass it before the next event

    init() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        world.frame = CGRect(origin: .zero, size: Film.size); world.anchorPoint = .zero
        world.addSublayer(Desk.make(Film.size))
        stage.topInset = 43  // menu bar and notch, as HUD.show works it out on this kind of screen
        stage.resize(Film.size, scale: 2)
        world.addSublayer(stage.root)
        host.anchorPoint = .zero; host.addSublayer(world)
        host.bounds = CGRect(x: 0, y: 0, width: Film.size.width * 2, height: Film.size.height * 2)
        CATransaction.commit()
        queue = device.makeCommandQueue()!
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: Int(host.bounds.width), height: Int(host.bounds.height), mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]; d.storageMode = .shared
        texture = device.makeTexture(descriptor: d)!
        renderer = CARenderer(mtlTexture: texture, options: [kCARendererColorSpace: srgb, kCARendererMetalCommandQueue: queue])
        renderer.layer = host
        CATransaction.flush()  // the renderer only sees the tree once it is committed after attaching
    }

    /// The moment an event started, called right after it: shot times count from here.
    func mark() { CATransaction.flush(); t0 = CACurrentMediaTime() }

    /// Lets real time pass `s` seconds, and past every moment already drawn, so the next event starts in the present.
    func wait(_ s: Double) {
        CATransaction.flush()
        Thread.sleep(forTimeInterval: max(s, drawn - CACurrentMediaTime() + 0.05))
    }

    /// Several views of one event, shot in time order whatever order they are listed in.
    func takes(_ views: [(name: String, times: [Double], region: CGRect, scale: CGFloat)]) -> [String: [(String, CGImage)]] {
        var all: [(Double, Int)] = []
        for (i, v) in views.enumerated() { all += v.times.map { ($0, i) } }
        var result: [String: [(String, CGImage)]] = [:]
        for (t, i) in all.sorted(by: { $0.0 < $1.0 }) {
            let v = views[i]
            result[v.name, default: []].append(("\(t)s", shot(t, v.region, scale: v.scale)))
        }
        return result
    }

    func shot(_ at: Double, _ region: CGRect, scale: CGFloat = 1) -> CGImage {
        let w = Int(region.width * scale), h = Int(region.height * scale)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        world.transform = CATransform3DMakeScale(scale, scale, 1)
        world.position = CGPoint(x: -region.minX * scale, y: -region.minY * scale)
        CATransaction.commit()
        CATransaction.flush()
        renderer.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        drawn = max(drawn, t0 + at)
        renderer.beginFrame(atTime: t0 + at, timeStamp: nil)
        renderer.addUpdate(renderer.bounds)
        renderer.render()
        renderer.endFrame()
        let cb = queue.makeCommandBuffer()!; cb.commit(); cb.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        texture.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        var flipped = [UInt8](repeating: 0, count: bytes.count)  // the texture's first row is the bottom of the picture
        for y in 0..<h { flipped.replaceSubrange((h - 1 - y) * w * 4 ..< (h - y) * w * 4, with: bytes[y * w * 4 ..< (y + 1) * w * 4]) }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: srgb, bitmapInfo: info,
                       provider: CGDataProvider(data: Data(flipped) as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }
}

/// The desktop the overlay is judged against: a light window (most apps) and a dark one, so contrast is checked on both.
@MainActor enum Desk {
    static let to = CGRect(x: 170, y: 672, width: 560, height: 30)
    static let subject = CGRect(x: 170, y: 628, width: 560, height: 30)
    static let send = CGRect(x: 662, y: 196, width: 68, height: 28)
    static let share = CGRect(x: 1318, y: 642, width: 76, height: 28)
    static let export = CGRect(x: 1232, y: 642, width: 76, height: 28)
    static let row = CGRect(x: 870, y: 470, width: 524, height: 40)

    static func make(_ size: CGSize) -> CALayer {
        let desk = CAGradientLayer()
        desk.frame = CGRect(origin: .zero, size: size)
        desk.colors = [NSColor(srgbRed: 0.16, green: 0.22, blue: 0.33, alpha: 1), NSColor(srgbRed: 0.42, green: 0.36, blue: 0.48, alpha: 1)].map(\.cgColor)
        let bar = box(CGRect(x: 0, y: size.height - 33, width: size.width, height: 33), NSColor(white: 0.95, alpha: 0.75))
        desk.addSublayer(bar)
        bar.addSublayer(text("Mail   File   Edit   View", CGRect(x: 40, y: 8, width: 300, height: 18), 13, NSColor(white: 0.1, alpha: 1)))
        let notch = box(CGRect(x: size.width / 2 - 95, y: size.height - 33, width: 190, height: 33), .black)
        notch.cornerRadius = 10; desk.addSublayer(notch)

        let light = window(CGRect(x: 110, y: 170, width: 680, height: 590), NSColor(white: 1, alpha: 1), bar: NSColor(white: 0.93, alpha: 1))
        desk.addSublayer(light)
        let ink = NSColor(white: 0.12, alpha: 1), faint = NSColor(white: 0.6, alpha: 1), line = NSColor(white: 0.85, alpha: 1)
        for (r, label) in [(to, "To:"), (subject, "Subject:")] {
            let f = box(r, .white); f.borderWidth = 1; f.borderColor = line.cgColor; f.cornerRadius = 6
            desk.addSublayer(f)
            desk.addSublayer(text(label, CGRect(x: r.minX + 10, y: r.minY + 7, width: 80, height: 18), 13, faint))
        }
        let bodyText = "Hi Sam,\n\nThe slides are attached. Shout if anything needs changing before Thursday.\n\nAsha"
        desk.addSublayer(text(bodyText, CGRect(x: 172, y: 420, width: 540, height: 180), 14, ink))
        let send = box(Desk.send, NSColor(srgbRed: 0.0, green: 0.48, blue: 1.0, alpha: 1)); send.cornerRadius = 7
        desk.addSublayer(send)
        desk.addSublayer(text("Send", CGRect(x: Desk.send.minX + 17, y: Desk.send.minY + 5, width: 50, height: 18), 13, .white))

        let dark = window(CGRect(x: 840, y: 130, width: 580, height: 580), NSColor(white: 0.13, alpha: 1), bar: NSColor(white: 0.2, alpha: 1))
        desk.addSublayer(dark)
        for (r, label) in [(export, "Export"), (share, "Share")] {
            let b = box(r, NSColor(white: 0.28, alpha: 1)); b.cornerRadius = 7; desk.addSublayer(b)
            desk.addSublayer(text(label, CGRect(x: r.minX + 14, y: r.minY + 5, width: 60, height: 18), 13, NSColor(white: 0.92, alpha: 1)))
        }
        for i in 0..<5 {
            let r = CGRect(x: 870, y: 570 - CGFloat(i) * 50, width: 524, height: 40)
            let b = box(r, NSColor(white: i == 2 ? 0.2 : 0.16, alpha: 1)); b.cornerRadius = 8; desk.addSublayer(b)
            desk.addSublayer(text(["Quarterly report.pdf", "Slides v3.key", "Budget.numbers", "Notes.txt", "Photos"][i],
                                  CGRect(x: r.minX + 14, y: r.minY + 11, width: 300, height: 18), 13, NSColor(white: 0.85, alpha: 1)))
        }
        return desk
    }

    private static func box(_ r: CGRect, _ c: NSColor) -> CALayer {
        let l = CALayer(); l.frame = r; l.backgroundColor = c.cgColor; return l
    }

    private static func window(_ r: CGRect, _ c: NSColor, bar: NSColor) -> CALayer {
        let w = box(r, c)
        w.cornerRadius = 12; w.masksToBounds = false
        w.shadowOpacity = 0.4; w.shadowRadius = 24; w.shadowOffset = CGSize(width: 0, height: -10)
        w.shadowPath = CGPath(roundedRect: w.bounds, cornerWidth: 12, cornerHeight: 12, transform: nil)
        let b = box(CGRect(x: 0, y: r.height - 32, width: r.width, height: 32), bar)
        b.cornerRadius = 12; b.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        w.addSublayer(b)
        for (i, c) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
            let d = box(CGRect(x: 14 + CGFloat(i) * 20, y: r.height - 22, width: 12, height: 12), c); d.cornerRadius = 6
            w.addSublayer(d)
        }
        return w
    }

    private static func text(_ s: String, _ r: CGRect, _ size: CGFloat, _ c: NSColor) -> CATextLayer {
        let t = CATextLayer()
        t.frame = r; t.string = s; t.fontSize = size; t.font = NSFont.systemFont(ofSize: size); t.foregroundColor = c.cgColor
        t.isWrapped = true; t.contentsScale = 2
        return t
    }
}

/// Lays pictures out in a grid with a caption under each and writes one PNG.
func sheet(_ name: String, _ tiles: [(String, CGImage)], columns: Int, width: CGFloat) {
    guard let first = tiles.first?.1 else { return }
    let h = (width * CGFloat(first.height) / CGFloat(first.width)).rounded(), cap: CGFloat = 22, pad: CGFloat = 8
    let rows = (tiles.count + columns - 1) / columns
    let W = Int(pad + CGFloat(columns) * (width + pad)), H = Int(pad + CGFloat(rows) * (h + cap + pad))
    let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(NSColor(white: 0.08, alpha: 1).cgColor); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
    ctx.interpolationQuality = .high
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    for (i, (label, img)) in tiles.enumerated() {
        let x = pad + CGFloat(i % columns) * (width + pad)
        let y = CGFloat(H) - pad - CGFloat(i / columns + 1) * (h + cap + pad) + cap + pad
        ctx.draw(img, in: CGRect(x: x, y: y, width: width, height: h))
        (label as NSString).draw(at: CGPoint(x: x + 2, y: y - cap + 4),
                                 withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor(white: 0.85, alpha: 1)])
    }
    NSGraphicsContext.restoreGraphicsState()
    let url = out.appendingPathComponent(name + ".png")
    let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
    print("wrote", url.path)
}

func around(_ r: CGRect, _ w: CGFloat, _ h: CGFloat) -> CGRect {
    CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h)
}

@MainActor func scenes() {
    let screen = CGRect(origin: .zero, size: Film.size)
    let top = CGRect(x: Film.size.width / 2 - 330, y: Film.size.height - 200, width: 660, height: 200)

    // 1. each state: four moments on the whole screen, and the pill close up
    var states: [(String, CGImage)] = [], pills: [(String, CGImage)] = []
    let lines: [(HUDState, String, String)] = [
        (.listening, "listening", "Listening"), (.thinkingLocal, "thinkingLocal", "Thinking"),
        (.thinkingClaude, "thinkingClaude", "Asking Claude"), (.acting, "acting", "Sending the message to Sam"),
        (.waiting, "waiting", "Waiting for your OK"), (.stopped, "stopped", "Stopped: you moved the mouse"),
    ]
    for (state, name, line) in lines {
        let f = Film()
        f.stage.set(text: line, animated: false)
        if state == .stopped { f.stage.apply(.acting, activate: true, reduce: false); f.wait(0.6) }
        f.stage.apply(state, activate: state != .stopped, reduce: false)
        if state == .listening { f.stage.level(0.6) }
        f.mark()
        let v = f.takes([("s", [0.25, 0.9, 1.6, 2.3], screen, 0.5), ("p", [1.6], top, 2), ("full", state == .acting ? [0.6, 1.5] : [], screen, 0.7)])
        states += v["s"]!.map { ("\(name) \($0.0)", $0.1) }
        pills += v["p"]!.map { ("\(name) \($0.0)", $0.1) }
        if let full = v["full"] { sheet("acting-comets", full, columns: 1, width: 1058) }
    }
    sheet("states", states, columns: 4, width: 420)
    sheet("states-pill", pills, columns: 2, width: 660)

    // 2. pointer: first appearance out of the orb to Send, a click, then across to Share in the dark window
    let f = Film()
    f.stage.set(text: "Sending the message to Sam", animated: false)
    f.stage.apply(.acting, activate: true, reduce: false)
    f.wait(0.7)
    f.stage.act(on: Desk.send, label: "Send", typing: false, reduce: false)
    f.mark()
    var v = f.takes([("path", [0, 0.05, 0.1, 0.15, 0.2, 0.25, 0.3, 0.4], CGRect(x: 380, y: 120, width: 760, height: 862), 0.75),
                     ("zoom", [0.2, 0.24, 0.28, 0.32, 0.38, 0.46, 0.6, 0.8, 1.1], around(Desk.send, 300, 180), 2)])
    sheet("click-path", v["path"]!, columns: 4, width: 380)
    sheet("click-zoom", v["zoom"]!, columns: 3, width: 450)
    f.wait(1.2)
    f.stage.act(on: Desk.share, label: "Share", typing: false, reduce: false)
    f.mark()
    v = f.takes([("across", [0, 0.06, 0.12, 0.18, 0.24, 0.3, 0.45, 0.9], CGRect(x: 560, y: 120, width: 900, height: 620), 0.75),
                 ("dark", [0.24, 0.3, 0.38, 0.6], around(Desk.share, 320, 180), 2)])
    sheet("click-across", v["across"]!, columns: 4, width: 420)
    sheet("click-dark", v["dark"]!, columns: 4, width: 320)

    // 3. typing into the To field, then done
    f.wait(1.2)
    f.stage.act(on: Desk.to, label: "To", typing: true, reduce: false)
    f.mark()
    let field = around(Desk.to, 700, 160)
    var typing = f.takes([("t", [0, 0.1, 0.2, 0.3, 0.5, 0.8, 1.1, 1.5], field, 1.5)])["t"]!
    f.wait(1.6)
    f.stage.endTyping(reduce: false)
    f.mark()
    typing += f.takes([("t", [0.05, 0.15, 0.3], field, 1.5)])["t"]!.map { ("done +\($0.0)", $0.1) }
    sheet("typing", typing, columns: 3, width: 520)

    // 4. an arrow annotation on Export
    f.wait(0.5)
    f.stage.annotate(Desk.export, label: "Export is here", seconds: 4, reduce: false)
    f.mark()
    sheet("arrow", f.takes([("a", [0, 0.1, 0.2, 0.3, 0.45, 0.7, 2.5, 4.2, 4.5], around(Desk.export, 520, 300), 1.5)])["a"]!, columns: 3, width: 480)

    // 5. finish
    f.wait(0.5)
    f.stage.set(text: "Done. The message to Sam is sent.", animated: true)
    f.stage.finish(reduce: false)
    f.mark()
    let burst = CGRect(x: Film.size.width / 2 - 420, y: Film.size.height - 640, width: 840, height: 640)
    v = f.takes([("b", [0, 0.1, 0.2, 0.3, 0.45, 0.6, 0.8, 1.0, 1.3], burst, 0.75), ("p", [0.1, 0.35], top, 2)])
    sheet("finish", v["b"]!, columns: 3, width: 520)
    sheet("finish-pill", v["p"]!, columns: 2, width: 660)

    // 6. long answers: a question with an eight-line answer, the reveal, a plan with steps, and an answer too long for eight lines
    let answer = "Tomorrow you have three things. At 9:30 the design review with Priya and Tom in the Orchid room, about an hour. "
        + "At 12:00 lunch with Sam at Lupa, booked under your name. At 3:00 a call with the bank about the business account; "
        + "the dial-in is in the invite and they asked for last year's statements, which are in Documents, Finance. "
        + "Nothing after 4:00, so the evening is free. The weather says rain in the afternoon, so take a coat for lunch. "
        + "Priya also moved Friday's standup to 10:00, which now clashes with your dentist at 10:15; want me to ask her to move it?"
    let tall = CGRect(x: Film.size.width / 2 - 330, y: Film.size.height - 260, width: 660, height: 260)
    let a = Film()
    a.stage.set(question: "What's on my calendar tomorrow?", animated: false)
    a.stage.set(text: "Checking your calendar", animated: false)
    a.stage.apply(.acting, activate: true, reduce: false)
    a.wait(0.6)
    a.stage.set(text: answer, animated: true)
    a.mark()
    var long = a.takes([("r", [0, 0.08, 0.16, 0.24, 0.32, 0.5], tall, 1.4)])["r"]!.map { ("reveal \($0.0)", $0.1) }
    let p = Film()
    p.stage.set(question: "Send Sam the slides and tell him I'm running late", animated: false)
    p.stage.set(text: "Attaching the slides", animated: false)
    p.stage.set(steps: ["Open Mail", "New message to Sam", "Attach Slides v3.key", "Write: running ten minutes late", "Send"], done: 2, animated: false)
    p.stage.apply(.acting, activate: true, reduce: false)
    p.mark()
    long.append(("plan with steps", p.shot(1, tall, scale: 1.4)))
    let o = Film()
    o.stage.set(text: answer + " " + answer, animated: false)
    o.stage.apply(.waiting, activate: true, reduce: false)
    o.mark()
    long.append(("too long for eight lines", o.shot(1, tall, scale: 1.4)))
    sheet("answer", long, columns: 2, width: 660)

    // 7. Reduce Motion: no glide or burst, things fade
    let r = Film()
    r.stage.set(text: "Sending the message to Sam", animated: false)
    r.stage.apply(.acting, activate: true, reduce: true)
    r.wait(0.5)
    r.stage.act(on: Desk.send, label: "Send", typing: false, reduce: true)
    r.mark()
    var reduced = r.takes([("c", [0, 0.1, 0.4], around(Desk.send, 300, 180), 1.5)])["c"]!.map { ("click \($0.0)", $0.1) }
    r.wait(1)
    r.stage.act(on: Desk.to, label: "To", typing: true, reduce: true)
    r.mark()
    reduced += r.takes([("t", [0.1, 0.6], around(Desk.to, 640, 180), 0.8)])["t"]!.map { ("typing \($0.0)", $0.1) }
    r.wait(0.5)
    r.stage.finish(reduce: true)
    r.mark()
    reduced.append(("finish 0.3s", r.shot(0.3, top, scale: 0.7)))
    sheet("reduce-motion", reduced, columns: 3, width: 460)

    // 7. the large size: an answer drawn 1.6 times larger and in red, popping in, and a circle drawn round Export
    f.wait(1)
    f.stage.reset()
    f.stage.setSize(1.6)
    f.stage.ink = NSColor(srgbRed: 1, green: 0.27, blue: 0.23, alpha: 1)
    f.stage.set(question: "Can you hear me?", animated: false)
    f.stage.set(text: "Yes, I can hear you. What would you like done?", animated: false)
    f.stage.apply(.acting, activate: true, reduce: false)
    f.stage.annotate(Desk.export, label: "", seconds: 4, reduce: false)
    f.mark()
    let big = CGRect(x: Film.size.width / 2 - 500, y: Film.size.height - 240, width: 1000, height: 240)
    v = f.takes([("p", [0.02, 0.1, 0.2, 0.6], big, 1), ("c", [0.15, 0.35, 0.6, 2.5], around(Desk.export, 520, 300), 1.5)])
    sheet("large", v["p"]!, columns: 2, width: 1000)
    sheet("circle", v["c"]!, columns: 2, width: 480)
}

/// The overlay's maths, checked without drawing: run with `tools/hud.sh test`.
@MainActor func check() -> Bool {
    var ok = true
    func expect(_ c: Bool, _ what: String) { if !c { print("FAIL:", what); ok = false } }
    // a 100 x 40 button 50 pt below the top of a 1000 pt tall primary screen
    expect(Motion.layerRect(CGRect(x: 200, y: 50, width: 100, height: 40), panel: CGRect(x: 0, y: 0, width: 1500, height: 1000), primaryHeight: 1000)
        == CGRect(x: 200, y: 910, width: 100, height: 40), "Accessibility frame flips into layer space")
    expect(Motion.glideTime(.zero, .zero) == 0.12 && Motion.glideTime(.zero, CGPoint(x: 3000, y: 0)) == 0.26, "glide stays between 0.12 and 0.26 s")
    expect(Motion.bow(.zero, CGPoint(x: 1000, y: 0)) == CGPoint(x: 500, y: 60), "glide bows up, at most 60 pt")
    expect(Motion.bow(CGPoint(x: 1000, y: 0), .zero) == CGPoint(x: 500, y: 60), "leftward glide bows up too")
    let screen = CGRect(x: 0, y: 0, width: 1000, height: 800), tag = CGSize(width: 80, height: 22)
    expect(Motion.tagOffset(tip: CGPoint(x: 500, y: 400), size: tag, bounds: screen) == CGPoint(x: 14, y: -48), "tag below right")
    expect(Motion.tagOffset(tip: CGPoint(x: 950, y: 20), size: tag, bounds: screen) == CGPoint(x: -92, y: 12), "tag flips at the edges")
    for t in [CGRect(x: 400, y: 300, width: 120, height: 30), CGRect(x: 10, y: 760, width: 60, height: 30), CGRect(x: 930, y: 10, width: 60, height: 30)] {
        let c = Motion.callout(target: t, label: CGSize(width: 140, height: 28), bounds: screen)
        let pad = t.insetBy(dx: -8, dy: -8), e: CGFloat = 0.01
        expect(screen.insetBy(dx: 12, dy: 12).contains(c.label), "callout label on screen for \(t)")
        let onEdge = abs(c.to.x - pad.minX) < e || abs(c.to.x - pad.maxX) < e || abs(c.to.y - pad.minY) < e || abs(c.to.y - pad.maxY) < e
        expect(onEdge && pad.insetBy(dx: -e, dy: -e).contains(c.to), "arrow ends on the target's frame for \(t)")
        expect(!c.label.intersects(pad), "label clear of the target for \(t)")
    }
    let p = CGPoint(x: 100, y: 100)
    expect(Motion.fall(p, angle: 0, speed: 300, t: 0) == p, "confetti starts at the orb")
    expect(Motion.fall(p, angle: .pi / 2, speed: 300, t: 2).y < p.y, "confetti thrown up still comes down")
    expect(Motion.confetti(34).map(\.angle) == Motion.confetti(34).map(\.angle), "the burst is the same every time")
    print(ok ? "hud maths: all checks pass" : "hud maths: FAILED")
    return ok
}

MainActor.assumeIsolated {
    if args.first == "test" { exit(check() ? 0 : 1) }
    try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    scenes()
}
