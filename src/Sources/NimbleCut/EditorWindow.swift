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
    private var observers: [Any] = []
    /// Wird beim Schließen gerufen (App-Delegate räumt auf)
    var onClose: ((EditorWindowController) -> Void)?

    init(model: ProjectModel) {
        self.model = model
        timeline = TimelineView(model: model)
        let window = EditorWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 640),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Theme.background
        window.minSize = NSSize(width: 760, height: 420)
        window.timeline = timeline
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self
        timeline.onAddFiles = { [weak self] in self?.cutAddFiles(nil) }

        let top = NSHostingView(rootView: TopBar(model: model, transport: model.transport, actions: TopBarActions(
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
            top.heightAnchor.constraint(equalToConstant: 50),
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
                let report = try await Exporter.export(build: { try Mixer.build(model.project, media: model.library.loaded) },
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
    var zoomIn: () -> Void
    var zoomOut: () -> Void
    var fit: () -> Void
    var export: () -> Void
    var settings: () -> Void
    var focus: () -> Void
}

struct TopBar: View {
    @ObservedObject var model: ProjectModel
    @ObservedObject var transport: Transport
    let actions: TopBarActions

    var body: some View {
        HStack(spacing: 16) {
            Button {
                transport.toggle()
                actions.focus()
            } label: {
                Image(systemName: transport.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 34, height: 28)
            }
            .buttonStyle(.bordered)
            .help("Abspielen / Anhalten (Leertaste)")
            .disabled(model.project.isEmpty)

            Text("\(TimeText.format(transport.time))  /  \(TimeText.format(model.project.duration))")
                .font(.system(size: 13, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)

            Spacer()

            Button {
                model.toggleMagnet()
                actions.focus()
            } label: {
                Label("Magnet", systemImage: "arrow.right.and.line.vertical.and.arrow.left")
                    .foregroundStyle(model.project.magnet ? Theme.accentColor : Color.secondary)
            }
            .buttonStyle(.bordered)
            .help("Magnet (M): gelöschte Stellen schließen sich, Clips rasten beim Verschieben ein")

            HStack(spacing: 2) {
                Button { actions.zoomOut(); actions.focus() } label: { Image(systemName: "minus.magnifyingglass") }
                    .help("Verkleinern (⌘−)")
                Button { actions.fit(); actions.focus() } label: { Image(systemName: "arrow.left.and.right") }
                    .help("Ganzes Projekt (⌘0)")
                Button { actions.zoomIn(); actions.focus() } label: { Image(systemName: "plus.magnifyingglass") }
                    .help("Vergrößern (⌘+)")
            }
            .buttonStyle(.bordered)

            Button("Exportieren …") { actions.export() }
                .buttonStyle(AccentButtonStyle())
                .disabled(model.project.isEmpty)
                .help("Als M4A oder WAV sichern (⌘E)")

            Button { actions.settings() } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 14))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Einstellungen (⌘,)")
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: Theme.header))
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
                Text("Leertaste Abspielen · S Teilen · ⌫ Löschen · ⌘-Klick mehrere Spuren · Linie im Clip ziehen = Lautstärke")
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            if !model.selectedClips.isEmpty {
                Text(model.selectedClips.count == 1 ? "1 Clip gewählt" : "\(model.selectedClips.count) Clips gewählt")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 11))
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
