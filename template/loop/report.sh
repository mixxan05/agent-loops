#!/usr/bin/env bash
# =====================================================================
#  Agent-Loop-Report — Generator (Unix)
#  Funktionsgleich zu report.ps1. Datenvertrag: Spec §4.
# =====================================================================
set -u

PROJECT_DIR=""; ITERATION=0; AKTUELLE_TASK=""; VERSUCH=0; LAUF_AKTIV=false
while [ $# -gt 0 ]; do
  case "$1" in
    --project-dir)    PROJECT_DIR="$2"; shift 2 ;;
    --iteration)      ITERATION="$2"; shift 2 ;;
    --aktuelle-task)  AKTUELLE_TASK="$2"; shift 2 ;;
    --versuch)        VERSUCH="$2"; shift 2 ;;
    --lauf-aktiv)     LAUF_AKTIV=true; shift ;;
    *) shift ;;
  esac
done
[ -n "$PROJECT_DIR" ] || { echo "  - Report übersprungen: --project-dir fehlt."; exit 0; }

PROJECT_DIR="$(cd "$PROJECT_DIR" && pwd)"
LOOP_DIR="$PROJECT_DIR/loop"
STATE_DIR="$LOOP_DIR/state"

# --- JSON-Escaping (der kritische Paritätspunkt) ---
json_str() {
  local s="${1-}"
  s="${s//\\/\\\\}"      # Backslash zuerst
  s="${s//\"/\\\"}"      # Anführungszeichen
  s="${s//$'\r'/\\r}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\t'/\\t}"
  # verbleibende Steuerzeichen unter U+0020 entfernen
  s="$(printf '%s' "$s" | tr -d '\000-\010\013\014\016-\037')"
  printf '"%s"' "$s"
}
lies() { [ -f "$1" ] && cat "$1" || printf ''; }
cfg_wert() {  # $1 = Key → Skalarwert aus loop.config.json
  grep -m1 -o "\"$1\"[[:space:]]*:[[:space:]]*[^,}]*" "$LOOP_DIR/loop.config.json" 2>/dev/null \
    | sed -E "s/\"$1\"[[:space:]]*:[[:space:]]*//; s/^\"//; s/\"?[[:space:]]*$//"
}

AGENT="$(cfg_wert agent)"
MAX_VERSUCHE="$(cfg_wert maxAttemptsPerTask)"; MAX_VERSUCHE="${MAX_VERSUCHE:-0}"
MAX_ITER="$(cfg_wert maxIterationsPerRun)";    MAX_ITER="${MAX_ITER:-0}"
VER_AN="$(cfg_wert verifierEnabled)"; VER_AN="${VER_AN:-true}"
if printf '%s' "$VER_AN" | grep -qi '^true$'; then
  VERIFIER="$(cfg_wert verifierAgent)"; [ -n "$VERIFIER" ] || VERIFIER="$AGENT"
else
  VERIFIER="deaktiviert"
fi

TASK_JETZT="$AKTUELLE_TASK"
[ -n "$TASK_JETZT" ] || TASK_JETZT="$(lies "$STATE_DIR/current-task.txt" | tr -d '\r\n')"

# --- Versuchszähler: gültiges JSON-Objekt oder {} ---
VERSUCHE_JSON="{}"
if [ -f "$STATE_DIR/attempts.json" ]; then
  V="$(tr -d '\r\n' < "$STATE_DIR/attempts.json")"
  case "$V" in \{*\}) VERSUCHE_JSON="$V" ;; esac
fi

# --- Commits ---
COMMITS="["; ERSTER=1
while IFS='|' read -r SHA TITEL; do
  [ -n "$SHA" ] || continue
  [ $ERSTER -eq 1 ] || COMMITS="$COMMITS,"
  ERSTER=0
  COMMITS="$COMMITS{\"sha\":$(json_str "$SHA"),\"titel\":$(json_str "$TITEL")}"
done <<EOF
$(git -C "$PROJECT_DIR" log --oneline -n 20 --format='%h%x7C%s' 2>/dev/null)
EOF
COMMITS="$COMMITS]"

# --- Remote-URL ---
REMOTE="$(git -C "$PROJECT_DIR" config --get remote.origin.url 2>/dev/null || printf '')"
case "$REMOTE" in
  https://github.com/*) REMOTE="${REMOTE%.git}"; REMOTE_JSON="$(json_str "$REMOTE")" ;;
  git@github.com:*)     REMOTE="https://github.com/${REMOTE#git@github.com:}"; REMOTE="${REMOTE%.git}"; REMOTE_JSON="$(json_str "$REMOTE")" ;;
  *) REMOTE_JSON="null" ;;
esac

# --- Diff mit Größengrenze (200 KB) ---
DIFF_JSON="null"; DIFF_GEKUERZT="false"
if [ -f "$STATE_DIR/current-diff.patch" ]; then
  GROESSE=$(wc -c < "$STATE_DIR/current-diff.patch")
  if [ "$GROESSE" -gt 204800 ]; then
    DIFF_JSON="$(json_str "$(head -c 204800 "$STATE_DIR/current-diff.patch")")"; DIFF_GEKUERZT="true"
  else
    DIFF_JSON="$(json_str "$(lies "$STATE_DIR/current-diff.patch")")"
  fi
fi

VERDICT="$(lies "$STATE_DIR/verdict.md")"
[ -n "$VERDICT" ] && VERDICT_JSON="$(json_str "$VERDICT")" || VERDICT_JSON="null"
[ -n "$TASK_JETZT" ] && TASK_JSON="$(json_str "$TASK_JETZT")" || TASK_JSON="null"
[ -f "$STATE_DIR/loop.enabled" ] && LOOP_AN="true" || LOOP_AN="false"

JSON="{\"erzeugt\":$(json_str "$(date '+%Y-%m-%d %H:%M')"),\
\"projekt\":$(json_str "$(basename "$PROJECT_DIR")"),\
\"loopAn\":$LOOP_AN,\"laufAktiv\":$LAUF_AKTIV,\
\"agent\":$(json_str "$AGENT"),\"verifier\":$(json_str "$VERIFIER"),\
\"maxVersuche\":${MAX_VERSUCHE:-0},\"aktuelleTask\":$TASK_JSON,\
\"aktuellerVersuch\":${VERSUCH:-0},\"iteration\":${ITERATION:-0},\
\"maxIterationen\":${MAX_ITER:-0},\"versuche\":$VERSUCHE_JSON,\
\"remoteUrl\":$REMOTE_JSON,\
\"roh\":{\"todo\":$(json_str "$(lies "$LOOP_DIR/tasks/todo.md")"),\
\"done\":$(json_str "$(lies "$LOOP_DIR/tasks/done.md")"),\
\"eskalationen\":$(json_str "$(lies "$STATE_DIR/escalations.md")"),\
\"lessons\":$(json_str "$(lies "$LOOP_DIR/tasks/lessons.md")")},\
\"commits\":$COMMITS,\"verdict\":$VERDICT_JSON,\
\"diffGekuerzt\":$DIFF_GEKUERZT,\"diff\":$DIFF_JSON}"

# SICHERHEITSKRITISCH: JEDES "<" maskieren, nicht nur "</".
# "</script>" bricht den Datenblock auf; "<!--" gefolgt von "<script" schickt
# den HTML-Tokenizer in "script data double escaped" und verschluckt den Block
# ebenso. "\u003c" ist in JSON gültig und liefert beim Parsen wieder "<".
# Der Ersatz MUSS über eine Variable laufen — bei direkt eingesetztem Backslash
# verschluckt Bash ihn und die Maskierung bleibt wirkungslos (empirisch geprüft).
ERSATZ='\u003c'
JSON="${JSON//</$ERSATZ}"

TEMPLATE="$LOOP_DIR/report-template.html"
if [ ! -f "$TEMPLATE" ]; then
  echo "  - Report übersprungen: report-template.html fehlt."
  exit 0
fi

# Platzhalter ersetzen; awk statt sed, damit Sonderzeichen im JSON unangetastet
# bleiben. "/*{{LOOP_DATA}}*/" ist exakt 17 Zeichen lang — der Rest der Zeile
# beginnt daher bei i+17.
# WICHTIG: Die Daten gehen über die Umgebung an awk, nicht über -v.
# "awk -v" wertet Escape-Sequenzen im Wert aus und macht aus \u003c ein
# schlichtes u003c — das zerstört das JSON. ENVIRON interpretiert nichts.
LOOP_DATA_JSON="$JSON" awk 'BEGIN { daten = ENVIRON["LOOP_DATA_JSON"] }
{ i = index($0, "/*{{LOOP_DATA}}*/");
  if (i > 0) { print substr($0, 1, i-1) daten substr($0, i+17) } else { print }
}' "$TEMPLATE" > "$LOOP_DIR/report.html"
