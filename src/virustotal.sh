#!/bin/bash
# Lädt eine Datei zum Virenscan bei VirusTotal hoch und gibt den Link zum Bericht aus.
# Nur mit eigenem (kostenlosem) API-Schlüssel: Umgebungsvariable VIRUSTOTAL_API_KEY
# oder Schlüsselbund-Eintrag „Nimble VirusTotal“ (gemeinsam mit Nimble) (einmalig anlegen, nie in Dateien schreiben):
#   security add-generic-password -s "Nimble VirusTotal" -a nimble -w
# Ohne Schlüssel oder bei einem Fehler gibt das Skript nichts aus – das Release läuft trotzdem weiter.
set -uo pipefail
FILE="$1"
[ -f "$FILE" ] || exit 0
KEY="${VIRUSTOTAL_API_KEY:-}"
[ -n "$KEY" ] || KEY=$(security find-generic-password -s "Nimble VirusTotal" -w 2>/dev/null || true)
[ -n "$KEY" ] || exit 0
SHA=$(shasum -a 256 "$FILE" | cut -d' ' -f1)
# Schlüssel per Kopfzeile aus einer Datei, damit er nicht in der Prozessliste steht
HDR=$(mktemp)
trap 'rm -f "$HDR"' EXIT
printf 'x-apikey: %s\n' "$KEY" > "$HDR"
if curl -sS --fail --max-time 300 -H @"$HDR" --form "file=@$FILE" \
     https://www.virustotal.com/api/v3/files >/dev/null 2>&1; then
  echo "https://www.virustotal.com/gui/file/$SHA"
fi
