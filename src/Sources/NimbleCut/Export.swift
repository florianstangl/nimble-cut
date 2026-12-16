import AVFoundation

enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
    case m4a, wav
    var id: String { rawValue }
    var label: String { self == .m4a ? "M4A (AAC)" : "WAV" }
    var fileExtension: String { rawValue }
    var fileType: AVFileType { self == .m4a ? .m4a : .wav }
}

struct ExportOptions: Sendable {
    var format: ExportFormat = .m4a
    /// Lautheit angleichen (Podcast-Norm)
    var normalize = true
    var targetLUFS = -16.0
    /// Höchster Ausschlag nach dem Begrenzer (dBFS)
    var ceilingDB = -1.0
}

struct ExportReport: Sendable {
    /// Lautheit der Mischung vor dem Angleichen
    var measuredLUFS: Double
    var gainDB: Double
    /// Lautheit und Spitze des fertigen Tons (vor dem Kodieren)
    var resultLUFS: Double
    var resultPeakDB: Double
    var duration: Double
}

/// Export in zwei Durchgängen: erst die Mischung messen (Lautheit), dann mit passender Verstärkung und Begrenzer
/// schreiben. macOS hat keinen MP3-Kodierer – deshalb nur M4A (AAC) und WAV.
enum Exporter {
    static let sampleRate = 48_000.0
    static let channels = 2

    static func export(build makeBuild: @escaping @MainActor () throws -> MixBuild?,
                       to url: URL, options: ExportOptions,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> ExportReport {
        try? FileManager.default.removeItem(at: url)
        do {
            return try await run(makeBuild, url, options, progress)
        } catch {
            try? FileManager.default.removeItem(at: url)
            if error is CancellationError { throw error }
            throw CutError.wrap(error, "Export")
        }
    }

    private static func run(_ makeBuild: @escaping @MainActor () throws -> MixBuild?, _ url: URL, _ options: ExportOptions,
                            _ progress: @escaping @Sendable (Double) -> Void) async throws -> ExportReport {
        // 1. Messen
        var gainDB = 0.0
        var measured = -Double.infinity
        guard let first = try await MainActor.run(body: { try makeBuild() }) else {
            throw CutError(message: "Das Projekt ist leer.")
        }
        let duration = first.duration
        if options.normalize {
            var meter = LoudnessMeter(channels: channels)
            try await read(first, progress: { progress($0 * 0.45) }) { data in
                meter.add(UnsafeBufferPointer(data))
            }
            measured = meter.integrated
            if measured.isFinite { gainDB = min(max(options.targetLUFS - measured, -30), 24) }
        }

        // 2. Schreiben (neue Zusammenstellung – die Abgriffe der ersten gehören zum ersten Leser)
        guard let second = try await MainActor.run(body: { try makeBuild() }) else {
            throw CutError(message: "Das Projekt ist leer.")
        }
        let writer = try AVAssetWriter(outputURL: url, fileType: options.format.fileType)
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
        let layoutData = Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
        let settings: [String: Any]
        switch options.format {
        case .m4a:
            settings = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate,
                        AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: 192_000, AVChannelLayoutKey: layoutData]
        case .wav:
            settings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate,
                        AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false,
                        AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
                        AVChannelLayoutKey: layoutData]
        }
        let format = try floatFormat()
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings, sourceFormatHint: format)
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { throw CutError(message: "Export: Format wird nicht unterstützt.") }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CutError(message: "Export: Datei lässt sich nicht anlegen.") }
        writer.startSession(atSourceTime: .zero)

        let gain = Float(pow(10, gainDB / 20))
        var limiter = Limiter(ceiling: Float(pow(10, options.ceilingDB / 20)), channels: channels)
        var resultMeter = LoudnessMeter(channels: channels)
        var skip = limiter.lookahead   // Verzögerung des Begrenzers vorn abschneiden
        var written: Int64 = 0

        func append(_ samples: [Float]) async throws {
            guard !samples.isEmpty else { return }
            samples.withUnsafeBufferPointer { resultMeter.add($0) }
            guard let buffer = makeSampleBuffer(samples, at: written, format: format) else {
                throw CutError(message: "Export: Tonpuffer lässt sich nicht anlegen.")
            }
            while !input.isReadyForMoreMediaData {
                try Task.checkCancellation()
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            guard input.append(buffer) else {
                throw writer.error ?? CutError(message: "Export: Schreiben fehlgeschlagen.")
            }
            written += Int64(samples.count / channels)
        }

        let base = options.normalize ? 0.45 : 0.0
        var pending: [[Float]] = []
        try await read(second, progress: { progress(base + $0 * (0.98 - base)) }) { data in
            limiter.process(data, gain: gain)
            let frames = data.count / channels
            let drop = min(skip, frames)
            skip -= drop
            if drop < frames { pending.append(Array(data[(drop * channels)...])) }
        } flushEach: {
            for chunk in pending { try await append(chunk) }
            pending.removeAll()
        }
        try await append(limiter.flush())
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed {
            throw writer.error ?? CutError(message: "Export: Datei wurde nicht fertig.")
        }
        progress(1)
        return ExportReport(measuredLUFS: measured, gainDB: gainDB, resultLUFS: resultMeter.integrated,
                            resultPeakDB: 20 * log10(Double(max(resultMeter.peak, 1e-9))), duration: duration)
    }

    /// Liest die fertige Mischung als 48 kHz Stereo (32-Bit-Gleitkomma, verschachtelt) und reicht jedes Stück weiter.
    /// `flushEach` läuft nach jedem Stück (dort darf gewartet werden).
    static func read(_ build: MixBuild, progress: (Double) -> Void,
                     _ body: (UnsafeMutableBufferPointer<Float>) throws -> Void,
                     flushEach: () async throws -> Void = {}) async throws {
        let reader = try AVAssetReader(asset: build.composition)
        reader.timeRange = CMTimeRange(start: .zero, duration: Mixer.time(build.duration))
        let output = AVAssetReaderAudioMixOutput(audioTracks: build.composition.tracks(withMediaType: .audio), audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.audioMix = build.audioMix
        // Schneller/langsamer gestellte Clips: Tonhöhe bleibt (wie in der Vorschau)
        output.audioTimePitchAlgorithm = .spectral
        guard reader.canAdd(output) else { throw CutError(message: "Export: Mischung lässt sich nicht lesen.") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CutError(message: "Export: Lesen startet nicht.") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var samples: [Float] = []
        let total = max(build.duration, 0.001)
        // Gestreckte Abschnitte (Tempo) lassen den Leser ein paar Hundertstel über das Ende hinauslaufen:
        // genau auf die Projektlänge kappen
        var left = Int((build.duration * sampleRate).rounded()) * channels
        while left > 0, let buffer = output.copyNextSampleBuffer() {
            if Task.isCancelled { reader.cancelReading(); throw CancellationError() }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let count = min(CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size, left)
            left -= count
            samples = [Float](repeating: 0, count: count)
            samples.withUnsafeMutableBytes { raw in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * 4, destination: raw.baseAddress!)
            }
            try samples.withUnsafeMutableBufferPointer { try body($0) }
            try await flushEach()
            let t = buffer.presentationTimeStamp.seconds + buffer.duration.seconds
            if t.isFinite { progress(min(1, t / total)) }
        }
        if reader.status == .failed {
            throw reader.error ?? CutError(message: "Export: Lesen fehlgeschlagen.")
        }
    }

    /// Mischung zwischen den Zeitleisten-Stellen a und b als 48 kHz Stereo im Speicher (fürs Ziehen der Abspiellinie).
    /// `start` = Zeitstempel des ersten Stücks.
    static func renderRange(_ build: MixBuild, from a: Double, to b: Double) throws -> (start: Double, samples: [Float]) {
        let reader = try AVAssetReader(asset: build.composition)
        let end = min(b, build.duration)
        guard end > a else { return (a, []) }
        reader.timeRange = CMTimeRange(start: Mixer.time(a), end: Mixer.time(end))
        let output = AVAssetReaderAudioMixOutput(audioTracks: build.composition.tracks(withMediaType: .audio), audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.audioMix = build.audioMix
        output.audioTimePitchAlgorithm = .spectral
        guard reader.canAdd(output) else { throw CutError(message: "Mischung lässt sich nicht lesen.") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CutError(message: "Mischung: Lesen startet nicht.") }
        var samples: [Float] = []
        samples.reserveCapacity(Int((end - a) * sampleRate) * channels + 8192)
        var first: Double?
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            if first == nil {
                let pts = buffer.presentationTimeStamp
                first = pts.isNumeric ? pts.seconds : a
            }
            let count = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
            let old = samples.count
            samples.append(contentsOf: repeatElement(0, count: count))
            samples.withUnsafeMutableBytes { raw in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * 4,
                                               destination: raw.baseAddress! + old * MemoryLayout<Float>.size)
            }
        }
        if reader.status == .failed { throw reader.error ?? CutError(message: "Mischung: Lesen fehlgeschlagen.") }
        if reader.status == .reading { reader.cancelReading() }
        let wanted = Int(((end - (first ?? a)) * sampleRate).rounded()) * channels
        if samples.count > wanted { samples.removeLast(samples.count - max(0, wanted)) }
        return (first ?? a, samples)
    }

    static func floatFormat() throws -> CMAudioFormatDescription {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels),
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
                                                    magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                                    formatDescriptionOut: &format)
        guard status == noErr, let format else { throw CutError(message: "Export: Tonformat (\(status))") }
        return format
    }

    static func makeSampleBuffer(_ samples: [Float], at frame: Int64, format: CMAudioFormatDescription) -> CMSampleBuffer? {
        let bytes = samples.count * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes,
                                                 blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                 blockBufferOut: &block) == noErr, let block else { return nil }
        let ok = samples.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
        }
        guard ok == noErr else { return nil }
        var buffer: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: samples.count / channels,
            presentationTimeStamp: CMTime(value: frame, timescale: CMTimeScale(sampleRate)),
            packetDescriptions: nil, sampleBufferOut: &buffer) == noErr else { return nil }
        return buffer
    }
}
