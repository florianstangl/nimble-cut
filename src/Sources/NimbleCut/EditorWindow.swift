import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Fenster, das Tasten ohne ⌘ immer an die Zeitleiste gibt (außer beim Schreiben in einem Textfeld) –
/// sonst „drückt“ die Leertaste z. B. den zuletzt geklickten Knopf.
final class EditorWindow: NSWindow {
    weak var timeline: TimelineView?
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, !(firstResponder is NSText), let timeline, timeline.handleKey(event) { return }
        super.sendEvent(event)
    }
}

@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    let model: ProjectModel
    let timeline: TimelineView
    let exportState = ExportState()
    let barState = TopBarState()
    private var observers: [Any] = []
    /// Wird beim Schließen gerufen (App-Delegate räumt auf)
    var onClose: ((EditorWindowController) -> Void)?

    init(model: ProjectModel) {
        self.model = model
        timeline = TimelineView(model: model)
        let window = EditorWindow(contentRect: NSRect(x: 0, y: 0, width: 1340, height: 680),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Theme.background
        window.minSize = NSSize(width: 1300, height: 460)
        window.timeline = timeline
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self
        timeline.onAddFiles = { [weak self] in self?.cutAddFiles(nil) }

        let top = NSHostingView(rootView: TopBar(model: model, transport: model.transport, state: barState, actions: TopBarActions(
            addFiles: { [weak self] in self?.cutAddFiles(nil) },
            zoomIn: { [weak self] in self?.timeline.zoom(by: 1.5) },
            zoomOut: { [weak self] in self?.timeline.zoom(by: 1 / 1.5) },
            fit: { [weak self] in self?.timeline.zoomToFit() },
            export: { [weak self] in self?.showExport() },
            settings: { SettingsWindowController.show() },
            focus: { [weak self] in self?.focusTimeline() })))
        let bottom = NSHostingView(rootView: StatusBar(model: model))
        let content = NSView()
        for v in [top, timeline, bottom] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: content.topAnchor),
            top.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            top.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            top.heightAnchor.constraint(equalToConstant: 58),
            timeline.topAnchor.constraint(equalTo: top.bottomAnchor),
            timeline.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            timeline.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            timeline.bottomAnchor.constraint(equalTo: bottom.topAnchor),
            bottom.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            bottom.heightAnchor.constraint(equalToConstant: 26),
        ])
        window.contentView = content
        window.initialFirstResponder = timeline
        updateTitle()
        observers.append(model.$fileURL.sink { [weak self] _ in DispatchQueue.main.async { MainActor.assumeIsolated { self?.updateTitle() } } })
        observers.append(model.$needsSaving.sink { [weak self] _ in DispatchQueue.main.async { MainActor.assumeIsolated { self?.updateTitle() } } })
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateTitle() {
        window?.title = model.displayName
        window?.representedURL = model.fileURL
        window?.isDocumentEdited = model.needsSaving
    }

    func focusTimeline() { window?.makeFirstResponder(timeline) }

    // MARK: Schließen

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model.needsSaving else { return true }
        let alert = NSAlert()
        alert.messageText = "„\(model.displayName)“ sichern?"
        alert.informativeText = "Das Projekt wurde noch nicht gesichert. Deine Originaldateien bleiben in jedem Fall unverändert."
        alert.addButton(withTitle: "Sichern …")
        alert.addButton(withTitle: "Abbrechen")
        alert.addButton(withTitle: "Nicht sichern")
        alert.beginSheetModal(for: sender) { [weak self] r in
            guard let self else { return }
            switch r {
            case .alertFirstButtonReturn:
                self.saveAs { saved in if saved { self.window?.close() } }
            case .alertThirdButtonReturn:
                self.model.close(discardUnsaved: true)
                self.window?.close()
            default: break
            }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        model.close(discardUnsaved: true)
        onClose?(self)
    }

    // MARK: Menübefehle (über die Responder-Kette)

    @objc func cutSave(_ sender: Any?) {
        if model.fileURL != nil {
            model.autosaveNow()
            model.show("Gesichert.")
        } else {
            saveAs { _ in }
        }
    }

    @objc func cutSaveAs(_ sender: Any?) { saveAs { _ in } }

    func saveAs(_ done: @escaping (Bool) -> Void) {
        guard let window else { return done(false) }
        let panel = NSSavePanel()
        if let type = UTType(filenameExtension: ProjectModel.fileExtension) { panel.allowedContentTypes = [type] }
        panel.nameFieldStringValue = model.fileURL?.lastPathComponent ?? "Podcast.\(ProjectModel.fileExtension)"
        panel.message = "Das Projekt merkt sich nur, wo deine Aufnahmen liegen."
        panel.directoryURL = model.projectFolder ?? AppSettings.shared.usableSaveFolder()
        panel.beginSheetModal(for: window) { [weak self] r in
            guard let self, r == .OK, let url = panel.url else { return done(false) }
            do {
                try self.model.save(to: url)
                NSDocumentController.shared.noteNewRecentDocumentURL(url)
                done(true)
            } catch {
                self.model.show((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                done(false)
            }
        }
    }

    @objc func cutAddFiles(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.audio, .movie]
        panel.message = "Jede Datei kommt auf eine eigene Spur."
        panel.beginSheetModal(for: window) { [weak self] r in
            guard let self, r == .OK else { return }
            let urls = panel.urls
            Task { await self.model.importFiles(urls) }
        }
    }

    @objc func cutExport(_ sender: Any?) { showExport() }
    @objc func cutUndo(_ sender: Any?) { model.undo() }
    @objc func cutRedo(_ sender: Any?) { model.redo() }
    @objc func cutSplit(_ sender: Any?) { model.splitAtPlayhead() }
    @objc func cutDelete(_ sender: Any?) { model.deleteSelection() }
    @objc func cutSelectAll(_ sender: Any?) { model.selectAll() }
    @objc func cutMagnet(_ sender: Any?) { model.toggleMagnet() }
    @objc func cutPlayPause(_ sender: Any?) { model.transport.toggle() }
    @objc func cutZoomIn(_ sender: Any?) { timeline.zoom(by: 1.5) }
    @objc func cutZoomOut(_ sender: Any?) { timeline.zoom(by: 1 / 1.5) }
    @objc func cutZoomFit(_ sender: Any?) { timeline.zoomToFit() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(cutUndo(_:)): return model.canUndo
        case #selector(cutRedo(_:)): return model.canRedo
        case #selector(cutDelete(_:)): return !model.selectedClips.isEmpty
        case #selector(cutExport(_:)), #selector(cutSplit(_:)), #selector(cutPlayPause(_:)): return !model.project.isEmpty
        case #selector(cutMagnet(_:)):
            item.state = model.project.magnet ? .on : .off
            return true
        default: return true
        }
    }

    // MARK: Export

    func showExport() {
        guard let window, !model.project.isEmpty else { return }
        model.transport.pause()
        exportState.reset()
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 280), styleMask: [.titled], backing: .buffered, defer: false)
        sheet.appearance = NSAppearance(named: .darkAqua)
        sheet.contentView = NSHostingView(rootView: ExportView(state: exportState, actions: ExportActions(
            start: { [weak self, weak sheet] in if let sheet { self?.chooseExportFile(sheet: sheet) } },
            cancel: { [weak self] in self?.exportState.task?.cancel() },
            close: { [weak self, weak sheet] in
                if let sheet { self?.window?.endSheet(sheet) }
                self?.focusTimeline()
            },
            reveal: { [weak self] in
                if let url = self?.exportState.outputURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            })))
        window.beginSheet(sheet)
    }

    private func chooseExportFile(sheet: NSWindow) {
        let panel = NSSavePanel()
        let format = exportState.format
        panel.allowedContentTypes = [format == .m4a ? UTType.mpeg4Audio : UTType.wav]
        panel.nameFieldStringValue = "\(model.displayName == "Unbenannt" ? "Podcast" : model.displayName).\(format.fileExtension)"
        panel.directoryURL = AppSettings.shared.usableSaveFolder() ?? model.projectFolder
        panel.beginSheetModal(for: sheet) { [weak self] r in
            guard let self, r == .OK, let url = panel.url else { return }
            self.runExport(to: url)
        }
    }

    func runExport(to url: URL) {
        var options = ExportOptions()
        options.format = exportState.format
        options.normalize = exportState.normalize
        UserDefaults.standard.set(options.format.rawValue, forKey: "exportFormat")
        UserDefaults.standard.set(options.normalize, forKey: "exportNormalize")
        let state = exportState
        state.running = true
        state.progress = 0
        state.outputURL = url
        state.task = Task { [model] in
            do {
                let report = try await Exporter.export(build: { try model.makeBuild() },
                                                       to: url, options: options) { p in
                    Task { @MainActor in state.progress = p }
                }
                state.finish(report: report, url: url)
            } catch is CancellationError {
                state.running = false
                state.error = "Abgebrochen."
            } catch {
                state.running = false
                state.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }
}

// MARK: - Obere Leiste

struct TopBarActions {
    var addFiles: () -> Void
    var zoomIn: () -> Void
    var zoomOut: () -> Void
    var fit: () -> Void
    var export: () -> Void
    var settings: () -> Void
    var focus: () -> Void
}

/// Zustand der Leiste (offene Aufklapper) – eigenes Objekt, weil SwiftUI-Makros wie @State hier nicht gehen
@MainActor
final class TopBarState: ObservableObject {
    @Published var showDucking = false
    @Published var showPauses = false
    @Published var duckDB = Ducking.defaultDB
    @Published var pauseLonger = 1.0
    @Published var pauseKeep = 0.4
    @Published var showTempo = false
    /// Schieber „gewählte Clips“ in Prozent
    @Published var clipSpeed = 100.0
}

/// Knopf der Leiste: Symbol mit kurzem Wort darunter (gut lesbar), Akzentfarbe wenn eingeschaltet
struct BarButton: View {
    let title: String
    let symbol: String
    var active = false
    var help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .medium))
                    .frame(height: 18)
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(active ? Theme.accentColor : Color.primary.opacity(0.85))
            .padding(.horizontal, 7)
            .frame(minWidth: 46, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(BarButtonStyle(active: active))
        .help(help)
    }
}

struct BarButtonStyle: ButtonStyle {
    var active: Bool
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 8).fill(
                Color.white.opacity(configuration.isPressed ? 0.16 : active ? 0.10 : 0.05)))
            .opacity(isEnabled ? 1 : 0.35)
    }
}

struct TopBar: View {
    @ObservedObject var model: ProjectModel
    @ObservedObject var transport: Transport
    @ObservedObject var state: TopBarState
    @ObservedObject var updates = UpdateCheck.shared
    let actions: TopBarActions

    private var empty: Bool { model.project.isEmpty }

    var body: some View {
        HStack(spacing: 6) {
            BarButton(title: "Hinzufügen", symbol: "plus", help: "Aufnahmen hinzufügen – jede Datei bekommt eine eigene Spur (⌘I)") {
                actions.addFiles()
            }
            divider
            BarButton(title: transport.isPlaying ? "Anhalten" : "Abspielen", symbol: transport.isPlaying ? "pause.fill" : "play.fill",
                      help: "Abspielen / Anhalten (Leertaste)") {
                transport.toggle()
                actions.focus()
            }
            .disabled(empty)
            Text("\(TimeText.format(transport.time))\n\(TimeText.format(model.project.duration))")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .frame(width: 64, alignment: .leading)
            BarButton(title: transport.playbackRate == 1 ? "Tempo" : "Tempo \(TimeText.rate(transport.playbackRate))",
                      symbol: "gauge.with.dots.needle.33percent", active: transport.playbackRate != 1,
                      help: "Langsamer oder schneller anhören – und gewählte Abschnitte schneller/langsamer stellen") {
                state.clipSpeed = (model.project.allClips.first { model.selectedClips.contains($0.id) }?.speed ?? 1) * 100
                state.showTempo = true
            }
            .disabled(empty)
            .popover(isPresented: $state.showTempo, arrowEdge: .bottom) {
                TempoPopover(model: model, transport: transport, state: state)
            }
            divider
            BarButton(title: "Zurück", symbol: "arrow.uturn.backward", help: "Widerrufen (⌘Z)") { model.undo(); actions.focus() }
                .disabled(!model.canUndo)
            BarButton(title: "Wieder", symbol: "arrow.uturn.forward", help: "Wiederholen (⌘⇧Z)") { model.redo(); actions.focus() }
                .disabled(!model.canRedo)
            divider
            BarButton(title: "Teilen", symbol: "scissors", help: "Gewählte Spuren an der Abspiellinie teilen – ohne Auswahl alle (S)") {
                model.splitAtPlayhead()
                actions.focus()
            }
            .disabled(empty)
            BarButton(title: "Löschen", symbol: "trash", help: "Gewählte Clips löschen (⌫)") {
                model.deleteSelection()
                actions.focus()
            }
            .disabled(model.selectedClips.isEmpty)

            Spacer(minLength: 6)

            BarButton(title: "Magnet", symbol: "arrow.right.and.line.vertical.and.arrow.left", active: model.project.magnet,
                      help: "Magnet (M): Lücken schließen sich, Clips rasten beim Verschieben ein") {
                model.toggleMagnet()
                actions.focus()
            }
            BarButton(title: "Musik leiser", symbol: "music.note", active: model.project.ducking,
                      help: "Musik automatisch leiser, solange jemand spricht") {
                state.duckDB = model.project.duckingDB
                state.showDucking = true
            }
            .popover(isPresented: $state.showDucking, arrowEdge: .bottom) {
                DuckingPopover(model: model, state: state)
            }
            BarButton(title: "Stille kürzen", symbol: "waveform.badge.minus", help: "Lange Pausen zwischen dem Gesprochenen automatisch kürzen") {
                state.showPauses = true
            }
            .disabled(empty)
            .popover(isPresented: Binding(get: { state.showPauses }, set: { open in
                state.showPauses = open
                if !open { model.pausePreview = [] }
            }), arrowEdge: .bottom) {
                PausesPopover(model: model, state: state, close: {
                    state.showPauses = false
                    model.pausePreview = []
                    actions.focus()
                })
            }
            divider
            BarButton(title: "Kleiner", symbol: "minus.magnifyingglass", help: "Verkleinern (⌘−)") { actions.zoomOut(); actions.focus() }
            BarButton(title: "Ganz", symbol: "arrow.left.and.right", help: "Ganzes Projekt zeigen (⌘0)") { actions.fit(); actions.focus() }
            BarButton(title: "Größer", symbol: "plus.magnifyingglass", help: "Vergrößern (⌘+)") { actions.zoomIn(); actions.focus() }
            divider
            Button("Exportieren …") { actions.export() }
                .buttonStyle(AccentButtonStyle())
                .disabled(empty)
                .help("Als M4A oder WAV sichern (⌘E)")
            if let release = updates.available {
                BarButton(title: "Update \(release.version)", symbol: "arrow.down.circle.fill", active: true,
                          help: "Nimble Cut \(release.version) ist da – laden, Signatur prüfen, neu starten") {
                    updates.offerAvailable()
                }
            }
            BarButton(title: "Einstellungen", symbol: "gearshape", help: "Einstellungen (⌘,)") { actions.settings() }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: Theme.header))
    }

    private var divider: some View {
        Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1, height: 30).padding(.horizontal, 2)
    }
}

/// Tempo: oben nur zum Anhören (Datei bleibt), unten für gewählte Clips (kommt so in den Export)
struct TempoPopover: View {
    @ObservedObject var model: ProjectModel
    @ObservedObject var transport: Transport
    @ObservedObject var state: TopBarState

    private var chosen: [Clip] {
        let ids = model.project.editable(model.selectedClips)
        return model.project.allClips.filter { ids.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Abspielen – nur zum Anhören").font(.system(size: 13, weight: .semibold))
            Picker("", selection: Binding(get: { transport.playbackRate }, set: { transport.setPlaybackRate($0) })) {
                ForEach(Transport.playbackRates, id: \.self) { Text(TimeText.rate($0)).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text("Die Datei bleibt, wie sie ist. Tipp: auf ½× oder ¼× stellen, abspielen und mit der Leertaste genau zwischen zwei Wörtern anhalten – dort dann mit S schneiden.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            Text("Gewählte Abschnitte – auch im Export").font(.system(size: 13, weight: .semibold))
            if chosen.isEmpty {
                Text("Erst einen Abschnitt wählen: mit S an Anfang und Ende zerschneiden, dann den Clip anklicken (⌘-Klick für mehrere Spuren).")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack {
                    Text("langsamer").font(.system(size: 10)).foregroundStyle(.secondary)
                    Slider(value: $state.clipSpeed, in: 50...200, step: 5) { editing in
                        if !editing { model.setSpeed(state.clipSpeed / 100, clips: model.selectedClips) }
                    }
                    Text("schneller").font(.system(size: 10)).foregroundStyle(.secondary)
                    Text("\(Int(state.clipSpeed)) %").font(.system(size: 12).monospacedDigit()).frame(width: 46, alignment: .trailing)
                }
                let now = chosen.reduce(0) { $0 + $1.length }
                let after = chosen.reduce(0) { $0 + $1.sourceLength } / (state.clipSpeed / 100)
                Text("\(chosen.count == 1 ? "1 Clip" : "\(chosen.count) Clips"): \(TimeText.short(now)) → \(TimeText.short(after)). Tonhöhe bleibt, Dahinterliegendes rückt mit.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Normal (100 %)") {
                        state.clipSpeed = 100
                        model.setSpeed(1, clips: model.selectedClips)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 360)
    }
}

struct DuckingPopover: View {
    @ObservedObject var model: ProjectModel
    @ObservedObject var state: TopBarState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Musik leiser, wenn jemand spricht", isOn: Binding(get: { model.project.ducking }, set: { on in
                if on != model.project.ducking { model.toggleDucking() }
            }))
            .font(.system(size: 13, weight: .semibold))
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Wie viel leiser")
                    Spacer()
                    Text("\(Int(state.duckDB.rounded())) dB").monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.system(size: 12))
                Slider(value: $state.duckDB, in: -30 ... -3, step: 1) { editing in
                    if !editing { model.setDuckingDB(state.duckDB) }
                }
                HStack {
                    Text("kräftig").font(.system(size: 10)).foregroundStyle(.secondary)
                    Spacer()
                    Text("sanft").font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
            .disabled(!model.project.ducking)
            Text(hint)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 300)
    }

    private var hint: String {
        if !model.project.tracks.contains(where: { $0.kind == .music }) {
            return "Noch keine Musikspur: Über „⋯“ am Spurkopf eine Spur auf „Musik“ stellen. Dateien mit „Musik“, „Intro“ oder „Jingle“ im Namen erkennt Nimble Cut selbst."
        }
        return "Die Musik geht kurz vor dem ersten Wort herunter und danach langsam wieder hoch. Die Kurve siehst du als Bernstein-Linie in der Musikspur."
    }
}

struct PausesPopover: View {
    @ObservedObject var model: ProjectModel
    @ObservedObject var state: TopBarState
    let close: () -> Void

    var body: some View {
        let found = model.findPauses(longerThan: state.pauseLonger, keep: state.pauseKeep)
        let saved = found.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
        VStack(alignment: .leading, spacing: 12) {
            Text("Stille kürzen").font(.system(size: 13, weight: .semibold))
            row("Pausen länger als", value: TimeText.short(state.pauseLonger))
            Slider(value: $state.pauseLonger, in: 0.5...4, step: 0.1)
            row("kürzen auf", value: TimeText.short(state.pauseKeep))
            Slider(value: $state.pauseKeep, in: 0.1...1.5, step: 0.05)
            Text(found.isEmpty ? "Keine solchen Pausen zwischen dem Gesprochenen gefunden."
                               : "\(found.count == 1 ? "1 Pause" : "\(found.count) Pausen") – \(TimeText.short(saved)) kürzer. Rot markiert in der Zeitleiste.")
                .font(.system(size: 12))
                .foregroundStyle(found.isEmpty ? Color.secondary : Theme.accentColor)
                .fixedSize(horizontal: false, vertical: true)
            Text("Geschnitten wird nur auf den Stimmen-Spuren (alle gemeinsam, damit sie zusammenpassen) – Musik läuft ungeschnitten weiter. Gesperrte Spuren bleiben, wie sie sind. Vor dem ersten und nach dem letzten Wort bleibt alles.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Abbrechen") { close() }
                Button("Kürzen") {
                    model.removePauses(longerThan: state.pauseLonger, keep: state.pauseKeep)
                    close()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(found.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 320)
        .onAppear { model.pausePreview = found }
        .onChange(of: state.pauseLonger) { _ in model.pausePreview = model.findPauses(longerThan: state.pauseLonger, keep: state.pauseKeep) }
        .onChange(of: state.pauseKeep) { _ in model.pausePreview = model.findPauses(longerThan: state.pauseLonger, keep: state.pauseKeep) }
    }

    private func row(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).monospacedDigit().foregroundStyle(.secondary)
        }
        .font(.system(size: 12))
    }
}

/// Bernstein-Knopf mit dunkler Schrift (gleich in Fenster und Testbild, unabhängig vom Systemakzent)
struct AccentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color.black.opacity(0.85))
            .padding(.horizontal, 14)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7).fill(Theme.accentColor.opacity(configuration.isPressed ? 0.75 : 1)))
            .opacity(isEnabled ? 1 : 0.4)
    }
}

struct StatusBar: View {
    @ObservedObject var model: ProjectModel

    var body: some View {
        HStack {
            if let m = model.message {
                Text(m).foregroundStyle(Theme.accentColor)
            } else if model.isImporting {
                Text("Dateien werden geöffnet …").foregroundStyle(.secondary)
            } else {
                Text("Leertaste Abspielen · Abspiellinie ziehen = langsam anhören · S Teilen · ⌫ Löschen · Linie im Clip ziehen = Lautstärke · Spur unten aufziehen = größer")
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            if !model.selectedClips.isEmpty {
                Text(model.selectedClips.count == 1 ? "1 Clip gewählt" : "\(model.selectedClips.count) Clips gewählt")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12))
        .lineLimit(1)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: Theme.header))
    }
}

// MARK: - Export-Dialog

@MainActor
final class ExportState: ObservableObject {
    @Published var format: ExportFormat = .m4a
    @Published var normalize = true
    @Published var running = false
    @Published var progress = 0.0
    @Published var result: String?
    @Published var error: String?
    var outputURL: URL?
    var task: Task<Void, Never>?
    private(set) var report: ExportReport?

    func reset() {
        format = ExportFormat(rawValue: UserDefaults.standard.string(forKey: "exportFormat") ?? "") ?? .m4a
        normalize = UserDefaults.standard.object(forKey: "exportNormalize") as? Bool ?? true
        running = false
        progress = 0
        result = nil
        error = nil
        report = nil
    }

    func finish(report: ExportReport, url: URL) {
        self.report = report
        running = false
        progress = 1
        let lufs = report.resultLUFS.isFinite ? String(format: "%.1f LUFS", report.resultLUFS) : "–"
        let peak = String(format: "%.1f dB", report.resultPeakDB)
        result = "Fertig: \(url.lastPathComponent)\nLautheit \(lufs) · Spitze \(peak) · \(TimeText.format(report.duration, tenths: false))"
    }
}

struct ExportActions {
    var start: () -> Void
    var cancel: () -> Void
    var close: () -> Void
    var reveal: () -> Void
}

struct ExportView: View {
    @ObservedObject var state: ExportState
    let actions: ExportActions

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Exportieren").font(.system(size: 15, weight: .semibold))
            Picker("Format", selection: $state.format) {
                ForEach(ExportFormat.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(state.running)
            Toggle("Lautheit auf −16 LUFS angleichen (Podcast-Norm)", isOn: $state.normalize)
                .disabled(state.running)
            Text("M4A nehmen Spotify, Apple Podcasts & Co. direkt an. MP3 kann macOS nicht selbst erzeugen. Spitzen werden bei −1 dB sanft begrenzt.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if state.running {
                ProgressView(value: state.progress)
            }
            if let r = state.result {
                Text(r).font(.system(size: 12)).foregroundStyle(Theme.accentColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let e = state.error {
                Text(e).font(.system(size: 12)).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            HStack {
                if state.result != nil {
                    Button("Im Finder zeigen") { actions.reveal() }
                }
                Spacer()
                if state.running {
                    Button("Abbrechen") { actions.cancel() }
                } else {
                    Button(state.result == nil ? "Abbrechen" : "Fertig") { actions.close() }
                        .keyboardShortcut(.cancelAction)
                    if state.result == nil {
                        Button("Exportieren …") { actions.start() }
                            .keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 440, height: 280)
    }
}
