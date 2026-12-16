import AVFoundation
import Combine

/// Ein offenes Projekt: Stand, Auswahl, Rückgängig, Abspielen, Speichern und Autosave.
@MainActor
final class ProjectModel: ObservableObject {
    static let fileExtension = "nimblecut"
    /// Ordner für Wiederherstellung unbenannter Projekte (im Prüfprogramm umgelenkt)
    static var supportFolder: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Nimble Cut", isDirectory: true)
    static var recoveryFolder: URL { supportFolder.appendingPathComponent("Wiederherstellen", isDirectory: true) }
    static var autosaveDelay: TimeInterval = 1.5

    @Published private(set) var project = Project()
    @Published var selectedTracks: Set<UUID> = []
    @Published var selectedClips: Set<UUID> = []
    @Published private(set) var fileURL: URL?
    /// Unbenanntes Projekt mit Inhalt, das noch nie gesichert wurde
    @Published private(set) var needsSaving = false
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    /// Kurzer Hinweis unten im Fenster (verschwindet von selbst)
    @Published var message: String?
    @Published private(set) var isImporting = false
    /// Musik-Absenkung unter Sprache (nil = keine); wird mit dem Projekt und neuen Wellenformen neu berechnet
    @Published private(set) var duckCurve: DuckCurve?
    /// Pausen, die „Stille kürzen“ gerade herausnehmen würde (Vorschau in der Zeitleiste)
    @Published var pausePreview: [ClosedRange<Double>] = []

    let library = MediaLibrary()
    let transport = Transport()
    private(set) var build: MixBuild?
    private var history = History()
    private var liveBefore: Project?
    private var autosaveTimer: Timer?
    private var messageTimer: Timer?
    /// Name der Wiederherstellungsdatei
    let recoveryID: UUID
    /// Zählt Neuaufbauten der Vorschau (Prüfprogramm)
    private(set) var rebuildCount = 0

    init(recoveryID: UUID = UUID()) {
        self.recoveryID = recoveryID
        library.onChange = { [weak self] in
            self?.objectWillChange.send()
            self?.refreshMix()
        }
        library.onSamples = { [weak self] in self?.objectWillChange.send() }
        // Mischung fürs Ziehen der Abspiellinie: frisch zusammengestellt (eigene Abgriffe), im Hintergrund gelesen
        transport.mixSource = { [weak self] a, b in
            guard let self, let build = try? self.makeBuild() else { return nil }
            return await Task.detached(priority: .userInitiated) { try? Exporter.renderRange(build, from: a, to: b) }.value
        }
    }

    var displayName: String { fileURL?.deletingPathExtension().lastPathComponent ?? "Unbenannt" }
    var projectFolder: URL? { fileURL?.deletingLastPathComponent() }
    var recoveryURL: URL { Self.recoveryFolder.appendingPathComponent("\(recoveryID.uuidString).\(Self.fileExtension)") }

    // MARK: Ändern (jede Änderung ein Schritt für ⌘Z)

    /// Ändert das Projekt als ein Rückgängig-Schritt. Ohne echte Änderung passiert nichts.
    @discardableResult
    func change(_ body: (inout Project) -> Void) -> Bool {
        var p = project
        body(&p)
        guard p != project else { return false }
        history.record(project)
        apply(p)
        return true
    }

    private func apply(_ p: Project) {
        project = p
        cleanSelection()
        updateUndoFlags()
        projectChanged()
        rebuildPlayback()
    }

    /// Ziehen (Lautstärke, Verschieben): Zwischenstände ohne eigenen Schritt, am Ende ein Schritt.
    func beginLive() { liveBefore = project }

    func live(_ body: (inout Project) -> Void, mixOnly: Bool) {
        var p = project
        body(&p)
        guard p != project else { return }
        project = p
        if mixOnly { refreshMix() }
    }

    func endLive() {
        guard let before = liveBefore else { return }
        liveBefore = nil
        guard before != project else { return }
        history.record(before)
        cleanSelection()
        updateUndoFlags()
        projectChanged()
        rebuildPlayback()
    }

    func cancelLive() {
        guard let before = liveBefore else { return }
        liveBefore = nil
        project = before
        rebuildPlayback()
    }

    func undo() {
        guard liveBefore == nil, let p = history.undo(current: project) else { return }
        apply(p)
    }

    func redo() {
        guard liveBefore == nil, let p = history.redo(current: project) else { return }
        apply(p)
    }

    /// Zahl der Rückgängig-Schritte (Prüfprogramm)
    var undoCount: Int { history.undoStack.count }

    private func updateUndoFlags() {
        if canUndo != history.canUndo { canUndo = history.canUndo }
        if canRedo != history.canRedo { canRedo = history.canRedo }
    }

    private func cleanSelection() {
        let clips = Set(project.allClips.map(\.id)), tracks = Set(project.tracks.map(\.id))
        if !selectedClips.isSubset(of: clips) { selectedClips.formIntersection(clips) }
        if !selectedTracks.isSubset(of: tracks) { selectedTracks.formIntersection(tracks) }
    }

    /// Ducking-Kurve neu berechnen und nur die Mischung tauschen (ohne Neuaufbau)
    func refreshMix() {
        let curve = Ducking.curve(project, peaks: library.peaks)
        if curve != duckCurve { duckCurve = curve }
        guard let build else { return }
        transport.setMix(Mixer.audioMix(project, composition: build.composition, trackMap: build.trackMap, duck: duckCurve))
    }

    /// Zusammenstellung für Export und Prüfprogramm (wie die Vorschau, mit Ducking)
    func makeBuild() throws -> MixBuild? {
        try Mixer.build(project, media: library.loaded, duck: Ducking.curve(project, peaks: library.peaks))
    }

    func rebuildPlayback() {
        rebuildCount += 1
        let curve = Ducking.curve(project, peaks: library.peaks)
        if curve != duckCurve { duckCurve = curve }
        do {
            build = try Mixer.build(project, media: library.loaded, duck: duckCurve)
        } catch {
            build = nil
            show((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
        transport.load(build)
    }

    func show(_ text: String) {
        message = text
        messageTimer?.invalidate()
        messageTimer = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.message = nil }
        }
    }

    // MARK: Auswahl

    func selectClip(_ id: UUID, extend: Bool) {
        guard let track = project.trackID(ofClip: id) else { return }
        if extend {
            if selectedClips.contains(id) {
                selectedClips.remove(id)
            } else {
                selectedClips.insert(id)
                selectedTracks.insert(track)
            }
        } else {
            selectedClips = [id]
            selectedTracks = [track]
        }
    }

    func selectTrack(_ id: UUID, extend: Bool) {
        if extend {
            if selectedTracks.contains(id) { selectedTracks.remove(id) } else { selectedTracks.insert(id) }
        } else {
            selectedTracks = [id]
            selectedClips = []
        }
    }

    func selectAll() {
        selectedTracks = Set(project.tracks.map(\.id))
        selectedClips = Set(project.allClips.map(\.id))
    }

    func clearSelection() {
        selectedTracks = []
        selectedClips = []
    }

    // MARK: Bearbeiten

    /// S: teilt alle gewählten Spuren an der Abspiellinie (ohne Auswahl: alle Spuren)
    func splitAtPlayhead() {
        let t = transport.time
        let tracks = selectedTracks.isEmpty ? Set(project.tracks.map(\.id)) : selectedTracks
        var created: [UUID] = []
        if !change({ created = Edit.split(&$0, at: t, tracks: tracks) }) {
            let lockedOnly = project.tracks.filter { tracks.contains($0.id) }.allSatisfy(\.locked)
            show(lockedOnly ? "Die gewählte Spur ist gesperrt – erst das Schloss am Spurkopf öffnen."
                            : "An der Abspiellinie liegt auf den gewählten Spuren kein Clip zum Teilen.")
        }
        _ = created
    }

    /// ⌫: gewählte Clips löschen; mit Magnet schließt sich die Stelle, wenn dort keine Spur mehr Ton hat
    func deleteSelection() {
        guard !selectedClips.isEmpty else {
            show("Erst einen Clip anklicken (⌘-Klick für mehrere), dann ⌫.")
            return
        }
        let ids = project.editable(selectedClips)
        guard !ids.isEmpty else {
            show("Diese Spur ist gesperrt – erst das Schloss am Spurkopf öffnen.")
            return
        }
        let removed = project.allClips.filter { ids.contains($0.id) }.map(\.range)
        var closed: [ClosedRange<Double>] = []
        change { closed = Edit.delete(&$0, clips: ids) }
        selectedClips = []
        // Abspiellinie wandert mit, wenn Stellen vor ihr herausfallen
        movePlayhead(for: closed)
        if project.magnet, closed.isEmpty, !removed.isEmpty, removed.contains(where: { $0.lowerBound < project.duration }) {
            show("Lücke bleibt: Eine andere Spur hat dort noch Ton. Zum Schließen die Stelle auf allen Spuren schneiden.")
        }
    }

    /// Magnet aus: nur eine Einstellung. Magnet an: vorhandene Lücken schließen sich (ein ⌘Z-Schritt), aber nur dort,
    /// wo keine Spur mehr Ton hat – sonst liefen die Spuren auseinander.
    func toggleMagnet() {
        guard !project.magnet else {
            project.magnet = false
            projectChanged()
            show("Magnet aus: Gelöschte Stellen bleiben als Lücke, Clips lassen sich frei verschieben.")
            return
        }
        var closed: [ClosedRange<Double>] = []
        let changed = change {
            $0.magnet = true
            closed = Edit.closeAllGaps(&$0)
        }
        if !changed {
            project.magnet = true
            projectChanged()
        }
        movePlayhead(for: closed)
        let saved = closed.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
        let blocked = project.tracks.contains { !$0.locked && !Edit.gaps(in: $0).isEmpty }
        var text = closed.isEmpty ? "Magnet an." : "Magnet an: \(closed.count == 1 ? "1 Lücke" : "\(closed.count) Lücken") geschlossen (\(TimeText.short(saved)))."
        if blocked {
            text += " Wo eine andere Spur weiterläuft, bleibt die Lücke – Rechtsklick auf den Spurkopf → „Lücken dieser Spur schließen“."
        }
        show(text)
    }

    /// Abspiellinie rückt mit, wenn vor ihr Zeit herausfällt
    private func movePlayhead(for removed: [ClosedRange<Double>]) {
        var t = transport.time
        for gap in removed.sorted(by: { $0.lowerBound > $1.lowerBound }) where t > gap.lowerBound {
            t -= min(t, gap.upperBound) - gap.lowerBound
        }
        if t != transport.time { transport.seek(to: t) }
    }

    /// Nur diese Spur zusammenschieben (andere bleiben stehen)
    func closeGaps(track id: UUID) {
        if !change({ Edit.closeGaps(&$0, track: id) }) { show("Diese Spur hat keine Lücken.") }
    }

    // MARK: Musik leiser bei Sprache

    func toggleDucking() {
        change { $0.ducking.toggle() }
        if project.ducking {
            let hasMusic = project.tracks.contains { $0.kind == .music }
            show(hasMusic ? "Musik wird leiser, sobald jemand spricht (\(Int(project.duckingDB)) dB)."
                          : "Musik leiser bei Sprache ist an – es gibt aber noch keine Musikspur (Rechtsklick auf den Spurkopf → Musik).")
        } else {
            show("Musik bleibt immer gleich laut.")
        }
    }

    func setDuckingDB(_ db: Double) {
        change {
            $0.duckingDB = min(max(db, -30), -3)
            $0.ducking = true
        }
    }

    // MARK: Stille kürzen

    func findPauses(longerThan: Double, keep: Double) -> [ClosedRange<Double>] {
        Pauses.find(project, peaks: library.peaks, longerThan: longerThan, keep: keep)
    }

    /// Spuren, auf denen „Stille kürzen“ schneidet: alle Stimmen gemeinsam (bleiben synchron), Musik läuft weiter.
    /// Gesperrte Spuren bleiben unverändert.
    var pauseTracks: Set<UUID> { Set(project.tracks.filter { $0.kind == .voice && !$0.locked }.map(\.id)) }

    /// Schneidet die Pausen aus den Stimmen-Spuren heraus (ein ⌘Z-Schritt)
    @discardableResult
    func removePauses(longerThan: Double, keep: Double) -> Int {
        let ranges = findPauses(longerThan: longerThan, keep: keep)
        pausePreview = []
        guard !ranges.isEmpty else {
            show("Keine Pausen über \(TimeText.short(longerThan)) gefunden.")
            return 0
        }
        guard !pauseTracks.isEmpty else {
            show("Alle Stimmen-Spuren sind gesperrt – erst ein Schloss öffnen.")
            return 0
        }
        let only = pauseTracks
        change { Edit.removeTime(&$0, ranges: ranges, only: only) }
        movePlayhead(for: ranges)
        let saved = ranges.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
        show("\(ranges.count == 1 ? "1 Pause" : "\(ranges.count) Pausen") gekürzt – \(TimeText.short(saved)) kürzer. ⌘Z nimmt es zurück.")
        return ranges.count
    }

    /// Gewählte Clips schneller/langsamer (ein ⌘Z-Schritt); kommt so auch in den Export
    func setSpeed(_ speed: Double, clips: Set<UUID>) {
        let ids = project.editable(clips)
        guard !ids.isEmpty else {
            show(clips.isEmpty ? "Erst einen Abschnitt wählen: mit S zerschneiden, dann den Clip anklicken."
                               : "Diese Spur ist gesperrt – erst das Schloss am Spurkopf öffnen.")
            return
        }
        let before = project.duration
        change { Edit.setSpeed(&$0, clips: ids, speed: speed) }
        let diff = project.duration - before
        let pct = Int((min(max(speed, Clip.speedRange.lowerBound), Clip.speedRange.upperBound) * 100).rounded())
        show(pct == 100 ? "Tempo normal." : "Tempo \(pct) %" + (abs(diff) > 0.05 ? " – Projekt \(diff < 0 ? "kürzer" : "länger") um \(TimeText.short(abs(diff)))." : "."))
    }

    func setGain(_ gain: Float, clips: Set<UUID>) {
        change { Edit.setGain(&$0, clips: clips, gain: gain) }
    }

    func renameTrack(_ id: UUID, to name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        change { p in if let i = p.tracks.firstIndex(where: { $0.id == id }) { p.tracks[i].name = n } }
    }

    func setKind(_ kind: TrackKind, track id: UUID) {
        change { p in if let i = p.tracks.firstIndex(where: { $0.id == id }), !p.tracks[i].locked { p.tracks[i].kind = kind } }
    }

    func removeTrack(_ id: UUID) {
        if project.track(id)?.locked == true { show("Gesperrte Spur – erst das Schloss öffnen."); return }
        change { Edit.removeTrack(&$0, id) }
    }

    /// Schloss am Spurkopf (⌘Z-fähig)
    func toggleLock(track id: UUID) {
        guard let i = project.tracks.firstIndex(where: { $0.id == id }) else { return }
        let lock = !project.tracks[i].locked
        change { $0.tracks[i].locked = lock }
        if lock { selectedClips.subtract(project.tracks[i].clips.map(\.id)) }
        show(lock ? "„\(project.tracks[i].name)“ gesperrt: nichts lässt sich mehr schneiden, verschieben oder löschen."
                  : "„\(project.tracks[i].name)“ wieder offen.")
    }

    /// Auge am Spurkopf: Spur aus- bzw. einblenden (⌘Z-fähig)
    func toggleHidden(track id: UUID) {
        guard let i = project.tracks.firstIndex(where: { $0.id == id }) else { return }
        let hide = !project.tracks[i].hidden
        change { $0.tracks[i].hidden = hide }
        show(hide ? "„\(project.tracks[i].name)“ ausgeblendet: nicht zu hören, auch nicht im Export."
                  : "„\(project.tracks[i].name)“ wieder zu hören.")
    }

    // MARK: Import

    /// Dateien öffnen und einfügen (ein Rückgängig-Schritt). Ohne Zielspur je Datei eine neue Spur.
    func importFiles(_ urls: [URL], toTrack target: UUID? = nil, at time: Double = 0) async {
        let accepted = urls.filter(MediaProbe.accepts)
        let rejected = urls.filter { !MediaProbe.accepts($0) }
        isImporting = true
        defer { isImporting = false }
        var refs: [MediaRef] = []
        var problems: [String] = rejected.map { "„\($0.lastPathComponent)“: Dateiart wird nicht unterstützt." }
        for url in accepted {
            do {
                let media = try await MediaProbe.load(url)
                let path = url.standardizedFileURL.path
                let existing = project.media.first { $0.path == path }
                let ref = existing ?? MediaRef(path: path, name: url.lastPathComponent,
                                               duration: media.duration, channels: media.channels)
                library.register(ref.id, media)
                refs.append(ref)
            } catch {
                problems.append((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
        if let target, project.track(target)?.locked == true {
            problems.append("Die Spur ist gesperrt – die Aufnahme kommt auf eine neue Spur.")
        }
        if !refs.isEmpty {
            let wasEmpty = project.isEmpty
            var created: [UUID] = []
            change { created = Edit.add(&$0, media: refs, toTrack: target, at: time) }
            selectedClips = Set(created)
            selectedTracks = Set(created.compactMap { project.trackID(ofClip: $0) })
            if wasEmpty { NotificationCenter.default.post(name: .cutZoomToFit, object: self) }
        }
        if !problems.isEmpty { show(problems.joined(separator: " ")) }
    }

    // MARK: Speichern und Öffnen

    func encoded(relativeTo folder: URL?) throws -> Data {
        var p = project
        for i in p.media.indices {
            p.media[i].relativePath = folder.flatMap { Self.relativePath(from: $0, to: URL(fileURLWithPath: p.media[i].path)) }
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(p)
    }

    /// Sichern unter `url` (wird ab dann die Projektdatei, Autosave schreibt dorthin)
    func save(to url: URL) throws {
        let data = try encoded(relativeTo: url.deletingLastPathComponent())
        do { try data.write(to: url, options: .atomic) } catch { throw CutError.wrap(error, "Sichern") }
        fileURL = url
        needsSaving = false
        autosaveTimer?.invalidate()
        removeRecovery()
    }

    /// Öffnet eine Projektdatei (auch Wiederherstellungs-Dateien: dann bleibt das Projekt unbenannt)
    static func open(_ url: URL, asRecovery: Bool = false) async throws -> ProjectModel {
        let data: Data
        do { data = try Data(contentsOf: url) } catch { throw CutError.wrap(error, "Öffnen") }
        let p: Project
        do { p = try JSONDecoder().decode(Project.self, from: data) } catch {
            throw CutError(message: "„\(url.lastPathComponent)“ ist keine lesbare Nimble-Cut-Datei.")
        }
        let id = asRecovery ? (UUID(uuidString: url.deletingPathExtension().lastPathComponent) ?? UUID()) : UUID()
        let model = ProjectModel(recoveryID: id)
        model.project = p
        if asRecovery {
            model.needsSaving = !p.isEmpty
        } else {
            model.fileURL = url
        }
        await model.loadMedia()
        return model
    }

    /// Originale öffnen; gefundene neue Orte (relativ verschobener Ordner) übernehmen
    func loadMedia() async {
        let lost = await library.load(project.media, projectFolder: projectFolder)
        for i in project.media.indices {
            if let u = library.loaded[project.media[i].id]?.url, u.path != project.media[i].path {
                project.media[i].path = u.path
            }
        }
        if !lost.isEmpty {
            show("Nicht gefunden: " + lost.map(\.name).joined(separator: ", ") + " – diese Clips bleiben still.")
        }
        rebuildPlayback()
        objectWillChange.send()
    }

    /// Nach jeder Änderung: in ein paar Sekunden automatisch sichern
    private func projectChanged() {
        if fileURL == nil { needsSaving = !project.isEmpty }
        autosaveTimer?.invalidate()
        autosaveTimer = Timer.scheduledTimer(withTimeInterval: Self.autosaveDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.autosaveNow() }
        }
    }

    /// Gesicherte Projekte direkt in ihre Datei, unbenannte in den Wiederherstellungs-Ordner
    func autosaveNow() {
        autosaveTimer?.invalidate()
        autosaveTimer = nil
        do {
            if let fileURL {
                try encoded(relativeTo: fileURL.deletingLastPathComponent()).write(to: fileURL, options: .atomic)
            } else if !project.isEmpty {
                try FileManager.default.createDirectory(at: Self.recoveryFolder, withIntermediateDirectories: true)
                try encoded(relativeTo: nil).write(to: recoveryURL, options: .atomic)
            } else {
                removeRecovery()
            }
        } catch {
            show("Automatisch sichern ging nicht: \(error.localizedDescription)")
        }
    }

    var hasPendingAutosave: Bool { autosaveTimer != nil }

    func removeRecovery() { try? FileManager.default.removeItem(at: recoveryURL) }

    /// Fenster wird geschlossen: offene Änderungen sichern bzw. Wiederherstellung verwerfen
    func close(discardUnsaved: Bool) {
        transport.pause()
        if fileURL != nil { if hasPendingAutosave { autosaveNow() } }
        if discardUnsaved || fileURL != nil { removeRecovery() }
        autosaveTimer?.invalidate()
    }

    /// Relativer Pfad von einem Ordner zu einer Datei („../Aufnahmen/a.wav“)
    nonisolated static func relativePath(from folder: URL, to file: URL) -> String? {
        let a = folder.standardizedFileURL.pathComponents, b = file.standardizedFileURL.pathComponents
        var i = 0
        while i < a.count, i < b.count, a[i] == b[i] { i += 1 }
        guard i > 0 else { return nil }
        let ups = Array(repeating: "..", count: a.count - i)
        return (ups + b[i...]).joined(separator: "/")
    }
}

extension Notification.Name {
    static let cutZoomToFit = Notification.Name("NimbleCutZoomToFit")
}
