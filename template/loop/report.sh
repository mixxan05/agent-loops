#!/usr/bin/env bash
# =====================================================================
#  Agent-Loop-Report — Generator (Unix)
#  Funktionsgleich zu report.ps1. Datenvertrag: Spec §4.
#
#  Große Inhalte (todo, done, Eskalationen, Lessons, Verdict, Diff)
#  laufen byteweise durch awk — linear statt quadratisch wie Bash-
#  Ersetzungen (ein 190-KB-Diff brauchte so 25 s) und nie über Umgebung
#  oder Argumente: Linux begrenzt dort jede einzelne Zeichenkette auf
#  128 KiB, awk bräche ab, nachdem die Umleitung report.html schon
#  geleert hat — weiße Seite, und die Live-Ansicht stünde still.
# =====================================================================
set -u
shopt -s extglob   # für das ANSI-Muster in json_esc (auch in bash 3.2 vorhanden)

PROJECT_DIR=""; ITERATION=0; AKTUELLE_TASK=""; VERSUCH=0; LAUF_AKTIV=false; PHASE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --project-dir)    PROJECT_DIR="$2"; shift 2 ;;
    --iteration)      ITERATION="$2"; shift 2 ;;
    --aktuelle-task)  AKTUELLE_TASK="$2"; shift 2 ;;
    --versuch)        VERSUCH="$2"; shift 2 ;;
    --phase)          PHASE="$2"; shift 2 ;;
    --lauf-aktiv)     LAUF_AKTIV=true; shift ;;
    *) shift ;;
  esac
done
[ -n "$PROJECT_DIR" ] || { echo "  - Report übersprungen: --project-dir fehlt."; exit 0; }
PROJECT_DIR="$(cd "$PROJECT_DIR" 2>/dev/null && pwd)" || { echo "  - Report übersprungen: Projektverzeichnis nicht gefunden."; exit 0; }
LOOP_DIR="$PROJECT_DIR/loop"
STATE_DIR="$LOOP_DIR/state"
TEMPLATE="$LOOP_DIR/report-template.html"
if [ ! -f "$TEMPLATE" ]; then
  echo "  - Report übersprungen: report-template.html fehlt."
  exit 0
fi

# Zwischendateien in state/ (gitignored) — ein Abbruch soll nichts in einen
# WIP-Commit des Runners spülen. Ohne state/ (manueller Aufruf vor dem ersten
# Einschalten) dient das Temp-Verzeichnis.
if [ -d "$STATE_DIR" ]; then ZWISCHEN="$STATE_DIR"; else ZWISCHEN="${TMPDIR:-/tmp}"; fi
DATEN="$ZWISCHEN/report-daten.$$"
SEITE="$ZWISCHEN/report-seite.$$"
trap 'rm -f "$DATEN" "$SEITE"' EXIT

# --- JSON-Escaping (der kritische Paritätspunkt) ---
# Dieselben Regeln in beiden Wegen hier und in report.ps1: ANSI-Farbsequenzen
# (ESC [ … Buchstabe) aus farbiger Gate-Ausgabe entfernen, die übrigen
# Steuerzeichen unter U+0020 außer Tab, LF und CR ebenfalls; \ " Tab LF CR
# maskieren und JEDES "<" als \u003c — "</script>" oder "<!--" im
# Agenten-Text brächen sonst aus dem Datenblock aus (Spec §7).
# Der Ersatz MUSS über eine Variable laufen — bei direkt eingesetztem Backslash
# verschluckt Bash ihn und die Maskierung bleibt wirkungslos (empirisch geprüft).
ERSATZ='\u003c'

# Kurze, einzeilige Werte (IDs, Namen, Datum): reine Bash, ohne Prozessstart —
# jeder kostet unter Git Bash rund 0,1 s. Ergebnis per printf -v in die Variable $1.
json_esc() {  # $1 = Zielvariable, $2 = Text
  local _s="${2-}"
  _s="${_s//\\/\\\\}"      # Backslash zuerst
  _s="${_s//\"/\\\"}"      # Anführungszeichen
  _s="${_s//$'\r'/\\r}"
  _s="${_s//$'\n'/\\n}"
  _s="${_s//$'\t'/\\t}"
  _s="${_s//</"$ERSATZ"}"
  case "$_s" in
    *[[:cntrl:]]*)
      _s="${_s//$'\033'\[*([0-9;])[@-~]/}"
      _s="$(printf '%s' "$_s" | tr -d '\000-\010\013\014\016-\037')" ;;
  esac
  printf -v "$1" '"%s"' "$_s"
}

# Dateien und Commit-Titel: byteweise in awk. Kein Backslash-Literal im
# Programm — der Backslash entsteht per sprintf("%c", 92), so gibt es keine
# Escape-Unterschiede zwischen gawk, mawk und BSD-awk. BINMODE=3: MSYS-gawk
# läse sonst im Textmodus und verlöre jedes CR.
AWK_GEMEINSAM='
BEGIN {
  BS = sprintf("%c", 92); Q = sprintf("%c", 34); ESC = sprintf("%c", 27)
  for (i = 1; i < 256; i++) { c = sprintf("%c", i); ord[c] = i; if (i < 32) weg[c] = 1 }
  delete weg[sprintf("%c", 9)]; delete weg[sprintf("%c", 13)]
  esc[sprintf("%c", 9)] = BS "t"; esc[sprintf("%c", 13)] = BS "r"
  esc[Q] = BS Q; esc[BS] = BS BS; esc["<"] = BS "u003c"
}
function aus(z,   i, n, c) {
  gsub(ESC "[[][0-9;]*[@-~]", "", z)
  n = length(z)
  for (i = 1; i <= n; i++) { c = substr(z, i, 1); if (c in weg) continue; printf "%s", ((c in esc) ? esc[c] : c) }
}'

# Eine Datei als JSON-Zeichenkette. Die BOM entfällt (wie beim .NET-Lesen in
# report.ps1). Mit Bytegrenze (-v grenze) wird nach Bytes an einer UTF-8-
# Zeichengrenze gekürzt: Liegt die Grenze in einem Mehrbytezeichen, fällt es
# ganz weg (Folgebytes haben die Form 10xxxxxx, also 128–191).
AWK_DATEI="$AWK_GEMEINSAM"'
BEGIN { NL = BS "n"; rest = grenze + 0; printf "%s", Q }
{
  z = $0
  if (NR == 1 && substr(z, 1, 3) == sprintf("%c%c%c", 239, 187, 191)) { z = substr(z, 4); rest -= 3 }
  if (NR > 1) { if (grenze > 0 && rest < 1) { gekappt = 1; exit } printf "%s", NL; rest-- }
  if (grenze > 0 && length(z) > rest) {
    naechst = ord[substr(z, rest + 1, 1)]; z = substr(z, 1, rest); gekappt = 1
    if (naechst >= 128 && naechst < 192) {
      while (length(z) > 0 && ord[substr(z, length(z), 1)] >= 128 && ord[substr(z, length(z), 1)] < 192) z = substr(z, 1, length(z) - 1)
      if (length(z) > 0 && ord[substr(z, length(z), 1)] >= 192) z = substr(z, 1, length(z) - 1)
    }
    aus(z); exit
  }
  rest -= length(z); aus(z)
}
END { if (!gekappt && nl && !(grenze > 0 && rest < 1)) printf "%s", NL; printf "%s", Q }'

json_datei() {  # $1 = Datei, $2 = optionale Bytegrenze → JSON-Zeichenkette auf stdout
  local nl=0
  [ -f "$1" ] || { printf '""'; return 0; }
  # awk sieht nicht, ob die letzte Zeile mit einem Umbruch endet — report.ps1
  # behält ihn, also muss er auch hier erhalten bleiben.
  [ -s "$1" ] && [ -z "$(tail -c 1 "$1")" ] && nl=1
  tr -d '\000' < "$1" | LC_ALL=C awk -v BINMODE=3 -v grenze="${2:-0}" -v nl="$nl" "$AWK_DATEI"
}

# Commits als JSON-Array-Inhalt: "sha|titel" je Zeile (git: %h%x7C%s).
AWK_COMMITS="$AWK_GEMEINSAM"'
{
  i = index($0, "|"); if (i < 2) next
  if (n++) printf ","
  printf "{%ssha%s:%s", Q, Q, Q; aus(substr($0, 1, i - 1))
  printf "%s,%stitel%s:%s", Q, Q, Q, Q; aus(substr($0, i + 1)); printf "%s}", Q
}'

lies_in() {  # $1 = Zielvariable, $2 = Datei — vollständig, samt abschließender Umbrüche
  local _t=""
  if [ -f "$2" ]; then IFS= read -r -d '' _t < "$2" || true; fi
  printf -v "$1" '%s' "$_t"
}
zahl() {  # $1 = Wert → nichtnegative Ganzzahl (führende Nullen weg), sonst 0 — hält das JSON gültig
  case "${1-}" in ''|*[!0-9]*) printf '0' ;; *) printf '%s' "$((10#$1))" ;; esac
}
trim() {  # $1 = Zielvariable, $2 = Text → ohne Leerraum am Anfang und Ende (wie .Trim())
  local _s="${2-}"
  _s="${_s#"${_s%%[![:space:]]*}"}"; _s="${_s%"${_s##*[![:space:]]}"}"
  printf -v "$1" '%s' "$_s"
}

# --- Konfiguration: einmal lesen, Werte per Bash-Regex (ohne Prozessstart) ---
lies_in CFG_TEXT "$LOOP_DIR/loop.config.json"
cfg_wert() {  # $1 = Zielvariable, $2 = Key → Skalarwert (String ohne Quotes, Zahl, bool), leer wenn fehlt
  local _muster="\"$2\"[[:space:]]*:[[:space:]]*(\"([^\"]*)\"|([^,}[:space:]]*))"
  if [[ $CFG_TEXT =~ $_muster ]]; then printf -v "$1" '%s' "${BASH_REMATCH[2]}${BASH_REMATCH[3]}"; else printf -v "$1" '%s' ""; fi
}
cfg_wert AGENT agent
cfg_wert WERT maxAttemptsPerTask;  MAX_VERSUCHE="$(zahl "$WERT")"
cfg_wert WERT maxIterationsPerRun; MAX_ITER="$(zahl "$WERT")"
cfg_wert WERT agentTimeoutMinutes; TIMEOUT_MIN="$(zahl "$WERT")"
cfg_wert VER_AN verifierEnabled
# Fehlt verifierEnabled, gilt es als an — wie in beiden Runnern.
case "${VER_AN:-true}" in
  [Tt][Rr][Uu][Ee]) cfg_wert VERIFIER verifierAgent; [ -n "$VERIFIER" ] || VERIFIER="$AGENT" ;;
  *) VERIFIER="deaktiviert" ;;
esac

# --- Laufzeitwerte: Parameter haben Vorrang. Nur ein manueller Aufruf (ohne
# --lauf-aktiv) greift auf state/current-task.txt zurück — während eines Laufs
# gibt der Runner die Task immer selbst an. ---
TASK_JETZT="$AKTUELLE_TASK"
if [ -z "$TASK_JETZT" ] && [ "$LAUF_AKTIV" = false ]; then
  lies_in TASK_JETZT "$STATE_DIR/current-task.txt"
  TASK_JETZT="${TASK_JETZT#$'\xef\xbb\xbf'}"
fi
trim TASK_JETZT "$TASK_JETZT"

# --- Versuchszähler: nur gültige Paare "T-<n>": <Zahl> übernehmen ---
# attempts.json gehört dem Runner. Ist sie beschädigt (oder von einem Agenten
# manipuliert), darf das weder das JSON zerlegen noch Felder überschreiben —
# deshalb wird das Objekt aus den Paaren neu aufgebaut (wie in report.ps1).
VERSUCHE=""
if [ -f "$STATE_DIR/attempts.json" ]; then
  for PAAR in $(grep -o '"T-[0-9][0-9]*"[[:space:]]*:[[:space:]]*[0-9][0-9]*' "$STATE_DIR/attempts.json" 2>/dev/null | tr -d ' \t"'); do
    VERSUCHE="$VERSUCHE${VERSUCHE:+,}\"${PAAR%%:*}\":$(zahl "${PAAR#*:}")"
  done
fi

# --- Remote-URL (nur GitHub, für SHA-Links) ---
# git per cd im Projekt starten statt mit "git -C <pfad>": Git Bash wandelt einen
# POSIX-Pfad mit ' [ ] * ? ; oder : für native Programme nicht um.
REMOTE="$(cd "$PROJECT_DIR" && git config --get remote.origin.url 2>/dev/null)"
REMOTE="${REMOTE%/}"
case "$REMOTE" in
  https://github.com/*) REMOTE="${REMOTE%.git}" ;;
  git@github.com:*)     REMOTE="https://github.com/${REMOTE#git@github.com:}"; REMOTE="${REMOTE%.git}" ;;
  *) REMOTE="" ;;
esac

# --- Platzhalter-Gates: Dateien, die noch die unveränderte Vorlage enthalten ---
PLATZHALTER=""
for G in gates.ps1 gates.sh; do
  if [ -f "$LOOP_DIR/$G" ] && grep -q 'Platzhalter-Gates aktiv' "$LOOP_DIR/$G"; then
    PLATZHALTER="$PLATZHALTER${PLATZHALTER:+,}\"loop/$G\""
  fi
done

DIFF_PFAD="$STATE_DIR/current-diff.patch"; DIFF_GEKUERZT=false
[ -f "$DIFF_PFAD" ] && [ "$(wc -c < "$DIFF_PFAD")" -gt 204800 ] && DIFF_GEKUERZT=true

# Ein Verdict aus nichts als einer BOM ist leer — wie in report.ps1 dann null.
VERDICT_JSON=null
if [ -s "$STATE_DIR/verdict.md" ]; then
  VERDICT_JSON="$(json_datei "$STATE_DIR/verdict.md")"
  [ "$VERDICT_JSON" = '""' ] && VERDICT_JSON=null
fi

[ -f "$STATE_DIR/loop.enabled" ] && LOOP_AN=true || LOOP_AN=false
case "$PHASE" in worker|gates|verifier) json_esc PHASE_J "$PHASE" ;; *) PHASE_J=null ;; esac
if [ -n "$TASK_JETZT" ]; then json_esc TASK_J "$TASK_JETZT"; else TASK_J=null; fi
if [ -n "$REMOTE" ]; then json_esc REMOTE_J "$REMOTE"; else REMOTE_J=null; fi
json_esc ERZEUGT_J "$(date '+%Y-%m-%d %H:%M')"
json_esc PROJEKT_J "${PROJECT_DIR##*/}"
json_esc AGENT_J "$AGENT"; json_esc VERIFIER_J "$VERIFIER"

{
  printf '{"erzeugt":%s,"projekt":%s,"loopAn":%s,"laufAktiv":%s' "$ERZEUGT_J" "$PROJEKT_J" "$LOOP_AN" "$LAUF_AKTIV"
  printf ',"agent":%s,"verifier":%s,"maxVersuche":%s,"aktuelleTask":%s' "$AGENT_J" "$VERIFIER_J" "$MAX_VERSUCHE" "$TASK_J"
  printf ',"aktuellerVersuch":%s,"phase":%s,"iteration":%s' "$(zahl "$VERSUCH")" "$PHASE_J" "$(zahl "$ITERATION")"
  printf ',"maxIterationen":%s,"timeoutMinuten":%s,"versuche":{%s},"remoteUrl":%s' "$MAX_ITER" "$TIMEOUT_MIN" "$VERSUCHE" "$REMOTE_J"
  printf ',"roh":{"todo":';  json_datei "$LOOP_DIR/tasks/todo.md"
  printf ',"done":';         json_datei "$LOOP_DIR/tasks/done.md"
  printf ',"eskalationen":'; json_datei "$STATE_DIR/escalations.md"
  printf ',"lessons":';      json_datei "$LOOP_DIR/tasks/lessons.md"
  printf '},"commits":['
  # Trenner als %x7C (git-Pretty-Platzhalter für das Byte 0x7C) — identisch zu report.ps1.
  (cd "$PROJECT_DIR" && git log -n 20 --format='%h%x7C%s' 2>/dev/null) | LC_ALL=C awk -v BINMODE=3 "$AWK_COMMITS"
  printf '],"verdict":%s,"diffGekuerzt":%s,"diff":' "$VERDICT_JSON" "$DIFF_GEKUERZT"
  if [ -f "$DIFF_PFAD" ]; then json_datei "$DIFF_PFAD" 204800; else printf 'null'; fi
  printf ',"platzhalterGates":[%s]}' "$PLATZHALTER"
} > "$DATEN"

# Platzhalter im Template ersetzen; die Daten liest awk aus der Datei (siehe
# Kopf). FILENAME statt NR==FNR: Eine leere erste Datei ließe sonst das Template
# selbst als Daten gelten. "/*{{LOOP_DATA}}*/" ist exakt 17 Zeichen lang.
# Erst vollständig in eine Zwischendatei schreiben, dann per mv ersetzen: Ein
# Browser, der gerade neu lädt, sieht so nie eine halb geschriebene Seite — der
# fehlte womöglich das Nachladeskript am Dateiende, und die Live-Ansicht stünde.
LC_ALL=C awk -v BINMODE=3 'FILENAME == ARGV[1] { daten = daten $0; next }
{ i = index($0, "/*{{LOOP_DATA}}*/")
  if (i > 0) { print substr($0, 1, i-1) daten substr($0, i+17) } else { print }
}' "$DATEN" "$TEMPLATE" > "$SEITE" && mv -f "$SEITE" "$LOOP_DIR/report.html"
