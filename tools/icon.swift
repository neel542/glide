import AppKit

// Draws Glide's icon, the overlay's ring on a dark tile, into AppIcon.iconset. To rebuild AppIcon.icns:
//   swift tools/icon.swift && iconutil -c icns AppIcon.iconset && rm -r AppIcon.iconset
let cyan = NSColor(srgbRed: 0.25, green: 0.86, blue: 1.00, alpha: 1)
func png(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024
    let tile = NSBezierPath(roundedRect: NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s), xRadius: 185 * s, yRadius: 185 * s)
    NSGradient(colors: [NSColor(srgbRed: 0.10, green: 0.13, blue: 0.18, alpha: 1), NSColor(srgbRed: 0.03, green: 0.04, blue: 0.06, alpha: 1)])!.draw(in: tile, angle: -90)
    let glow = NSShadow()
    glow.shadowColor = cyan.withAlphaComponent(0.9)
    glow.shadowBlurRadius = 70 * s
    glow.set()
    cyan.setStroke()
    let ring = NSBezierPath(ovalIn: NSRect(x: 302 * s, y: 302 * s, width: 420 * s, height: 420 * s))
    ring.lineWidth = 46 * s
    ring.stroke()
    cyan.setFill()
    NSBezierPath(ovalIn: NSRect(x: 460 * s, y: 460 * s, width: 104 * s, height: 104 * s)).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
try FileManager.default.createDirectory(atPath: "AppIcon.iconset", withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try png(size).write(to: URL(fileURLWithPath: "AppIcon.iconset/icon_\(size)x\(size).png"))
    try png(size * 2).write(to: URL(fileURLWithPath: "AppIcon.iconset/icon_\(size)x\(size)@2x.png"))
}
