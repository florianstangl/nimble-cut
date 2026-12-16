#!/bin/bash
# Release von Nimble Cut vom eigenen Mac – nach dem Muster von Nimbles release-lokal.sh.
# Bauen, mit „Nimble Signatur“ signieren (wie Nimble, damit eine spätere Update-Suche dieselbe Signatur prüfen kann),
# DMG erzeugen, prüfen und als Release v<Version> mit NimbleCut_v<Version>.dmg + NimbleCut.dmg veröffentlichen.
#
#   bash release-lokal.sh                      Zertifikat „Nimble Signatur“ aus dem Schlüsselbund (Normalfall)
#   bash release-lokal.sh ~/…/Nimble-Signatur.p12   Zertifikat aus der Datei (Passwort wird abgefragt)
#
# Normalweg ist die App „Release“ (Vibe-Coding/Release-Werkzeug): Projekt „Nimble Cut“ wählen.
# Probelauf ohne Zertifikat und ohne Hochladen: RELEASE_PROBE=1 bash release-lokal.sh
set -euo pipefail
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Library/Developer/CommandLineTools}"

REPO="florianstangl/nimble-cut"
APP_NAME="Nimble Cut"
BUNDLE_ID="de.florian.nimblecut"
CERT_HASH="1928a7bc77ccd2b098f69178b3f0de7eb4a3dd89"   # Wurzel von „Nimble Signatur“ (wie bei Nimble)
PROBE="${RELEASE_PROBE:-${NIMBLE_PROBE:-0}}"
P12="${1:-}"
REQ="identifier \"$BUNDLE_ID\" and certificate root = H\"$CERT_HASH\""
TOP="$(git rev-parse --show-toplevel)"

fail() { echo "❌ $*" >&2; exit 1; }

# ── Vorab prüfen ─────────────────────────────────────────────
V=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist)
echo "$APP_NAME $V"
python3 - "$V" <<'PY' || fail "Changelog.json: Eintrag für Version $V fehlt oder ist fehlerhaft"
import json, sys
v = sys.argv[1]
e = next(e for e in json.load(open("Changelog.json")) if e["version"] == v)
assert e["items"] and all(i["type"] in ("neu", "besser", "behoben") and i["text"] for i in e["items"])
PY

git fetch -q origin main || [ "$PROBE" = 1 ] || fail "GitHub nicht erreichbar."
TARGET=$(git rev-parse origin/main)
# Gebaut wird genau der veröffentlichte Stand: Quellcode muss mit main übereinstimmen.
# (neue, noch nicht eingecheckte Dateien zählen mit – git diff allein sieht sie nicht)
SRC_PATHS=(Sources Package.swift Info.plist Changelog.json Installer Icon)
if ! git diff --quiet "$TARGET" -- "${SRC_PATHS[@]}" || [ -n "$(git ls-files --others --exclude-standard -- "${SRC_PATHS[@]}")" ]; then
  [ "$PROBE" = 1 ] || fail "Der Quellcode hier weicht von main ab. Erst nach main pushen."
  echo "ℹ️  Probelauf: Stand hier ist noch nicht auf main – gebaut wird der Stand hier."
elif [ "$(git show "$TARGET:./Info.plist" | plutil -extract CFBundleShortVersionString raw -)" != "$V" ]; then
  fail "Auf main steht eine andere Version als $V."
fi

GH=$(command -v gh || echo "$HOME/.local/bin/gh")
[ -x "$GH" ] || fail "GitHub-Programm „gh“ fehlt (brew install gh, dann gh auth login)."
if [ "$PROBE" != 1 ]; then
  "$GH" auth status >/dev/null 2>&1 || fail "Bei GitHub nicht angemeldet: gh auth login"
  if "$GH" release view "v$V" -R "$REPO" >/dev/null 2>&1; then
    fail "Release v$V gibt es schon – erst Version und Changelog.json erhöhen."
  fi
  if [ -n "$P12" ]; then
    [ -f "$P12" ] || fail "Zertifikatsdatei nicht gefunden: $P12"
  else
    IDENT=$(security find-identity -p codesigning | awk '/"Nimble Signatur"/ {print $2; exit}')
    [ -n "$IDENT" ] || fail "Zertifikat „Nimble Signatur“ ist nicht im Schlüsselbund. In der App „Release“ → „Zertifikat einrichten“ (einmalig) oder die .p12 angeben: bash release-lokal.sh ~/…/Nimble-Signatur.p12"
  fi
fi

# ── Bauen ────────────────────────────────────────────────────
echo "🔨 Baue (Release, Apple Silicon) …"
swift build -c release --arch arm64 2>&1 | tail -3
BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"
mkdir -p build
APP="build/$APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/NimbleCut" "$APP/Contents/MacOS/NimbleCut"
cp Info.plist "$APP/Contents/Info.plist"
iconutil -c icns Icon/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

# ── Signieren (mit .p12: eigener, vorübergehender Schlüsselbund – der normale bleibt unberührt) ──
if [ "$PROBE" = 1 ]; then
  echo "⚠️  Probelauf: nur ad hoc signiert"
  codesign --force --deep --sign - "$APP"
elif [ -z "$P12" ]; then
  echo "✍️  Signiere mit Nimble Signatur (Schlüsselbund – macOS fragt evtl. einmal: „Immer erlauben“)"
  codesign --force --deep --sign "$IDENT" "$APP"
  codesign -v -R="$REQ" "$APP" || fail "Signatur passt nicht zu „Nimble Signatur“."
else
  read -r -s -p "🔑 Passwort für das Zertifikat: " CERT_PW; echo
  KC="$PWD/build/nimblecut-release.keychain-db"
  KPW=$(openssl rand -hex 12)
  OLD_KCS=$(security list-keychains -d user | tr -d '"')
  cleanup() { security list-keychains -d user -s $OLD_KCS 2>/dev/null || true; security delete-keychain "$KC" 2>/dev/null || true; }
  trap cleanup EXIT
  security delete-keychain "$KC" 2>/dev/null || true
  security create-keychain -p "$KPW" "$KC"
  security set-keychain-settings -lut 3600 "$KC"
  security unlock-keychain -p "$KPW" "$KC"
  security import "$P12" -k "$KC" -P "$CERT_PW" -T /usr/bin/codesign >/dev/null || fail "Zertifikat ließ sich nicht laden (Passwort?)"
  unset CERT_PW
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KPW" "$KC" >/dev/null
  security list-keychains -d user -s "$KC" $OLD_KCS
  IDENT=$(security find-identity -p codesigning "$KC" | awk '/Nimble Signatur/ {print $2; exit}')
  [ -n "$IDENT" ] || fail "In der .p12 steckt kein Zertifikat „Nimble Signatur“."
  echo "✍️  Signiere mit Nimble Signatur"
  codesign --force --deep --keychain "$KC" --sign "$IDENT" "$APP"
  codesign -v -R="$REQ" "$APP" || fail "Signatur passt nicht zu „Nimble Signatur“."
fi
codesign --verify --verbose "$APP"

# ── DMG ──────────────────────────────────────────────────────
echo "📦 Erzeuge DMG …"
mkdir -p Fertig
OUT="$PWD/Fertig/NimbleCut_v$V.dmg"
tiffutil -cathidpicheck Installer/dmg-hintergrund.png Installer/dmg-hintergrund@2x.png -out build/hintergrund.tiff
# dmgbuild in eigener Umgebung unter build/ (nichts wird systemweit installiert)
[ -x build/venv/bin/python3 ] || python3 -m venv build/venv
build/venv/bin/python3 -c "import dmgbuild" 2>/dev/null || build/venv/bin/pip install --quiet dmgbuild
EXTRA="$PWD/build/extra"
rm -rf "$EXTRA" && mkdir -p "$EXTRA"
cp Installer/Hilfe.txt "$EXTRA/"
swift Installer/icons.swift "$EXTRA/Hilfe.txt" questionmark 0.34 8E8E93
for try in 1 2 3; do
  rm -f "$OUT"
  if build/venv/bin/python3 -m dmgbuild -s Installer/dmg-settings.py \
      -D app="$PWD/$APP" -D bg="$PWD/build/hintergrund.tiff" -D extra="$EXTRA" \
      --detach-retries 10 "$APP_NAME $V" "$OUT" >/dev/null; then break; fi
  echo "dmgbuild Versuch $try fehlgeschlagen – neuer Versuch"
  sleep 5
done
[ -f "$OUT" ] || fail "DMG wurde nicht erzeugt."

# ── DMG prüfen: unbeschädigt, richtige App, richtige Signatur ──
echo "🔍 Prüfe DMG …"
hdiutil verify "$OUT" >/dev/null 2>&1 || fail "DMG ist beschädigt."
MNT=$(mktemp -d)
hdiutil attach -nobrowse -readonly -mountpoint "$MNT" "$OUT" >/dev/null
DMG_V=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$MNT/$APP_NAME.app/Contents/Info.plist" 2>/dev/null || echo "?")
if [ "$PROBE" = 1 ]; then codesign --verify "$MNT/$APP_NAME.app" && SIG_OK=1 || SIG_OK=0
else codesign -v -R="$REQ" "$MNT/$APP_NAME.app" && SIG_OK=1 || SIG_OK=0; fi
hdiutil detach "$MNT" -quiet; rmdir "$MNT" 2>/dev/null || true
[ "$DMG_V" = "$V" ] || fail "In der DMG steckt Version $DMG_V statt $V."
[ "$SIG_OK" = 1 ] || fail "App in der DMG ist nicht richtig signiert."
echo "✅ DMG in Ordnung: $APP_NAME $V, $(du -h "$OUT" | cut -f1)"

if [ "$PROBE" = 1 ]; then
  echo "Probelauf fertig – nichts hochgeladen. DMG: $OUT"
  exit 0
fi

# ── Veröffentlichen ──────────────────────────────────────────
python3 - "$V" > build/changes.md <<'PY'
import json, sys
v = sys.argv[1]
e = next(x for x in json.load(open("Changelog.json")) if x["version"] == v)
labels = {"neu": "Neu", "besser": "Verbessert", "behoben": "Behoben"}
print("**Was ist neu**")
if e.get("summary"):
    print(e["summary"])
print()
for i in e["items"]:
    print(f"- {labels[i['type']]}: {i['text']}")
PY
cat > build/notes.md <<EOF
## $APP_NAME $V – Podcast-Schnitt am Mac

$(cat build/changes.md)

**Installieren**
1. \`NimbleCut_v$V.dmg\` herunterladen und öffnen.
2. Nimble Cut auf „Programme“ ziehen (eine ältere Fassung ersetzen – Projekte und Einstellungen bleiben).

**Beim ersten Start einmalig freischalten** – Nimble Cut ist nicht bei Apple registriert:
Nimble Cut öffnen → „Fertig“ → Systemeinstellungen → Datenschutz & Sicherheit → ganz unten „Dennoch öffnen“ → bestätigen.

Notfallweg im Terminal:
\`\`\`
pkill -9 -x NimbleCut; xattr -cr "/Applications/Nimble Cut.app"; open -a "Nimble Cut"
\`\`\`

Kostenlos, ohne Account, ohne Tracking. Alles bleibt auf deinem Mac – deine Originaldateien werden nie verändert.
EOF
cp "$OUT" Fertig/NimbleCut.dmg

VIS=$("$GH" repo view "$REPO" --json visibility -q .visibility 2>/dev/null || echo "?")
read -r -p "🚀 Release v$V jetzt auf GitHub veröffentlichen? (j/n) " OK
[ "$OK" = "j" ] || { echo "Abgebrochen – nichts hochgeladen. DMG liegt unter $OUT"; exit 0; }
SHA=$(shasum -a 256 "$OUT" | cut -d' ' -f1)
# VirusTotal nur bei öffentlichem Repo: hochgeladene Dateien sind dort für andere abrufbar.
VT=""
[ "$VIS" = "PUBLIC" ] && VT=$(bash ./virustotal.sh "$OUT")
{
  echo
  echo "**Echtheit prüfen**"
  echo "- SHA-256 von \`NimbleCut_v$V.dmg\`: \`$SHA\` – vergleichen mit \`shasum -a 256 NimbleCut_v$V.dmg\`"
  [ -n "$VT" ] && echo "- Virenscan: [Bericht bei VirusTotal]($VT)"
  [ -f "$TOP/SECURITY.md" ] && echo "- Was Nimble Cut tut und nicht tut: [SECURITY.md](https://github.com/$REPO/blob/main/SECURITY.md)"
  true
} >> build/notes.md
if [ -n "$VT" ]; then echo "🛡  VirusTotal: $VT"
elif [ "$VIS" != "PUBLIC" ]; then echo "ℹ️  Repo ist privat – kein VirusTotal-Scan, nur die Prüfsumme steht in den Notizen."
else echo "ℹ️  Kein VirusTotal-Schlüssel – nur die Prüfsumme steht in den Notizen."; fi
"$GH" release create "v$V" "$OUT" Fertig/NimbleCut.dmg -R "$REPO" --title "$APP_NAME $V" --target "$TARGET" \
  --notes-file build/notes.md
# Hochgeladene Dateien gegenprüfen (gleiche Größe wie geprüfte DMG) und Kopie im Projektordner ablegen
SIZE=$(stat -f%z "$OUT")
for name in "NimbleCut_v$V.dmg" NimbleCut.dmg; do
  UP=$("$GH" release view "v$V" -R "$REPO" --json assets -q ".assets[] | select(.name==\"$name\") | .size")
  [ "$UP" = "$SIZE" ] || fail "$name auf GitHub hat $UP Byte statt $SIZE – bitte das Release prüfen."
done
cp "$OUT" "$TOP/NimbleCut_v$V.dmg"
echo "✅ Veröffentlicht: https://github.com/$REPO/releases/tag/v$V"
echo "   Kopie: $TOP/NimbleCut_v$V.dmg"
