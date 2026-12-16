// Erzeugt das App-Symbol „Welle mit Schnitt“: Graphit-Grund wie Nimble, helle Wellenbalken, eine schmale
// Lücke in Bernstein schneidet durch die Welle.
// Aufruf (im Ordner src):  swift Icon/make_icon.swift
import AppKit

let graphiteTop = NSColor(srgbRed: 0x38 / 255.0, green: 0x38 / 255.0, blue: 0x38 / 255.0, alpha: 1)
let graphiteBottom = NSColor(srgbRed: 0x1A / 255.0, green: 0x1A / 255.0, blue: 0x1A / 255.0, alpha: 1)
let light = NSColor(srgbRed: 0xF5 / 255.0, green: 0xF5 / 255.0, blue: 0xF5 / 255.0, alpha: 1)
let amber = NSColor(srgbRed: 0xF5 / 255.0, green: 0xA5 / 255.0, blue: 0x24 / 255.0, alpha: 1)

func render(_ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    // macOS-Raster: Inhalt 824/1024 mit Rand, Ecken ~ 185/1024
    let inset = s * 100 / 1024
    let body = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let shape = NSBezierPath(roundedRect: body, xRadius: s * 185 / 1024, yRadius: s * 185 / 1024)
    NSGradient(starting: graphiteTop, ending: graphiteBottom)!.draw(in: shape, angle: -90)

    // Welle: 11 Balken, symmetrisch um die Mitte, Höhen wie Sprache mit kurzer Pause
    let heights: [CGFloat] = [0.18, 0.34, 0.58, 0.42, 0.74, 0.50, 0.30, 0.62, 0.86, 0.46, 0.22]
    let n = CGFloat(heights.count)
    let area = body.insetBy(dx: body.width * 0.15, dy: body.height * 0.22)
    let pitch = area.width / n
    let barW = pitch * 0.56
    light.setFill()
    for (i, h) in heights.enumerated() {
        let x = area.minX + CGFloat(i) * pitch + (pitch - barW) / 2
        let bh = max(barW, area.height * h)
        let r = NSRect(x: x, y: area.midY - bh / 2, width: barW, height: bh)
        NSBezierPath(roundedRect: r, xRadius: barW / 2, yRadius: barW / 2).fill()
    }

    // Schnitt: schmale schräge Lücke in Grundfarbe, darin eine feine Bernstein-Linie
    let cx = area.minX + 6 * pitch
    let cut = NSBezierPath()
    let tilt = body.height * 0.06
    cut.move(to: NSPoint(x: cx - tilt, y: body.minY + body.height * 0.14))
    cut.line(to: NSPoint(x: cx + tilt, y: body.maxY - body.height * 0.14))
    cut.lineWidth = pitch * 0.62
    cut.lineCapStyle = .round
    NSColor(srgbRed: 0x2A / 255.0, green: 0x2A / 255.0, blue: 0x2A / 255.0, alpha: 1).setStroke()
    cut.stroke()
    cut.lineWidth = max(1, pitch * 0.2)
    amber.setStroke()
    cut.stroke()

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
