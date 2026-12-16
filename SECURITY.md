# Sicherheit

Nimble Cut ist kostenlos und quelloffen. Hier steht, was die App tut, was sie nicht tut und wie du das selbst
nachprüfen kannst.

## Was Nimble Cut nicht tut

- **Kein Konto, kein Tracking, keine Werbung, keine Analyse.** Es gibt keinen Server, an den Nimble Cut etwas schickt.
- **Deine Aufnahmen bleiben, wo sie sind, und werden nie verändert.** Schnitte, Lautstärke und Tempo stehen nur in der
  Projektdatei (`.nimblecut`). Autosave und Wiederherstellung liegen in `~/Library/Application Support/Nimble Cut`,
  die Wellenform-Vorschau in `~/Library/Caches/de.florian.nimblecut`.
- **Kein Mikrofon.** Nimble Cut nimmt nicht auf und öffnet kein Mikrofon; es spielt nur ab.
- **Nichts nachladen.** Nimble Cut lädt keinen Code aus dem Netz und führt keine fremden Skripte aus.

## Die einzige Verbindung ins Netz

Die Update-Suche, höchstens einmal am Tag:

1. Eine Anfrage an `https://api.github.com/repos/florianstangl/nimble-cut/releases/latest`, ohne Daten über dich,
   deinen Mac oder deine Projekte.
2. Nur wenn du einem Update zustimmst: der Download der neuen DMG von GitHub.

Abschaltbar in den Einstellungen → Updates. Im Quelltext steht sie in
[`Update.swift`](src/Sources/NimbleCut/Update.swift); andere Netzzugriffe gibt es nicht. Prüfen kannst du das mit
einer Suche nach `URLSession` im Ordner `src/Sources`.

## Echtheit einer Version prüfen

- **Signatur:** Jede offizielle Version ist mit dem Zertifikat „Nimble Signatur“ signiert (dasselbe wie bei Nimble).
  Die Update-Funktion installiert nur Dateien mit genau dieser Signatur und der Kennung `de.florian.nimblecut`:
  ```
  codesign -dv --verbose=2 "/Applications/Nimble Cut.app"
  ```
- **Prüfsumme:** In den Release-Notizen steht die SHA-256-Prüfsumme der DMG:
  ```
  shasum -a 256 ~/Downloads/NimbleCut.dmg
  ```
- **Virenscan:** Die Release-Notizen verlinken den Bericht von [VirusTotal](https://www.virustotal.com).
- **Netzwerk selbst beobachten:** Mit einer Firewall wie [LuLu](https://objective-see.org/products/lulu.html)
  (kostenlos) oder Little Snitch siehst du, dass Nimble Cut nur die Update-Suche bei GitHub aufruft.

## Warum Nimble Cut nicht bei Apple registriert ist

Eine Notarisierung kostet 99 € im Jahr für ein Apple-Entwicklerkonto. Für ein kostenloses Werkzeug ist das bewusst
nicht vorgesehen. Deshalb muss man Nimble Cut beim ersten Start einmal unter Systemeinstellungen → Datenschutz &
Sicherheit → „Dennoch öffnen“ freigeben.

## Eine Sicherheitslücke melden

Bitte **nicht** als öffentliches Issue melden, sondern vertraulich:

- auf GitHub unter **Security → Report a vulnerability**
  ([direkt melden](https://github.com/florianstangl/nimble-cut/security/advisories/new)), oder
- über das [Kontaktformular](https://kontakt.leben-offroad.de/kontakt.php).

Unterstützt wird immer die neueste Version.
