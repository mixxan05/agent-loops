#!/usr/bin/env bash
# Prüft, dass report.ps1 und report.sh für dieselbe Eingabe strukturgleiches
# JSON erzeugen — insbesondere beim Escaping von Sonderzeichen und Umlauten.
set -u
PROJEKT="${1:?Aufruf: verify-parity.sh <projektverzeichnis>}"
PROJEKT="$(cd "$PROJEKT" && pwd)"
FEHLER=0

# Task mit Sonderzeichen anlegen: Anführungszeichen, Backslash, Markup, Umlaute
cat >> "$PROJEKT/loop/tasks/todo.md" <<'EOF'

## T-900: Sonderzeichen "zitiert" \ <script>x</script> Größe [status: open] [critical: no]
**Ziel:** Prüft Escaping — Tabulator	und Umlaute äöüß
**Akzeptanz:**
- [ ] Zeichen bleiben erhalten
**Scope:** keiner
EOF

json_aus() {  # $1 = erzeugte HTML-Datei → eingebettetes JSON
  # Der Datenblock enthält "<\/script>" (maskiert), die Suche nach dem echten
  # schließenden Tag bricht daher nicht vorzeitig ab.
  sed -n 's|.*<script type="application/json" id="loop-daten">\(.*\)</script>.*|\1|p' "$1" | head -1
}

bash "$PROJEKT/loop/report.sh" --project-dir "$PROJEKT"
cp "$PROJEKT/loop/report.html" "$PROJEKT/loop/report.sh.html"
powershell -NoProfile -ExecutionPolicy Bypass -File "$PROJEKT/loop/report.ps1" -ProjectDir "$PROJEKT"
cp "$PROJEKT/loop/report.html" "$PROJEKT/loop/report.ps1.html"

A=$(json_aus "$PROJEKT/loop/report.sh.html")
B=$(json_aus "$PROJEKT/loop/report.ps1.html")

pruefe() { if [ "$2" = "ja" ]; then echo "  OK      $1"; else echo "  FEHLER  $1"; FEHLER=$((FEHLER+1)); fi; }

[ -n "$A" ] && pruefe "Bash-Generator hat JSON eingebettet" ja || pruefe "Bash-Generator hat JSON eingebettet" nein
[ -n "$B" ] && pruefe "PS-Generator hat JSON eingebettet" ja   || pruefe "PS-Generator hat JSON eingebettet" nein

# Beide müssen gültiges JSON sein und im Feld roh.todo denselben Text tragen.
FELD_A=$(printf '%s' "$A" | python -c "import sys,json; print(json.load(sys.stdin)['roh']['todo'])" 2>/dev/null)
FELD_B=$(printf '%s' "$B" | python -c "import sys,json; print(json.load(sys.stdin)['roh']['todo'])" 2>/dev/null)
[ -n "$FELD_A" ] && pruefe "Bash-JSON ist parsebar" ja || pruefe "Bash-JSON ist parsebar" nein
[ -n "$FELD_B" ] && pruefe "PS-JSON ist parsebar" ja   || pruefe "PS-JSON ist parsebar" nein
[ "$FELD_A" = "$FELD_B" ] && pruefe "roh.todo identisch in beiden Generatoren" ja \
                          || pruefe "roh.todo identisch in beiden Generatoren" nein

case "$FELD_A" in *'"zitiert"'*) pruefe "Anführungszeichen erhalten" ja ;; *) pruefe "Anführungszeichen erhalten" nein ;; esac
case "$FELD_A" in *'äöüß'*)      pruefe "Umlaute erhalten" ja ;;          *) pruefe "Umlaute erhalten" nein ;; esac
case "$FELD_A" in *'<script>'*)  pruefe "Markup als Text erhalten" ja ;;  *) pruefe "Markup als Text erhalten" nein ;; esac

rm -f "$PROJEKT/loop/report.sh.html" "$PROJEKT/loop/report.ps1.html"
echo ""
if [ "$FEHLER" -eq 0 ]; then echo "ERGEBNIS: Parität bestätigt."; exit 0
else echo "ERGEBNIS: $FEHLER Prüfung(en) fehlgeschlagen."; exit 1; fi
