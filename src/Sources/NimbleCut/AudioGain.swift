import AVFoundation
import MediaToolbox

/// Lautstärke über 100 %: Die Lautstärke einer Audio-Mischung (`AVAudioMixInputParameters.setVolume`) ist nur für
/// 0…1 dokumentiert – darüber ist sie in der Vorschau unzuverlässig, und im Export wird Lautes hart abgeschnitten.
/// Deshalb verstärkt Nimble Cut selbst (übernommen aus Nimbles `AudioGain.swift`): ein Abgriff (`MTAudioProcessingTap`) je Tonspur multipliziert die Samples und drückt
/// Spitzen mit einem sanften Begrenzer unter 0 dB. Vorschau und Export nutzen dieselbe Mischung, klingen also gleich.
enum AudioGain {
    /// Höchste Verstärkung (400 % ≈ +12 dB)
    static let maximum: Float = 4

    /// Ab hier setzt der Begrenzer ein (≈ −1 dB)
    static let knee: Float = 0.89

    /// Decke des Begrenzers (≈ −0,2 dB): Starke Übersteuerung nähert sich ihr nur. Läge sie bei 1,0, kämen
    /// laute Stellen so nah an 1,0, dass der AAC-Kodierer sie wieder übersteuert.
    static let ceiling: Float = 0.98

    /// Sanfter Begrenzer: unterhalb `knee` unverändert, darüber weich zur Decke zusammengedrückt
    @inline(__always) static func limit(_ x: Float) -> Float {
        let a = abs(x)
        guard a > knee else { return x }
        let room = ceiling - knee
        let y = knee + room * tanh((a - knee) / room)
        return x < 0 ? -y : y
    }

    /// Fertig gemischter Ton (32-Bit-Gleitkomma, verschachtelt – so liest der Export): Spitzen sanft begrenzen.
    /// Jede Spur ist schon begrenzt, aber zwei gleichzeitig können zusammen wieder über 1,0 gehen.
    @Sendable static func limitMixed(_ sample: CMSampleBuffer) {
        guard let block = CMSampleBufferGetDataBuffer(sample),
              let asbd = sample.formatDescription.flatMap({ CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }),
              asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0, asbd.mBitsPerChannel == 32 else { return }
        var length = 0
        var pointer: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length,
                                          dataPointerOut: &pointer) == noErr,
              let pointer, CMBlockBufferIsRangeContiguous(block, atOffset: 0, length: length) else { return }
        pointer.withMemoryRebound(to: Float.self, capacity: length / 4) { data in
            for i in 0..<(length / 4) where abs(data[i]) > knee { data[i] = limit(data[i]) }
        }
    }

    /// Ein Teil einer Tonspur im Ergebnis (Ergebniszeit in Sekunden) mit eigener Lautstärke und Ein-/Ausblenden
    struct Span: Equatable, Sendable {
        var start: Double
        var end: Double
        var gain: Float
        var fadeIn: Double
        var fadeOut: Double
    }

    /// Ein Stück Lautstärke-Verlauf (Ergebniszeit): von `from` linear nach `to`
    struct Segment: Equatable, Sendable {
        var start: Double
        var end: Double
        var from: Float
        var to: Float
    }

    /// Teile mit Ein-/Ausblenden als Verlauf
    static func segments(for spans: [Span], volume: Float = 1) -> [Segment] {
        var out: [Segment] = []
        for span in spans.sorted(by: { $0.start < $1.start }) {
            let v = volume * span.gain
            let inEnd = span.start + span.fadeIn, outStart = span.end - span.fadeOut
            if span.fadeIn > 0.001 { out.append(Segment(start: span.start, end: inEnd, from: 0, to: v)) }
            out.append(Segment(start: span.fadeIn > 0.001 ? inEnd : span.start, end: span.fadeOut > 0.001 ? outStart : span.end, from: v, to: v))
            if span.fadeOut > 0.001 { out.append(Segment(start: outStart, end: span.end, from: v, to: 0)) }
        }
        return out
    }

    /// Mischungs-Einstellung für eine Spur: `volume` gilt für die ganze Quelle, `spans` je Teil zusätzlich.
    static func parameters(track: AVAssetTrack, volume: Float, spans: [Span] = []) -> AVMutableAudioMixInputParameters {
        if spans.isEmpty { return parameters(track: track, segments: [Segment(start: 0, end: .greatestFiniteMagnitude, from: volume, to: volume)]) }
        return parameters(track: track, segments: segments(for: spans, volume: volume))
    }

    /// Mischungs-Einstellung aus einem Lautstärke-Verlauf. Bis 100 % über die Lautstärke der Mischung, darüber mit
    /// eigenem Abgriff. Der Abgriff sitzt hinter der Lautstärke (`PostEffects`): Teile unter dem Höchstwert werden über
    /// die Lautstärke um genau so viel leiser gestellt, wie der Abgriff verstärkt – Verlauf und Verstärkung zusammen
    /// ergeben den gewünschten Wert.
    static func parameters(track: AVAssetTrack, segments: [Segment]) -> AVMutableAudioMixInputParameters {
        let p = AVMutableAudioMixInputParameters(track: track)
        let clamp = { (g: Float) in min(max(g, 0), maximum) }
        let peak = segments.map { max(clamp($0.from), clamp($0.to)) }.max() ?? 1
        let flat = segments.allSatisfy { abs($0.from - $0.to) < 0.0005 && abs($0.from - peak) < 0.0005 }
        if flat {
            if peak > 1.001, let tap = tap(gain: peak) {
                p.setVolume(1, at: .zero)
                p.audioTapProcessor = tap
            } else {
                p.setVolume(peak, at: .zero)
            }
            return p
        }
        var scale: Float = 1
        if peak > 1.001, let tap = tap(gain: peak) {
            p.audioTapProcessor = tap
            scale = 1 / peak
        }
        func time(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 48_000) }
        p.setVolume(0, at: .zero)
        for s in segments.sorted(by: { $0.start < $1.start }) where s.end - s.start > 0.0005 {
            p.setVolumeRamp(fromStartVolume: min(clamp(s.from) * scale, 1), toEndVolume: min(clamp(s.to) * scale, 1),
                            timeRange: CMTimeRange(start: time(s.start), end: time(s.end)))
        }
        return p
    }

    /// Verstärkung und ob das Format passt (nur 32-Bit-Gleitkomma wird bearbeitet – das liefert AVFoundation hier)
    private final class State {
        let gain: Float
        var isFloat = false
        init(gain: Float) { self.gain = gain }
    }

    static func tap(gain: Float) -> MTAudioProcessingTap? {
        let state = Unmanaged.passRetained(State(gain: gain)).toOpaque()
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: state,
            init: { _, clientInfo, storageOut in
                storageOut.pointee = clientInfo
            },
            finalize: { tap in
                Unmanaged<State>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                let s = Unmanaged<State>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let f = format.pointee
                s.isFloat = f.mFormatID == kAudioFormatLinearPCM && f.mFormatFlags & kAudioFormatFlagIsFloat != 0 && f.mBitsPerChannel == 32
            },
            unprepare: nil,
            process: { tap, frames, _, bufferList, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, bufferList, flagsOut, nil, framesOut) == noErr else { return }
                let s = Unmanaged<State>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                guard s.isFloat else { return }
                let gain = s.gain
                for buffer in UnsafeMutableAudioBufferListPointer(bufferList) {
                    guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                    let n = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
                    for i in 0..<n { data[i] = AudioGain.limit(data[i] * gain) }
                }
            })
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == noErr,
              let tap else {
            Unmanaged<State>.fromOpaque(state).release()
            return nil
        }
        return tap
    }

    // MARK: Regler

    /// Reglerstellung 0…1 ↔ Lautstärke: linke Hälfte 0–100 % gleichmäßig, rechte Hälfte 100–400 % in gleichen
    /// Schritten fürs Ohr (je Viertel der Hälfte +3 dB). 100 % sitzt in der Mitte.
    static func volume(forSlider x: Double) -> Float {
        if x <= 0.5 { return Float(x * 2) }
        return Float(pow(Double(maximum), (x - 0.5) * 2))
    }

    static func slider(forVolume v: Float) -> Double {
        if v <= 1 { return Double(max(v, 0)) / 2 }
        return 0.5 + log(Double(min(v, maximum))) / log(Double(maximum)) / 2
    }
}
