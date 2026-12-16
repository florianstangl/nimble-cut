import AVFoundation
import CryptoKit

/// Fehler mit verständlicher Meldung; AVFoundation-Fehler behalten Domain und Code (sonst sagt die Meldung nichts).
struct CutError: LocalizedError {
    let message: String
    var errorDescription: String? { message }

    static func wrap(_ error: Error, _ what: String) -> CutError {
        if let e = error as? CutError { return e }
        let ns = error as NSError
        return CutError(message: "\(what): \(ns.localizedDescription) (\(ns.domain) \(ns.code))")
    }
}

/// Eine geöffnete Originaldatei mit ihrer Tonspur
struct LoadedMedia: @unchecked Sendable {
    let url: URL
    let asset: AVURLAsset
    let track: AVAssetTrack
    /// Zeitbereich der Tonspur in der Datei
    let range: CMTimeRange
    let channels: Int
    var duration: Double { range.end.seconds }
}

enum MediaProbe {
    /// Dateiendungen, die Nimble Cut annimmt (Ton und Video – von Video nur der Ton)
    static let extensions: Set<String> = ["wav", "wave", "m4a", "mp3", "aif", "aiff", "aifc", "caf", "aac",
                                          "flac", "mov", "mp4", "m4v"]

    static func accepts(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    static func load(_ url: URL) async throws -> LoadedMedia {
        // Genaue Zeiten: bei MP3 sonst ungenaue Sprünge und Längen
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        do {
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            var chosen: AVAssetTrack?
            for t in tracks where try await t.load(.isEnabled) { chosen = t; break }
            guard let track = chosen ?? tracks.first else {
                throw CutError(message: "„\(url.lastPathComponent)“ enthält keine Tonspur.")
            }
            let range = try await track.load(.timeRange)
            var channels = 1
            if let fd = try await track.load(.formatDescriptions).first,
               let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee {
                channels = Int(asbd.mChannelsPerFrame)
            }
            guard range.duration.seconds > 0.01 else {
                throw CutError(message: "„\(url.lastPathComponent)“ ist leer.")
            }
            return LoadedMedia(url: url, asset: asset, track: track, range: range, channels: max(1, channels))
        } catch {
            throw CutError.wrap(error, "„\(url.lastPathComponent)“ lässt sich nicht öffnen")
        }
    }
}

// MARK: - Wellenform

/// Spitzenwerte einer Datei: je 1/200 s der lauteste Wert (über alle Kanäle), dazu gröbere Stufen (je × 8) zum
/// schnellen Zeichnen bei kleinem Zoom. Auf Platte liegt nur die feinste Stufe.
struct Peaks: Sendable {
    static let rate = 200.0
    static let factor = 8
    /// Zeit in der Datei, bei der Wert 0 beginnt
    let offset: Double
    let levels: [[Float]]

    init(offset: Double, base: [Float]) {
        self.offset = offset
        var levels = [base]
        while let last = levels.last, last.count > 64 {
            var next = [Float](repeating: 0, count: (last.count + Self.factor - 1) / Self.factor)
            for i in last.indices { next[i / Self.factor] = max(next[i / Self.factor], last[i]) }
            levels.append(next)
        }
        self.levels = levels
    }

    func rate(level: Int) -> Double { Self.rate / pow(Double(Self.factor), Double(level)) }

    /// Gröbste Stufe, die bei `secondsPerPixel` noch mindestens einen Wert je Bildpunkt hat
    func level(forSecondsPerPixel spp: Double) -> Int {
        var l = 0
        while l + 1 < levels.count, rate(level: l + 1) * spp >= 1 { l += 1 }
        return l
    }

    /// Lautester Wert zwischen den Dateizeiten `a` und `b`
    func peak(from a: Double, to b: Double, level l: Int) -> Float {
        let values = levels[l]
        let r = rate(level: l)
        let i0 = max(0, Int(((a - offset) * r).rounded(.down)))
        let i1 = min(values.count, max(i0 + 1, Int(((b - offset) * r).rounded(.up))))
        guard i0 < i1 else { return 0 }
        var m: Float = 0
        for i in i0..<i1 where values[i] > m { m = values[i] }
        return m
    }
}

enum Waveform {
    /// Cache-Ordner (im Prüfprogramm umgelenkt)
    nonisolated(unsafe) static var cacheFolder: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("de.florian.nimblecut/Wellen", isDirectory: true)

    /// Aus dem Cache oder neu berechnet (dann im Cache abgelegt)
    static func peaks(for media: LoadedMedia) async throws -> Peaks {
        let file = cacheFile(for: media.url)
        if let file, let data = try? Data(contentsOf: file), data.count >= 4 {
            let base = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            return Peaks(offset: media.range.start.seconds, base: base)
        }
        let base = try compute(media)
        if let file {
            try? FileManager.default.createDirectory(at: cacheFolder, withIntermediateDirectories: true)
            try? base.withUnsafeBytes { Data($0) }.write(to: file, options: .atomic)
        }
        return Peaks(offset: media.range.start.seconds, base: base)
    }

    /// Schlüssel aus Pfad, Größe und Änderungsdatum: ändert sich die Datei, wird neu gerechnet
    static func cacheFile(for url: URL) -> URL? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = a[.size] as? NSNumber, let date = a[.modificationDate] as? Date else { return nil }
        let key = "\(url.standardizedFileURL.path)|\(size)|\(date.timeIntervalSince1970)|v1"
        let hash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return cacheFolder.appendingPathComponent(hash + ".peaks")
    }

    /// Liest die Tonspur ganz und merkt sich je Abschnitt den lautesten Wert. Format wird aus jedem Stück gelesen.
    static func compute(_ media: LoadedMedia) throws -> [Float] {
        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: media.asset) } catch { throw CutError.wrap(error, "Wellenform") }
        let output = AVAssetReaderTrackOutput(track: media.track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else {
            throw CutError.wrap(reader.error ?? CutError(message: "unbekannt"), "Wellenform")
        }
        var peaks: [Float] = []
        peaks.reserveCapacity(Int(media.duration * Peaks.rate) + 16)
        var frame = 0
        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            guard let fd = buffer.formatDescription,
                  let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee,
                  let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let channels = max(1, Int(asbd.mChannelsPerFrame))
            let rate = asbd.mSampleRate > 0 ? asbd.mSampleRate : 48_000
            let length = CMBlockBufferGetDataLength(block)
            let count = length / MemoryLayout<Float>.size
            if samples.count < count { samples = [Float](repeating: 0, count: count) }
            samples.withUnsafeMutableBytes { raw in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * 4, destination: raw.baseAddress!)
            }
            let frames = count / channels
            var i = 0
            for _ in 0..<frames {
                var m: Float = 0
                for _ in 0..<channels {
                    let v = abs(samples[i])
                    if v > m { m = v }
                    i += 1
                }
                let bin = Int(Double(frame) * Peaks.rate / rate)
                while peaks.count <= bin { peaks.append(0) }
                if m > peaks[bin] { peaks[bin] = m }
                frame += 1
            }
        }
        if reader.status == .failed {
            throw CutError.wrap(reader.error ?? CutError(message: "unbekannt"), "Wellenform")
        }
        return peaks
    }
}

// MARK: - Bibliothek der geöffneten Dateien eines Projekts

@MainActor
final class MediaLibrary {
    private(set) var loaded: [UUID: LoadedMedia] = [:]
    private(set) var peaks: [UUID: Peaks] = [:]
    /// Dateien, die nicht (mehr) gefunden wurden
    private(set) var missing: Set<UUID> = []
    private var peakTasks: [UUID: Task<Void, Never>] = [:]
    /// Wird nach jeder Änderung gerufen (neue Wellenform, Datei geladen)
    var onChange: (() -> Void)?

    /// Original suchen: erst der gemerkte absolute Pfad, dann relativ zur Projektdatei
    nonisolated static func resolve(_ ref: MediaRef, projectFolder: URL?) -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: ref.path) { return URL(fileURLWithPath: ref.path) }
        if let rel = ref.relativePath, let folder = projectFolder {
            let u = folder.appendingPathComponent(rel).standardizedFileURL
            if fm.fileExists(atPath: u.path) { return u }
        }
        return nil
    }

    func register(_ id: UUID, _ media: LoadedMedia) {
        loaded[id] = media
        missing.remove(id)
        startPeaks(id, media)
    }

    /// Lädt alle noch nicht geöffneten Dateien des Projekts. Gibt zurück, welche fehlen.
    func load(_ refs: [MediaRef], projectFolder: URL?) async -> [MediaRef] {
        var lost: [MediaRef] = []
        for ref in refs where loaded[ref.id] == nil {
            guard let url = Self.resolve(ref, projectFolder: projectFolder),
                  let media = try? await MediaProbe.load(url) else {
                missing.insert(ref.id)
                lost.append(ref)
                continue
            }
            register(ref.id, media)
        }
        onChange?()
        return lost
    }

    private func startPeaks(_ id: UUID, _ media: LoadedMedia) {
        guard peaks[id] == nil, peakTasks[id] == nil else { return }
        peakTasks[id] = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { try? await Waveform.peaks(for: media) }.value
            guard let self else { return }
            self.peakTasks[id] = nil
            if let result {
                self.peaks[id] = result
                self.onChange?()
            }
        }
    }

    /// Wartet, bis alle Wellenformen berechnet sind (Prüfprogramm)
    func waitForPeaks() async {
        while let t = peakTasks.values.first { await t.value }
    }
}
