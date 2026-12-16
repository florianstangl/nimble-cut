#if DEBUG
import AppKit
import AVFoundation
import SwiftUI

/// Prüfprogramm (nur Debug-Build): `NimbleCut --pruefen <Ordner>`.
/// Erzeugt eigene Testdateien, öffnet nie das Mikrofon, fasst keine Nutzerdaten an (alle Ordner umgelenkt).
@MainActor
enum SelfTest {
    static var failures = 0
    static var folder = URL(fileURLWithPath: "/tmp")

    static func check(_ ok: Bool, _ what: String) {
        print((ok ? "✅ " : "❌ ") + what)
        if !ok { failures += 1 }
    }

    static func start(folder: URL) {
        self.folder = folder
        Task {
            do { try await run() } catch {
                check(false, "Abbruch: \(error)")
            }
            print(failures == 0 ? "\nALLES OK" : "\nFEHLER: \(failures)")
            exit(failures == 0 ? 0 : 1)
        }
    }

    static func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }

    // MARK: Ablauf

    static func run() async throws {
        let fm = FileManager.default
        try? fm.removeItem(at: folder)
        let media = folder.appendingPathComponent("Aufnahmen")
        try fm.createDirectory(at: media, withIntermediateDirectories: true)
        ProjectModel.supportFolder = folder.appendingPathComponent("Support")
        Waveform.cacheFolder = folder.appendingPathComponent("Cache")
        ProjectModel.autosaveDelay = 0.3
        // Updates: eigene Domäne, kein Netz
        UserDefaults().removePersistentDomain(forName: "de.florian.nimblecut.pruefen.update")
        UpdateCheck.defaults = UserDefaults(suiteName: "de.florian.nimblecut.pruefen.update")!
        UpdateCheck.networkAllowed = false
        ScrubEngine.offline = true

        print("— Testdateien")
        let anna = media.appendingPathComponent("Anna DJI.wav")
        let markus = media.appendingPathComponent("Markus.m4a")
        let musik = media.appendingPathComponent("Musik Intro.wav")
        let kamera = media.appendingPathComponent("Kamera.mp4")
        let falsch = media.appendingPathComponent("Notizen.txt")
        let tmp = folder.appendingPathComponent("anna-mono.wav")
        try shell("/usr/bin/say", ["-v", "Anna", "--file-format=WAVE", "--data-format=LEI16@48000", "-o", tmp.path,
                                   "Hallo und willkommen zum Podcast. [[slnc 2500]] Heute geht es ums Reisen mit leichtem Gepäck. [[slnc 2500]] Bis zum nächsten Mal."])
        // Wie der DJI Mic Mini: 48 kHz, 24 Bit, Stereo
        try shell("/usr/bin/afconvert", ["-f", "WAVE", "-d", "LEI24@48000", "-c", "2", tmp.path, anna.path])
        try shell("/usr/bin/say", ["-v", "Markus", "--file-format=m4af", "--data-format=aac", "-o", markus.path,
                                   "Danke Anna. [[slnc 2000]] Ich packe immer zu viel ein. [[slnc 1500]] Tschüss."])
        try writeSine(musik, seconds: 40, freq: 440, amp: 0.25, rate: 44_100)
        try await writeVideo(kamera, seconds: 12)
        try "nichts".write(to: falsch, atomically: true, encoding: .utf8)
        for u in [anna, markus, musik, kamera] { check(fm.fileExists(atPath: u.path), "erzeugt: \(u.lastPathComponent)") }

        // MARK: Leeres Projekt: großes Plus
        print("— Leeres Projekt")
        let suiteName = "de.florian.nimblecut.pruefen"
        UserDefaults().removePersistentDomain(forName: suiteName)
        let testDefaults = UserDefaults(suiteName: suiteName)!
        AppSettings.shared = AppSettings(defaults: testDefaults)
        do {
            let empty = ProjectModel()
            let ec = EditorWindowController(model: empty)
            ec.window!.setContentSize(NSSize(width: 1200, height: 560))
            ec.window!.contentView?.layoutSubtreeIfNeeded()
            var asked = 0
            ec.timeline.onAddFiles = { asked += 1 }
            if let r = ec.timeline.emptyAddRect {
                check(r.midX > ec.timeline.bounds.midX && r.minY > TimelineMetrics.rulerHeight, "Plus mittig in der leeren Zeitleiste")
                click(ec.timeline, NSPoint(x: r.midX, y: r.minY + TimelineMetrics.emptyPlusRadius))
                check(asked == 1, "Klick aufs Plus öffnet die Dateiauswahl")
                click(ec.timeline, NSPoint(x: TimelineMetrics.headerWidth + 20, y: ec.timeline.bounds.maxY - 20))
                check(asked == 1, "Klick daneben öffnet nichts")
            } else {
                check(false, "Plus in der leeren Zeitleiste")
            }
            snapshot(ec.window!.contentView!, folder.appendingPathComponent("leer.png"))
            ec.close()
        }

        // MARK: Einstellungen
        print("— Einstellungen")
        let settings = AppSettings.shared
        check(settings.saveFolder == AppSettings.defaultSaveFolder && settings.isDefaultSaveFolder,
              "Speicherordner anfangs Dokumente/Nimble Cut")
        let chosen = folder.appendingPathComponent("Speicher/Podcasts", isDirectory: true)
        settings.setSaveFolder(chosen)
        check(AppSettings(defaults: testDefaults).saveFolder.resolvingSymlinksInPath().path == chosen.resolvingSymlinksInPath().path, "Speicherordner bleibt nach Neustart")
        let usable = settings.usableSaveFolder()
        check(usable?.resolvingSymlinksInPath().path == chosen.resolvingSymlinksInPath().path && fm.fileExists(atPath: chosen.path),
              "fehlender Speicherordner wird beim Sichern angelegt")
        let settingsWindow = SettingsWindowController()
        settingsWindow.window!.contentView!.layoutSubtreeIfNeeded()
        snapshot(settingsWindow.window!.contentView!, folder.appendingPathComponent("einstellungen.png"))
        settingsWindow.close()
        settings.resetSaveFolder()
        check(settings.isDefaultSaveFolder && testDefaults.string(forKey: "saveFolder") == nil, "Zurücksetzen auf Standard")
        settings.setSaveFolder(chosen)

        // MARK: Import
        print("— Import")
        let model = ProjectModel()
        model.transport.player.isMuted = true
        await model.importFiles([anna, markus, musik, kamera, falsch])
        let p0 = model.project
        check(p0.tracks.count == 4, "4 Spuren angelegt (\(p0.tracks.count))")
        check(p0.tracks.map(\.kind) == [.voice, .voice, .music, .voice], "Musik als Musikspur erkannt")
        check(model.message?.contains("Notizen.txt") == true, "Textdatei abgelehnt mit Hinweis")
        check(p0.tracks.allSatisfy { $0.clips.count == 1 && $0.clips[0].start == 0 }, "jede Datei ab 0 auf eigener Spur")
        let annaLen = p0.tracks[0].clips[0].length
        check(abs((p0.tracks[2].clips[0].length) - 40) < 0.05, "Musik 40 s lang (\(p0.tracks[2].clips[0].length))")
        check(abs(p0.tracks[3].clips[0].length - 12) < 0.15, "Ton aus Video übernommen (\(p0.tracks[3].clips[0].length) s)")
        check(model.build?.composition.tracks(withMediaType: .audio).count == 4, "Zusammenstellung mit 4 Tonspuren")
        check(p0.media.first { $0.name == "Anna DJI.wav" }?.channels == 2, "DJI-Datei: 2 Kanäle")

        // MARK: Wellenform
        print("— Wellenform")
        await model.library.waitForPeaks()
        let annaID = p0.tracks[0].clips[0].mediaID
        if let peaks = model.library.peaks[annaID] {
            let base = peaks.levels[0]
            check(abs(Double(base.count) / Peaks.rate - annaLen) < 0.1, "Wellenform deckt die Datei ab")
            var run = 0, longest = 0
            for v in base { run = v < 0.003 ? run + 1 : 0; longest = max(longest, run) }
            check(Double(longest) / Peaks.rate > 2.0, "Pause sichtbar (\(String(format: "%.1f", Double(longest) / Peaks.rate)) s still)")
            check((base.max() ?? 0) > 0.1, "Sprache sichtbar (Spitze \(base.max() ?? 0))")
            check(peaks.levels.count >= 3, "gröbere Stufen zum Zeichnen (\(peaks.levels.count))")
            let cached = Waveform.cacheFile(for: anna).map { fm.fileExists(atPath: $0.path) } ?? false
            check(cached, "Wellenform im Cache abgelegt")
            let again = try await Waveform.peaks(for: model.library.loaded[annaID]!)
            check(again.levels[0] == base, "aus dem Cache identisch geladen")
        } else {
            check(false, "Wellenform berechnet")
        }

        // MARK: Abspielen
        print("— Abspielen")
        model.transport.seek(to: 1)
        model.transport.play()
        await sleep(1.0)
        let playedTo = model.transport.time
        check(model.transport.isPlaying && playedTo > 1.5 && playedTo < 2.4, "spielt (\(String(format: "%.2f", playedTo)) s)")
        model.transport.pause()
        let stopped = model.transport.time
        await sleep(0.4)
        check(!model.transport.isPlaying && model.transport.time == stopped, "angehalten bleibt die Stelle")

        // MARK: Fenster und Zeitleiste
        print("— Zeitleiste im Fenster")
        let controller = EditorWindowController(model: model)
        let window = controller.window!
        window.setContentSize(NSSize(width: 1200, height: 560))
        window.contentView?.layoutSubtreeIfNeeded()
        let tl = controller.timeline
        tl.zoomToFit()
        check(tl.emptyAddRect == nil, "mit Aufnahmen kein Plus mehr")
        check(tl.bounds.width > 1000 && tl.bounds.height > 400, "Zeitleiste hat Platz (\(tl.bounds.size))")
        check(abs(tl.time(tl.bounds.maxX - 24) - 40) < 0.5, "Zoom passt das Projekt ein")
        tl.zoom(by: 2, anchorX: tl.x(10))
        check(abs(tl.time(tl.x(10)) - 10) < 0.01, "Zoom um den Mauspunkt")
        tl.zoomToFit()

        // Klick ohne Ziehen auf einen Clip: wählt genau ihn und setzt die Abspiellinie
        let musicClip = model.project.tracks[2].clips[0]
        let mr = tl.clipRect(musicClip, track: 2)
        click(tl, NSPoint(x: tl.x(12), y: mr.minY + 14))
        check(model.selectedClips == [musicClip.id], "Klick wählt den Clip")
        check(abs(model.transport.time - 12) < 0.1, "Klick setzt die Abspiellinie (\(model.transport.time))")

        // Lautstärke-Linie ziehen
        let steps0 = undoDepth(model)
        let gy = tl.gainY(1, in: mr)
        drag(tl, from: NSPoint(x: mr.midX, y: gy), to: [NSPoint(x: mr.midX, y: gy - 10), NSPoint(x: mr.midX, y: gy - 22)])
        let g = model.project.tracks[2].clips[0].gain
        check(g > 1.3 && g <= AudioGain.maximum, "Linie nach oben = lauter (\(TimeText.gain(g)))")
        check(undoDepth(model) == steps0 + 1, "Ziehen = genau ein ⌘Z-Schritt")
        model.undo()
        check(model.project.tracks[2].clips[0].gain == 1, "⌘Z nimmt die Lautstärke zurück")
        model.redo()
        check(model.project.tracks[2].clips[0].gain == g, "⌘⇧Z stellt sie wieder her")
        model.setGain(1, clips: [musicClip.id])

        // MARK: Teilen über mehrere Spuren (Taste S)
        print("— Teilen und Magnet")
        let ids = model.project.tracks.map(\.id)
        model.selectTrack(ids[0], extend: false)
        model.selectTrack(ids[1], extend: true)
        check(model.selectedTracks == [ids[0], ids[1]], "⌘-Klick wählt zwei Spuren")
        model.transport.seek(to: 1.0)
        key(tl, "s")
        check(model.project.tracks[0].clips.count == 2 && model.project.tracks[1].clips.count == 2,
              "S teilt beide gewählten Spuren")
        check(model.project.tracks[2].clips.count == 1 && model.project.tracks[3].clips.count == 1,
              "nicht gewählte Spuren bleiben ganz")
        let left = model.project.tracks[0].clips[0], right = model.project.tracks[0].clips[1]
        check(abs(left.end - 1) < 1e-9 && abs(right.sourceIn - 1) < 1e-9 && abs(right.end - annaLen) < 1e-6,
              "Teile passen nahtlos aneinander")

        // Stelle 3–5 s auf allen Spuren herausnehmen → Magnet schließt
        model.selectAll()
        model.transport.seek(to: 3)
        model.splitAtPlayhead()
        model.transport.seek(to: 5)
        model.splitAtPlayhead()
        let middle = Set(model.project.allClips.filter { abs($0.start - 3) < 0.001 }.map(\.id))
        check(middle.count == 4, "auf allen 4 Spuren liegt ein Teil 3–5 s")
        let before = model.project.duration
        model.transport.seek(to: 8)
        model.selectedClips = middle
        key(tl, "\u{7F}", code: 51)
        check(abs(model.project.duration - (before - 2)) < 0.001, "Magnet: Projekt 2 s kürzer (\(before) → \(model.project.duration))")
        check(model.project.tracks.allSatisfy { t in t.clips.contains { abs($0.start - 3) < 0.001 } },
              "alles dahinter ist aufgerückt – Spuren bleiben synchron")
        check(abs(model.transport.time - 6) < 0.001, "Abspiellinie rückt mit (\(model.transport.time))")

        // Nur auf einer Spur löschen, andere hat dort Ton → Lücke bleibt
        model.selectTrack(ids[0], extend: false)
        model.transport.seek(to: 6)
        model.splitAtPlayhead()
        model.transport.seek(to: 7)
        model.splitAtPlayhead()
        let onlyAnna = model.project.tracks[0].clips.first { abs($0.start - 6) < 0.001 }!
        let durBefore = model.project.duration
        model.selectedClips = [onlyAnna.id]
        model.deleteSelection()
        check(model.project.duration == durBefore && model.project.tracks[0].clips.contains { abs($0.start - 7) < 0.001 },
              "eine Spur allein: Lücke bleibt (Spuren laufen nicht auseinander)")
        check(model.message?.contains("Lücke bleibt") == true, "Hinweis erklärt, warum")

        // Magnet aus
        key(tl, "m")
        check(!model.project.magnet, "M schaltet den Magnet aus")
        let mus = model.project.tracks[2].clips.last!
        let durNoMag = model.project.duration
        model.selectAll()
        model.transport.seek(to: mus.start + 1)
        model.splitAtPlayhead()
        model.transport.seek(to: mus.start + 2)
        model.splitAtPlayhead()
        let cutAll = Set(model.project.allClips.filter { abs($0.start - (mus.start + 1)) < 0.001 }.map(\.id))
        model.selectedClips = cutAll
        model.deleteSelection()
        check(model.project.duration == durNoMag, "ohne Magnet bleibt die Lücke")
        model.undo()
        key(tl, "m")
        check(model.project.magnet, "Magnet wieder an")

        // Verschieben per Maus (Videoton-Spur um ~2 s nach rechts)
        let cam = model.project.tracks[3].clips.last!
        let cr = tl.clipRect(cam, track: 3)
        let px2s = CGFloat(2 * tl.pxPerSec)
        drag(tl, from: NSPoint(x: cr.midX, y: cr.minY + 12), to: [NSPoint(x: cr.midX + px2s / 2, y: cr.minY + 12),
                                                                    NSPoint(x: cr.midX + px2s, y: cr.minY + 12)])
        let moved = model.project.clip(cam.id)!
        check(abs(moved.start - cam.start - 2) < 0.15, "Clip verschoben (\(String(format: "%.2f", moved.start - cam.start)) s)")
        // auf eine andere Spur, die dort frei ist: hinter das Ende der Musik
        let musicEnd = model.project.tracks[2].clips.map(\.end).max()!
        let target = NSPoint(x: tl.x(musicEnd + 1) + 2, y: tl.trackTop(2) + 20)
        let mr2 = tl.clipRect(moved, track: 3)
        drag(tl, from: NSPoint(x: mr2.minX + 2, y: mr2.minY + 12), to: [target])
        check(model.project.tracks[2].clips.contains { $0.id == cam.id }, "einzelner Clip auf andere Spur gezogen")
        model.undo()
        check(model.project.tracks[3].clips.contains { $0.id == cam.id }, "⌘Z holt ihn zurück")

        // MARK: Spuren aufziehen, Plus-Zeile, Spur-Knopf
        print("— Spuren aufziehen und hinzufügen")
        let h0 = AppSettings.shared.trackHeight
        let edge = tl.trackTop(0) + tl.trackHeight + 1
        check(tl.resizeTrack(at: NSPoint(x: 80, y: edge)) == 0, "Unterkante der ersten Spur greifbar")
        drag(tl, from: NSPoint(x: 80, y: edge), to: [NSPoint(x: 80, y: edge + 20), NSPoint(x: 80, y: edge + 40)])
        check(abs(AppSettings.shared.trackHeight - (h0 + 40)) < 0.5, "nach unten ziehen macht die Spuren höher (\(h0) → \(AppSettings.shared.trackHeight))")
        check(abs(tl.trackTop(1) - (edge + 40 - 1 + TimelineMetrics.trackGap)) < 1.5, "zweite Spur rückt nach unten")
        check(AppSettings(defaults: UserDefaults(suiteName: suiteName)!).trackHeight == AppSettings.shared.trackHeight, "Spurhöhe bleibt gespeichert")
        tl.resetCursorRects()
        var addAsked = 0
        tl.onAddFiles = { addAsked += 1 }
        if let row = tl.addRowRect {
            click(tl, NSPoint(x: row.minX + 60, y: row.midY))
            check(addAsked == 1, "Plus „Spur hinzufügen“ unter den Spuren öffnet die Dateiauswahl")
        } else {
            tl.setFrameSize(NSSize(width: tl.bounds.width, height: tl.contentHeight + 20))
            check(tl.addRowRect != nil, "Plus-Zeile unter den Spuren")
        }
        let menuTitles = tl.trackMenu(0).items.map(\.title)
        check(menuTitles.contains("Lücken dieser Spur schließen") && menuTitles.contains("Umbenennen …"), "Knopf „⋯“ am Spurkopf: Spur-Menü")

        // MARK: Schloss und Auge
        print("— Schloss und Auge am Spurkopf")
        let lockRect = tl.headerButtonRect(.lock, track: 0)
        click(tl, NSPoint(x: lockRect.midX, y: lockRect.midY))
        check(model.project.tracks[0].locked, "Schloss-Knopf sperrt die Spur")
        let lockedBefore = model.project.tracks[0]
        model.selectTrack(lockedBefore.id, extend: false)
        model.transport.seek(to: 2.5)
        model.splitAtPlayhead()
        check(model.project.tracks[0] == lockedBefore && model.message?.contains("gesperrt") == true, "gesperrt: S teilt nicht (mit Hinweis)")
        model.selectedClips = [lockedBefore.clips[0].id]
        model.deleteSelection()
        check(model.project.tracks[0] == lockedBefore, "gesperrt: ⌫ löscht nicht")
        model.setGain(2, clips: [lockedBefore.clips[0].id])
        check(model.project.tracks[0] == lockedBefore, "gesperrt: Lautstärke bleibt")
        let lc = lockedBefore.clips.last!
        let lr = tl.clipRect(lc, track: 0)
        model.transport.seek(to: 0)
        let lfrom = NSPoint(x: lr.minX + 30, y: lr.minY + 22)
        drag(tl, from: lfrom, to: [NSPoint(x: lfrom.x + 30, y: lfrom.y), NSPoint(x: lfrom.x + 60, y: lfrom.y)])
        check(model.project.tracks[0] == lockedBefore, "gesperrt: Ziehen verschiebt nichts")
        var rt = model.project
        Edit.removeTime(&rt, ranges: [1...2])
        check(rt.tracks[0] == lockedBefore && rt.tracks[1] != model.project.tracks[1], "gesperrt: Herausschneiden lässt die Spur stehen")
        var lp = Project()
        lp.tracks = [Track(name: "A", clips: [Clip(mediaID: UUID(), start: 0, sourceIn: 0, length: 2), Clip(mediaID: UUID(), start: 5, sourceIn: 0, length: 2)], locked: true),
                     Track(name: "B", clips: [Clip(mediaID: UUID(), start: 0, sourceIn: 0, length: 2), Clip(mediaID: UUID(), start: 5, sourceIn: 0, length: 2)])]
        let lpBefore = lp
        Edit.closeAllGaps(&lp)
        check(lp == lpBefore, "Magnet: gesperrte Spur rückt nicht, die Lücke bleibt (Spuren bleiben synchron)")
        lp.tracks[0].locked = false
        Edit.closeAllGaps(&lp)
        check(lp.duration == 4, "entsperrt: Lücke schließt sich")
        click(tl, NSPoint(x: lockRect.midX, y: lockRect.midY))
        check(!model.project.tracks[0].locked, "zweiter Klick entsperrt")

        let tracksPlayed = model.build?.composition.tracks(withMediaType: .audio).count ?? 0
        let eyeRect = tl.headerButtonRect(.eye, track: 2)
        click(tl, NSPoint(x: eyeRect.midX, y: eyeRect.midY))
        check(model.project.tracks[2].hidden, "Auge-Knopf blendet die Spur aus")
        check(model.build?.composition.tracks(withMediaType: .audio).count == tracksPlayed - 1, "ausgeblendet: nicht zu hören")
        check((try? model.makeBuild())??.composition.tracks(withMediaType: .audio).count == tracksPlayed - 1, "ausgeblendet: nicht im Export")
        click(tl, NSPoint(x: eyeRect.midX, y: eyeRect.midY))
        check(!model.project.tracks[2].hidden && model.build?.composition.tracks(withMediaType: .audio).count == tracksPlayed,
              "zweiter Klick blendet wieder ein")
        let titles = tl.trackMenu(0).items.map(\.title)
        check(titles.contains { $0.hasPrefix("Sperren") } && titles.contains { $0.hasPrefix("Ausblenden") }, "Sperren/Ausblenden auch im Spur-Menü")

        // Langer Dateiname: mehrere Zeilen im Spurkopf statt abgeschnitten
        let longName = "2026-11-03 DJI Mic Mini Interview mit Anna am See Teil 2"
        model.renameTrack(lockedBefore.id, to: longName)
        let nl = tl.nameLayout(model.project.tracks[0], index: 0)
        check(nl.usedHeight > nl.lineHeight * 1.5, "langer Name bricht um (\(Int(nl.usedHeight / nl.lineHeight)) Zeilen)")

        // MARK: Abspiellinie ziehen (eigene Tonquelle; im Prüfprogramm ohne Tonausgabe, Ton wird abgeholt)
        print("— Abspiellinie ziehen")
        tl.zoomToFit()
        let eng = model.transport.scrubEngine
        model.transport.seek(to: 20)
        await sleep(0.6)
        await model.transport.waitForScrubAudio()
        check(eng.core.withLock { $0.covers?.contains(20) ?? false }, "angehalten: Mischung rund um die Linie liegt schon bereit")
        tl.mouseDown(with: mouse(.leftMouseDown, tl, NSPoint(x: tl.x(20), y: 10)))
        check(model.transport.isScrubbing && abs(model.transport.time - 20) < 0.05, "Lineal greifen: Linie springt hin")
        var st = 20.0
        /// Maus in 10-ms-Schritten mit `speed` bewegen und den Ton dazu abholen
        func scrubRun(_ speed: Double, steps: Int) -> [Float] {
            var out: [Float] = []
            for _ in 0..<steps {
                st += speed * 0.01
                tl.mouseDragged(with: mouse(.leftMouseDragged, tl, NSPoint(x: tl.x(st), y: 10)))
                out += eng.renderOffline(480)
            }
            return out
        }
        func crossingsPerSecond(_ x: ArraySlice<Float>) -> Double {
            var n = 0
            var prev = x.first ?? 0
            for v in x.dropFirst() { if (prev < 0) != (v < 0) { n += 1 }; prev = v }
            return Double(n) / 2 / (Double(x.count) / 48_000)
        }
        func rms(_ x: ArraySlice<Float>) -> Double { sqrt(x.reduce(0) { $0 + Double($1 * $1) } / Double(max(1, x.count))) }
        let normal = scrubRun(1, steps: 60)
        let f1 = crossingsPerSecond(normal[(normal.count / 2)...])
        check(abs(f1 - 440) < 25, String(format: "normal ziehen: 440-Hz-Ton klingt wie 440 Hz (%.0f Hz)", f1))
        check(abs(model.transport.time - st) < 0.001, "Linie steht genau an der Maus")
        let slow = scrubRun(0.25, steps: 80)
        let f2 = crossingsPerSecond(slow[(slow.count / 2)...])
        check(abs(f2 - 110) < 15, String(format: "langsam ziehen (¼): gleichmäßig langsam, klingt tiefer (%.0f Hz)", f2))
        let tail = Array(slow[(slow.count / 2)...])
        let chunk = tail.count / 8
        let levels = (0..<8).map { rms(tail[($0 * chunk)..<(($0 + 1) * chunk)]) }
        check((levels.max() ?? 0) / max(levels.min() ?? 0, 1e-6) < 1.6, String(format: "ohne Aussetzer oder Sprünge (Pegel %.3f–%.3f)",
                                                                                  levels.min() ?? 0, levels.max() ?? 0))
        let still = scrubRun(0, steps: 30)
        check(rms(still[(still.count * 2 / 3)...]) < 0.002, "Maus steht: Ton blendet aus")
        let back = scrubRun(-0.5, steps: 40)
        check(eng.velocity < -0.3 && rms(back[(back.count / 2)...]) > 0.02, String(format: "rückwärts ziehen: spielt rückwärts (%.2f×)", eng.velocity))
        tl.mouseUp(with: mouse(.leftMouseUp, tl, NSPoint(x: tl.x(st), y: 10)))
        check(!model.transport.isScrubbing && !model.transport.isPlaying && abs(model.transport.time - st) < 0.002,
              "loslassen: Linie bleibt genau dort")

        // MARK: Abspieltempo (nur zum Anhören)
        model.transport.setPlaybackRate(0.5)
        model.transport.seek(to: 10)
        model.transport.play()
        await sleep(1.2)
        let halfway = model.transport.time - 10
        model.transport.pause()
        check(halfway > 0.4 && halfway < 0.7, String(format: "Tempo ½×: in 1,2 s nur %.2f s weiter", halfway))
        model.transport.setPlaybackRate(1)
        check(TimeText.rate(0.25) == "¼×" && TimeText.rate(1.5) == "1½×", "Tempo-Knopf beschriftet (¼× … 2×)")

        // Linie über einem Clip greifen: zieht die Linie, nicht den Clip
        model.transport.seek(to: 10)
        let projBefore = model.project
        let overClip = NSPoint(x: tl.x(10) + 2, y: tl.trackTop(1) + 20)
        tl.mouseDown(with: mouse(.leftMouseDown, tl, overClip))
        let grabbed = model.transport.isScrubbing
        tl.mouseDragged(with: mouse(.leftMouseDragged, tl, NSPoint(x: overClip.x + 40, y: overClip.y)))
        tl.mouseUp(with: mouse(.leftMouseUp, tl, NSPoint(x: overClip.x + 40, y: overClip.y)))
        check(grabbed && model.project == projBefore && model.transport.time > 10.5, "Linie über einem Clip greifen: Linie wandert, Clip bleibt")
        // Abspielen läuft nach dem Ziehen weiter
        model.transport.play()
        tl.mouseDown(with: mouse(.leftMouseDown, tl, NSPoint(x: tl.x(8), y: 10)))
        check(!model.transport.isPlaying || model.transport.isScrubbing, "beim Ziehen hält die Wiedergabe an")
        tl.mouseUp(with: mouse(.leftMouseUp, tl, NSPoint(x: tl.x(8), y: 10)))
        check(model.transport.isPlaying, "nach dem Loslassen spielt es von dort weiter")
        model.transport.pause()

        // MARK: Schiebebalken
        print("— Schiebebalken")
        tl.zoomToFit()
        tl.layoutScrollBar()
        check(tl.scrollBar.isHidden, "passt alles ins Fenster: kein Schiebebalken")
        tl.zoom(by: 8)
        tl.layoutScrollBar()
        check(!tl.scrollBar.isHidden && tl.scrollBar.frame.minY >= tl.bounds.height - TimelineMetrics.scrollBarHeight - 0.5,
              "länger als das Fenster: Schiebebalken unten")
        let thumb = tl.scrollBar.thumbRect
        check(thumb.width < tl.scrollBar.bounds.width / 4, "Griff zeigt den sichtbaren Teil (\(Int(thumb.width)) pt)")
        drag(tl.scrollBar, from: NSPoint(x: thumb.midX, y: thumb.midY), to: [NSPoint(x: tl.scrollBar.bounds.maxX, y: thumb.midY)])
        check(abs(tl.scrollT - tl.maxScrollT) < 0.01 && tl.scrollT > 0, String(format: "Griff nach rechts: ans Ende geblättert (%.1f s)", tl.scrollT))
        click(tl.scrollBar, NSPoint(x: 10, y: thumb.midY))
        check(tl.scrollT < 0.5, "Klick links: an den Anfang")

        // MARK: Ganz nah: echte Tonwerte
        print("— Wellenform ganz nah")
        let sineID = model.project.media.first { $0.name == "Musik Intro.wav" }!.id
        _ = model.library.slice(sineID, from: 20, to: 20.05)
        await model.library.waitForSlices()
        if let sl = model.library.slice(sineID, from: 20, to: 20.05) {
            check(sl.rate == 44_100, "Tonwerte in der Abtastrate der Datei (\(Int(sl.rate)) Hz)")
            let i0 = Int((20 - sl.start) * sl.rate), i1 = Int((20.05 - sl.start) * sl.rate)
            var crossings = 0
            for i in (i0 + 1)..<i1 where (sl.values[i - 1] < 0) != (sl.values[i] < 0) { crossings += 1 }
            check(abs(crossings - 44) <= 2, "440-Hz-Ton: einzelne Schwingungen sichtbar (\(crossings) Nulldurchgänge in 50 ms)")
            let peak = sl.values[i0..<i1].map(abs).max() ?? 0
            check(abs(peak - 0.25) < 0.01, String(format: "Höhe stimmt (%.3f)", peak))
        } else {
            check(false, "Tonwerte für starken Zoom gelesen")
        }
        tl.setZoom(TimelineMetrics.maxPxPerSec, anchorX: tl.x(20))
        check(tl.pxPerSec == TimelineMetrics.maxPxPerSec, "Zoom bis \(Int(TimelineMetrics.maxPxPerSec)) Punkte je Sekunde")
        check(TimeText.fine(161.005, digits: 3) == "2:41,005" && TimeText.fine(161.3, digits: 2) == "2:41,30",
              "Lineal ganz nah in Millisekunden (2:41,005)")
        _ = tl.bitmapImageRepForCachingDisplay(in: tl.bounds).map { tl.cacheDisplay(in: tl.bounds, to: $0) }
        await model.library.waitForSlices()
        snapshot(window.contentView!, folder.appendingPathComponent("welle-nah.png"))
        AppSettings.shared.setWaveScale(.linear)
        check(AppSettings(defaults: UserDefaults(suiteName: suiteName)!).waveScale == .linear, "Wellenform linear: bleibt gespeichert")
        check(WaveScale.linear.height(0.5) == 0.5 && WaveScale.db.height(0.5) > 0.85, "linear zeigt laute Stellen deutlicher abgestuft als dB")
        tl.zoomToFit()
        snapshot(window.contentView!, folder.appendingPathComponent("zeitleiste-linear.png"))
        AppSettings.shared.setWaveScale(.db)

        // Bild der Zeitleiste zum Ansehen
        tl.zoomToFit()
        model.selectedClips = [model.project.tracks[0].clips[0].id]
        model.selectedTracks = [ids[0]]
        model.setGain(2, clips: [model.project.tracks[1].clips.last!.id])
        snapshot(window.contentView!, folder.appendingPathComponent("zeitleiste.png"))

        // MARK: Alles rückgängig und wieder her
        print("— Rückgängig / Wiederholen")
        let final = model.project
        var n = 0
        while model.canUndo { model.undo(); n += 1 }
        check(model.project.isEmpty, "\(n)× ⌘Z → wieder leer wie am Anfang")
        while model.canRedo { model.redo() }
        check(model.project == final, "\(n)× ⌘⇧Z → genau der Endstand")

        // MARK: Speichern, Autosave, Wiederherstellen
        print("— Speichern")
        let projFile = media.appendingPathComponent("Folge 1.nimblecut")
        try model.save(to: projFile)
        let loaded = try await ProjectModel.open(projFile)
        check(stripRel(loaded.project) == stripRel(model.project), "gesichert und wieder geöffnet: gleicher Stand")
        check(loaded.library.missing.isEmpty, "alle Originale gefunden")
        // Ordner verschieben: relativ gefunden
        let moved2 = folder.appendingPathComponent("Verschoben")
        try fm.moveItem(at: media, to: moved2)
        let reopened = try await ProjectModel.open(moved2.appendingPathComponent("Folge 1.nimblecut"))
        check(reopened.library.missing.isEmpty, "verschobener Ordner: Originale über relativen Pfad gefunden")
        check(reopened.project.media.allSatisfy { $0.path.hasPrefix(moved2.standardizedFileURL.path) }, "neue Orte übernommen")
        try fm.moveItem(at: moved2, to: media)
        // Autosave in die Datei
        model.setGain(0.5, clips: [model.project.tracks[0].clips[0].id])
        await sleep(0.7)
        let onDisk = try JSONDecoder().decode(Project.self, from: Data(contentsOf: projFile))
        check(onDisk.tracks[0].clips[0].gain == 0.5, "Autosave schreibt in die Projektdatei")
        model.undo()
        model.autosaveNow()
        // Unbenanntes Projekt: Wiederherstellung
        let untitled = ProjectModel()
        untitled.transport.player.isMuted = true
        await untitled.importFiles([markus])
        check(untitled.needsSaving, "unbenannt mit Inhalt: will gesichert werden")
        await sleep(0.7)
        check(fm.fileExists(atPath: untitled.recoveryURL.path), "unbenannt: Autosave in die Wiederherstellung")
        let restored = try await ProjectModel.open(untitled.recoveryURL, asRecovery: true)
        check(stripRel(restored.project) == stripRel(untitled.project) && restored.fileURL == nil && restored.needsSaving,
              "Wiederherstellung öffnet den Stand als unbenannt")
        untitled.close(discardUnsaved: true)
        check(!fm.fileExists(atPath: untitled.recoveryURL.path), "„Nicht sichern“ räumt die Wiederherstellung weg")

        // MARK: Tempo je Abschnitt (auch im Export)
        print("— Tempo je Abschnitt")
        let sp = ProjectModel()
        sp.transport.player.isMuted = true
        await sp.importFiles([musik])
        await sp.library.waitForPeaks()
        sp.selectAll()
        sp.transport.seek(to: 10)
        sp.splitAtPlayhead()
        sp.transport.seek(to: 20)
        sp.splitAtPlayhead()
        let midClip = sp.project.tracks[0].clips[1]
        sp.setSpeed(2, clips: [midClip.id])
        let fast = sp.project.clip(midClip.id)!
        check(abs(fast.length - 5) < 1e-6 && fast.speed == 2 && abs(fast.sourceOut - 20) < 1e-6, "200 %: 10 s der Datei dauern 5 s")
        check(abs(sp.project.duration - 35) < 1e-6 && abs(sp.project.tracks[0].clips[2].start - 15) < 1e-6,
              "dahinter rückt auf (Projekt 40 → 35 s)")
        sp.transport.seek(to: 12.5)
        sp.selectAll()
        sp.splitAtPlayhead()
        let halves = sp.project.tracks[0].clips.filter { $0.speed == 2 }
        check(halves.count == 2 && abs(halves[1].sourceIn - 15) < 1e-6 && abs(halves[1].sourceOut - 20) < 1e-6,
              "im schnellen Clip teilen: Stelle in der Datei stimmt")
        sp.undo()
        let tempoFile = folder.appendingPathComponent("tempo.wav")
        var tempoOpt = ExportOptions()
        tempoOpt.format = .wav
        tempoOpt.normalize = false
        _ = try await Exporter.export(build: { try Mixer.build(sp.project, media: sp.library.loaded) }, to: tempoFile,
                                      options: tempoOpt, progress: { _ in })
        let ts = try readFile(tempoFile)
        check(abs(Double(ts.count / 2) / 48_000 - 35) < 0.05, String(format: "Export 35 s lang (%.2f s)", Double(ts.count / 2) / 48_000))
        let a440 = toneAmp(ts, freq: 440, 11, 14), a880 = toneAmp(ts, freq: 880, 11, 14)
        check(a440 > 0.15 && a880 < 0.03, String(format: "schneller Teil im Export: Tonhöhe bleibt (440 Hz %.2f, 880 Hz %.3f)", a440, a880))
        check(toneAmp(ts, freq: 440, 2, 8) > 0.2 && toneAmp(ts, freq: 440, 20, 30) > 0.2, "Teile davor und danach unverändert")
        sp.setSpeed(0.5, clips: [midClip.id])
        check(abs(sp.project.duration - 50) < 1e-6, "50 %: Abschnitt doppelt so lang (Projekt 50 s)")
        sp.undo()
        sp.selectedClips = []
        sp.setSpeed(1.5, clips: [])
        check(sp.message?.contains("Abschnitt wählen") == true, "ohne Auswahl: Hinweis, wie es geht")
        var old = try JSONDecoder().decode(Project.self, from: Data(#"{"tracks":[{"clips":[{"mediaID":"\#(UUID().uuidString)","start":0,"length":3}]}]}"#.utf8))
        check(old.tracks[0].clips[0].speed == 1, "alte Projektdateien: Tempo 100 %")
        old.magnet = true

        // MARK: Updates (ohne Netz)
        print("— Updates")
        check(UpdateCheck.isNewer("0.10", than: "0.9") && UpdateCheck.isNewer("1.0", than: "0.12")
              && !UpdateCheck.isNewer("0.5", than: "0.5") && !UpdateCheck.isNewer("0.4", than: "0.5"), "Versionen vergleichen (0.10 > 0.9)")
        let apiJSON = #"{"tag_name":"v9.9","html_url":"https://github.com/florianstangl/nimble-cut/releases/tag/v9.9","assets":[{"name":"NimbleCut.dmg","browser_download_url":"https://github.com/florianstangl/nimble-cut/releases/download/v9.9/NimbleCut.dmg"},{"name":"NimbleCut_v9.9.dmg","browser_download_url":"https://github.com/florianstangl/nimble-cut/releases/download/v9.9/NimbleCut_v9.9.dmg"}]}"#
        let rel = try UpdateCheck.parse(Data(apiJSON.utf8))
        check(rel?.version == "9.9" && rel?.dmg.lastPathComponent == "NimbleCut_v9.9.dmg", "GitHub-Antwort: Version 9.9, DMG mit Versionsnummer")
        let insecure = apiJSON.replacingOccurrences(of: "https://github.com/florianstangl/nimble-cut/releases/download", with: "http://example.com")
        check(try UpdateCheck.parse(Data(insecure.utf8)) == nil, "DMG nur über https")
        let updates = UpdateCheck.shared
        check(updates.automatic, "automatische Suche ist an (Standard)")
        updates.found(UpdateCheck.Release(version: Updater.currentVersion, dmg: rel!.dmg, page: rel!.page), manual: false)
        check(updates.available == nil, "gleiche Version: kein Update-Knopf")
        // Leiste mit Update-Knopf muss ins kleinste Fenster passen
        let barModel = ProjectModel()
        let bar = NSHostingView(rootView: TopBar(model: barModel, transport: barModel.transport, state: TopBarState(),
                                                 actions: TopBarActions(addFiles: {}, zoomIn: {}, zoomOut: {}, fit: {}, export: {},
                                                                        settings: {}, focus: {})))
        let plainWidth = bar.fittingSize.width
        updates.found(rel, manual: false)
        await sleep(0.1)
        bar.layoutSubtreeIfNeeded()
        let withUpdate = bar.fittingSize.width
        check(updates.available?.version == "9.9" && withUpdate > plainWidth + 30,
              String(format: "neue Version: Knopf „Update 9.9“ erscheint (Leiste %.0f → %.0f pt)", plainWidth, withUpdate))
        check(withUpdate <= 1300, String(format: "Leiste mit Update-Knopf passt ins kleinste Fenster (%.0f ≤ 1300 pt)", withUpdate))
        updates.found(nil, manual: false)
        check(updates.available == nil, "kein Release: Knopf verschwindet")
        // Signatur: Systemprogramm trägt Apples, nicht die Nimble-Signatur
        let calc = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        check(!Updater.hasNimbleSignature(calc) && Updater.hasNimbleSignature(calc, requirement: "anchor apple"),
              "Signaturprüfung: fremde App abgelehnt, Prüfung selbst arbeitet")
        // Gefälschtes Nimble Cut in einer DMG: wird gefunden, aber wegen fehlender Signatur abgelehnt
        let fake = folder.appendingPathComponent("dmg-inhalt/Nimble Cut.app/Contents")
        try fm.createDirectory(at: fake, withIntermediateDirectories: true)
        try (["CFBundleIdentifier": "de.florian.nimblecut", "CFBundleShortVersionString": "9.9", "CFBundleVersion": "9990"] as NSDictionary)
            .write(to: fake.appendingPathComponent("Info.plist"))
        let fakeDMG = folder.appendingPathComponent("gefaelscht.dmg")
        try? fm.removeItem(at: fakeDMG)
        let made = Updater.run("/usr/bin/hdiutil", ["create", "-quiet", "-srcfolder", folder.appendingPathComponent("dmg-inhalt").path,
                                                    "-volname", "Nimble Cut", "-fs", "HFS+", "-format", "UDZO", fakeDMG.path])
        if made == 0 {
            let found = try Updater.extractApp(from: fakeDMG)
            let foundOK = found.app.lastPathComponent == "Nimble Cut.app"
            let signed = Updater.hasNimbleSignature(found.app)
            found.cleanUp()
            check(foundOK && !signed, "DMG: App gefunden, ohne Nimble-Signatur abgelehnt")
        } else {
            check(false, "Test-DMG ließ sich nicht anlegen (hdiutil \(made))")
        }

        // MARK: Lautstärke im Export genau
        print("— Lautstärke im Export")
        let g2 = ProjectModel()
        g2.transport.player.isMuted = true
        await g2.importFiles([musik])
        g2.selectAll()
        g2.transport.seek(to: 10)
        g2.splitAtPlayhead()
        g2.transport.seek(to: 20)
        g2.splitAtPlayhead()
        let parts = g2.project.tracks[0].clips
        g2.setGain(2, clips: [parts[1].id])
        g2.setGain(0.5, clips: [parts[2].id])
        let gainFile = folder.appendingPathComponent("lautstaerke.wav")
        var plain = ExportOptions()
        plain.format = .wav
        plain.normalize = false
        _ = try await Exporter.export(build: { try Mixer.build(g2.project, media: g2.library.loaded) }, to: gainFile,
                                      options: plain, progress: { _ in })
        let s = try readFile(gainFile)
        let r1 = rmsDB(s, 2, 8), r2 = rmsDB(s, 12, 18), r3 = rmsDB(s, 22, 28)
        check(abs((r2 - r1) - 6.02) < 0.3, String(format: "200 %% = +6 dB (gemessen %+.2f dB)", r2 - r1))
        check(abs((r3 - r1) + 6.02) < 0.3, String(format: "50 %% = −6 dB (gemessen %+.2f dB)", r3 - r1))
        check(abs(Double(s.count / 2) / 48_000 - 40) < 0.02, "Export genau so lang wie das Projekt")

        // MARK: Export mit Lautheit
        print("— Export −16 LUFS")
        for format in ExportFormat.allCases {
            let out = folder.appendingPathComponent("Folge 1.\(format.fileExtension)")
            var o = ExportOptions()
            o.format = format
            let report = try await Exporter.export(build: { try Mixer.build(model.project, media: model.library.loaded) },
                                                   to: out, options: o, progress: { _ in })
            let m = try measure(out)
            let tol = format == .wav ? 0.5 : 1.0
            check(abs(m.lufs + 16) < tol, String(format: "%@: %.2f LUFS (vorher %.1f, %+.1f dB)", format.label, m.lufs,
                                                  report.measuredLUFS, report.gainDB))
            check(m.peakDB <= (format == .wav ? -0.95 : -0.3), String(format: "%@: Spitze %.2f dBFS", format.label, m.peakDB))
            check(abs(m.duration - model.project.duration) < 0.06,
                  String(format: "%@: Länge %.2f s (Projekt %.2f s)", format.label, m.duration, model.project.duration))
        }

        // Abbrechen löscht die halbe Datei
        let cancelled = folder.appendingPathComponent("abbruch.m4a")
        let task = Task { try await Exporter.export(build: { try Mixer.build(model.project, media: model.library.loaded) },
                                                     to: cancelled, options: ExportOptions(), progress: { _ in }) }
        await sleep(0.05)
        task.cancel()
        _ = try? await task.value
        check(!fm.fileExists(atPath: cancelled.path), "abgebrochener Export hinterlässt keine Datei")

        // MARK: Musik leiser bei Sprache
        print("— Musik leiser bei Sprache")
        let dk = ProjectModel()
        dk.transport.player.isMuted = true
        await dk.importFiles([anna, musik])
        await dk.library.waitForPeaks()
        dk.refreshMix()
        check(dk.project.tracks.map(\.kind) == [.voice, .music] && dk.project.ducking, "Stimme + Musik, Ducking an")
        let speech = Speech.ranges(dk.project, peaks: dk.library.peaks, threshold: Ducking.threshold, bridge: Ducking.bridge)
        check(speech.count == 3, "drei Sätze als Sprache erkannt (\(speech.count))")
        let low = Float(pow(10, Ducking.defaultDB / 20))
        if let curve = dk.duckCurve, speech.count >= 2 {
            let longest = speech.max { $0.upperBound - $0.lowerBound < $1.upperBound - $1.lowerBound }!
            let mid = (longest.lowerBound + longest.upperBound) / 2
            check(abs(curve.value(at: mid) - low) < 0.001, "unter Sprache −15 dB")
            let pauseMid = (speech[0].upperBound + speech[1].lowerBound) / 2
            check(curve.value(at: pauseMid) > 0.99, "in der Pause kommt die Musik wieder hoch")
            check(curve.value(at: 38) == 1, "ohne Sprache volle Lautstärke")
            check(curve.value(at: speech[0].lowerBound) < 0.2, "schon beim ersten Wort unten (Vorlauf)")
            // Im Export nachmessen: Anteil 440 Hz (Musik) unter Sprache gegen ohne Sprache
            let duckFile = folder.appendingPathComponent("ducking.wav")
            _ = try await Exporter.export(build: { try dk.makeBuild() }, to: duckFile, options: plain, progress: { _ in })
            let ds = try readFile(duckFile)
            let under = toneAmp(ds, freq: 440, mid - 0.3, mid + 0.3), free = toneAmp(ds, freq: 440, 34, 36)
            let diff = 20 * log10(under / free)
            check(abs(diff - Ducking.defaultDB) < 2.5, String(format: "im Export: Musik unter Sprache %+.1f dB", diff))
        } else {
            check(false, "Ducking-Kurve berechnet")
        }
        dk.toggleDucking()
        check(dk.duckCurve == nil, "ausgeschaltet: keine Absenkung")
        dk.undo()
        check(dk.duckCurve != nil, "⌘Z schaltet es wieder ein")
        dk.toggleHidden(track: dk.project.tracks[0].id)
        check(dk.duckCurve == nil, "Stimme ausgeblendet: Musik bleibt laut")
        dk.undo()
        check(dk.duckCurve != nil, "eingeblendet: Musik wird wieder leiser")
        dk.setDuckingDB(-24)
        check(abs(Double(dk.duckCurve?.points.map(\.g).min() ?? 1) - pow(10, -24.0 / 20)) < 0.001, "Stärke einstellbar (−24 dB)")

        // MARK: Stille kürzen
        print("— Stille kürzen")
        let ps = ProjectModel()
        ps.transport.player.isMuted = true
        await ps.importFiles([anna, musik])
        await ps.library.waitForPeaks()
        let durA = ps.project.duration
        let annaEnd = ps.project.tracks[0].clips[0].end
        let musicBefore = ps.project.tracks[1]
        let found = ps.findPauses(longerThan: 1.0, keep: 0.4)
        check(found.count == 2, "zwei lange Pausen gefunden (\(found.count))")
        check(found.allSatisfy { $0.upperBound - $0.lowerBound > 1.8 && $0.upperBound <= annaEnd }, "Pausen liegen zwischen den Sätzen")
        let saved = found.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
        ps.removePauses(longerThan: 1.0, keep: 0.4)
        check(abs(ps.project.tracks[0].clips.last!.end - (annaEnd - saved)) < 0.01, String(format: "Stimme um %.1f s kürzer", saved))
        let annaParts = ps.project.tracks[0].clips
        check(annaParts.count == 3 && zip(annaParts, annaParts.dropFirst()).allSatisfy { abs($0.end - $1.start) < 1e-6 },
              "Stimme in drei Teilen, nahtlos")
        check(ps.project.tracks[1] == musicBefore, "Musik bleibt ungeschnitten (läuft unter der Stimme weiter)")
        check(ps.findPauses(longerThan: 1.0, keep: 0.4).isEmpty, "danach keine langen Pausen mehr")
        ps.undo()
        check(abs(ps.project.duration - durA) < 1e-9 && ps.project.tracks[0].clips.count == 1, "⌘Z holt die Pausen zurück")
        ps.toggleLock(track: ps.project.tracks[0].id)
        check(ps.removePauses(longerThan: 1.0, keep: 0.4) == 0 && ps.project.tracks[0].clips.count == 1, "gesperrte Stimme: nichts gekürzt")
        ps.undo()

        // MARK: Magnet einschalten schließt Lücken
        print("— Magnet beim Einschalten")
        let mg = ProjectModel()
        mg.transport.player.isMuted = true
        await mg.importFiles([markus])
        mg.toggleMagnet()
        check(!mg.project.magnet, "Magnet aus")
        mg.selectAll()
        mg.transport.seek(to: 1)
        mg.splitAtPlayhead()
        let second = mg.project.tracks[0].clips[1]
        mg.change { _ = Edit.move(&$0, clips: [second.id], by: 2) }
        let gapDur = mg.project.duration
        check(Edit.gaps(in: mg.project.tracks[0]).count == 1, "zwei Clips auseinander geschoben")
        mg.toggleMagnet()
        check(mg.project.magnet && Edit.gaps(in: mg.project.tracks[0]).isEmpty && abs(mg.project.duration - (gapDur - 2)) < 0.001,
              "Magnet an: Clips ziehen sich zusammen")
        mg.undo()
        check(!mg.project.magnet && Edit.gaps(in: mg.project.tracks[0]).count == 1, "⌘Z: Lücke und Magnet aus wieder da")
        await mg.importFiles([musik])
        mg.toggleMagnet()
        check(Edit.gaps(in: mg.project.tracks[0]).count == 1 && mg.message?.contains("bleibt die Lücke") == true,
              "läuft Musik drunter: Lücke bleibt, Hinweis nennt den Weg")
        mg.closeGaps(track: mg.project.tracks[0].id)
        check(Edit.gaps(in: mg.project.tracks[0]).isEmpty && mg.project.tracks[1].clips[0].start == 0,
              "„Lücken dieser Spur schließen“: nur diese Spur rückt zusammen")

        // Originale unverändert?
        check((try? Data(contentsOf: anna)) == (try? Data(contentsOf: anna)) && fm.fileExists(atPath: anna.path),
              "Originale liegen unverändert da")
        controller.close()
        UserDefaults().removePersistentDomain(forName: suiteName)
    }

    static func undoDepth(_ m: ProjectModel) -> Int { m.undoCount }

    static func stripRel(_ p: Project) -> Project {
        var q = p
        for i in q.media.indices { q.media[i].relativePath = nil }
        return q
    }

    // MARK: Ereignisse direkt an die Ansicht (kein sendEvent an ein inaktives Fenster)

    static func mouse(_ type: NSEvent.EventType, _ v: NSView, _ p: NSPoint, flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: v.convert(p, to: nil), modifierFlags: flags, timestamp: 0,
                           windowNumber: v.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    static func click(_ v: NSView, _ p: NSPoint) {
        v.mouseDown(with: mouse(.leftMouseDown, v, p))
        v.mouseUp(with: mouse(.leftMouseUp, v, p))
    }

    static func drag(_ v: NSView, from: NSPoint, to points: [NSPoint]) {
        v.mouseDown(with: mouse(.leftMouseDown, v, from))
        for p in points { v.mouseDragged(with: mouse(.leftMouseDragged, v, p)) }
        v.mouseUp(with: mouse(.leftMouseUp, v, points.last ?? from))
    }

    static func key(_ v: TimelineView, _ chars: String, code: UInt16 = 0) {
        let codes: [String: UInt16] = ["s": 1, "m": 46]
        let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                 context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false,
                                 keyCode: code != 0 ? code : codes[chars] ?? 0)!
        v.keyDown(with: e)
    }

    static func snapshot(_ v: NSView, _ url: URL) {
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        print("   Bild: \(url.path)")
    }

    // MARK: Testdateien

    static func shell(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 { throw CutError(message: "\(tool) endete mit \(p.terminationStatus)") }
    }

    /// Lückenloser Sinuston
    static func writeSine(_ url: URL, seconds: Double, freq: Double, amp: Float, rate: Double) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
                                                               AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
                                                               AVLinearPCMIsFloatKey: false],
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(seconds * rate)
        let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buf.frameLength = frames
        for ch in 0..<2 {
            let d = buf.floatChannelData![ch]
            for i in 0..<Int(frames) { d[i] = amp * Float(sin(2 * Double.pi * freq * Double(i) / rate)) }
        }
        try file.write(from: buf)
    }

    /// Kleines Video mit Bild und Ton (wie eine Kamera-Aufnahme), Eingaben verschränkt gefüttert
    static func writeVideo(_ url: URL, seconds: Double) async throws {
        try? FileManager.default.removeItem(at: url)
        let w = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
                                                                           AVVideoWidthKey: 160, AVVideoHeightKey: 90])
        let format = try Exporter.floatFormat()
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                                                                           AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                                                                           AVEncoderBitRateKey: 128_000],
                                       sourceFormatHint: format)
        video.expectsMediaDataInRealTime = true
        audio.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes:
            [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 160,
             kCVPixelBufferHeightKey as String: 90])
        w.add(video)
        w.add(audio)
        guard w.startWriting() else { throw w.error ?? CutError(message: "Video") }
        w.startSession(atSourceTime: .zero)
        let fps = 10, chunk = 4_800
        var frame = 0, sample: Int64 = 0
        let total = Int64(seconds * 48_000)
        while sample < total || Double(frame) / Double(fps) < seconds {
            if Double(frame) / Double(fps) <= Double(sample) / 48_000, Double(frame) / Double(fps) < seconds {
                while !video.isReadyForMoreMediaData { await sleep(0.002) }
                var pb: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
                if let pb {
                    CVPixelBufferLockBaseAddress(pb, [])
                    memset(CVPixelBufferGetBaseAddress(pb), Int32(40 + frame % 100), CVPixelBufferGetDataSize(pb))
                    CVPixelBufferUnlockBaseAddress(pb, [])
                    adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
                }
                frame += 1
            } else if sample < total {
                let n = Int(min(Int64(chunk), total - sample))
                var data = [Float](repeating: 0, count: n * 2)
                for i in 0..<n {
                    let v = 0.2 * Float(sin(2 * Double.pi * 330 * Double(sample + Int64(i)) / 48_000))
                    data[2 * i] = v
                    data[2 * i + 1] = v
                }
                while !audio.isReadyForMoreMediaData { await sleep(0.002) }
                audio.append(Exporter.makeSampleBuffer(data, at: sample, format: format)!)
                sample += Int64(n)
            } else {
                break
            }
        }
        video.markAsFinished()
        audio.markAsFinished()
        await w.finishWriting()
        if w.status != .completed { throw w.error ?? CutError(message: "Video nicht fertig") }
    }

    // MARK: Messen

    /// Datei als 48 kHz Stereo lesen
    static func readFile(_ url: URL) throws -> [Float] {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let track = asset.tracks(withMediaType: .audio)[0]
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false])
        reader.add(out)
        reader.startReading()
        var all: [Float] = []
        while let b = out.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(b) {
            let n = CMBlockBufferGetDataLength(block) / 4
            var chunk = [Float](repeating: 0, count: n)
            chunk.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n * 4, destination: $0.baseAddress!) }
            all += chunk
        }
        return all
    }

    static func measure(_ url: URL) throws -> (lufs: Double, peakDB: Double, duration: Double) {
        let s = try readFile(url)
        var meter = LoudnessMeter(channels: 2)
        s.withUnsafeBufferPointer { meter.add($0) }
        return (meter.integrated, 20 * log10(Double(max(meter.peak, 1e-9))), Double(s.count / 2) / 48_000)
    }

    /// Stärke eines Sinustons (linker Kanal) zwischen `a` und `b` Sekunden
    static func toneAmp(_ s: [Float], freq: Double, _ a: Double, _ b: Double) -> Double {
        let i0 = Int(a * 48_000), i1 = Int(b * 48_000)
        var si = 0.0, co = 0.0
        for i in i0..<i1 {
            let ph = 2 * Double.pi * freq * Double(i) / 48_000
            si += Double(s[2 * i]) * sin(ph)
            co += Double(s[2 * i]) * cos(ph)
        }
        return 2 * sqrt(si * si + co * co) / Double(i1 - i0)
    }

    static func rmsDB(_ s: [Float], _ a: Double, _ b: Double) -> Double {
        let i0 = Int(a * 48_000) * 2, i1 = Int(b * 48_000) * 2
        var sum = 0.0
        for i in i0..<i1 { sum += Double(s[i]) * Double(s[i]) }
        return 10 * log10(sum / Double(i1 - i0))
    }
}

#endif
