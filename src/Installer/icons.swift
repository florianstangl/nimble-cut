// Setzt eigene Symbole für die Hilfsdateien in der DMG.
// Aufruf: swift Installer/icons.swift <Datei> <SF-Symbol> <Größe 0–1> <Farbe hex> [weitere Vierergruppen …]
// Das Symbol wird bewusst kleiner als die Fläche gezeichnet – so wirkt es im Finder kleiner als die App.
import AppKit

func makeIcon(symbol: String, scale: CGFloat, color: NSColor) -> NSImage {
    let side: CGFloat = 512
    return NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
        let d = side * scale
        let circle = NSRect(x: (side - d) / 2, y: (side - d) / 2, width: d, height: d)
        color.setFill()
        NSBezierPath(ovalIn: circle).fill()
        let config = NSImage.SymbolConfiguration(pointSize: d * 0.42, weight: .bold)
        guard let base = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return true }
        let white = NSImage(size: base.size, flipped: false) { r in
            base.draw(in: r)
            NSColor.white.set()
            r.fill(using: .sourceAtop)
            return true
        }
        let s = white.size
        white.draw(in: NSRect(x: circle.midX - s.width / 2, y: circle.midY - s.height / 2,
                              width: s.width, height: s.height))
        return true
    }
}

func color(_ hex: String) -> NSColor {
    let v = UInt32(hex.replacingOccurrences(of: "#", with: ""), radix: 16) ?? 0
    return NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                   blue: CGFloat(v & 0xFF) / 255, alpha: 1)
}

let args = Array(CommandLine.arguments.dropFirst())
var i = 0
var failed = false
while i + 3 < args.count {
    let image = makeIcon(symbol: args[i + 1], scale: CGFloat(Double(args[i + 2]) ?? 0.6), color: color(args[i + 3]))
    let ok = NSWorkspace.shared.setIcon(image, forFile: args[i], options: [])
    print(ok ? "Symbol gesetzt: \(args[i])" : "Symbol NICHT gesetzt: \(args[i])")
    if !ok { failed = true }
    i += 4
}
exit(failed ? 1 : 0)
