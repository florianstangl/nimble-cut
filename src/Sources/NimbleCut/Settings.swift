import AppKit
import SwiftUI

/// Einstellungen von Nimble Cut (UserDefaults). Bisher: der Speicherordner, den „Sichern unter“ und „Exportieren“
/// vorschlagen. Prüfprogramme setzen `shared` auf eine eigene Instanz mit eigener Domäne.
@MainActor
final class AppSettings: ObservableObject {
    static var shared = AppSettings()

    private let defaults: UserDefaults
    private static let saveFolderKey = "saveFolder"

    /// Standard: Dokumente/Nimble Cut (wird erst angelegt, wenn wirklich etwas gesichert wird)
    nonisolated static var defaultSaveFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Nimble Cut", isDirectory: true)
    }

    @Published private(set) var saveFolder: URL
    /// Höhe jeder Spur in Punkten (unten am Spurkopf aufziehen)
    @Published private(set) var trackHeight: Double
    static let trackHeightRange = 60.0...320.0
    static let defaultTrackHeight = 92.0
    private static let trackHeightKey = "trackHeight"
    /// Höhe der Wellenform: dB (leise Stellen gut sichtbar) oder linear (laute Musik zeigt ihren Verlauf)
    @Published private(set) var waveScale: WaveScale
    private static let waveScaleKey = "waveScale"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let h = defaults.double(forKey: Self.trackHeightKey)
        trackHeight = h > 0 ? min(max(h, Self.trackHeightRange.lowerBound), Self.trackHeightRange.upperBound) : Self.defaultTrackHeight
        waveScale = defaults.string(forKey: Self.waveScaleKey).flatMap(WaveScale.init(rawValue:)) ?? .db
        if let path = defaults.string(forKey: Self.saveFolderKey), !path.isEmpty {
            saveFolder = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            saveFolder = Self.defaultSaveFolder
        }
    }

    func setTrackHeight(_ h: Double) {
        let v = min(max(h.rounded(), Self.trackHeightRange.lowerBound), Self.trackHeightRange.upperBound)
        guard v != trackHeight else { return }
        trackHeight = v
        defaults.set(v, forKey: Self.trackHeightKey)
    }

    func setWaveScale(_ scale: WaveScale) {
        guard scale != waveScale else { return }
        waveScale = scale
        defaults.set(scale.rawValue, forKey: Self.waveScaleKey)
    }

    var isDefaultSaveFolder: Bool { saveFolder.standardizedFileURL == Self.defaultSaveFolder.standardizedFileURL }

    func setSaveFolder(_ url: URL) {
        let folder = url.standardizedFileURL
        guard folder != saveFolder.standardizedFileURL else { return }
        saveFolder = folder
        defaults.set(folder.path, forKey: Self.saveFolderKey)
    }

    func resetSaveFolder() {
        defaults.removeObject(forKey: Self.saveFolderKey)
        if !isDefaultSaveFolder { saveFolder = Self.defaultSaveFolder }
    }

    /// Ordner für Sichern-/Export-Fenster. Fehlt er, wird er angelegt; klappt das nicht (z. B. Laufwerk fehlt),
    /// nil – dann nimmt macOS den zuletzt benutzten Ordner.
    func usableSaveFolder() -> URL? {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: saveFolder.path, isDirectory: &isDir) { return isDir.boolValue ? saveFolder : nil }
        do {
            try FileManager.default.createDirectory(at: saveFolder, withIntermediateDirectories: true)
            return saveFolder
        } catch {
            return nil
        }
    }

    /// Lesbarer Pfad mit ~ statt /Users/<name>
    var saveFolderDisplay: String { (saveFolder.path as NSString).abbreviatingWithTildeInPath }
}

// MARK: - Fenster

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static var shared: SettingsWindowController?

    static func show() {
        let c = shared ?? SettingsWindowController()
        shared = c
        c.window?.center()
        c.showWindow(nil)
        c.window?.makeKeyAndOrderFront(nil)
    }

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 640),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Einstellungen"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Theme.background
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentView = NSHostingView(rootView: SettingsView(settings: AppSettings.shared, actions: SettingsActions(
            choose: { [weak window] in Self.chooseFolder(for: window) },
            reveal: {
                if let folder = AppSettings.shared.usableSaveFolder() { NSWorkspace.shared.open(folder) }
            },
            reset: { AppSettings.shared.resetSaveFolder() })))
        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func chooseFolder(for window: NSWindow?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Auswählen"
        panel.message = "Hier schlägt Nimble Cut neue Projekte und Exporte vor."
        panel.directoryURL = AppSettings.shared.usableSaveFolder()
        panel.beginSheetModal(for: window) { r in
            guard r == .OK, let url = panel.url else { return }
            AppSettings.shared.setSaveFolder(url)
        }
    }
}

struct SettingsActions {
    var choose: () -> Void
    var reveal: () -> Void
    var reset: () -> Void
}

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    let actions: SettingsActions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Speicherordner").font(.system(size: 13, weight: .semibold))
                HStack(spacing: 10) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(Theme.accentColor)
                    Text(settings.saveFolderDisplay)
                        .font(.system(size: 12))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(settings.saveFolder.path)
                    Spacer(minLength: 8)
                    Button("Ändern …") { actions.choose() }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: Theme.lane)))
                Text("Hier schlägt Nimble Cut neue Projekte und Exporte vor. Deine Aufnahmen bleiben, wo sie sind.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 14) {
                    Button("Im Finder zeigen") { actions.reveal() }
                    if !settings.isDefaultSaveFolder {
                        Button("Zurücksetzen auf Dokumente/Nimble Cut") { actions.reset() }
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accentColor)
                .font(.system(size: 11))
            }
            .padding(20)

            VStack(alignment: .leading, spacing: 8) {
                Text("Spurhöhe").font(.system(size: 13, weight: .semibold))
                HStack(spacing: 10) {
                    Image(systemName: "rectangle.compress.vertical").foregroundStyle(.secondary)
                    Slider(value: Binding(get: { settings.trackHeight }, set: { settings.setTrackHeight($0) }),
                           in: AppSettings.trackHeightRange)
                    Image(systemName: "rectangle.expand.vertical").foregroundStyle(.secondary)
                    Text("\(Int(settings.trackHeight)) pt").font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .trailing)
                }
                Text("Geht auch direkt in der Zeitleiste: unten am Spurkopf greifen und nach unten ziehen.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)

            VStack(alignment: .leading, spacing: 8) {
                Text("Wellenform").font(.system(size: 13, weight: .semibold))
                Picker("", selection: Binding(get: { settings.waveScale }, set: { settings.setWaveScale($0) })) {
                    ForEach(WaveScale.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(settings.waveScale.hint)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)

            UpdateSettingsSection(check: UpdateCheck.shared)

            Spacer(minLength: 0)

            SettingsFooter()
        }
        .frame(width: 520, height: 640)
        .background(Color(nsColor: Theme.background))
        .environment(\.colorScheme, .dark)
    }
}

/// Footer-Zeile (Vibecoding-Pflicht): Blog-Link · Version · © Jahr
struct SettingsFooter: View {
    var body: some View {
        HStack(spacing: 6) {
            Button("leben-offroad.de") { NSWorkspace.shared.open(URL(string: "https://leben-offroad.de")!) }
                .buttonStyle(.plain)
                .onHover { inside in (inside ? NSCursor.pointingHand : NSCursor.arrow).set() }
            Text("·")
            Text("v\(AppDelegate.version)")
            Text("·")
            Text("© \(String(Calendar.current.component(.year, from: Date()))) Leben Offroad")
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color(nsColor: Theme.header))
    }
}

/// Höhe der Wellenform
enum WaveScale: String, CaseIterable, Sendable {
    case db, linear

    var title: String { self == .db ? "Leise Stellen betonen (dB)" : "Lautstärke-Verlauf (linear)" }
    var hint: String {
        self == .db ? "Gut für Sprache: Pausen und leises Sprechen sind klar zu sehen. Laute Musik wirkt dafür wie ein Block."
                    : "Gut für laute Musik und fertig gemischte Dateien: Höhen und Tiefen der Lautstärke werden sichtbar."
    }

    /// Höhe 0…1 für einen Betrag 0…1 (nach Clip-Lautstärke)
    func height(_ v: Float) -> CGFloat {
        guard v > 0.0001 else { return 0 }
        switch self {
        case .db: return CGFloat(min(1, max(0, (20 * log10(Double(v)) + 48) / 48)))
        case .linear: return CGFloat(min(1, v))
        }
    }
}
