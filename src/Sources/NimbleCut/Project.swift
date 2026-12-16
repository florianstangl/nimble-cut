import Foundation

// MARK: - Projekt (nur Angaben, nie die Tondaten selbst)

/// Art einer Spur – bestimmt Farbe und (später) Ducking.
enum TrackKind: String, Codable, Sendable {
    case voice, music
}

/// Eine Originaldatei. Sie wird nie verändert; das Projekt merkt sich nur, wo sie liegt.
struct MediaRef: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    /// Absoluter Pfad beim letzten Sichern
    var path: String
    /// Pfad relativ zum Ordner der Projektdatei (damit ein mitverschobener Ordner weiter funktioniert)
    var relativePath: String?
    var name: String
    /// Länge der Tonspur in Sekunden
    var duration: Double
    var channels: Int

    init(id: UUID = UUID(), path: String, relativePath: String? = nil, name: String, duration: Double, channels: Int) {
        self.id = id
        self.path = path
        self.relativePath = relativePath
        self.name = name
        self.duration = duration
        self.channels = channels
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        path = try c.decode(String.self, forKey: .path)
        relativePath = try c.decodeIfPresent(String.self, forKey: .relativePath)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? (path as NSString).lastPathComponent
        duration = try c.decodeIfPresent(Double.self, forKey: .duration) ?? 0
        channels = try c.decodeIfPresent(Int.self, forKey: .channels) ?? 1
    }
}

/// Ein Stück einer Originaldatei auf der Zeitleiste.
struct Clip: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var mediaID: UUID
    /// Beginn auf der Zeitleiste (Sekunden)
    var start: Double
    /// Stelle in der Originaldatei, an der der Clip beginnt (Sekunden)
    var sourceIn: Double
    /// Länge (Sekunden)
    var length: Double
    /// Lautstärke: 1 = unverändert, bis `AudioGain.maximum`
    var gain: Float
    /// Tempo: Sekunden der Datei je Sekunde Zeitleiste (1 = normal, 1,25 = schneller, 0,8 = langsamer; Tonhöhe bleibt).
    /// `length` ist immer die Länge auf der Zeitleiste.
    var speed: Double

    static let speedRange = 0.5...2.0

    var end: Double { start + length }
    /// Länge des genutzten Stücks in der Datei
    var sourceLength: Double { length * speed }
    var sourceOut: Double { sourceIn + sourceLength }
    var range: ClosedRange<Double> { start...end }
    /// Stelle in der Datei für die Zeitleisten-Stelle t
    func source(at t: Double) -> Double { sourceIn + (t - start) * speed }

    init(id: UUID = UUID(), mediaID: UUID, start: Double, sourceIn: Double, length: Double, gain: Float = 1, speed: Double = 1) {
        self.id = id
        self.mediaID = mediaID
        self.start = start
        self.sourceIn = sourceIn
        self.length = length
        self.gain = gain
        self.speed = speed
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        mediaID = try c.decode(UUID.self, forKey: .mediaID)
        start = try c.decode(Double.self, forKey: .start)
        sourceIn = try c.decodeIfPresent(Double.self, forKey: .sourceIn) ?? 0
        length = try c.decode(Double.self, forKey: .length)
        gain = try c.decodeIfPresent(Float.self, forKey: .gain) ?? 1
        speed = try c.decodeIfPresent(Double.self, forKey: .speed) ?? 1
    }
}

struct Track: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var kind: TrackKind
    /// Nach Beginn sortiert, ohne Überlappung
    var clips: [Clip]
    /// Schloss: Clips dieser Spur lassen sich nicht schneiden, verschieben, löschen oder in der Lautstärke ändern
    var locked: Bool = false
    /// Auge zu: Spur ist nicht zu hören (weder beim Abspielen noch im Export) und zählt nicht als Sprache
    var hidden: Bool = false

    init(id: UUID = UUID(), name: String, kind: TrackKind = .voice, clips: [Clip] = [], locked: Bool = false, hidden: Bool = false) {
        self.id = id
        self.name = name
        self.kind = kind
        self.clips = clips
        self.locked = locked
        self.hidden = hidden
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Spur"
        kind = try c.decodeIfPresent(TrackKind.self, forKey: .kind) ?? .voice
        clips = try c.decodeIfPresent([Clip].self, forKey: .clips) ?? []
        locked = try c.decodeIfPresent(Bool.self, forKey: .locked) ?? false
        hidden = try c.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
    }
}

struct Project: Codable, Equatable, Sendable {
    /// Dateiformat – erhöhen, wenn sich die Bedeutung vorhandener Felder ändert
    var format: Int = 1
    var media: [MediaRef] = []
    var tracks: [Track] = []
    /// Magnet: gelöschte Stellen schließen sich, sobald dort keine Spur mehr Ton hat
    var magnet: Bool = true
    /// Musik automatisch leiser, solange gesprochen wird
    var ducking: Bool = true
    /// Um so viel dB wird die Musik unter Sprache abgesenkt (negativ)
    var duckingDB: Double = Ducking.defaultDB

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decodeIfPresent(Int.self, forKey: .format) ?? 1
        media = try c.decodeIfPresent([MediaRef].self, forKey: .media) ?? []
        tracks = try c.decodeIfPresent([Track].self, forKey: .tracks) ?? []
        magnet = try c.decodeIfPresent(Bool.self, forKey: .magnet) ?? true
        ducking = try c.decodeIfPresent(Bool.self, forKey: .ducking) ?? true
        duckingDB = try c.decodeIfPresent(Double.self, forKey: .duckingDB) ?? Ducking.defaultDB
    }

    /// Ende des letzten Clips
    var duration: Double { tracks.flatMap(\.clips).map(\.end).max() ?? 0 }
    var isEmpty: Bool { tracks.allSatisfy { $0.clips.isEmpty } }
    var allClips: [Clip] { tracks.flatMap(\.clips) }

    func media(_ id: UUID) -> MediaRef? { media.first { $0.id == id } }
    func track(_ id: UUID) -> Track? { tracks.first { $0.id == id } }

    /// Lage eines Clips: (Spur-Index, Clip-Index)
    func locate(clip id: UUID) -> (track: Int, clip: Int)? {
        for (t, track) in tracks.enumerated() {
            if let c = track.clips.firstIndex(where: { $0.id == id }) { return (t, c) }
        }
        return nil
    }

    func clip(_ id: UUID) -> Clip? { locate(clip: id).map { tracks[$0.track].clips[$0.clip] } }
    func trackID(ofClip id: UUID) -> UUID? { locate(clip: id).map { tracks[$0.track].id } }

    /// Clips auf gesperrten Spuren
    var lockedClips: Set<UUID> { Set(tracks.filter(\.locked).flatMap(\.clips).map(\.id)) }
    /// Nur die Clips aus `ids`, die geändert werden dürfen (nicht auf gesperrten Spuren)
    func editable(_ ids: Set<UUID>) -> Set<UUID> { ids.subtracting(lockedClips) }
}

// MARK: - Bearbeitungen (rein rechnerisch, ohne Oberfläche – so auch im Prüfprogramm nutzbar)

enum Edit {
    /// Kürzer als das gilt als „dieselbe Stelle“ (Sekunden)
    static let epsilon = 0.005

    // MARK: Bereiche

    static func merge(_ ranges: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = []
        for r in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = out.last, r.lowerBound <= last.upperBound + epsilon {
                out[out.count - 1] = last.lowerBound...max(last.upperBound, r.upperBound)
            } else {
                out.append(r)
            }
        }
        return out
    }

    /// `range` ohne die Löcher – was übrig bleibt, der Reihe nach
    static func subtract(_ range: ClosedRange<Double>, minus holes: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = []
        var start = range.lowerBound
        for h in merge(holes) where h.upperBound > start && h.lowerBound < range.upperBound {
            if h.lowerBound - start > epsilon { out.append(start...h.lowerBound) }
            start = max(start, h.upperBound)
        }
        if range.upperBound - start > epsilon { out.append(start...range.upperBound) }
        return out
    }

    // MARK: Teilen

    /// Teilt auf den Spuren `trackIDs` den Clip, der über `t` liegt. Gibt die neuen rechten Teile zurück.
    @discardableResult
    static func split(_ p: inout Project, at t: Double, tracks trackIDs: Set<UUID>) -> [UUID] {
        var created: [UUID] = []
        for ti in p.tracks.indices where trackIDs.contains(p.tracks[ti].id) && !p.tracks[ti].locked {
            guard let ci = p.tracks[ti].clips.firstIndex(where: { t > $0.start + epsilon && t < $0.end - epsilon }) else { continue }
            let c = p.tracks[ti].clips[ci]
            var left = c
            left.length = t - c.start
            var right = c
            right.id = UUID()
            right.start = t
            right.sourceIn = c.source(at: t)
            right.length = c.end - t
            p.tracks[ti].clips.replaceSubrange(ci...ci, with: [left, right])
            created.append(right.id)
        }
        return created
    }

    // MARK: Löschen

    /// Entfernt Clips. Mit Magnet schließen sich die frei gewordenen Stellen – aber nur dort, wo danach keine Spur
    /// mehr Ton hat. Löscht man nur auf einer Spur, während eine andere weiterläuft, bleibt die Lücke (sonst liefen
    /// die Spuren auseinander). Gibt die geschlossenen Bereiche zurück.
    @discardableResult
    static func delete(_ p: inout Project, clips wanted: Set<UUID>) -> [ClosedRange<Double>] {
        let ids = p.editable(wanted)
        var freed: [ClosedRange<Double>] = []
        for ti in p.tracks.indices {
            for c in p.tracks[ti].clips where ids.contains(c.id) { freed.append(c.range) }
            p.tracks[ti].clips.removeAll { ids.contains($0.id) }
        }
        dropUnusedMedia(&p)
        guard p.magnet else { return [] }
        return closeGaps(&p, in: freed)
    }

    /// Schließt in den Bereichen `ranges` jede Stelle, an der keine Spur einen Clip hat: alles dahinter rückt auf.
    @discardableResult
    static func closeGaps(_ p: inout Project, in ranges: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        let occupied = merge(p.allClips.map(\.range))
        var gaps: [ClosedRange<Double>] = []
        for r in merge(ranges) { gaps += subtract(r, minus: occupied) }
        // Von hinten nach vorn, damit frühere Lücken ihre Lage behalten
        // Gesperrte Spuren dürfen nicht rücken: Liegt dahinter auf einer gesperrten Spur noch ein Clip, bleibt die Lücke.
        gaps.removeAll { gap in
            p.tracks.contains { $0.locked && $0.clips.contains { c in c.start >= gap.upperBound - epsilon } }
        }
        for gap in gaps.sorted(by: { $0.lowerBound > $1.lowerBound }) {
            let len = gap.upperBound - gap.lowerBound
            for ti in p.tracks.indices {
                for ci in p.tracks[ti].clips.indices where p.tracks[ti].clips[ci].start >= gap.upperBound - epsilon {
                    p.tracks[ti].clips[ci].start = max(0, p.tracks[ti].clips[ci].start - len)
                }
            }
        }
        return gaps
    }

    /// Alle Stellen ohne Ton auf irgendeiner Spur schließen (Magnet einschalten). Gibt die geschlossenen Bereiche zurück.
    @discardableResult
    static func closeAllGaps(_ p: inout Project) -> [ClosedRange<Double>] {
        guard p.duration > epsilon else { return [] }
        return closeGaps(&p, in: [0...p.duration])
    }

    /// Lücken zwischen den Clips einer Spur (und vor dem ersten), die andere Spuren noch füllen
    static func gaps(in track: Track) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = []
        var t = 0.0
        for c in track.clips.sorted(by: { $0.start < $1.start }) {
            if c.start - t > epsilon { out.append(t...c.start) }
            t = max(t, c.end)
        }
        return out
    }

    /// Nur auf einer Spur zusammenschieben: jeder Clip rückt an den vorigen bzw. an 0 (andere Spuren bleiben).
    static func closeGaps(_ p: inout Project, track id: UUID) {
        guard let ti = p.tracks.firstIndex(where: { $0.id == id }), !p.tracks[ti].locked else { return }
        var t = 0.0
        let order = p.tracks[ti].clips.indices.sorted { p.tracks[ti].clips[$0].start < p.tracks[ti].clips[$1].start }
        for ci in order {
            p.tracks[ti].clips[ci].start = t
            t += p.tracks[ti].clips[ci].length
        }
    }

    // MARK: Zeit herausschneiden

    /// Schneidet die Bereiche heraus: Clips werden gekürzt bzw. geteilt, alles dahinter rückt auf. Nur auf den Spuren
    /// `only` (nil = alle); gesperrte Spuren bleiben immer, wie sie sind.
    static func removeTime(_ p: inout Project, ranges: [ClosedRange<Double>], only: Set<UUID>? = nil) {
        for r in merge(ranges).sorted(by: { $0.lowerBound > $1.lowerBound }) {
            let len = r.upperBound - r.lowerBound
            guard len > epsilon else { continue }
            for ti in p.tracks.indices where !p.tracks[ti].locked && (only?.contains(p.tracks[ti].id) ?? true) {
                var out: [Clip] = []
                for c in p.tracks[ti].clips {
                    if c.end <= r.lowerBound + epsilon {
                        out.append(c)
                    } else if c.start >= r.upperBound - epsilon {
                        var moved = c
                        moved.start -= len
                        out.append(moved)
                    } else {
                        if r.lowerBound - c.start > epsilon {
                            var left = c
                            left.length = r.lowerBound - c.start
                            out.append(left)
                        }
                        if c.end - r.upperBound > epsilon {
                            var right = c
                            if r.lowerBound - c.start > epsilon { right.id = UUID() }
                            right.sourceIn = c.source(at: r.upperBound)
                            right.length = c.end - r.upperBound
                            right.start = r.lowerBound
                            out.append(right)
                        }
                    }
                }
                p.tracks[ti].clips = out.sorted { $0.start < $1.start }
            }
        }
        dropUnusedMedia(&p)
    }

    /// Medien, die kein Clip mehr braucht, aus dem Projekt nehmen (die Datei bleibt natürlich, wo sie ist)
    static func dropUnusedMedia(_ p: inout Project) {
        let used = Set(p.allClips.map(\.mediaID))
        p.media.removeAll { !used.contains($0.id) }
    }

    // MARK: Verschieben

    /// Wie weit sich die Clips `ids` gemeinsam um `delta` verschieben lassen, ohne über einen anderen Clip derselben
    /// Spur zu springen oder vor 0 zu rutschen.
    static func clampDelta(_ p: Project, clips ids: Set<UUID>, delta: Double) -> Double {
        var lo = -Double.infinity, hi = Double.infinity
        for track in p.tracks {
            let others = track.clips.filter { !ids.contains($0.id) }
            for c in track.clips where ids.contains(c.id) {
                let leftLimit = others.filter { $0.end <= c.start + epsilon }.map(\.end).max() ?? 0
                let rightLimit = others.filter { $0.start >= c.end - epsilon }.map(\.start).min() ?? .infinity
                lo = max(lo, leftLimit - c.start)
                hi = min(hi, rightLimit - c.end)
            }
        }
        guard lo <= hi else { return 0 }
        return min(max(delta, lo), hi)
    }

    /// Verschiebt die Clips gemeinsam (auf ihren Spuren). Ergebnis: tatsächlich verschobene Strecke.
    @discardableResult
    static func move(_ p: inout Project, clips wanted: Set<UUID>, by delta: Double) -> Double {
        let ids = p.editable(wanted)
        guard !ids.isEmpty else { return 0 }
        let d = clampDelta(p, clips: ids, delta: delta)
        guard abs(d) > 1e-9 else { return 0 }
        for ti in p.tracks.indices {
            for ci in p.tracks[ti].clips.indices where ids.contains(p.tracks[ti].clips[ci].id) {
                p.tracks[ti].clips[ci].start += d
            }
            p.tracks[ti].clips.sort { $0.start < $1.start }
        }
        return d
    }

    /// Ist auf der Spur zwischen `start` und `start + length` Platz (Clip `ignoring` zählt nicht)?
    static func isFree(_ track: Track, start: Double, length: Double, ignoring: UUID? = nil) -> Bool {
        guard start >= -epsilon else { return false }
        return !track.clips.contains { c in
            c.id != ignoring && c.start < start + length - epsilon && c.end > start + epsilon
        }
    }

    /// Einen Clip auf eine andere Spur an `start` legen – nur, wenn dort Platz ist.
    @discardableResult
    static func moveClip(_ p: inout Project, clip id: UUID, toTrack target: UUID, start: Double) -> Bool {
        guard let (ti, ci) = p.locate(clip: id), let tt = p.tracks.firstIndex(where: { $0.id == target }),
              !p.tracks[ti].locked, !p.tracks[tt].locked else { return false }
        var c = p.tracks[ti].clips[ci]
        let s = max(0, start)
        guard isFree(p.tracks[tt], start: s, length: c.length, ignoring: id) else { return false }
        p.tracks[ti].clips.remove(at: ci)
        c.start = s
        p.tracks[tt].clips.append(c)
        p.tracks[tt].clips.sort { $0.start < $1.start }
        return true
    }

    // MARK: Tempo

    /// Clips schneller/langsamer: Die Länge auf der Zeitleiste ändert sich (gleiches Stück der Datei), alles dahinter
    /// auf derselben Spur rückt mit. Wählt man dieselbe Stelle auf allen Spuren, bleiben sie so zusammen.
    /// Mit Magnet schließen sich danach Lücken wie gewohnt. Gesperrte Spuren bleiben.
    static func setSpeed(_ p: inout Project, clips wanted: Set<UUID>, speed: Double) {
        let ids = p.editable(wanted)
        let v = min(max(speed, Clip.speedRange.lowerBound), Clip.speedRange.upperBound)
        for ti in p.tracks.indices where !p.tracks[ti].locked {
            var shift = 0.0
            var clips = p.tracks[ti].clips.sorted { $0.start < $1.start }
            for ci in clips.indices {
                clips[ci].start += shift
                guard ids.contains(clips[ci].id) else { continue }
                let newLength = clips[ci].sourceLength / v
                shift += newLength - clips[ci].length
                clips[ci].length = newLength
                clips[ci].speed = v
            }
            p.tracks[ti].clips = clips
        }
        if p.magnet { closeAllGaps(&p) }
    }

    // MARK: Lautstärke

    static func setGain(_ p: inout Project, clips ids: Set<UUID>, gain: Float) {
        let g = min(max(gain, 0), AudioGain.maximum)
        for ti in p.tracks.indices where !p.tracks[ti].locked {
            for ci in p.tracks[ti].clips.indices where ids.contains(p.tracks[ti].clips[ci].id) {
                p.tracks[ti].clips[ci].gain = g
            }
        }
    }

    // MARK: Hinzufügen

    /// Erste freie Stelle ab `from` für eine Länge `length` auf der Spur
    static func firstFree(_ track: Track, from: Double, length: Double) -> Double {
        var s = max(0, from)
        for c in track.clips.sorted(by: { $0.start < $1.start }) where c.end > s + epsilon {
            if c.start >= s + length - epsilon { break }
            s = c.end
        }
        return s
    }

    /// Fügt Medien als Clips ein. Ohne Zielspur bekommt jede Datei eine eigene neue Spur ab `at`
    /// (z. B. zwei Sender, die gleichzeitig aufgenommen haben). Mit Zielspur kommen die Dateien nacheinander
    /// auf diese Spur, ab der ersten freien Stelle. Gibt die neuen Clips zurück.
    @discardableResult
    static func add(_ p: inout Project, media refs: [MediaRef], toTrack target: UUID?, at: Double) -> [UUID] {
        var created: [UUID] = []
        for ref in refs where p.media(ref.id) == nil { p.media.append(ref) }
        if let target, let ti = p.tracks.firstIndex(where: { $0.id == target }), !p.tracks[ti].locked {
            var t = at
            for ref in refs {
                let s = firstFree(p.tracks[ti], from: t, length: ref.duration)
                let clip = Clip(mediaID: ref.id, start: s, sourceIn: 0, length: ref.duration)
                p.tracks[ti].clips.append(clip)
                p.tracks[ti].clips.sort { $0.start < $1.start }
                created.append(clip.id)
                t = s + ref.duration
            }
        } else {
            for ref in refs {
                let clip = Clip(mediaID: ref.id, start: max(0, at), sourceIn: 0, length: ref.duration)
                let name = (ref.name as NSString).deletingPathExtension
                p.tracks.append(Track(name: name, kind: guessKind(name), clips: [clip]))
                created.append(clip.id)
            }
        }
        return created
    }

    /// Musik an typischen Namen erkennen (änderbar per Rechtsklick auf den Spurkopf)
    static func guessKind(_ name: String) -> TrackKind {
        let n = name.lowercased()
        let words = ["musik", "music", "jingle", "intro", "outro", "song", "bgm", "theme"]
        return words.contains { n.contains($0) } ? .music : .voice
    }

    static func removeTrack(_ p: inout Project, _ id: UUID) {
        p.tracks.removeAll { $0.id == id && !$0.locked }
        dropUnusedMedia(&p)
    }
}

// MARK: - Rückgängig / Wiederholen

/// Ganze Projektstände als Schritte: einfach, sicher, und das Projekt ist klein (nur Angaben).
struct History {
    static let limit = 300
    private(set) var undoStack: [Project] = []
    private(set) var redoStack: [Project] = []

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    mutating func record(_ before: Project) {
        undoStack.append(before)
        if undoStack.count > Self.limit { undoStack.removeFirst(undoStack.count - Self.limit) }
        redoStack.removeAll()
    }

    mutating func undo(current: Project) -> Project? {
        guard let prev = undoStack.popLast() else { return nil }
        redoStack.append(current)
        return prev
    }

    mutating func redo(current: Project) -> Project? {
        guard let next = redoStack.popLast() else { return nil }
        undoStack.append(current)
        return next
    }

    mutating func clear() {
        undoStack.removeAll()
        redoStack.removeAll()
    }
}
