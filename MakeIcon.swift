import AppKit

// Draws the app icon: a gauge on a blue to violet rounded square.
let out = CommandLine.arguments[1]
try! FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let k = CGFloat(px) / 1024
    let t = NSAffineTransform(); t.scale(by: k); t.concat()

    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(starting: NSColor(red: 0.36, green: 0.22, blue: 0.86, alpha: 1),
               ending: NSColor(red: 0.10, green: 0.62, blue: 0.98, alpha: 1))!.draw(in: tile, angle: 90)

    let center = NSPoint(x: 512, y: 470)
    func arc(_ from: CGFloat, _ to: CGFloat, _ color: NSColor) {
        let p = NSBezierPath()
        p.appendArc(withCenter: center, radius: 262, startAngle: from, endAngle: to, clockwise: true)
        p.lineWidth = 78; p.lineCapStyle = .round; color.setStroke(); p.stroke()
    }
    arc(215, -35, NSColor.white.withAlphaComponent(0.28))
    arc(215, 55, NSColor.white)

    let angle = CGFloat(55) * .pi / 180
    let needle = NSBezierPath()
    needle.move(to: center)
    needle.line(to: NSPoint(x: center.x + 190 * cos(angle), y: center.y + 190 * sin(angle)))
    needle.lineWidth = 46; needle.lineCapStyle = .round
    NSColor(red: 1, green: 0.82, blue: 0.22, alpha: 1).setStroke(); needle.stroke()
    NSColor.white.setFill()
    NSBezierPath(ovalIn: NSRect(x: center.x - 56, y: center.y - 56, width: 112, height: 112)).fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try! draw(size).write(to: URL(fileURLWithPath: "\(out)/icon_\(size)x\(size).png"))
    try! draw(size * 2).write(to: URL(fileURLWithPath: "\(out)/icon_\(size)x\(size)@2x.png"))
}
