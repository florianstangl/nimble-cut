import Foundation

/// Lautheit nach ITU-R BS.1770-4 (LUFS): K-Filter, Blöcke von 400 ms mit 75 % Überlappung,
/// absolute Schwelle −70 LUFS, relative Schwelle −10 LU. Erwartet 48 kHz, verschachtelte Kanäle.
struct LoudnessMeter {
    static let sampleRate = 48_000.0
    private let channels: Int
    /// Filterzustand je Kanal und Stufe
    private var z1: [Double], z2: [Double], w1: [Double], w2: [Double]
    /// Summe der gefilterten Quadrate (alle Kanäle) je 100 ms
    private(set) var subBlocks: [Double] = []
    private var current = 0.0
    private var count = 0
    private let subLength = 4_800
    /// Lautester Wert (Betrag) über alles
    private(set) var peak: Float = 0

    // Koeffizienten für 48 kHz (aus der Norm)
    private static let shelfB = (1.53512485958697, -2.69169618940638, 1.19839281085285)
    private static let shelfA = (-1.69065929318241, 0.73248077421585)
    private static let hpB = (1.0, -2.0, 1.0)
    private static let hpA = (-1.99004745483398, 0.99007225036621)

    init(channels: Int) {
        self.channels = channels
        z1 = Array(repeating: 0, count: channels); z2 = z1; w1 = z1; w2 = z1
    }

    mutating func add(_ samples: UnsafeBufferPointer<Float>) {
        let frames = samples.count / channels
        var i = 0
        for _ in 0..<frames {
            var sum = 0.0
            for ch in 0..<channels {
                let x = Double(samples[i])
                if abs(samples[i]) > peak { peak = abs(samples[i]) }
                i += 1
                // Stufe 1: Höhenanhebung (Transposed Direct Form II)
                let y1 = Self.shelfB.0 * x + z1[ch]
                z1[ch] = Self.shelfB.1 * x - Self.shelfA.0 * y1 + z2[ch]
                z2[ch] = Self.shelfB.2 * x - Self.shelfA.1 * y1
                // Stufe 2: Hochpass
                let y2 = Self.hpB.0 * y1 + w1[ch]
                w1[ch] = Self.hpB.1 * y1 - Self.hpA.0 * y2 + w2[ch]
                w2[ch] = Self.hpB.2 * y1 - Self.hpA.1 * y2
                sum += y2 * y2
            }
            current += sum
            count += 1
            if count == subLength {
                subBlocks.append(current)
                current = 0
                count = 0
            }
        }
    }

    /// Integrierte Lautheit in LUFS (−∞, wenn nur Stille)
    var integrated: Double {
        guard subBlocks.count >= 4 else { return -.infinity }
        var blocks: [Double] = []
        blocks.reserveCapacity(subBlocks.count)
        let n = Double(subLength * 4)
        for j in 0...(subBlocks.count - 4) {
            blocks.append((subBlocks[j] + subBlocks[j + 1] + subBlocks[j + 2] + subBlocks[j + 3]) / n)
        }
        func lufs(_ z: Double) -> Double { -0.691 + 10 * log10(z) }
        let absGated = blocks.filter { $0 > 0 && lufs($0) > -70 }
        guard !absGated.isEmpty else { return -.infinity }
        let relative = lufs(absGated.reduce(0, +) / Double(absGated.count)) - 10
        let gated = absGated.filter { lufs($0) > relative }
        guard !gated.isEmpty else { return -.infinity }
        return lufs(gated.reduce(0, +) / Double(gated.count))
    }
}

/// Begrenzer mit Vorausschau: Spitzen werden vorher sanft heruntergeregelt, sodass kein Wert die Decke überschreitet.
/// Alle Kanäle gemeinsam (Stereobild bleibt). Ablauf je Bild: nötige Dämpfung → Minimum über die letzten L+1 Bilder
/// (gleitend, O(1)) → langsames Loslassen → Mittelwert über L Bilder; der Ton läuft um L Bilder verzögert hinterher.
/// So liegt jede Spitze beim Ausgeben im ganzen Mittelungsfenster – die Decke hält, ohne harten Knick.
/// `flush` holt die letzten L Bilder.
struct Limiter {
    let ceiling: Float
    let channels: Int
    let lookahead: Int
    private let releasePerFrame: Float
    private var delay: [Float]
    private var dpos = 0
    /// Gleitendes Minimum: Ring aus (Bildnummer, Wert), Werte steigend
    private var dqFrame: [Int], dqValue: [Float]
    private var dqHead = 0, dqCount = 0
    private var frame = 0
    private var held: Float = 1
    private var avgBuffer: [Float]
    private var apos = 0
    private var avgSum: Float

    init(ceiling: Float, channels: Int, sampleRate: Double = 48_000, lookaheadMs: Double = 5, releaseMs: Double = 80) {
        self.ceiling = ceiling
        self.channels = channels
        let l = max(1, Int(sampleRate * lookaheadMs / 1000))
        lookahead = l
        releasePerFrame = Float(1 / (sampleRate * releaseMs / 1000))
        delay = Array(repeating: 0, count: l * channels)
        dqFrame = Array(repeating: 0, count: l + 2)
        dqValue = Array(repeating: 1, count: l + 2)
        avgBuffer = Array(repeating: 1, count: l)
        avgSum = Float(l)
    }

    /// Verarbeitet verschachtelte Bilder an Ort und Stelle (Ausgabe um `lookahead` Bilder verzögert)
    mutating func process(_ data: UnsafeMutableBufferPointer<Float>, gain: Float) {
        let frames = data.count / channels
        let cap = dqFrame.count
        for f in 0..<frames {
            let base = f * channels
            var m: Float = 0
            for ch in 0..<channels {
                let v = data[base + ch] * gain
                data[base + ch] = v
                if abs(v) > m { m = abs(v) }
            }
            let need: Float = m > ceiling ? ceiling / m : 1
            // Gleitendes Minimum über die Bilder [frame − L, frame]
            while dqCount > 0, dqValue[(dqHead + dqCount - 1) % cap] >= need { dqCount -= 1 }
            dqFrame[(dqHead + dqCount) % cap] = frame
            dqValue[(dqHead + dqCount) % cap] = need
            dqCount += 1
            while dqFrame[dqHead] < frame - lookahead { dqHead = (dqHead + 1) % cap; dqCount -= 1 }
            let minNeed = dqValue[dqHead]
            // Sofort runter, langsam wieder hoch
            held = minNeed < held ? minNeed : min(minNeed, held + releasePerFrame)
            avgSum += held - avgBuffer[apos]
            avgBuffer[apos] = held
            apos = (apos + 1) % lookahead
            let g = avgSum / Float(lookahead)
            // Verzögerten Wert ausgeben, neuen ablegen
            for ch in 0..<channels {
                let out = delay[dpos * channels + ch] * g
                delay[dpos * channels + ch] = data[base + ch]
                data[base + ch] = max(-ceiling, min(ceiling, out))
            }
            dpos = (dpos + 1) % lookahead
            frame += 1
        }
    }

    /// Restliche verzögerte Bilder (Stille hineinschieben)
    mutating func flush() -> [Float] {
        var tail = [Float](repeating: 0, count: lookahead * channels)
        tail.withUnsafeMutableBufferPointer { process($0, gain: 1) }
        return tail
    }
}
