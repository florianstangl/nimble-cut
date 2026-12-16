<p align="center">
  <img src="src/Icon/AppIcon.png" width="128" alt="Nimble Cut">
</p>

<h1 align="center">Nimble Cut</h1>
<p align="center"><b>Podcast-Schnitt am Mac – ruhig, einfach, auf Deutsch.</b><br>
Aufnahmen hineinziehen, schneiden, Lautstärke anpassen, als fertige Datei für Spotify &amp; Co. exportieren.
Kostenlos, quelloffen, ohne Account, ohne Tracking.</p>

<p align="center">
  <a href="https://github.com/florianstangl/nimble-cut/releases/latest"><b>⬇︎ Neueste Version laden</b></a>
  · macOS 14 oder neuer · Apple Silicon
</p>

---

## Was Nimble Cut macht

Nimble Cut ist die Schwester-App von [Nimble](https://github.com/florianstangl/nimble): ein Editor für Leute, die
unterwegs mit einem Funkmikro (z. B. DJI Mic, RØDE) oder der Kamera aufnehmen und daraus eine Podcast-Folge machen
wollen – ohne Abo und ohne die Fülle von Audacity.

- **Spuren:** Jede Aufnahme bekommt eine eigene Spur (Stimme oder Musik), Video liefert seinen Ton.
- **Schneiden:** Abspiellinie setzen, **S** schneidet, **⌫** löscht. Der **Magnet** schließt Lücken, ohne dass
  Spuren auseinanderlaufen. Alles lässt sich mit ⌘Z zurücknehmen; die Originaldateien werden nie verändert.
- **Genau hinhören:** Abspiellinie ziehen und langsam mithören, Tempo ¼× bis 2× zum Anhören, Zoom bis zu einzelnen
  Schwingungen.
- **Lautstärke:** Linie im Clip ziehen (bis 400 %), Musik automatisch leiser, solange jemand spricht.
- **Stille kürzen:** lange Pausen zwischen dem Gesprochenen mit einem Klick kürzen – nur auf den Stimmen, die Musik
  läuft weiter.
- **Tempo je Abschnitt:** einzelne Abschnitte schneller oder langsamer (50–200 %), Tonhöhe bleibt.
- **Schloss und Auge** am Spurkopf: Spur sperren oder ausblenden.
- **Export:** M4A (AAC) oder WAV, auf −16 LUFS angeglichen, mit Begrenzer.

## Installieren

1. [`NimbleCut.dmg`](https://github.com/florianstangl/nimble-cut/releases/latest/download/NimbleCut.dmg) laden und
   öffnen, **Nimble Cut** auf **Programme** ziehen.
2. **Beim ersten Start einmalig freischalten** – Nimble Cut ist nicht bei Apple registriert:
   öffnen → Meldung „nicht geöffnet“ → **Fertig** → Systemeinstellungen → **Datenschutz & Sicherheit** → ganz unten
   **Dennoch öffnen**.
3. Notfallweg im Terminal:
   ```
   pkill -9 -x NimbleCut; xattr -cr "/Applications/Nimble Cut.app"; open -a "Nimble Cut"
   ```

### Updates

Nimble Cut sucht höchstens einmal am Tag hier auf GitHub nach einer neuen Version. Gibt es eine, erscheint oben in
der Leiste ein Knopf **Update** – ein Klick lädt sie, prüft die Signatur und startet neu. Von Hand: Menü
**Nimble Cut → Nach Updates suchen …**; abschaltbar in den Einstellungen.

Jede Version ist mit dem Zertifikat „Nimble Signatur“ signiert. Nimble Cut installiert nur Updates mit genau dieser
Signatur – eine veränderte oder fremde Datei wird abgelehnt.

## Datenschutz

Alles bleibt auf deinem Mac. Kein Account, keine Werbung, kein Tracking. Die einzige Verbindung ins Netz ist die
Update-Suche bei GitHub. Details und wie du das selbst prüfst: [SECURITY.md](SECURITY.md).

## Mitentwickeln

Mitmachen ist willkommen – Fehlermeldungen, Ideen und Pull Requests.

- **Fehler oder Idee:** als [Issue](https://github.com/florianstangl/nimble-cut/issues) melden.
  Sicherheitslücken bitte vertraulich, siehe [SECURITY.md](SECURITY.md).
- **Was als Nächstes ansteht:** [ROADMAP.md](ROADMAP.md).
- **Bauen:** Swift mit den Command Line Tools reicht (kein Xcode nötig), macOS 14+.
  ```
  cd src
  bash build.sh                 # baut und signiert lokal → build/Nimble Cut.app
  swift build && .build/debug/NimbleCut --pruefen /tmp/nimblecut-pruefung   # Prüfprogramm
  ```
  Das Prüfprogramm erzeugt eigene Testaufnahmen und prüft Schneiden, Abspielen, Export (Lautheit, Länge) und die
  Zeitleiste mit echten Mausereignissen. Ein Pull Request sollte es grün halten.
- **Regeln für den Code** (Swift-5-Modus, keine SwiftUI-Makros, Aufbau der Dateien): [CLAUDE.md](CLAUDE.md).
- Die Oberfläche ist auf Deutsch; Texte bitte kurz, freundlich und ohne Fachjargon.
- Offizielle Versionen veröffentlicht nur der Besitzer (signiert mit „Nimble Signatur“). Selbst gebaute Fassungen
  sind ad hoc signiert und werden von der Update-Funktion nicht als Update angenommen.

## Lizenz

[MIT](LICENSE) · © Florian Stangl · [leben-offroad.de](https://leben-offroad.de)
