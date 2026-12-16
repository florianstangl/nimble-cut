import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var controllers: [EditorWindowController] = []
    private var launched = false
    private var pendingOpen: [URL] = []

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.6" }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.build()
        NotificationCenter.default.addObserver(forName: .cutOpenProjects, object: nil, queue: .main) { [weak self] note in
            let urls = note.object as? [URL] ?? []
            MainActor.assumeIsolated { self?.open(urls) }
        }
        launched = true
        UpdateCheck.shared.start()
        Task {
            await restoreRecovery()
            if !pendingOpen.isEmpty {
                let urls = pendingOpen
                pendingOpen = []
                open(urls)
            } else if controllers.isEmpty {
                newWindow()
            }
        }
    }

    /// Unbenannte Projekte, die beim letzten Mal nicht gesichert waren (Absturz oder Beenden), wieder öffnen
    private func restoreRecovery() async {
        let folder = ProjectModel.recoveryFolder
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for url in files where url.pathExtension == ProjectModel.fileExtension {
            if let model = try? await ProjectModel.open(url, asRecovery: true), !model.project.isEmpty {
                show(model)
                model.show("Wiederhergestellt – noch nicht gesichert.")
            } else {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        if launched { open(urls) } else { pendingOpen += urls }
    }

    func open(_ urls: [URL]) {
        let projects = urls.filter { $0.pathExtension == ProjectModel.fileExtension }
        let media = urls.filter(MediaProbe.accepts)
        for url in projects {
            if let c = controllers.first(where: { $0.model.fileURL?.standardizedFileURL == url.standardizedFileURL }) {
                c.window?.makeKeyAndOrderFront(nil)
                continue
            }
            Task {
                do {
                    let model = try await ProjectModel.open(url)
                    // Ein leeres, unbenanntes Fenster wird ersetzt
                    if let empty = controllers.first(where: { $0.model.project.isEmpty && $0.model.fileURL == nil }) {
                        empty.window?.close()
                    }
                    show(model)
                    NSDocumentController.shared.noteNewRecentDocumentURL(url)
                } catch {
                    NSAlert(error: error).runModal()
                }
            }
        }
        if !media.isEmpty {
            let target = (NSApp.keyWindow?.windowController as? EditorWindowController) ?? controllers.last ?? newWindow()
            Task { await target.model.importFiles(media) }
        }
    }

    @discardableResult
    func show(_ model: ProjectModel) -> EditorWindowController {
        let c = EditorWindowController(model: model)
        c.onClose = { [weak self] closed in self?.controllers.removeAll { $0 === closed } }
        controllers.append(c)
        if let last = controllers.dropLast().last?.window {
            c.window?.setFrameTopLeftPoint(NSPoint(x: last.frame.minX + 24, y: last.frame.maxY - 24))
        } else {
            c.window?.center()
        }
        c.showWindow(nil)
        c.focusTimeline()
        return c
    }

    @discardableResult
    func newWindow() -> EditorWindowController { show(ProjectModel()) }

    @objc func cutNew(_ sender: Any?) { newWindow() }

    @objc func cutOpen(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.audio, .movie] + ([ProjectModel.fileExtension].compactMap { .init(filenameExtension: $0) })
        panel.message = "Projekt öffnen – oder Aufnahmen, die in ein neues Projekt sollen."
        guard panel.runModal() == .OK else { return }
        let projects = panel.urls.filter { $0.pathExtension == ProjectModel.fileExtension }
        let media = panel.urls.filter(MediaProbe.accepts)
        open(projects)
        if !media.isEmpty {
            let c = newWindow()
            Task { await c.model.importFiles(media) }
        }
    }

    @objc func cutSettings(_ sender: Any?) { SettingsWindowController.show() }
    @objc func cutCheckUpdates(_ sender: Any?) { UpdateCheck.shared.checkNow() }

    @objc func cutAbout(_ sender: Any?) {
        let year = Calendar.current.component(.year, from: Date())
        let credits = NSMutableAttributedString()
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let base: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor,
                                                   .paragraphStyle: style]
        credits.append(NSAttributedString(string: "Einfacher Podcast-Schnitt – ohne Konto, ohne Tracking. Offen auf GitHub: Mitentwickeln willkommen.\n\n", attributes: base))
        var link = base
        link[.link] = URL(string: "https://leben-offroad.de")!
        credits.append(NSAttributedString(string: "leben-offroad.de", attributes: link))
        credits.append(NSAttributedString(string: " · v\(Self.version) · © \(year) Leben Offroad", attributes: base))
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Nimble Cut",
            .applicationVersion: "v\(Self.version)",
            .version: "",
            .credits: credits,
        ])
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { newWindow() }
        return true
    }

    /// Beenden fragt nicht: Gesicherte Projekte werden in ihre Datei geschrieben, unbenannte bleiben in der
    /// Wiederherstellung und öffnen sich beim nächsten Start wieder.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        for c in controllers {
            c.model.transport.pause()
            c.model.autosaveNow()
        }
        return .terminateNow
    }
}

// MARK: - Menüs

@MainActor
enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()

        let app = submenu(main, "Nimble Cut")
        app.addItem(item("Über Nimble Cut", #selector(AppDelegate.cutAbout(_:))))
        app.addItem(item("Nach Updates suchen …", #selector(AppDelegate.cutCheckUpdates(_:))))
        app.addItem(.separator())
        app.addItem(item("Einstellungen …", #selector(AppDelegate.cutSettings(_:)), ","))
        app.addItem(.separator())
        app.addItem(item("Nimble Cut ausblenden", #selector(NSApplication.hide(_:)), "h"))
        let others = item("Andere ausblenden", #selector(NSApplication.hideOtherApplications(_:)), "h")
        others.keyEquivalentModifierMask = [.command, .option]
        app.addItem(others)
        app.addItem(item("Alle einblenden", #selector(NSApplication.unhideAllApplications(_:))))
        app.addItem(.separator())
        app.addItem(item("Nimble Cut beenden", #selector(NSApplication.terminate(_:)), "q"))

        let file = submenu(main, "Ablage")
        file.addItem(item("Neues Projekt", #selector(AppDelegate.cutNew(_:)), "n"))
        file.addItem(item("Öffnen …", #selector(AppDelegate.cutOpen(_:)), "o"))
        file.addItem(.separator())
        file.addItem(item("Aufnahmen hinzufügen …", #selector(EditorWindowController.cutAddFiles(_:)), "i"))
        file.addItem(.separator())
        file.addItem(item("Schließen", #selector(NSWindow.performClose(_:)), "w"))
        file.addItem(item("Sichern", #selector(EditorWindowController.cutSave(_:)), "s"))
        let saveAs = item("Sichern unter …", #selector(EditorWindowController.cutSaveAs(_:)), "s")
        saveAs.keyEquivalentModifierMask = [.command, .shift]
        file.addItem(saveAs)
        file.addItem(.separator())
        file.addItem(item("Exportieren …", #selector(EditorWindowController.cutExport(_:)), "e"))

        let edit = submenu(main, "Bearbeiten")
        edit.addItem(item("Widerrufen", #selector(EditorWindowController.cutUndo(_:)), "z"))
        let redo = item("Wiederholen", #selector(EditorWindowController.cutRedo(_:)), "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(item("Ausschneiden", #selector(NSText.cut(_:)), "x"))
        edit.addItem(item("Kopieren", #selector(NSText.copy(_:)), "c"))
        edit.addItem(item("Einsetzen", #selector(NSText.paste(_:)), "v"))
        edit.addItem(item("Alles auswählen", #selector(EditorWindowController.cutSelectAll(_:)), "a"))
        edit.addItem(.separator())
        // Einfache Tasten (S, ⌫, M) erledigt die Zeitleiste selbst – hier nur zum Nachschlagen
        edit.addItem(item("Teilen an der Abspiellinie (S)", #selector(EditorWindowController.cutSplit(_:))))
        edit.addItem(item("Löschen (⌫)", #selector(EditorWindowController.cutDelete(_:))))
        edit.addItem(item("Magnet (M)", #selector(EditorWindowController.cutMagnet(_:))))

        let view = submenu(main, "Darstellung")
        view.addItem(item("Abspielen / Anhalten (Leertaste)", #selector(EditorWindowController.cutPlayPause(_:))))
        view.addItem(.separator())
        view.addItem(item("Vergrößern", #selector(EditorWindowController.cutZoomIn(_:)), "+"))
        view.addItem(item("Verkleinern", #selector(EditorWindowController.cutZoomOut(_:)), "-"))
        view.addItem(item("Ganzes Projekt", #selector(EditorWindowController.cutZoomFit(_:)), "0"))

        let window = submenu(main, "Fenster")
        window.addItem(item("Im Dock ablegen", #selector(NSWindow.performMiniaturize(_:)), "m"))
        window.addItem(item("Zoomen", #selector(NSWindow.performZoom(_:))))
        NSApp.windowsMenu = window
        return main
    }

    private static func submenu(_ main: NSMenu, _ title: String) -> NSMenu {
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        holder.submenu = menu
        main.addItem(holder)
        return menu
    }

    private static func item(_ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
        NSMenuItem(title: title, action: action, keyEquivalent: key)
    }
}
