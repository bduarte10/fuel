// Gera o iconset do Fuel: swift icon.swift <pasta.iconset>
import AppKit

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }

func drawIcon() { // tela de 1024
    let plate = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = 24
    shadow.shadowOffset = NSSize(width: 0, height: -10)
    shadow.set()
    rgb(0.1, 0.1, 0.13).setFill()
    plate.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: rgb(0.2, 0.21, 0.26), ending: rgb(0.07, 0.07, 0.09))!.draw(in: plate, angle: -90)

    // Medidor: vermelho, amarelo e verde, do vazio ao cheio.
    let center = NSPoint(x: 512, y: 482)
    func arc(_ from: CGFloat, _ to: CGFloat, _ color: NSColor) {
        let p = NSBezierPath()
        p.appendArc(withCenter: center, radius: 268, startAngle: from, endAngle: to, clockwise: true)
        p.lineWidth = 76
        p.lineCapStyle = .round
        color.setStroke()
        p.stroke()
    }
    arc(220, 187, rgb(1, 0.42, 0.4))
    arc(158, 112, rgb(1, 0.78, 0.3))
    arc(83, -40, rgb(0.36, 0.84, 0.55))

    // Gota
    let drop = NSBezierPath()
    drop.move(to: NSPoint(x: 512, y: 640))
    drop.curve(to: NSPoint(x: 616, y: 442), controlPoint1: NSPoint(x: 548, y: 572), controlPoint2: NSPoint(x: 616, y: 512))
    drop.appendArc(withCenter: NSPoint(x: 512, y: 442), radius: 104, startAngle: 0, endAngle: 180, clockwise: true)
    drop.curve(to: NSPoint(x: 512, y: 640), controlPoint1: NSPoint(x: 408, y: 512), controlPoint2: NSPoint(x: 476, y: 572))
    drop.close()
    NSGradient(starting: .white, ending: rgb(0.8, 0.84, 0.9))!.draw(in: drop, angle: -90)
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = base * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let ctx = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.current = ctx
        ctx.cgContext.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
        drawIcon()
        let name = "icon_\(base)x\(base)\(scale == 2 ? "@2x" : "").png"
        try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name))
    }
}
