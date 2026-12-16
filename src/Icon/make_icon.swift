// Erzeugt das App-Symbol von Nimble Cut: Graphit-Grund wie Nimble, darauf Nimbles drei aufsteigende Punkte in
// Bernstein, verbunden durch eine feine geschwungene Linie (Nimbles Sprung-Bogen).
// Aufruf (im Ordner src):  swift Icon/make_icon.swift [Zielordner]
import AppKit

let amberLight = NSColor(srgbRed: 0xFF / 255.0, green: 0xC8 / 255.0, blue: 0x5C / 255.0, alpha: 1)
let amber = NSColor(srgbRed: 0xF5 / 255.0, green: 0xA5 / 255.0, blue: 0x24 / 255.0, alpha: 1)

/// Nimbles Bogen im 1024er-Raster (y nach oben): von links unten zum großen Punkt rechts oben
let p0 = NSPoint(x: 200, y: 318), p1 = NSPoint(x: 410, y: 318), p2 = NSPoint(x: 560, y: 430), p3 = NSPoint(x: 681, y: 616)
let endRadius: CGFloat = 100

func bezier(_ t: CGFloat) -> NSPoint {
    let u = 1 - t
    let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
    return NSPoint(x: a * p0.x + b * p1.x + c * p2.x + d * p3.x, y: a * p0.y + b * p1.y + c * p2.y + d * p3.y)
}

func tangent(_ t: CGFloat) -> NSPoint {
    let u = 1 - t
    let x = 3 * u * u * (p1.x - p0.x) + 6 * u * t * (p2.x - p1.x) + 3 * t * t * (p3.x - p2.x)
    let y = 3 * u * u * (p1.y - p0.y) + 6 * u * t * (p2.y - p1.y) + 3 * t * t * (p3.y - p2.y)
    let l = max(0.0001, hypot(x, y))
    return NSPoint(x: x / l, y: y / l)
}

/// Linie entlang des Bogens, seitlich um `offset(t)` verschoben
func linePath(steps: Int = 360, offset: (CGFloat) -> CGFloat) -> NSBezierPath {
    let path = NSBezierPath()
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps)
        let p = bezier(t), d = tangent(t)
        let o = offset(t)
        let q = NSPoint(x: p.x - d.y * o, y: p.y + d.x * o)
        if i == 0 { path.move(to: q) } else { path.line(to: q) }
    }
    return path
}

func fillAmber(_ path: NSBezierPath) {
    NSGraphicsContext.saveGraphicsState()
    path.addClip()
    NSGradient(starting: amber, ending: amberLight)!.draw(in: path.bounds.insetBy(dx: -2, dy: -2), angle: 45)
    NSGraphicsContext.restoreGraphicsState()
}

func strokeAmber(_ path: NSBezierPath, width: CGFloat) {
    let outline = NSBezierPath(cgPath: path.cgPath.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 4))
    fillAmber(outline)
}

func circle(_ c: NSPoint, _ r: CGFloat) -> NSBezierPath {
    NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
}

func render(_ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)

    // Fläche wie Nimble: Graphit, leichter Verlauf, Schatten, feiner Lichtrand
    let body = NSRect(x: 100, y: 100, width: 824, height: 824)
    let shape = NSBezierPath(roundedRect: body, xRadius: 186, yRadius: 186)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowOffset = NSSize(width: 0, height: -14)
    shadow.shadowBlurRadius = 28
    shadow.set()
    NSColor(white: 0.13, alpha: 1).setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: NSColor(white: 0.22, alpha: 1), ending: NSColor(white: 0.10, alpha: 1))!.draw(in: shape, angle: -90)
    NSColor(white: 1, alpha: 0.10).setStroke()
    let rim = NSBezierPath(roundedRect: body.insetBy(dx: 2, dy: 2), xRadius: 184, yRadius: 184)
    rim.lineWidth = 3
    rim.stroke()

    // Nimbles drei Punkte (Größe und Deckkraft wachsen), verbunden durch eine feine geschwungene Linie
    NSGraphicsContext.saveGraphicsState()
    ctx.setAlpha(0.55)
    strokeAmber(linePath { _ in 0 }, width: 14)
    NSGraphicsContext.restoreGraphicsState()
    for (t, r, a) in [(CGFloat(0.0), CGFloat(52), CGFloat(0.45)), (0.5, 72, 0.72), (1.0, endRadius, 1.0)] {
        NSGraphicsContext.saveGraphicsState()
        ctx.setAlpha(a)
        fillAmber(circle(bezier(t), r))
        NSGraphicsContext.restoreGraphicsState()
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let folder = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Icon")
let iconset = folder.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try! render(base * scale).representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(name))
    }
}
try! render(1024).representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent("AppIcon.png"))
print("Symbol erzeugt: \(iconset.path)")
