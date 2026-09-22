#!/usr/bin/env bash
# Prüft, dass report.ps1 und report.sh für dieselbe Eingabe strukturgleiches
# JSON erzeugen — über ALLE Felder, nicht nur roh.todo. Sonderzeichen, Umlaute
# (auch in Commit-Titeln, die PowerShell über eine Konsole lesen muss),
# Steuerzeichen und abschließende Zeilenumbrüche sind die typischen Bruchstellen.
set -u
QUELLE="$(cd "${1:?Aufruf: verify-parity.sh <projektverzeichnis>}" && pwd)"
HIER="$(cd "$(dirname "$0")" && pwd)"
FEHLER=0

# Auf einer Kopie arbeiten: Das übergebene Projekt bleibt unverändert — sonst
# stünde die Test-Task T-900 danach im echten Backlog, und ein folgender Lauf
# bearbeitete sie.
ARBEIT="$(mktemp -d "${TMPDIR:-/tmp}/agent-loop-paritaet.XXXXXX")" || exit 2
trap 'rm -rf "$ARBEIT"' EXIT
cp -R "$QUELLE" "$ARBEIT/projekt"
PROJEKT="$ARBEIT/projekt"

# Task mit Sonderzeichen anlegen: Anführungszeichen, Backslash, Markup, Umlaute,
# Tabulator, ein einzelnes CR, CRLF-Zeilen und ein Steuerzeichen (ESC aus einem
# ANSI-Farbcode), das beide Generatoren entfernen müssen
{
  printf '\n## T-900: Sonderzeichen "zitiert" \\ <script>x</script> Größe\rCR [status: open] [critical: no]\r\n'
  printf '**Ziel:** Prüft Escaping — Tabulator\tund Umlaute äöüß, Steuerzeichen \033[31mrot\033[0m\r\n'
  printf '**Akzeptanz:**\n- [ ] Zeichen bleiben erhalten\n**Scope:** keiner\n\n\n'
} >> "$PROJEKT/loop/tasks/todo.md"
# attempts.json so, wie PowerShell 5.1 sie schreibt (CRLF, Einrückung)
printf '{\r\n    "T-900":  2\r\n}' > "$PROJEKT/loop/state/attempts.json"
# Diff über der 200-KB-Grenze, voller Umlaute: "+ Größe " hat 10 Bytes, das
# Präfix "Diff:" 5 — Byte 204800 ist damit genau das zweite Byte eines "ö".
# Beide Generatoren müssen davor kürzen: 204799 Bytes, Ende "+ Gr".
( printf 'Diff:'; i=0; while [ $i -lt 26000 ]; do printf '+ Größe '; i=$((i + 1)); done ) > "$PROJEKT/loop/state/current-diff.patch"
# Commit mit Umlauten und Trennzeichen im Titel
( cd "$PROJEKT" && git -c user.email=paritaet@loop -c user.name=paritaet commit --allow-empty -q \
  -m 'Parität: Größe | "Anführung" & Umlaute äöü' )

# Beide Generatoren mit denselben Laufzeitwerten aufrufen
bash "$PROJEKT/loop/report.sh" --project-dir "$PROJEKT" --iteration 4 --aktuelle-task T-900 --versuch 2 --phase gates --lauf-aktiv
cp "$PROJEKT/loop/report.html" "$PROJEKT/loop/report.sh.html"
powershell -NoProfile -ExecutionPolicy Bypass -File "$PROJEKT/loop/report.ps1" -ProjectDir "$PROJEKT" -Iteration 4 -AktuelleTask T-900 -Versuch 2 -Phase gates -LaufAktiv
cp "$PROJEKT/loop/report.html" "$PROJEKT/loop/report.ps1.html"

pruefe() { if [ "$2" = "ja" ]; then echo "  OK      $1"; else echo "  FEHLER  $1"; FEHLER=$((FEHLER+1)); fi; }

# Feldweiser Vergleich (erzeugt ausgenommen — die Aufrufe liegen evtl. in
# verschiedenen Minuten) plus Inhaltsstichproben; Ausgabe: je Zeile "OK|FEHLER<TAB>Text".
ERGEBNIS=$(PYTHONIOENCODING=utf-8 python - "$PROJEKT/loop/report.sh.html" "$PROJEKT/loop/report.ps1.html" <<'PYEOF'
import json, re, sys

def daten(pfad, name):
    t = open(pfad, encoding="utf-8").read()
    m = re.search(r'<script type="application/json" id="loop-daten">(.*?)</script>', t, re.S)
    if not m:
        print("FEHLER\t%s: kein Datenblock eingebettet" % name); return None
    print("OK\t%s: Datenblock eingebettet" % name)
    roh = m.group(1)
    print(("FEHLER\t%s: rohes '<' im Datenblock (Maskierung wirkungslos)" if "<" in roh
           else "OK\t%s: jedes '<' maskiert") % name)
    try:
        d = json.loads(roh); print("OK\t%s: JSON parsebar" % name); return d
    except ValueError as e:
        print("FEHLER\t%s: JSON nicht parsebar (%s)" % (name, e)); return None

def vergleiche(a, b, pfad=""):
    if type(a) is not type(b):
        return ["%s: Typ %s != %s" % (pfad, type(a).__name__, type(b).__name__)]
    if isinstance(a, dict):
        aus = []
        for k in sorted(set(a) | set(b)):
            aus += vergleiche(a.get(k), b.get(k), pfad + "." + k) if k in a and k in b \
                   else ["%s.%s fehlt in %s" % (pfad, k, "Bash" if k not in a else "PowerShell")]
        return aus
    if isinstance(a, list):
        aus = [] if len(a) == len(b) else ["%s: Länge %d != %d" % (pfad, len(a), len(b))]
        for i, (x, y) in enumerate(zip(a, b)):
            aus += vergleiche(x, y, "%s[%d]" % (pfad, i))
        return aus
    return [] if a == b else ["%s: %r != %r" % (pfad, str(a)[:60], str(b)[:60])]

A = daten(sys.argv[1], "Bash-Generator")
B = daten(sys.argv[2], "PS-Generator")
if A is not None and B is not None:
    A.pop("erzeugt", None); B.pop("erzeugt", None)
    abw = vergleiche(A, B)
    for z in abw:
        print("FEHLER\tabweichend: " + z)
    if not abw:
        print("OK\talle Felder identisch in beiden Generatoren")
    todo = A["roh"]["todo"]
    print(("OK" if '"zitiert"' in todo else "FEHLER") + "\tAnführungszeichen erhalten")
    print(("OK" if "äöüß" in todo else "FEHLER") + "\tUmlaute erhalten")
    print(("OK" if "<script>" in todo else "FEHLER") + "\tMarkup als Text erhalten")
    print(("OK" if "\t" in todo else "FEHLER") + "\tTabulator erhalten")
    print(("FEHLER" if "\x1b" in todo else "OK") + "\tSteuerzeichen entfernt")
    titel = A["commits"][0]["titel"] if A["commits"] else ""
    print(("OK" if "Größe" in titel and "äöü" in titel else "FEHLER") + "\tUmlaute im Commit-Titel erhalten")
    d = A["diff"] or ""
    print(("OK" if A["diffGekuerzt"] is True and d.endswith("+ Gr") and len(d.encode("utf-8")) == 204799
           and chr(0xFFFD) not in d else "FEHLER") + "\tDiff über 200 KB an der Zeichengrenze gekürzt (204799 Bytes, Ende '+ Gr')")
    print(("OK" if A["versuche"] == {"T-900": 2} else "FEHLER") + "\tVersuchszähler aus attempts.json im PowerShell-Format gelesen")
PYEOF
)
while IFS=$'\t' read -r STATUS TEXT; do
  [ -n "$STATUS" ] || continue
  if [ "$STATUS" = "OK" ]; then pruefe "$TEXT" ja; else pruefe "$TEXT" nein; fi
done <<EOF
$ERGEBNIS
EOF
[ -n "$ERGEBNIS" ] || pruefe "Vergleich lief (python verfügbar?)" nein

# Die gerenderte Seite darf den Markup-Titel nur als Text zeigen
if powershell -NoProfile -ExecutionPolicy Bypass -File "$HIER/verify-report.ps1" -ProjectDir "$PROJEKT" > "$PROJEKT/loop/verify-dom.txt" 2>&1; then
  pruefe "gerenderte Seite ohne eingeschleuste Elemente (verify-report.ps1)" ja
else
  pruefe "gerenderte Seite ohne eingeschleuste Elemente (verify-report.ps1)" nein
  sed 's/^/    /' "$PROJEKT/loop/verify-dom.txt"
fi

echo ""
if [ "$FEHLER" -eq 0 ]; then echo "ERGEBNIS: Parität bestätigt."; exit 0
else echo "ERGEBNIS: $FEHLER Prüfung(en) fehlgeschlagen."; exit 1; fi
