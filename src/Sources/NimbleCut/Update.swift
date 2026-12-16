import AppKit
import Security
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Updates (aus Nimble kopiert und angepasst)
//
// Suche bei GitHub (Releases des öffentlichen Repos) höchstens einmal am Tag oder auf Wunsch. Gesendet wird nur die
// übliche Anfrage an die öffentliche GitHub-Schnittstelle – keine Daten über dich, deinen Mac oder deine Projekte.
// Ohne Internet passiert einfach nichts. Findet die automatische Suche etwas, erscheint oben in der Leiste ein
// Bernstein-Knopf „Update“ (kein Fenster mitten im Schneiden). Installiert wird nur, was die Nimble-Signatur trägt.

/// Update installieren: Datei (.dmg, .zip oder .app) → prüfen → ersetzen → neu starten
@MainActor
enum Updater {
    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? AppDelegate.version
    }
    static var currentBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
    }

    /// Nur Apps mit dem Zertifikat „Nimble Signatur“ (dasselbe wie bei Nimble) und der Kennung von Nimble Cut.
    /// Wird das Zertifikat je ersetzt, muss dieser Wert mit – sonst lehnt der Updater jede neue Version ab.
    nonisolated static let requiredSignature =
        #"identifier "de.florian.nimblecut" and certificate root = H"1928a7bc77ccd2b098f69178b3f0de7eb4a3dd89""#
    static let bundleID = "de.florian.nimblecut"

    static let signatureMessage = "Diese Datei ist nicht mit der Nimble-Signatur versehen. Sie stammt nicht aus einer offiziellen Version von Nimble Cut oder wurde verändert.\n\nAus Sicherheitsgründen wird sie nicht installiert."

    enum UpdateError: LocalizedError {
        case message(String)
        var errorDescription: String? {
            if case .message(let text) = self { return text }
            return nil
        }
    }

    // MARK: Ablauf

    static func chooseAndInstall() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "Nimble Cut aktualisieren"
        panel.message = "Wähle die neue Datei „NimbleCut_vX.Y.dmg“ aus – meist liegt sie im Ordner „Downloads“."
        panel.prompt = "Installieren"
        panel.allowedContentTypes = [.diskImage, .zip, .applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { return }
        install(from: url)
    }

    /// Findet die App in einer DMG, ZIP oder direkt (.app). `cleanUp` hängt die DMG wieder aus und räumt auf.
    static func extractApp(from url: URL) throws -> (app: URL, cleanUp: () -> Void) {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("NimbleCutUpdate-\(UUID().uuidString)")
        var mountPoint: URL?
        let cleanUp = {
            if let mountPoint { run("/usr/bin/hdiutil", ["detach", mountPoint.path, "-quiet", "-force"]) }
            try? fm.removeItem(at: work)
        }
        do {
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            var sourceApp: URL?
            switch url.pathExtension.lowercased() {
            case "dmg":
                let mp = work.appendingPathComponent("mnt")
                try fm.createDirectory(at: mp, withIntermediateDirectories: true)
                guard run("/usr/bin/hdiutil", ["attach", url.path, "-nobrowse", "-readonly",
                                               "-noautoopen", "-mountpoint", mp.path]) == 0 else {
                    throw UpdateError.message("Die DMG-Datei ließ sich nicht öffnen.")
                }
                mountPoint = mp
                sourceApp = findApp(in: mp)
            case "zip":
                let unzipped = work.appendingPathComponent("zip")
                guard run("/usr/bin/ditto", ["-x", "-k", url.path, unzipped.path]) == 0 else {
                    throw UpdateError.message("Die ZIP-Datei ließ sich nicht entpacken.")
                }
                sourceApp = findApp(in: unzipped)
                if sourceApp == nil && containsSourceCode(unzipped) {
                    throw UpdateError.message("Diese ZIP enthält nur den Quellcode von Nimble Cut, keine fertige App.\n\nWähle stattdessen die Datei „NimbleCut_vX.Y.dmg“.")
                }
            case "app":
                sourceApp = url
            default:
                break
            }
            guard let app = sourceApp else { throw UpdateError.message("In der Datei wurde kein Nimble Cut gefunden.") }
            return (app, cleanUp)
        } catch {
            cleanUp()
            throw error
        }
    }

    /// `confirm: false`, wenn schon vorher gefragt wurde (Update von GitHub) – dann nur bei gleicher/älterer Version nachfragen
    static func install(from url: URL, confirm: Bool = true) {
        var cleanUp: () -> Void = {}
        do {
            let found = try extractApp(from: url)
            cleanUp = found.cleanUp
            let app = found.app

            guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
                  info["CFBundleIdentifier"] as? String == bundleID else {
                throw UpdateError.message("Das ist kein Nimble Cut.")
            }
            guard hasNimbleSignature(app) else { throw UpdateError.message(signatureMessage) }
            let newVersion = info["CFBundleShortVersionString"] as? String ?? "?"
            let newBuild = Int(info["CFBundleVersion"] as? String ?? "") ?? 0
            let oldBuild = Int(currentBuild) ?? 0

            if confirm || newBuild <= oldBuild {
                let alert = NSAlert()
                if newBuild > oldBuild {
                    alert.messageText = "Nimble Cut \(newVersion) installieren?"
                } else if newBuild == oldBuild {
                    alert.messageText = "Version \(newVersion) ist bereits installiert. Trotzdem neu installieren?"
                } else {
                    alert.messageText = "Ältere Version \(newVersion) installieren?"
                }
                alert.informativeText = "Installiert: \(currentVersion)\nAusgewählt: \(newVersion)\n\nNimble Cut sichert deine Projekte und startet danach neu. Unbenannte Projekte öffnen sich wieder."
                alert.addButton(withTitle: "Installieren")
                alert.addButton(withTitle: "Abbrechen")
                guard alert.runModal() == .alertFirstButtonReturn else {
                    cleanUp()
                    return
                }
            }

            let target = Bundle.main.bundleURL
            try replaceInstalled(target, with: app)
            cleanUp()
            relaunch(target)
        } catch {
            cleanUp()
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Update nicht möglich"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    /// Kopiert `app` neben `target`, prüft die Kopie und ersetzt `target` (oder legt es neu an).
    static func replaceInstalled(_ target: URL, with app: URL) throws {
        let fm = FileManager.default
        let folder = target.deletingLastPathComponent()
        let staged = folder.appendingPathComponent(".NimbleCut-Update.app")
        try? fm.removeItem(at: staged)
        do {
            try fm.copyItem(at: app, to: staged)
        } catch {
            throw UpdateError.message("Keine Schreibrechte für „\(folder.path)“.\n\nZieh Nimble Cut stattdessen selbst in den Ordner „Programme“.\n\n\(error.localizedDescription)")
        }
        // Kopie noch einmal prüfen, bevor die Quarantäne fällt und sie die installierte App ersetzt
        guard hasNimbleSignature(staged) else {
            try? fm.removeItem(at: staged)
            throw UpdateError.message(signatureMessage)
        }
        run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", staged.path])   // keine Gatekeeper-Warnung beim Neustart
        if fm.fileExists(atPath: target.path) {
            _ = try fm.replaceItemAt(target, withItemAt: staged)
        } else {
            try fm.moveItem(at: staged, to: target)
        }
    }

    // MARK: Hilfsfunktionen

    /// Prüft die Code-Signatur gegen das Nimble-Zertifikat (alle Dateien im Bundle müssen unverändert sein)
    nonisolated static func hasNimbleSignature(_ app: URL, requirement text: String = requiredSignature) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    private static func findApp(in folder: URL) -> URL? {
        let fm = FileManager.default
        guard let en = fm.enumerator(at: folder, includingPropertiesForKeys: nil,
                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return nil }
        for case let url as URL in en {
            if url.pathExtension == "app" {
                let plist = url.appendingPathComponent("Contents/Info.plist")
                if let info = NSDictionary(contentsOf: plist), info["CFBundleIdentifier"] as? String == bundleID {
                    return url
                }
                en.skipDescendants()
            } else if en.level > 3 {
                en.skipDescendants()
            }
        }
        return nil
    }

    private static func containsSourceCode(_ folder: URL) -> Bool {
        guard let en = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { return false }
        for case let url as URL in en where url.lastPathComponent == "Package.swift" { return true }
        return false
    }

    @discardableResult
    nonisolated static func run(_ tool: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }

    /// Projekte sichern (wie beim Beenden), dann neu starten
    static func relaunch(_ appURL: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", appURL.path]
        try? process.run()
        NSApp.terminate(nil)
    }
}

/// Sucht bei GitHub nach einer neuen Version
@MainActor
final class UpdateCheck: ObservableObject {
    static let shared = UpdateCheck()

    static let repo = "florianstangl/nimble-cut"
    static let releasesPage = URL(string: "https://github.com/\(repo)/releases")!
    private static let latestAPI = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!
    /// Prüfprogramme setzen eine eigene Domäne und schalten das Netz ab
    static var defaults = UserDefaults.standard
    static var networkAllowed = true

    /// Automatisch nach Updates suchen (Standard: an)
    @Published var automatic: Bool {
        didSet { Self.defaults.set(automatic, forKey: "updateCheckAuto") }
    }
    @Published private(set) var busy = false
    /// Neue Version gefunden (automatische Suche) – oben erscheint dann der Knopf „Update“
    @Published private(set) var available: Release?

    private var lastCheck: Date {
        get { Date(timeIntervalSince1970: Self.defaults.double(forKey: "updateLastCheck")) }
        set { Self.defaults.set(newValue.timeIntervalSince1970, forKey: "updateLastCheck") }
    }
    private var skippedVersion: String? {
        get { Self.defaults.string(forKey: "updateSkipVersion") }
        set { Self.defaults.set(newValue, forKey: "updateSkipVersion") }
    }
    private var timer: Timer?

    private init() {
        automatic = Self.defaults.object(forKey: "updateCheckAuto") as? Bool ?? true
    }

    struct Release: Equatable {
        let version: String
        let dmg: URL
        let page: URL
    }

    /// Beim Start: kurz warten, dann stündlich schauen, ob ein Tag vergangen ist
    func start() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in self?.checkIfDue() }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            MainActor.assumeIsolated { UpdateCheck.shared.checkIfDue() }
        }
    }

    private func checkIfDue() {
        guard automatic, Date().timeIntervalSince(lastCheck) > 20 * 3600 else { return }
        Task { await check(manual: false) }
    }

    /// „Nach Updates suchen …“ – meldet sich immer, auch wenn alles aktuell ist
    func checkNow() {
        Task { await check(manual: true) }
    }

    /// Knopf „Update“ in der Leiste
    func offerAvailable() {
        guard let available else { checkNow(); return }
        Task { await offer(available) }
    }

    private func check(manual: Bool) async {
        guard !busy, Self.networkAllowed else { return }
        busy = true
        defer { busy = false }
        let release: Release?
        do {
            release = try await fetchLatest()
        } catch {
            if manual {
                info("Keine Verbindung zu GitHub",
                     "Nimble Cut konnte nicht nachsehen, ob es eine neue Version gibt. Prüfe die Internetverbindung und versuch es später noch einmal.\n\n\(error.localizedDescription)",
                     warning: true)
            }
            return
        }
        lastCheck = Date()
        found(release, manual: manual)
        if manual, let available { await offer(available) }
    }

    /// Ergebnis der Suche übernehmen (auch fürs Prüfprogramm)
    func found(_ release: Release?, manual: Bool) {
        guard let release, Self.isNewer(release.version, than: Updater.currentVersion) else {
            available = nil
            if manual { info("Nimble Cut ist aktuell", "Version \(Updater.currentVersion) ist die neueste.") }
            return
        }
        available = (!manual && release.version == skippedVersion) ? nil : release
    }

    private func offer(_ release: Release) async {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Nimble Cut \(release.version) ist da"
        alert.informativeText = "Installiert ist Version \(Updater.currentVersion).\n\nNimble Cut lädt die neue Version von GitHub, prüft die Signatur, sichert deine Projekte und startet neu."
        alert.addButton(withTitle: "Jetzt installieren")
        alert.addButton(withTitle: "Später")
        alert.addButton(withTitle: "Diese Version überspringen")
        let link = NSButton(title: "Was ist neu? (GitHub)", target: LinkTarget.shared, action: #selector(LinkTarget.open(_:)))
        link.bezelStyle = .inline
        link.isBordered = false
        link.contentTintColor = .linkColor
        LinkTarget.shared.url = release.page
        link.sizeToFit()
        alert.accessoryView = link
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            await download(release)
        case .alertThirdButtonReturn:
            skippedVersion = release.version
            available = nil
        default:
            break
        }
    }

    private func download(_ release: Release) async {
        let progress = ProgressWindow(text: "Nimble Cut \(release.version) wird geladen …")
        let fm = FileManager.default
        do {
            let (temp, response) = try await URLSession.shared.download(from: release.dmg)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                try? fm.removeItem(at: temp)
                throw Updater.UpdateError.message("GitHub hat die Datei nicht geliefert.")
            }
            let file = fm.temporaryDirectory.appendingPathComponent("NimbleCut_v\(release.version)-\(UUID().uuidString).dmg")
            try fm.moveItem(at: temp, to: file)
            progress.close()
            Updater.install(from: file, confirm: false)   // prüft Signatur und Version, ersetzt, startet neu
            try? fm.removeItem(at: file)
        } catch {
            progress.close()
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Download nicht möglich"
            alert.informativeText = "\(error.localizedDescription)\n\nDu kannst die DMG auch selbst laden und über Einstellungen → „Update aus Datei …“ installieren."
            alert.addButton(withTitle: "GitHub öffnen")
            alert.addButton(withTitle: "Schließen")
            if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(release.page) }
        }
    }

    // MARK: GitHub

    private struct APIRelease: Decodable {
        let tag_name: String
        let html_url: String
        let assets: [Asset]
        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
        }
    }

    private func fetchLatest() async throws -> Release? {
        var request = URLRequest(url: Self.latestAPI, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("NimbleCut/\(Updater.currentVersion)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return nil }   // noch kein Release
        guard status == 200 else {
            throw Updater.UpdateError.message("GitHub antwortet nicht wie erwartet (Code \(status)).")
        }
        return try Self.parse(data)
    }

    /// Neuestes Release aus der Antwort von GitHub. Am Release hängen NimbleCut_v<Version>.dmg und dieselbe Datei als
    /// NimbleCut.dmg – bevorzugt die mit Versionsnummer, sonst irgendeine DMG; nur https.
    nonisolated static func parse(_ data: Data) throws -> Release? {
        let api = try JSONDecoder().decode(APIRelease.self, from: data)
        let version = api.tag_name.hasPrefix("v") ? String(api.tag_name.dropFirst()) : api.tag_name
        let dmgs = api.assets.filter { $0.name.lowercased().hasSuffix(".dmg") }
        guard let asset = dmgs.first(where: { $0.name == "NimbleCut_v\(version).dmg" }) ?? dmgs.first,
              let dmg = URL(string: asset.browser_download_url), dmg.scheme == "https",
              let page = URL(string: api.html_url) else { return nil }
        return Release(version: version, dmg: dmg, page: page)
    }

    /// Vergleicht Versionen Stelle für Stelle: 0.10 > 0.9 > 0.1
    nonisolated static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = candidate.split(separator: ".").map { Int($0) ?? 0 }
        let b = current.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    private func info(_ title: String, _ text: String, warning: Bool = false) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        if warning { alert.alertStyle = .warning }
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }
}

/// Ziel für den Link im Hinweisfenster
@MainActor
private final class LinkTarget: NSObject {
    static let shared = LinkTarget()
    var url: URL?
    @objc func open(_ sender: Any?) {
        if let url { NSWorkspace.shared.open(url) }
    }
}

/// Kleines Fenster „wird geladen …“ während des Downloads
@MainActor
private final class ProgressWindow {
    private let panel: NSPanel

    init(text: String) {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 70),
                        styleMask: [.titled, .hudWindow, .utilityWindow], backing: .buffered, defer: false)
        panel.title = "Nimble Cut"
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        let label = NSTextField(labelWithString: text)
        let stack = NSStackView(views: [spinner, label])
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18)
        panel.contentView = stack
        panel.center()
        panel.orderFrontRegardless()
    }

    func close() { panel.close() }
}

/// Abschnitt „Updates“ im Einstellungsfenster
struct UpdateSettingsSection: View {
    @ObservedObject var check: UpdateCheck

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Updates").font(.system(size: 13, weight: .semibold))
            Toggle("Automatisch nach Updates suchen", isOn: $check.automatic)
                .font(.system(size: 12))
            HStack(spacing: 10) {
                Button(check.busy ? "Suche …" : "Jetzt nach Updates suchen") { check.checkNow() }
                    .disabled(check.busy)
                Button("Update aus Datei …") { Updater.chooseAndInstall() }
                Spacer()
                Button("Alle Versionen") { NSWorkspace.shared.open(UpdateCheck.releasesPage) }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.accentColor)
                    .font(.system(size: 11))
            }
            Text("Höchstens einmal am Tag eine Anfrage bei GitHub – ohne Daten über dich oder deine Projekte. Das ist die einzige Verbindung ins Netz. Installiert wird nur, was die Nimble-Signatur trägt.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
    }
}
