// The icon for macOS before 26, which shows it as drawn: the rounded shape, its shadow
// and margins are ours. 16 and 32 points get the simpler drawing.
// Usage: draw_icns <AppIcon.icon/Assets/Computer.svg> <Computer-small.svg> <output.iconset>
import AppKit

let args = CommandLine.arguments
let full = NSImage(contentsOfFile: args[1])!, small = NSImage(contentsOfFile: args[2])!

func body(_ s: CGFloat) -> CGPath {		// 824 of 1024, a superellipse
    let p = CGMutablePath(), r = 412 * s, c = 512 * s
    for i in 0..<720 {
        let t = CGFloat(i) * .pi / 360, x = cos(t), y = sin(t)
        let q = CGPoint(x: c + r * copysign(pow(abs(x), 0.4), x), y: c + r * copysign(pow(abs(y), 0.4), y))
        if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
    }
    p.closeSubpath()
    return p
}

func draw(_ px: Int, _ art: NSImage) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let g = NSGraphicsContext(bitmapImageRep: rep)!, c = g.cgContext, s = CGFloat(px) / 1024
    let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
    NSGraphicsContext.current = g
    g.imageInterpolation = .high
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -10 * s), blur: 24 * s, color: CGColor(gray: 0, alpha: 0.35))
    c.addPath(body(s)); c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fillPath()
    c.restoreGState()
    c.addPath(body(s)); c.clip()
    c.drawLinearGradient(CGGradient(colorsSpace: rgb, colors: [CGColor(red: 1, green: 1, blue: 1, alpha: 1),
        CGColor(red: 0.914, green: 0.914, blue: 0.933, alpha: 1)] as CFArray, locations: nil)!,
        start: CGPoint(x: 0, y: 924 * s), end: CGPoint(x: 0, y: 100 * s), options: [])
    c.setShadow(offset: CGSize(width: 0, height: -8 * s), blur: 18 * s, color: CGColor(gray: 0, alpha: 0.4))
    c.beginTransparencyLayer(auxiliaryInfo: nil)
    art.draw(in: NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s))
    c.endTransparencyLayer()
    g.flushGraphics()
    return rep.representation(using: .png, properties: [:])!
}

try! FileManager.default.createDirectory(atPath: args[3], withIntermediateDirectories: true)
for pt in [16, 32, 128, 256, 512] {
    for x in [1, 2] {
        let name = "\(args[3])/icon_\(pt)x\(pt)\(x == 2 ? "@2x" : "").png"
        try! draw(pt * x, pt <= 32 ? small : full).write(to: URL(fileURLWithPath: name))
    }
}
