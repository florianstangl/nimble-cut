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
                do {
                    try target.insertTimeRange(range, of: m.track, at: time(clip.start) + (range.start - wanted.start))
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
    /// Abspiellinie wird gezogen: der Ton folgt langsam der Maus (siehe `beginScrub`)
    private(set) var isScrubbing = false
    private var scrubTarget: Double = 0
    private var scrubTimer: Timer?
    private var scrubWasPlaying = false
    /// So weit (s) läuft der Ton beim Ziehen der Maus hinterher – je kleiner, desto schneller holt er auf
    static let scrubLag = 0.2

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
            // Bandmaschinen-Art: langsamer = tiefer. Bleibt beim Ziehen der Abspiellinie verständlich und
            // erlaubt sehr kleine Geschwindigkeiten (bei 1× klingt es wie immer).
            item.audioTimePitchAlgorithm = .varispeed
            player.replaceCurrentItem(with: item)
        } else {
            player.replaceCurrentItem(with: nil)
        }
        time = min(time, duration)
        player.seek(to: Mixer.time(time), toleranceBefore: .zero, toleranceAfter: .zero)
        if wasPlaying, build != nil { player.play() }
    }

    /// Nur die Lautstärken tauschen (beim Ziehen der Lautstärke-Linie, ohne Neuaufbau)
    func setMix(_ mix: AVAudioMix) { player.currentItem?.audioMix = mix }

    func play() {
        guard player.currentItem != nil, duration > 0 else { return }
        if time >= duration - 0.05 { seek(to: 0) }
        player.play()
        isPlaying = true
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
    }

    // MARK: Abspiellinie ziehen (Scrubbing)

    /// Ziehen beginnt: Abspielen hält an, ab jetzt folgt der Ton der Maus. Die Linie steht immer genau an der Maus,
    /// der Ton läuft hinterher – je langsamer man zieht, desto langsamer (bis 0,1×). Rückwärts springt er kurz
    /// vor die neue Stelle und spielt bis zu ihr.
    func beginScrub(at t: Double) {
        guard !isScrubbing else { return }
        scrubWasPlaying = isPlaying
        player.pause()
        isScrubbing = true
        seek(to: t)
        scrubTarget = time
        scrubTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.scrubTick() }
        }
    }

    func scrub(to t: Double) {
        guard isScrubbing, player.currentItem != nil else { seek(to: t); return }
        let target = min(max(0, t), max(duration, 0))
        let current = player.currentTime().isNumeric ? player.currentTime().seconds : time
        if target < current - 0.03 {
            player.seek(to: Mixer.time(max(0, target - 0.12)), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        scrubTarget = target
        time = target
    }

    /// Ziehen endet: Ton hält genau an der Linie an; lief vorher die Wiedergabe, geht sie von hier aus weiter.
    func endScrub() {
        guard isScrubbing else { return }
        scrubTimer?.invalidate()
        scrubTimer = nil
        player.pause()
        player.rate = 0
        isScrubbing = false
        seek(to: scrubTarget)
        isPlaying = false
        if scrubWasPlaying { play() }
    }

    /// Geschwindigkeit nachführen: Abstand zur Maus / Verzug, begrenzt auf 0,1×–2×
    private func scrubTick() {
        guard isScrubbing, player.currentItem != nil, player.currentTime().isNumeric else { return }
        let ahead = scrubTarget - player.currentTime().seconds
        if ahead > 0.004 {
            let rate = Float(min(2, max(0.1, ahead / Self.scrubLag)))
            if abs(player.rate - rate) > 0.03 { player.rate = rate }
        } else if player.rate != 0 {
            player.rate = 0
        }
    }

    /// Aktuelle Geschwindigkeit beim Ziehen (Prüfprogramm)
    var scrubRate: Float { isScrubbing ? player.rate : 0 }
}
