import AVFoundation
import os

// MARK: - Ton beim Ziehen der Abspiellinie
//
// Nicht über den AVPlayer (der braucht bei jeder Tempo-Änderung Vorlauf und holt dann ruckartig auf), sondern über
// eine eigene, kleine Tonquelle: Die fertige Mischung rund um die Linie liegt im Speicher, eine AVAudioSourceNode
// liest sie mit gleitender Geschwindigkeit. Die Lese-Stelle folgt der Maus mit kurzem Verzug – langsam ziehen klingt
// langsam (und tiefer, wie ein Tonband), rückwärts ziehen spielt rückwärts, Maus steht = Ton blendet aus.

/// Zustand für den Ton-Thread (nur unter der Sperre anfassen)
struct ScrubCore {
    static let rate = 48_000.0
    /// So weit (s) läuft der Ton der Maus hinterher – klein = direkt, groß = weicher
    static let lag = 0.08
    static let maxSpeed = 3.0

    /// Mischung als 48 kHz Stereo (verschachtelt) ab Zeitleisten-Stelle `start`
    var samples: [Float] = []
    var start = 0.0
    var target = 0.0
    var pos = 0.0
    var velocity = 0.0
    var gain: Float = 0
    var active = false

    var covers: ClosedRange<Double>? {
        samples.count >= 4 ? start...(start + Double(samples.count / 2) / Self.rate) : nil
    }

    /// Neues Ziel. Große Sprünge (Klick an eine andere Stelle) springen still, statt hinterherzurasen.
    mutating func setTarget(_ t: Double) {
        target = t
        if abs(t - pos) > 0.6 { pos = t; velocity = 0 }
    }

    mutating func render(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        // Fast angekommen (unter 3 ms): anhalten statt immer langsamer zu brummen
        let gap = target - pos
        let wanted = active && abs(gap) > 0.003 ? max(-Self.maxSpeed, min(Self.maxSpeed, gap / Self.lag)) : 0
        let v0 = velocity
        let v1 = v0 + (wanted - v0) * 0.5
        let g0 = gain
        let g1: Float = active ? Float(min(1, abs(v1) * 6)) : 0
        let n = samples.count / 2
        let step = 1 / Self.rate
        for i in 0..<frames {
            let f = Double(i) / Double(max(1, frames))
            pos += (v0 + (v1 - v0) * f) * step
            let g = g0 + (g1 - g0) * Float(f)
            let x = (pos - start) * Self.rate
            var l: Float = 0, r: Float = 0
            if x >= 0, x < Double(n - 1) {
                let k = Int(x)
                let fr = Float(x - Double(k))
                l = samples[2 * k] + (samples[2 * k + 2] - samples[2 * k]) * fr
                r = samples[2 * k + 1] + (samples[2 * k + 3] - samples[2 * k + 1]) * fr
            }
            left[i] = l * g
            right[i] = r * g
        }
        velocity = v1
        gain = g1
    }
}

@MainActor
final class ScrubEngine {
    /// Prüfprogramm: ohne Tonausgabe, Ton wird per `renderOffline` abgeholt
    static var offline = false

    let core = OSAllocatedUnfairLock(initialState: ScrubCore())
    private var engine: AVAudioEngine?
    private var stopTimer: Timer?
    private let format = AVAudioFormat(standardFormatWithSampleRate: ScrubCore.rate, channels: 2)!

    var velocity: Double { core.withLock { $0.velocity } }

    /// Tonquelle starten (falls sie noch steht). Nie den Eingang anfassen – kein Mikrofon.
    func start() {
        stopTimer?.invalidate()
        stopTimer = nil
        core.withLock { $0.active = true }
        if let engine, engine.isRunning { return }
        let engine = AVAudioEngine()
        let core = self.core
        let source = AVAudioSourceNode(format: format) { _, _, frameCount, abl in
            let buffers = UnsafeMutableAudioBufferListPointer(abl)
            guard let l = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let r = buffers.count > 1 ? (buffers[1].mData?.assumingMemoryBound(to: Float.self) ?? l) : l
            let frames = Int(frameCount)
            let done: Bool? = core.withLockIfAvailableUnchecked { state in
                state.render(frames: frames, left: l, right: r)
                return true
            }
            if done == nil {
                l.update(repeating: 0, count: frames)
                if r != l { r.update(repeating: 0, count: frames) }
            }
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        do {
            if Self.offline { try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096) }
            engine.prepare()
            try engine.start()
            self.engine = engine
        } catch {
            self.engine = nil   // kein Ausgabegerät o. Ä.: dann eben still
        }
    }

    /// Ton ausblenden lassen und die Quelle kurz danach anhalten
    func stopSoon() {
        core.withLock { $0.active = false }
        stopTimer?.invalidate()
        stopTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.engine?.stop()
                self?.engine = nil
            }
        }
    }

    /// Prüfprogramm: `frames` Bilder rechnen lassen, linker Kanal
    func renderOffline(_ frames: Int) -> [Float] {
        guard let engine, engine.manualRenderingMode == .offline,
              let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: AVAudioFrameCount(frames)),
              (try? engine.renderOffline(AVAudioFrameCount(frames), to: buffer)) == .success,
              let ch = buffer.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: ch[0], count: Int(buffer.frameLength)))
    }
}
