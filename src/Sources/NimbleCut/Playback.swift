import AVFoundation

// MARK: - Zusammenstellung (Vorschau und Export bauen dieselbe)

struct MixBuild: @unchecked Sendable {
    let composition: AVMutableComposition
    let audioMix: AVMutableAudioMix
    /// Projektspur → Spur der Zusammenstellung
    let trackMap: [UUID: CMPersistentTrackID]
    let duration: Double
}

enum Mixer {
    static func time(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 48_000) }

    /// Baut aus dem Projekt eine Zusammenstellung: je Projektspur eine Tonspur, jeder Clip an seiner Stelle.
    /// Clips, deren Datei fehlt, bleiben still.
    static func build(_ p: Project, media: [UUID: LoadedMedia], duck: DuckCurve? = nil) throws -> MixBuild? {
        guard !p.isEmpty else { return nil }
        let comp = AVMutableComposition()
        var map: [UUID: CMPersistentTrackID] = [:]
        for track in p.tracks where !track.hidden {   // Auge zu: nicht zu hören, auch nicht im Export
            guard let target = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { continue }
            for clip in track.clips.sorted(by: { $0.start < $1.start }) {
                guard let m = media[clip.mediaID] else { continue }
                let wanted = CMTimeRange(start: time(clip.sourceIn), end: time(clip.sourceOut))
                let range = wanted.intersection(m.range)
                guard range.duration.seconds > 0.001 else { continue }
                let at = time(clip.start + (range.start - wanted.start).seconds / clip.speed)
                do {
                    try target.insertTimeRange(range, of: m.track, at: at)
                    // Tempo: das eingefügte Stück auf die Länge in der Zeitleiste strecken/stauchen (Tonhöhe bleibt
                    // über den Zeitdehnungs-Algorithmus des Players bzw. Export-Lesers)
                    if abs(clip.speed - 1) > 1e-6 {
                        target.scaleTimeRange(CMTimeRange(start: at, duration: range.duration),
                                              toDuration: time(range.duration.seconds / clip.speed))
                    }
                } catch {
                    throw CutError.wrap(error, "Zusammenstellung")
                }
            }
            if target.segments.isEmpty {
                comp.removeTrack(target)
            } else {
                map[track.id] = target.trackID
            }
        }
        guard !map.isEmpty else { return nil }
        let mix = audioMix(p, composition: comp, trackMap: map, duck: duck)
        return MixBuild(composition: comp, audioMix: mix, trackMap: map, duration: p.duration)
    }

    /// Lautstärke je Clip als Mischung (über 100 % per eigenem Abgriff, siehe `AudioGain`); Musik-Spuren folgen
    /// zusätzlich der Ducking-Kurve.
    static func audioMix(_ p: Project, composition: AVComposition, trackMap: [UUID: CMPersistentTrackID],
                         duck: DuckCurve? = nil) -> AVMutableAudioMix {
        let mix = AVMutableAudioMix()
        var params: [AVAudioMixInputParameters] = []
        for track in p.tracks {
            guard let id = trackMap[track.id], let ct = composition.track(withTrackID: id) else { continue }
            var segments: [AudioGain.Segment] = []
            for c in track.clips.sorted(by: { $0.start < $1.start }) {
                if track.kind == .music, let duck {
                    segments += duck.segments(gain: c.gain, start: c.start, end: c.end)
                } else {
                    segments.append(AudioGain.Segment(start: c.start, end: c.end, from: c.gain, to: c.gain))
                }
            }
            params.append(AudioGain.parameters(track: ct, segments: segments))
        }
        mix.inputParameters = params
        return mix
    }
}

// MARK: - Abspielen

@MainActor
final class Transport: ObservableObject {
    /// Abspielposition (Sekunden). Angehalten gilt die zuletzt gesetzte Stelle, nicht die Meldung des Players.
    @Published private(set) var time: Double = 0
    @Published private(set) var isPlaying = false
    let player = AVPlayer()
    private(set) var duration: Double = 0
    private var timeObserver: Any?
    private var rateObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    /// Abspiellinie wird gezogen: der Ton kommt dann aus `scrubEngine`, nicht aus dem Player
    private(set) var isScrubbing = false
    private var scrubTarget: Double = 0
    private var scrubWasPlaying = false
    let scrubEngine = ScrubEngine()
    /// Liefert die fertige Mischung für einen Zeitbereich (setzt das Projekt; im Hintergrund gerechnet)
    var mixSource: (@MainActor (Double, Double) async -> (start: Double, samples: [Float])?)?
    private var scrubRange: ClosedRange<Double>?
    private var scrubLoad: (range: ClosedRange<Double>, task: Task<Void, Never>)?
    private var prefetchTimer: Timer?
    /// Abspieltempo nur zum Anhören (die Datei bleibt, wie sie ist): 0,25× … 2×, Tonhöhe bleibt
    @Published private(set) var playbackRate: Float = 1
    static let playbackRates: [Float] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2]

    init() {
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, self.player.rate != 0, !self.isScrubbing, t.isNumeric else { return }
                self.time = min(max(0, t.seconds), self.duration)
            }
        }
        rateObservation = player.observe(\.rate, options: [.new]) { [weak self] player, _ in
            let rate = player.rate
            Task { @MainActor in
                guard let self, !self.isScrubbing else { return }
                self.isPlaying = rate != 0
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                             object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated {
                guard let self, item === self.player.currentItem else { return }
                self.player.pause()
                self.time = self.duration
                self.isPlaying = false
            }
        }
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }

    /// Neue Zusammenstellung übernehmen; die Abspielposition bleibt, Abspielen läuft weiter.
    func load(_ build: MixBuild?) {
        let wasPlaying = player.rate != 0
        if wasPlaying, player.currentTime().isNumeric { time = player.currentTime().seconds }
        duration = build?.duration ?? 0
        if let build {
            let item = AVPlayerItem(asset: build.composition)
            item.audioMix = build.audioMix
            // Tonhöhe bleibt bei anderem Abspieltempo und bei schneller/langsamer gestellten Clips (wie im Export)
            item.audioTimePitchAlgorithm = .spectral
            player.replaceCurrentItem(with: item)
        } else {
            player.replaceCurrentItem(with: nil)
        }
        time = min(time, duration)
        player.seek(to: Mixer.time(time), toleranceBefore: .zero, toleranceAfter: .zero)
        if wasPlaying, build != nil { player.rate = playbackRate }
        // Projekt geändert: die Mischung fürs Ziehen ist veraltet
        scrubRange = nil
        scrubLoad?.task.cancel()
        scrubLoad = nil
        prefetchScrub()
    }

    /// Nur die Lautstärken tauschen – auch dann ist die Mischung fürs Ziehen veraltet
    private func invalidateScrub() {
        scrubRange = nil
        prefetchScrub()
    }

    /// Nur die Lautstärken tauschen (beim Ziehen der Lautstärke-Linie, ohne Neuaufbau)
    func setMix(_ mix: AVAudioMix) {
        player.currentItem?.audioMix = mix
        invalidateScrub()
    }

    func play() {
        guard player.currentItem != nil, duration > 0 else { return }
        if time >= duration - 0.05 { seek(to: 0) }
        player.rate = playbackRate
        isPlaying = true
    }

    func setPlaybackRate(_ r: Float) {
        playbackRate = min(max(r, 0.25), 2)
        if isPlaying { player.rate = playbackRate }
    }

    func pause() {
        player.pause()
        if player.currentTime().isNumeric { time = min(max(0, player.currentTime().seconds), duration) }
        isPlaying = false
    }

    func toggle() { isPlaying ? pause() : play() }

    func seek(to t: Double) {
        time = min(max(0, t), max(duration, 0))
        player.seek(to: Mixer.time(time), toleranceBefore: .zero, toleranceAfter: .zero)
        if !isScrubbing { prefetchScrub() }
    }

    // MARK: Abspiellinie ziehen (Scrubbing)

    /// Ziehen beginnt: Abspielen hält an, die Linie steht an der Maus, der Ton kommt aus der eigenen Tonquelle
    /// (`ScrubEngine`) und folgt der Maus flüssig – langsam ziehen = langsam anhören.
    func beginScrub(at t: Double) {
        guard !isScrubbing else { return }
        scrubWasPlaying = isPlaying
        if isPlaying { pause() }
        isScrubbing = true
        time = min(max(0, t), max(duration, 0))
        scrubTarget = time
        let start = time
        scrubEngine.core.withLock { $0.pos = start; $0.target = start; $0.velocity = 0 }
        scrubEngine.start()
        ensureScrubAudio(around: start)
    }

    func scrub(to t: Double) {
        guard isScrubbing else { seek(to: t); return }
        let target = min(max(0, t), max(duration, 0))
        scrubTarget = target
        time = target
        scrubEngine.core.withLock { $0.setTarget(target) }
        ensureScrubAudio(around: target)
    }

    /// Ziehen endet: Ton blendet aus, die Linie bleibt, wo sie ist; lief vorher die Wiedergabe, geht sie von hier aus weiter.
    func endScrub() {
        guard isScrubbing else { return }
        scrubEngine.stopSoon()
        isScrubbing = false
        seek(to: scrubTarget)
        if scrubWasPlaying { play() }
    }

    /// Mischung rund um `t` (±6 s) bereithalten; nahe am Rand rechtzeitig nachladen
    private func ensureScrubAudio(around t: Double) {
        if let r = scrubRange,
           t >= r.lowerBound + (r.lowerBound > 0 ? 1.5 : 0), t <= r.upperBound - (r.upperBound < duration ? 1.5 : 0) { return }
        if let pending = scrubLoad, pending.range.contains(t) { return }
        guard let mixSource, duration > 0 else { return }
        let a = max(0, t - 6), b = min(duration, t + 6)
        scrubLoad?.task.cancel()
        let task = Task { [weak self] in
            let audio = await mixSource(a, b)
            guard let self, !Task.isCancelled else { return }
            self.scrubLoad = nil
            guard let audio else { return }
            self.scrubEngine.core.withLock {
                $0.samples = audio.samples
                $0.start = audio.start
            }
            self.scrubRange = a...b
            if self.isScrubbing { self.ensureScrubAudio(around: self.scrubTarget) }
        }
        scrubLoad = (a...b, task)
    }

    /// Angehalten: Mischung rund um die Linie schon vorab rechnen, damit beim Ziehen sofort Ton kommt
    private func prefetchScrub() {
        prefetchTimer?.invalidate()
        guard !isPlaying, !isScrubbing, mixSource != nil else { return }
        prefetchTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isPlaying, !self.isScrubbing else { return }
                self.ensureScrubAudio(around: self.time)
            }
        }
    }

    /// Wartet, bis die Mischung fürs Ziehen geladen ist (Prüfprogramm)
    func waitForScrubAudio() async {
        while let t = scrubLoad?.task { await t.value }
    }

    /// Aktuelle Geschwindigkeit des Tons beim Ziehen (Prüfprogramm)
    var scrubRate: Double { isScrubbing ? scrubEngine.velocity : 0 }
}
