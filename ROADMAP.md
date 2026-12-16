# Nimble Cut – Roadmap

Arbeitsreihenfolge von oben nach unten. Erledigtes abhaken und die Version dazuschreiben.

## Phase 1 – Podcast-Grundlage (fertig in 0.1)
- [x] App-Gerüst: Fenster, Bauskript nur mit Command Line Tools, Version 0.1, „Über“-Fenster mit Versionszeile (0.1)
- [x] Import per Ziehen (WAV, M4A, MP3, AIFF, MOV, MP4): mehrere Tonspuren und Musikspur; aus Videodateien nur der Ton (0.1)
- [x] Zeitleiste (NSView): Lineal, Wellenform je Clip (gecacht, Pausen sichtbar), Zoom, Abspiellinie (0.1)
- [x] Abspielen/Anhalten mit Leertaste, Klick ins Lineal springt (0.1)
- [x] Spur-Auswahl: Klick wählt eine Spur, ⌘-Klick mehrere (0.1)
- [x] Schnitt (S) trennt alle gewählten Spuren an der Abspiellinie; Clips auswählen, löschen (⌫), verschieben (Ziehen) (0.1)
- [x] Magnet ein/aus: gelöschte Stellen schließen sich automatisch, sobald an der Stelle keine Spur mehr Ton hat (0.1)
      (so bleiben Spuren immer synchron)
- [x] Lautstärke-Linie direkt im Clip hoch/runter ziehen (0–400 %, über 100 % per eigener Verstärkung) (0.1)
- [x] Rückgängig/Wiederholen (⌘Z/⌘⇧Z) für alles; nicht-destruktiv, Originale bleiben unangetastet (0.1)
- [x] Projekt speichern/öffnen + Autosave, Wiederherstellen nach Absturz (0.1)
- [x] Export: M4A (AAC) und WAV, Lautheit auf ~−16 LUFS angleichen (mit Spitzenbegrenzung) (0.1)
      (kein MP3 – macOS bringt keinen MP3-Encoder mit)
- [x] Prüfprogramm mit erzeugten Testdateien (`say -v Anna`/`-v Markus`, Sinustöne, Videodatei mit Ton) (0.1)
- Import von MP3: vom Besitzer mit echten Dateien bestätigt (0.2).

## Zwischendurch (0.2)
- [x] Leere Zeitleiste zeigt ein großes Plus – Klick öffnet die Dateiauswahl (0.2)
- [x] Einstellungen (Zahnrad, ⌘,): Speicherordner für Projekte und Exporte, Versionszeile im Footer (0.2)
- [x] Neues App-Symbol: Nimbles drei Punkte mit geschwungener Linie in Bernstein (0.2)

## Rückmeldungen aus dem ersten Ausprobieren (0.3)
- [x] Spuren unten am Spurkopf aufziehen (größer, besser lesbar; Einstellung „Spurhöhe“) (0.3)
- [x] Plus-Zeile „Spur hinzufügen“ unter der letzten Spur (0.3)
- [x] Hand über der Lautstärke-Linie flackert beim Abspielen nicht mehr (0.3)
- [x] Magnet einschalten schließt vorhandene Lücken; „Lücken dieser Spur schließen“ am Spurkopf (0.3)
- [x] Alle Funktionen als beschriftete Knöpfe in der oberen Leiste, Spur-Menü per „⋯“ (0.3)

## Rückmeldungen nach 0.3 (0.4)
- [x] Abspiellinie ziehen = Ton läuft langsam mit (Schnittstelle zwischen zwei Wörtern finden) (0.4)
- [x] Feinere Wellenform: Zoom bis zu einzelnen Schwingungen, Lineal in ms; Ansicht dB oder linear (laute MP3s) (0.4)
- [x] Schiebebalken unten, wenn das Projekt länger ist als das Fenster (0.4)
- [x] Stille kürzen nur auf Stimmen-Spuren, Musik bleibt ganz (0.4)
- [x] Spurname dünner und umbrechend, voller Name beim Darüberfahren (0.4)
- [x] Schloss (Spur sperren) und Auge (Spur ausblenden) am Spurkopf (0.4)

## Rückmeldungen nach 0.4 (0.5)
- [x] Abspiellinie ziehen ruckelte (schnell/langsam im Wechsel): eigener Tonweg statt AVPlayer-Tempo (0.5)
- [x] Tempo-Regler zum Anhören, ¼×–2×, Tonhöhe bleibt (0.5)
- [x] Abschnitte schneller/langsamer (50–200 %), auch im Export (0.5)
- [ ] Tempo per Anfasser direkt am Clip ziehen

## Verteilung (0.6)
- [x] Update-Suche wie bei Nimble (GitHub-Releases, Signatur „Nimble Signatur“), Knopf „Update“ in der Leiste (0.6)
- [x] Repo öffentlich, MIT; README, SECURITY.md, Mitentwickeln-Hinweise (0.6)

## Phase 2 – Podcast komfortabel (erst wenn Phase 1 steht und der Besitzer will)
- [ ] Videospur (einfach): Video anzeigen und mitschneiden, Export als MP4 (in Phase 1 bewusst weggelassen)
- [x] Stille kürzen: Pausen länger als X s (auf allen Stimmen still) auf Y s kürzen, Vorschau rot markiert, ein Klick (0.3)
- [ ] Stille kürzen: einzelne Pausen abwählbar
- [ ] Spuren per Wellenform automatisch ausrichten (Kreuzkorrelation; getrennt aufnehmende DJI-Sender + Kamera)
- [ ] Ein-/Ausblenden per Anfasser am Clip
- [x] Musik-Ducking: Musik automatisch leiser, solange gesprochen wird; Stärke einstellbar, Kurve sichtbar (0.3)
- [ ] „Stimme verbessern“: Hochpass, Kompressor, Limiter – ein Schalter je Spur
- [x] Stumm je Spur: Auge am Spurkopf (0.4)
- [ ] Solo je Spur
- [ ] Kapitelmarken (im M4A-Export)

## Phase 3 / später
- [ ] Videospur richtig: mehrere Videospuren, Übergänge, Titel
- [ ] Nimble-Anbindung: Knopf in Nimble prüft per Bundle-ID, ob Nimble Cut installiert ist (sonst Download-Seite);
      „In Nimble Cut öffnen“ für Aufnahmen aus Nimble
- [x] Eigenes GitHub-Repo `florianstangl/nimble-cut` (privat) (0.3)
- [ ] Vor dem Öffentlichstellen: README mit Screenshot, LICENSE (MIT), SECURITY.md
- [x] Release-Ablauf wie bei Nimble: DMG, „Nimble Signatur“, über das Release-Werkzeug (0.3)
- [ ] Update-Suche in der App (wie Nimbles `UpdateCheck`; braucht öffentliche Releases)
