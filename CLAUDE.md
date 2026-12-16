# Nimble Cut – Hinweise für Claude Code

Nimble Cut ist die Schwester-App von Nimble: ein ruhiger, einfacher Editor für **Podcast-Schnitt** am Mac (später auch
einfacher Videoschnitt). Aufnahmen von unterwegs (DJI Mic Mini 2S, RØDE, Kamera) hineinziehen, Spuren schneiden,
Lautstärke anpassen, als Datei für Spotify & Co. exportieren. Ersatz für Filmora (Abo endet Mai 2027).
Kein KI-Schnickschnack, nicht so umfangreich wie Audacity. Alles auf Deutsch.

Projektordner `Vibe-Coding/Nimble/NimbleCut` (Quellcode in `src`), eigenes Git-Repo (Branch `main`), Remote `origin` =
`florianstangl/nimble-cut` (**öffentlich** seit 0.6, MIT; README, LICENSE, SECURITY.md im Repo-Wurzelordner). Pushen nur
auf ausdrücklichen Wunsch. Alles hier ist öffentlich lesbar: keine persönlichen Angaben, Schlüssel oder Pfade zu
privaten Daten in Code, Doku oder Commit-Texten. Nimble selbst (`../src`) wird aus diesem Projekt nicht geändert;
Bausteine aus Nimbles Video-Editor werden **kopiert und angepasst**, nicht verlinkt.

## Abweichungen von den Vibecoding-Grundregeln (wie bei Nimble)
- Native macOS-App (Swift, AppKit + SwiftUI) statt Single-File-HTML. Projekte liegen als Datei dort, wo der Nutzer sie
  speichert; Autosave/Wiederherstellung in `~/Library/Application Support/Nimble Cut`, Wellenform-Cache in
  `~/Library/Caches/de.florian.nimblecut`. Ohne Account, ohne Tracking. Einzige Verbindung ins Netz: die Update-Suche
  bei GitHub (wie bei Nimble, abschaltbar); sonst offline.
- Schrift: macOS-Systemschrift (SF) statt Barlow Condensed.
- Footer-Pflicht: Versionszeile unten im Einstellungsfenster (Zahnrad oben rechts bzw. ⌘,) und im Fenster
  „Über Nimble Cut“: „leben-offroad.de · v0.6 · © <Jahr> Leben Offroad“ (Jahr dynamisch). Keine Werbung, kein Banner im
  Arbeitsfenster.
- Originaldateien werden **nie** verändert: Schnitte, Lautstärke, Verschiebungen sind nur Angaben im Projekt.
- Kein Apple-Entwicklerkonto; lokale Signatur (ad hoc oder „Nimble Lokal“, falls vorhanden).

## Farbpalette
- Oberfläche: immer dunkel (`darkAqua`), ruhig. Grund `#1C1C1E`, Spurfläche `#232326`, gewählte Spur `#2A2A2E`,
  Spurköpfe `#19191B` (alles in `Theme.swift`).
- Akzent **Bernstein `#F5A524`**: Abspiellinie, Auswahl, Magnet an, Lautstärke-Linie beim Ziehen.
- Spurfarben (Wellenform): Stimme Sand `#C9B89A`, Musik Salbei `#8FB39A`, später Video Schieferblau `#7A8CA8`.
- App-Symbol (ab 0.2): Graphit-Fläche wie Nimble, darauf Nimbles drei aufsteigende Punkte in Bernstein
  (`#F5A524`→`#FFC85C`, Deckkraft wachsend), verbunden durch eine feine geschwungene Linie entlang Nimbles Bogen
  (`Icon/make_icon.swift` erzeugt Iconset und PNG).
- Leere Zeitleiste: großes Plus in Bernstein (Kreis + Plus) mit „Aufnahmen hinzufügen“ – Klick öffnet die Dateiauswahl.
  Unter der letzten Spur immer eine Zeile „Spur hinzufügen“ (kleines Plus). Ducking-Kurve als Bernstein-Linie in Musikspuren,
  Vorschau „Stille kürzen“ rot (`Theme.missing`).
- Alle Funktionen haben einen beschrifteten Knopf in der oberen Leiste (`BarButton`: Symbol + Wort, eingeschaltet in
  Bernstein) – das Menü oben ist nur zusätzlich da. Spurkopf unten: Auge (ausblenden), Schloss (sperren), „⋯“
  (gleiches Menü wie Rechtsklick); aktiv = Bernstein. Spurname in normaler Schrift, umbrechend (bis 4 Zeilen), voller
  Name als Hinweis. Gesperrte Clips: gestrichelter Bernstein-Rand + Schloss; ausgeblendete Spuren blass.
  Lieber größer und beschriftet als knapp.

## Bauen
- `bash build.sh` → baut mit SwiftPM (nur Command Line Tools, `DEVELOPER_DIR=/Library/Developer/CommandLineTools`),
  legt `build/Nimble Cut.app` an und signiert lokal. Installieren nach /Applications nur auf ausdrücklichen Wunsch.
- Version in `Info.plist`: `CFBundleShortVersionString` im Format `MAJOR.MINOR`, `CFBundleVersion` = Haupt × 1000 +
  Unter × 10 (0.1 → 10, 1.0 → 1000, 1.12 → 1120). Bei jeder maßgeblichen Änderung prüfen und mitcommitten.
- Bundle-ID `de.florian.nimblecut` (Nimble erkennt Nimble Cut später daran – nicht ändern).
- Release vom eigenen Mac über die App „Release“ (`Vibe-Coding/Release-Werkzeug`, Projekt „Nimble Cut“) bzw.
  `src/release-lokal.sh`: prüft `Changelog.json` (Eintrag zur Version Pflicht) und dass `main` auf GitHub genau diesen
  Stand hat, baut, signiert mit **„Nimble Signatur“** (wie Nimble – eine spätere Update-Suche kann dieselbe Signatur
  verlangen), erzeugt die DMG (`Installer/`: Fenster mit Hintergrund aus `hintergrund.py`, `Hilfe.txt`), prüft sie
  und hängt `NimbleCut_v<V>.dmg` + `NimbleCut.dmg` an das Release `v<V>`. VirusTotal nur bei öffentlichem Repo.
  Probelauf ohne Zertifikat/Upload: `RELEASE_PROBE=1 bash release-lokal.sh`. Veröffentlichen nur vom Besitzer.
  Neue Version = `Info.plist` + `Changelog.json` erhöhen und mitcommitten.
- Projektdatei: eine JSON-Datei `.nimblecut` mit Verweisen auf die Originale (absoluter + relativer Pfad zur
  Projektdatei). Neue Felder immer mit `decodeIfPresent` und Standardwert lesen, damit alte Projekte weiter laden.
- Commits mit Trailer `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Wichtige Regeln für den Code (von Nimble übernommen)
- SwiftPM, Swift-5-Sprachmodus, Ziel macOS 14. Linker-Flag `-platform_version macos 14.0 27.0` (sonst kein
  Liquid Glass; zweite Zahl = SDK des Build-Rechners, nie höher). Prüfen: `vtool -show-build <Binary> | grep sdk`.
- **Keine SwiftUI-Makros** (`@State`, `@Observable`, `@FocusState`, `#Preview` …) – mit den Command Line Tools fehlt das
  Makro-Plugin. Stattdessen `ObservableObject`, `@Published`, `@StateObject`, `@ObservedObject`, `Binding(get:set:)`.
- UI-Klassen `@MainActor`; in Timer-/NSEvent-Closures `MainActor.assumeIsolated`, aus Hintergrund `Task { @MainActor in }`.
  Zustandslose Hilfsfunktionen in `@MainActor`-Typen `nonisolated`.
- Lautstärke über 100 % nie per `setVolume` (wirkt > 1 nicht): Verstärkung per `MTAudioProcessingTap` mit sanftem
  Begrenzer, Decke < 1,0; die fertige Mischung im Export noch einmal begrenzen.
- Zeiten immer nach Zeitstempel rechnen, nie nach Ankunft der Stücke. Ton-Formate aus der
  `AudioStreamBasicDescription` lesen, nicht annehmen.
- Angehalten gilt die zuletzt gesetzte Abspielposition, nicht die Meldung des Players.
- AVFoundation-Fehler mit `domain` + `code` weiterreichen. Dateien immer mit passender Endung anlegen.

## Aufbau (src/Sources/NimbleCut)
- `Project.swift` – Datenmodell (`Project` → `Track` → `Clip`, `MediaRef`) und alle Bearbeitungen rein rechnerisch in
  `Edit` (Teilen, Löschen mit Magnet, Verschieben, Lautstärke, Hinzufügen); `History` = ganze Projektstände für ⌘Z.
  Clips liegen in Zeitleisten-Zeit (`start`) mit Stelle in der Datei (`sourceIn`) und Länge; je Clip eine Lautstärke.
  **Magnet** (`Edit.closeGaps`): eine gelöschte Stelle schließt sich nur dort, wo danach *keine* Spur mehr einen Clip
  hat – so laufen Spuren nie auseinander (auf einer Spur allein löschen lässt eine Lücke, mit Hinweis). Magnet
  einschalten und Verschieben mit Magnet schließen genauso alle solchen Lücken (`closeAllGaps`); nur eine Spur
  zusammenschieben geht ausdrücklich über „Lücken dieser Spur schließen“.
- `Media.swift` – Dateien öffnen (`MediaProbe`, von Video nur der Ton), Wellenform (`Peaks`: je 1/200 s Spitze, gröbere
  Stufen × 8; Cache nach Pfad+Größe+Datum in `~/Library/Caches/de.florian.nimblecut/Wellen`), `MediaLibrary` je Projekt.
- `Playback.swift` – `Mixer.build`: eine AVMutableComposition je Projekt (Spur = Tonspur), Lautstärke über
  `AudioGain.parameters` (aus Nimble kopiert, über 100 % per Abgriff). `Transport` = AVPlayer; angehalten gilt die
  zuletzt gesetzte Stelle. Jede Bearbeitung baut die Vorschau neu, Ziehen der Lautstärke tauscht nur die Mischung.
- `Loudness.swift` – `LoudnessMeter` (ITU-R BS.1770, 48 kHz) und `Limiter` (Vorausschau 5 ms, Decke −1 dBFS).
- `Export.swift` – zwei Durchgänge: Mischung messen, dann mit Verstärkung auf −16 LUFS + Begrenzer schreiben
  (M4A AAC 192 kbit/s oder WAV 24 Bit, 48 kHz Stereo). Abbrechen löscht die halbe Datei. Kein MP3 (kein Kodierer in macOS).
- `ProjectModel.swift` – ein offenes Projekt: `change {}` = ein ⌘Z-Schritt, `beginLive/live/endLive` fürs Ziehen,
  Auswahl (Spuren + Clips), Import, Sichern/Öffnen (absoluter + relativer Pfad), Autosave: gesicherte Projekte in
  ihre Datei, unbenannte nach `~/Library/Application Support/Nimble Cut/Wiederherstellen` (öffnen sich beim Start wieder).
- `TimelineView.swift` – Zeitleiste als NSView (Lineal, Spurköpfe, Clips, dB-Wellenform, Lautstärke-Linie, Einrasten
  mit Magnet, Ziehen und Ablegen); Abspiellinie als eigene Unteransicht (`PlayheadView`), damit Abspielen nicht die
  Wellen neu zeichnet. Tasten ohne ⌘ in `handleKey` (Leertaste, S, ⌫, M, ←/→, esc). Mauszeiger nur über
  Zeiger-Bereiche (`resetCursorRects`, neu in `viewWillDraw`) – `NSCursor.set` im Mausweg flackerte beim Abspielen.
  Spurhöhe: Unterkante greifen (alle Spuren gleich hoch, `AppSettings.trackHeight`), Schrift im Spurkopf wächst mit.
  Abspiellinie ziehen (Lineal, ±6 pt um die Linie, freie Stelle, gesperrter Clip) = `Transport.beginScrub/scrub/endScrub`:
  Linie steht an der Maus; der Ton kommt **nicht** vom AVPlayer (der ruckelt bei Tempo-Wechseln), sondern aus
  `ScrubEngine` (`Scrub.swift`): AVAudioEngine + AVAudioSourceNode (nur Ausgabe, nie `inputNode`) liest die fertige
  Mischung ±6 s um die Linie (`Exporter.renderRange`, im Hintergrund, angehalten schon vorab) mit gleitender
  Geschwindigkeit (Abstand/0,08 s, bis ±3×, rückwärts möglich, steht die Maus = ausblenden). Im Prüfprogramm
  `ScrubEngine.offline` (manuelles Rendern, keine Tonausgabe).
  Wellenform: bis 400 pt/s Spitzen (1/200 s), darüber echte Tonwerte (`SampleSlice`, im Hintergrund gelesen,
  `MediaLibrary.slice`), Zoom bis 24 000 pt/s, Lineal dann in Millisekunden. Höhe nach `AppSettings.waveScale`
  (dB oder linear). Schiebebalken unten (`TimelineScrollBar`), nur wenn das Projekt nicht ins Fenster passt.
- `EditorWindow.swift` – Fenster (`EditorWindow` leitet Tasten ohne ⌘ an die Zeitleiste, außer in Textfeldern),
  obere Leiste/Statuszeile (SwiftUI), Export-Dialog, Menübefehle über die Responder-Kette (`cut…:`).
- `Automation.swift` – `Speech.ranges` (Sprache aus den Wellenform-Spitzen der Stimmen-Spuren, kurze Lücken überbrückt),
  `Ducking.curve` → `DuckCurve` (Musik −15 dB unter Sprache, Vorlauf 0,35 s, Rückkehr 0,9 s; je Projekt `ducking`/
  `duckingDB`), `Pauses.find` (Pausen zwischen dem ersten und letzten Wort, auf allen Stimmen still; Intro/Abspann bleiben).
  Herausschneiden über `Edit.removeTime(only:)` nur auf den Stimmen-Spuren (gemeinsam), Musik läuft weiter.
  Die Mischung nimmt Lautstärke-Verläufe (`AudioGain.Segment`).
- Tempo: `Transport.playbackRate` (¼×–2×, nur Anhören, Tonhöhe bleibt: `.spectral`). Je Clip `speed` (0,5–2, Sekunden
  der Datei je Sekunde Zeitleiste): `length` bleibt Zeitleisten-Länge, `sourceOut = sourceIn + length × speed`,
  Datei-Stelle immer über `Clip.source(at:)`. Mischung: Stück einfügen, dann `scaleTimeRange`; Player-Item und
  Export-Leser mit `audioTimePitchAlgorithm = .spectral`. `Edit.setSpeed` lässt Dahinterliegendes auf derselben Spur
  mitrücken (Magnet an: danach `closeAllGaps`). Gestreckte Stücke lassen den Leser über das Ende hinauslaufen –
  Export und `renderRange` kappen auf die gewünschte Länge.
- Spur `locked` (Schloss): alle `Edit`-Funktionen lassen gesperrte Spuren unverändert; der Magnet schließt eine Lücke nur,
  wenn dahinter keine gesperrte Spur Clips hat (sonst liefen Spuren auseinander). Spur `hidden` (Auge): nicht in der
  Zusammenstellung (Abspielen und Export), zählt nicht als Sprache (Ducking, Pausen).
- `Settings.swift` – `AppSettings` (UserDefaults; Spurhöhe für alle Spuren, Speicherordner, Standard Dokumente/Nimble Cut, den „Sichern unter“
  und „Exportieren“ vorschlagen, wird erst beim Sichern angelegt), Einstellungsfenster mit Footer-Zeile. Prüfprogramme
  setzen `AppSettings.shared` auf eine eigene UserDefaults-Domäne.
- `Update.swift` – aus Nimble kopiert: `UpdateCheck` (GitHub-Releases von `florianstangl/nimble-cut`, höchstens einmal am
  Tag, abschaltbar; gefunden → Bernstein-Knopf „Update X“ in der Leiste statt Fenster beim Schneiden; von Hand über
  Menü/Einstellungen) und `Updater` (DMG/ZIP/App → Kennung `de.florian.nimblecut` + Signatur „Nimble Signatur“
  prüfen → neben die App kopieren, erneut prüfen, ersetzen, neu starten; Beenden sichert die Projekte). Das Release
  muss `NimbleCut_v<V>.dmg` tragen. Prüfprogramm: ohne Netz (`UpdateCheck.networkAllowed = false`, eigene Domäne).
- `App.swift` – Start, Wiederherstellung, Öffnen, Menüs, „Über Nimble Cut“ (Footer-Zeile). `main.swift` startet die App
  bzw. im Debug-Build das Prüfprogramm.

## Prüfprogramme
- `swift build && .build/debug/NimbleCut --pruefen <Ordner>` (nur Debug-Build, `SelfTest.swift`): erzeugt Testdateien
  (Anna als DJI-artiges WAV 48 kHz/24 Bit Stereo, Markus als M4A, Sinuston 44,1 kHz, MP4 mit Bild und Ton), prüft Import,
  Wellenform/Pausen, Abspielen, Klick/Ziehen/Tasten an der echten Zeitleiste, Magnet, ⌘Z/⌘⇧Z über alles,
  Sichern/verschobener Ordner/Autosave/Wiederherstellung, Lautstärke im Export (±6 dB gemessen) und −16 LUFS/Spitze/Länge
  von M4A und WAV. Legt `zeitleiste.png` ab. Alle Ordner (Support, Cache) liegen dabei im Prüfordner.
- Testdateien selbst erzeugen: `say -v Anna` / `say -v Markus` (nicht „Eddy“), Sinustöne lückenlos, Videos mit
  `AVAssetWriter` (`expectsMediaDataInRealTime = true` oder verschränkt füttern).
- Nie das echte Mikrofon öffnen, nie echte Nutzerdaten oder die installierte Nimble-App anfassen.
- Prüfprogramm nur nach erfolgreichem Build starten (`if swift build …; then …; fi`, Exit-Code prüfen).
- Async: `Task { …; exit(0) }` + `RunLoop.main.run()`, keine Semaphore auf dem Haupt-Thread; `setvbuf(stdout, nil, _IONBF, 0)`.
- Mausereignisse direkt an `view.mouseDown/…` geben statt `window.sendEvent` an ein inaktives Fenster.

## Fehlerarchiv
Behobene Fehler als Muster in `/Users/flo/Downloads/Vibe-Coding/fehlerarchiv.md` eintragen (Regel + Begründung).

## Roadmap
`ROADMAP.md` – Phasen und offene Punkte in Arbeitsreihenfolge. Erledigtes abhaken und die Version dazuschreiben.

## Vorlieben des Besitzers
- Ruhige Oberfläche, weiche Animationen, kein Gezappel. Bedienung direkt in der Zeitleiste statt in Menüs.
- Erst ausliefern, wenn es baut und im Prüfprogramm nachgewiesen ist.
