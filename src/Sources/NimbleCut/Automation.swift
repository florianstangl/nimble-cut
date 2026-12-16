import Foundation

// MARK: - Sprache erkennen (aus den Wellenform-Spitzen, ohne die Dateien neu zu lesen)

enum Speech {
    /// Zeitbereiche (Zeitleiste), in denen auf einer Stimmen-Spur gesprochen wird.
    /// - threshold: Spitze ab der „Ton“ zählt (linear, nach Clip-Lautstärke)
    /// - bridge: kürzere Lücken zwischen zwei lauten Stellen gelten noch als Sprache (Atempausen, Silben)
    static func ranges(_ p: Project, peaks: [UUID: Peaks], threshold: Float, bridge: Double) -> [ClosedRange<Double>] {
        var active: [ClosedRange<Double>] = []
        let step = 1 / Peaks.rate
        for track in p.tracks where track.kind == .voice && !track.hidden {
            for c in track.clips where c.gain > 0.01 {
                guard let pk = peaks[c.mediaID], let values = pk.levels.first else { continue }
                var runStart: Double?
                var t = c.sourceIn
                while t < c.sourceOut {
                    let i = Int(((t - pk.offset) * Peaks.rate).rounded(.down))
                    let loud = i >= 0 && i < values.count && values[i] * c.gain >= threshold
                    let at = c.start + (t - c.sourceIn) / c.speed
                    if loud, runStart == nil { runStart = at }
                    if !loud, let s = runStart {
                        active.append(s...at)
                        runStart = nil
                    }
                    t += step
                }
                if let s = runStart { active.append(s...c.end) }
            }
        }
        // Kurze Lücken überbrücken
        var out: [ClosedRange<Double>] = []
        for r in Edit.merge(active) {
            if let last = out.last, r.lowerBound - last.upperBound <= bridge {
                out[out.count - 1] = last.lowerBound...max(last.upperBound, r.upperBound)
            } else {
                out.append(r)
            }
        }
        return out
    }
}

// MARK: - Musik leiser bei Sprache (Ducking)

/// Lautstärke-Kurve für Musik-Spuren: 1 ohne Sprache, abgesenkt während Sprache, mit weichen Übergängen.
struct DuckCurve: Equatable, Sendable {
    /// Stützpunkte (Zeitleiste, Faktor), dazwischen linear; vor dem ersten und nach dem letzten gilt 1
    let points: [(t: Double, g: Float)]

    static func == (a: DuckCurve, b: DuckCurve) -> Bool {
        a.points.count == b.points.count && zip(a.points, b.points).allSatisfy { $0.t == $1.t && $0.g == $1.g }
    }

    func value(at t: Double) -> Float {
        guard let first = points.first, let last = points.last else { return 1 }
        if t <= first.t { return first.g }
        if t >= last.t { return last.g }
        var lo = 0, hi = points.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if points[mid].t <= t { lo = mid } else { hi = mid }
        }
        let a = points[lo], b = points[hi]
        guard b.t - a.t > 1e-9 else { return b.g }
        return a.g + (b.g - a.g) * Float((t - a.t) / (b.t - a.t))
    }

    /// Ein Clip mit Lautstärke `gain` von `start` bis `end`, zerlegt in Rampen entlang der Kurve
    func segments(gain: Float, start: Double, end: Double) -> [AudioGain.Segment] {
        var ts = [start]
        for p in points where p.t > start + 1e-6 && p.t < end - 1e-6 { ts.append(p.t) }
        ts.append(end)
        var out: [AudioGain.Segment] = []
        for i in 0..<(ts.count - 1) {
            out.append(AudioGain.Segment(start: ts[i], end: ts[i + 1], from: gain * value(at: ts[i]), to: gain * value(at: ts[i + 1])))
        }
        return out
    }
}

enum Ducking {
    static let defaultDB = -15.0
    /// Musik geht so lange vor dem ersten Wort herunter …
    static let attack = 0.35
    /// … und so langsam nach dem letzten wieder hoch
    static let release = 0.9
    /// Lauter als −32 dBFS zählt als Sprache, Lücken bis 0,8 s bleiben „Sprache“ (sonst pumpt die Musik)
    static let threshold: Float = 0.025
    static let bridge = 0.8

    /// Kurve für das Projekt – nil, wenn Ducking aus ist, keine Musik- oder keine Stimmen-Spur da ist
    static func curve(_ p: Project, peaks: [UUID: Peaks]) -> DuckCurve? {
        guard p.ducking,
              p.tracks.contains(where: { $0.kind == .music && !$0.hidden && !$0.clips.isEmpty }),
              p.tracks.contains(where: { $0.kind == .voice && !$0.hidden && !$0.clips.isEmpty }) else { return nil }
        let speech = Speech.ranges(p, peaks: peaks, threshold: threshold, bridge: bridge)
        guard !speech.isEmpty else { return nil }
        let low = Float(pow(10, min(0, p.duckingDB) / 20))
        // Bereiche, in denen die Musik unten ist; nah beieinander → zusammen (Musik kommt nicht kurz hoch)
        var down: [ClosedRange<Double>] = []
        for r in speech {
            if let last = down.last, r.lowerBound - last.upperBound < attack + release {
                down[down.count - 1] = last.lowerBound...r.upperBound
            } else {
                down.append(r)
            }
        }
        var points: [(t: Double, g: Float)] = []
        for r in down {
            // Vorlauf: beim ersten Wort ist die Musik schon unten. Beginnt die Sprache gleich am Anfang, von Beginn an unten.
            if r.lowerBound - attack >= 0 {
                points.append((r.lowerBound - attack, 1))
                points.append((r.lowerBound, low))
            } else {
                points.append((0, low))
            }
            points.append((r.upperBound, low))
            points.append((r.upperBound + release, 1))
        }
        return DuckCurve(points: points)
    }
}

// MARK: - Pausen finden (Stille kürzen)

enum Pauses {
    /// Leiser als −40 dBFS auf allen Stimmen-Spuren gilt als Pause
    static let threshold: Float = 0.01

    /// Bereiche, die herausfallen, wenn jede Pause zwischen zwei gesprochenen Stellen, die länger als `longerThan`
    /// ist, auf `keep` Sekunden gekürzt wird. Vor dem ersten und nach dem letzten Wort bleibt alles
    /// (Intro und Abspann mit Musik).
    static func find(_ p: Project, peaks: [UUID: Peaks], longerThan: Double, keep: Double) -> [ClosedRange<Double>] {
        let speech = Speech.ranges(p, peaks: peaks, threshold: threshold, bridge: 0.12)
        guard speech.count > 1 else { return [] }
        var out: [ClosedRange<Double>] = []
        for i in 1..<speech.count {
            let a = speech[i - 1].upperBound, b = speech[i].lowerBound
            let len = b - a
            guard len > longerThan, len - keep > 0.05 else { continue }
            out.append((a + keep / 2)...(b - keep / 2))
        }
        return out
    }
}
