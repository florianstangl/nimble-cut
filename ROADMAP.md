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
- Offen aus Phase 1: Import von MP3 ist eingebaut, aber nicht mit einer echten MP3-Datei geprüft (macOS kann keine MP3
  erzeugen) – beim ersten echten Podcast-Import einmal gegenprüfen.

## Zwischendurch (0.2)
- [x] Leere Zeitleiste zeigt ein großes Plus – Klick öffnet die Dateiauswahl (0.2)
- [x] Einstellungen (Zahnrad, ⌘,): Speicherordner für Projekte und Exporte, Versionszeile im Footer (0.2)
- [x] Neues App-Symbol: Nimbles drei Punkte mit geschwungener Linie in Bernstein (0.2)

## Phase 2 – Podcast komfortabel (erst wenn Phase 1 steht und der Besitzer will)
- [ ] Videospur (einfach): Video anzeigen und mitschneiden, Export als MP4 (in Phase 1 bewusst weggelassen)
- [ ] Pausen finden: leiser als Schwelle länger als X s; bei mehreren Spuren nur, wenn alle still sind.
      Farbig markieren, einzeln abwählbar, ein Klick schneidet alle heraus
- [ ] Spuren per Wellenform automatisch ausrichten (Kreuzkorrelation; getrennt aufnehmende DJI-Sender + Kamera)
- [ ] Ein-/Ausblenden per Anfasser am Clip
- [ ] Musik-Ducking (Musik leiser, solange gesprochen wird)
- [ ] „Stimme verbessern“: Hochpass, Kompressor, Limiter – ein Schalter je Spur
- [ ] Solo/Stumm je Spur
- [ ] Kapitelmarken (im M4A-Export)

## Phase 3 / später
- [ ] Videospur richtig: mehrere Videospuren, Übergänge, Titel
- [ ] Nimble-Anbindung: Knopf in Nimble prüft per Bundle-ID, ob Nimble Cut installiert ist (sonst Download-Seite);
      „In Nimble Cut öffnen“ für Aufnahmen aus Nimble
- [ ] Eigenes GitHub-Repo, Release-Ablauf wie bei Nimble (DMG, Signatur, Update-Suche)
