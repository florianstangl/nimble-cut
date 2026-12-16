import AppKit
import SwiftUI

/// Farben von Nimble Cut (siehe CLAUDE.md → Farbpalette)
enum Theme {
    static let accent = NSColor(hex: 0xF5A524)
    static let background = NSColor(hex: 0x1C1C1E)
    static let lane = NSColor(hex: 0x232326)
    static let laneSelected = NSColor(hex: 0x2A2A2E)
    static let header = NSColor(hex: 0x19191B)
    static let ruler = NSColor(hex: 0x161618)
    static let voice = NSColor(hex: 0xC9B89A)
    static let music = NSColor(hex: 0x8FB39A)
    static let missing = NSColor(hex: 0xC2544B)
    static let text = NSColor(white: 0.92, alpha: 1)
    static let secondaryText = NSColor(white: 0.6, alpha: 1)

    static func color(for kind: TrackKind) -> NSColor { kind == .music ? music : voice }

    static var accentColor: Color { Color(nsColor: accent) }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

/// Zeitangaben wie „1:02:03,4“ bzw. „12:03,4“
enum TimeText {
    static func format(_ t: Double, tenths: Bool = true) -> String {
        let total = max(0, t)
        let h = Int(total) / 3600, m = (Int(total) / 60) % 60, s = Int(total) % 60
        let d = Int((total - floor(total)) * 10)
        let main = h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
        return tenths ? main + ",\(d)" : main
    }

    /// Mit Nachkommastellen fürs Lineal bei starkem Zoom: „2:41,25“ (2 Stellen), „2:41,005“ (3 Stellen)
    static func fine(_ t: Double, digits: Int) -> String {
        let scale = pow(10, Double(digits))
        let units = Int((max(0, t) * scale).rounded())
        let whole = units / Int(scale), frac = units % Int(scale)
        let h = whole / 3600, m = (whole / 60) % 60, s = whole % 60
        let main = h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
        return main + "," + String(format: "%0\(digits)d", frac)
    }

    /// Tempo: „¼×“, „½×“, „¾×“, „1×“, „1¼×“, „1½×“, „2×“
    static func rate(_ r: Float) -> String {
        let names: [Float: String] = [0.25: "¼×", 0.5: "½×", 0.75: "¾×", 1: "1×", 1.25: "1¼×", 1.5: "1½×", 2: "2×"]
        return names[r] ?? String(format: "%.2g×", r)
    }

    /// Kurze Dauer: „0,8 s“, „12 s“, „1:05 min“
    static func short(_ s: Double) -> String {
        if s < 10 { return String(format: "%.1f s", s).replacingOccurrences(of: ".", with: ",") }
        if s < 60 { return "\(Int(s.rounded())) s" }
        let t = Int(s.rounded())
        return String(format: "%d:%02d min", t / 60, t % 60)
    }

    static func gain(_ g: Float) -> String {
        let pct = Int((g * 100).rounded())
        if g < 0.0005 { return "0 % (stumm)" }
        let db = 20 * log10(Double(g))
        return "\(pct) %  (\(db >= 0 ? "+" : "")\(String(format: "%.1f", db)) dB)"
    }
}
