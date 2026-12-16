import AppKit

setvbuf(stdout, nil, _IONBF, 0)
let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }

#if DEBUG
// Prüfprogramm: NimbleCut --pruefen <Ordner>  (nur im Debug-Build)
if let i = CommandLine.arguments.firstIndex(of: "--pruefen") {
    let folder = CommandLine.arguments.count > i + 1 ? CommandLine.arguments[i + 1] : NSTemporaryDirectory() + "NimbleCutPruefung"
    app.setActivationPolicy(.accessory)
    MainActor.assumeIsolated { SelfTest.start(folder: URL(fileURLWithPath: folder)) }
    app.run()
}
#endif

app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
