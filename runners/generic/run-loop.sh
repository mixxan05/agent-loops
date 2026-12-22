#!/usr/bin/env bash
# =====================================================================
#  Agent Loop — Generischer Runner (Bash: Git-Bash, macOS, Linux)
#  Funktionsgleich zu run-loop.ps1. Prompts werden IMMER als Datei
#  übergeben ({PROMPT_FILE}, z. B. per stdin-Redirect) — {PROMPT_TEXT}
#  ist absichtlich nicht unterstützt (Shell würde Prompt-Inhalte
#  interpretieren bzw. ausführen). Läuft auch mit bash 3.2 (macOS).
#
#  Exit-Codes: 0 = fertig | 2 = Iterationslimit | 3 = Loop ist AUS
#              4 = kein Git-Repo | 5 = Konfigurations-/Protokollfehler
#              (auch: nicht committete Änderungen außerhalb von
#              loop/tasks/, Agent-CLI nicht startbar, kein timeout)
#              130 = abgebrochen (Strg+C)
# =====================================================================
set -u
# Bash >= 5.2: "&" im Ersatzteil von ${var//muster/ersatz} stünde sonst für den
# Treffer — ein Projektpfad wie "R&D" würde beim Einsetzen verstümmelt.
shopt -u patsub_replacement 2>/dev/null || true

PROJECT_DIR="$(pwd)"; AGENT=""; MAX_ITER_OVERRIDE=0; MANUAL=0
while [ $# -gt 0 ]; do
  case "$1" in
    --project-dir)    PROJECT_DIR="$2"; shift 2 ;;
    --agent)          AGENT="$2"; shift 2 ;;
    --max-iterations) MAX_ITER_OVERRIDE="$2"; shift 2 ;;
    --manual)         MANUAL=1; shift ;;
    *) echo "Unbekannter Parameter: $1 (erlaubt: --project-dir --agent --max-iterations --manual)"; exit 5 ;;
  esac
done
case "$MAX_ITER_OVERRIDE" in ''|*[!0-9]*) echo "FEHLER: --max-iterations erwartet eine ganze Zahl."; exit 5 ;; esac

# Projektpfad absolut machen: Der Runner wechselt für Agent und Gates ins
# Projekt — ein relativer Pfad liefe dort ins Leere, und jede Task eskalierte.
ABS="$(cd "$PROJECT_DIR" 2>/dev/null && pwd)" || { echo "FEHLER: Projektverzeichnis '$PROJECT_DIR' existiert nicht."; exit 5; }
PROJECT_DIR="$ABS"
# Git Bash/Cygwin: Mischform "C:/…" — die verstehen die MSYS-Werkzeuge UND
# native Programme (git.exe, powershell.exe, Agent-CLIs). Einen POSIX-Pfad mit
# ' [ ] * ? oder ; wandelt MSYS für native Programme nämlich nicht um.
if command -v cygpath >/dev/null 2>&1; then PROJECT_DIR="$(cygpath -m "$PROJECT_DIR")"; fi

LOOP_DIR="$PROJECT_DIR/loop"
STATE_DIR="$LOOP_DIR/state"
TODO="$LOOP_DIR/tasks/todo.md"
DONE_LOG="$LOOP_DIR/tasks/done.md"
CFG="$LOOP_DIR/loop.config.json"

# ---------------------------------------------------------------- Helfer
g() { (cd "$PROJECT_DIR" && git "$@"); }   # git immer im Projekt — ohne "git -C <pfad>"

cfg_scalar() {  # $1 = Key → Wert (Zahl/bool/String ohne Quotes), leer wenn fehlt
  grep -o "\"$1\"[[:space:]]*:[[:space:]]*[^,}]*" "$CFG" 2>/dev/null | head -1 \
    | sed -E "s/\"$1\"[[:space:]]*:[[:space:]]*//; s/^\"//; s/\"?[[:space:]]*$//"
}

extract_cmd() {  # $1 = Preset-Name → cmd-Template ("cmd" muss der erste Schlüssel des Presets sein)
  local rest out c prev i
  # Ab dem Preset-Schlüssel suchen: Auch in einer kompakt (einzeilig)
  # geschriebenen Config gehört dann das "cmd" direkt dahinter zu diesem Preset.
  rest=$(grep -o "\"$1\"[[:space:]]*:[[:space:]]*{[[:space:]]*\"cmd\".*" "$CFG" | head -1)
  [ -n "$rest" ] || return 1
  rest="${rest#*\"cmd\"}"; rest="${rest#*\"}"
  out=""; prev=""
  for (( i=0; i<${#rest}; i++ )); do
    c="${rest:$i:1}"
    if [ "$c" = '"' ] && [ "$prev" != '\' ]; then break; fi
    out="$out$c"; prev="$c"
  done
  printf '%s' "$out" | sed 's/\\"/"/g'
}

lies_in() {  # $1 = Zielvariable, $2 = Datei — vollständig, samt abschließender Umbrüche
  local _t=""
  if [ -f "$2" ]; then IFS= read -r -d '' _t < "$2" || true; fi
  printf -v "$1" '%s' "$_t"
}

hex_anfang() { head -c "$2" "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n'; }   # $1 = Datei, $2 = Bytes
entferne_bom() {  # $1 = Datei — eine UTF-8-BOM am Anfang träfe den Anker "^##" der ersten Task
  [ -f "$1" ] && [ "$(hex_anfang "$1" 3)" = "efbbbf" ] || return 0
  tail -c +4 "$1" > "$1.tmp" && mv -f "$1.tmp" "$1"
}

# Kopfzeile einer Task (identisch im PowerShell-Runner): "## T-<Ziffern>: Titel
# [status: …] [critical: …]" — Status am ZEILENENDE verankert und whitespace-
# tolerant, damit ein "[status: …]" mitten im Titel weder Parsing noch
# Ersetzung trifft.
CRIT_REST='[[:blank:]]*(\[critical:[^]]*\])?[[:space:]]*$'

next_task() {  # → "ID|Titel|Status" der obersten offenen Task, leer wenn keine
  sed -nE "s/^##[[:blank:]]+(T-[0-9]+):[[:blank:]]*(.*[^[:space:]])[[:blank:]]*\[status:[[:blank:]]*(open|in-progress)\]$CRIT_REST/\1|\2|\3/p" "$TODO" | head -1
}

task_status() {  # $1 = ID → aktueller Status
  sed -nE "s/^##[[:blank:]]+$1:[[:blank:]]*[^[:space:]].*\[status:[[:blank:]]*([a-zA-Z-]+)\]$CRIT_REST/\1/p" "$TODO" | head -1
}

# Alle Kopfzeilen (ohne CR) — für den Vorher/Nachher-Vergleich um den Worker.
kopfzeilen() { grep -E '^##[[:blank:]]+T-[0-9]+:' "$TODO" 2>/dev/null | tr -d '\r'; }
kopf_von() {  # $1 = Kopfzeilen, $2 = ID → erste Kopfzeile dieser ID
  printf '%s\n' "$1" | grep -m1 -E "^##[[:blank:]]+$2:"
}

# awk mit BINMODE=3 und LC_ALL=C: bytegenau, CR bleiben erhalten — MSYS-awk
# läse sonst im Textmodus und schriebe eine CRLF-Datei als LF zurück.
ersetze_kopf() {  # $1 = ID, $2 = neue Kopfzeile (ersetzt die erste Kopfzeile dieser ID)
  ID="$1" ZEILE="$2" LC_ALL=C awk -v BINMODE=3 '
    BEGIN { kopf = "^##[ \t]+" ENVIRON["ID"] ":" }
    !fertig && $0 ~ kopf { cr = (substr($0, length($0)) == "\r") ? "\r" : ""; print ENVIRON["ZEILE"] cr; fertig = 1; next }
    { print }' "$TODO" > "$TODO.tmp" && mv -f "$TODO.tmp" "$TODO"
}

set_status() {  # $1 = ID, $2 = neuer Status, $3 = Kopfzeile von vor dem Worker (für die Reparatur)
  # [a-zA-Z-]+ statt Status-Alternation: repariert auch Protokollverstöße
  # des Workers (z. B. "DONE"), statt die Task unsichtbar zu machen.
  ID="$1" NEU="$2" LC_ALL=C awk -v BINMODE=3 '
    BEGIN { kopf = "^##[ \t]+" ENVIRON["ID"] ":"
            ende = "\\[status:[ \t]*[a-zA-Z-]+\\]([ \t]*\\[critical:[^]]*\\])?[ \t\r]*$" }
    !fertig && $0 ~ kopf && match($0, ende) {
      vorn = substr($0, 1, RSTART - 1); hinten = substr($0, RSTART)
      sub(/\[status:[ \t]*[a-zA-Z-]+\]/, "[status: " ENVIRON["NEU"] "]", hinten)
      $0 = vorn hinten; fertig = 1
    }
    { print }' "$TODO" > "$TODO.tmp" && mv -f "$TODO.tmp" "$TODO"
  [ "$(task_status "$1")" = "$2" ] && return 0
  # Hat der Worker die Kopfzeile verbastelt (z. B. Text hinter dem Status), griffe
  # das Ersetzen ins Leere, und die Task bliebe still auf "done" — ungeprüft.
  # Dann die Kopfzeile von vor dem Worker mit dem neuen Status zurückschreiben.
  if [ -n "${3:-}" ]; then
    ersetze_kopf "$1" "$(printf '%s' "$3" | sed -E "s/(.*)\[status:[[:blank:]]*[a-zA-Z-]+\]/\1[status: $2]/")"
  fi
  if [ "$(task_status "$1")" != "$2" ]; then
    echo "FEHLER: Kopfzeile von $1 ist nicht reparierbar (Status '$2' ließ sich nicht setzen) — bitte loop/tasks/todo.md prüfen."
    exit 5
  fi
}

task_block() {  # $1 = ID → kompletter (erster) Task-Block
  ID="$1" LC_ALL=C awk -v BINMODE=3 '
    BEGIN { kopf = "^##[ \t]+" ENVIRON["ID"] ":" }
    !drin && !fertig && $0 ~ kopf { drin = 1; print; next }
    drin && /^##[ \t]+T-[0-9]+:/ { drin = 0; fertig = 1 }
    drin { print }' "$TODO"
}

blocker_zahl() {  # $1 = ID → Zahl der **Blocker:**-Zeilen im Task-Block
  task_block "$1" | grep -c '^\*\*Blocker:\*\*'
}

add_feedback() {  # $1 = ID, $2 = Versuch, $3 = Quelle, $4 = Text
  local text="$4"
  # Anfang UND Ende behalten: Test-Runner und Builds melden den eigentlichen
  # Fehler meist zuletzt — die ersten 4000 Zeichen allein wären oft nur "PASSED".
  if [ ${#text} -gt 4000 ]; then text="${text:0:800}
... (gekürzt) ...
${text: -3200}"; fi
  FEEDBACK="
**Feedback Versuch $2 (Quelle: $3):**
$(printf '%s\n' "$text" | sed 's/^/  /')
" ID="$1" LC_ALL=C awk -v BINMODE=3 '
    BEGIN { kopf = "^##[ \t]+" ENVIRON["ID"] ":" }
    /^##[ \t]+T-[0-9]+:/ {
      if (drin && !fertig) { printf "%s", ENVIRON["FEEDBACK"]; fertig = 1 }
      drin = (!fertig && $0 ~ kopf)
    }
    { print }
    END { if (drin && !fertig) printf "%s", ENVIRON["FEEDBACK"] }
  ' "$TODO" > "$TODO.tmp" && mv -f "$TODO.tmp" "$TODO"
}

# Zustandsdateien in state/ werden einmal beim Start gelesen und danach nur noch
# geschrieben: Der Runner hält Versuche und Diff-Basen im Speicher — ein Agent,
# der die Dateien während des Laufs verändert, beeinflusst ihn so nicht.
# Listen der Form "ID=WERT ID=WERT" (bash 3.2 kennt keine assoziativen Arrays).
liste_wert() { local e; for e in $1; do [ "${e%%=*}" = "$2" ] && { printf '%s' "${e#*=}"; return 0; }; done; return 0; }
liste_ohne() { local e aus=""; for e in $1; do [ "${e%%=*}" = "$2" ] || aus="$aus${aus:+ }$e"; done; printf '%s' "$aus"; }
save_attempts() {
  local e aus=""
  for e in $ATTEMPTS; do aus="$aus${aus:+, }\"${e%%=*}\": ${e#*=}"; done
  printf '{%s}' "$aus" > "$STATE_DIR/attempts.json"
}
save_basen() {
  local e
  : > "$STATE_DIR/task-base.txt"
  for e in $BASEN; do printf '%s %s\n' "${e%%=*}" "${e#*=}" >> "$STATE_DIR/task-base.txt"; done
}

# Der Agent läuft im Hintergrund, der Runner wartet mit "wait". timeout legt sich
# (ohne --foreground) in eine eigene Prozessgruppe — das Strg+C des Terminals
# erreicht den Agenten dann nicht, und beim Warten im Vordergrund schöbe Bash den
# INT-Trap bis zum Ende des Agent-Aufrufs auf: bis zu agentTimeoutMinutes, in denen
# der Agent weiter das Repo verändert. "wait" dagegen bricht bei einem Signal
# sofort ab; der Trap beendet über agent_stoppen timeout, das den Agenten samt
# Unterprozessen beendet (-k 10s: notfalls per KILL, auch beim Zeitlimit).
AGENT_PID=""
run_agent() {  # $1 = cmd-Template, $2 = Prompt-Pfad, $3 = Logdatei → Exit-Code (124 = Timeout)
  local cmd="$1" rc
  cmd="${cmd//\{PROMPT_FILE\}/"$2"}"
  cmd="${cmd//\{PROJECT_DIR\}/"$PROJECT_DIR"}"
  cmd="${cmd//\{LOOP_DIR\}/"$LOOP_DIR"}"
  # exec: $! ist damit timeout selbst — nicht eine Subshell, deren Ende timeout überlebte.
  ( cd "$PROJECT_DIR" && exec "$TIMEOUT_BIN" -k 10s "${TIMEOUT_MIN}m" bash -c "$cmd" ) > "$3" 2> "$3.err" &
  AGENT_PID=$!
  wait "$AGENT_PID"; rc=$?
  AGENT_PID=""
  return "$rc"
}

agent_stoppen() {  # beendet einen laufenden Agent-Aufruf (für den Signal-Trap)
  [ -n "$AGENT_PID" ] || return 0
  kill -TERM "$AGENT_PID" 2>/dev/null
  wait "$AGENT_PID" 2>/dev/null
  AGENT_PID=""
}

log_ende() {  # $1 = Logdatei → die letzten nicht-leeren Zeilen von Log und .err
  local p
  for p in "$1" "$1.err"; do [ -f "$p" ] && grep -v '^[[:space:]]*$' "$p" | tail -n 15; done
}

run_gates() {  # → globale Variablen GATES_OK / GATES_OUT
  if [ ! -f "$LOOP_DIR/gates.sh" ]; then GATES_OK=1; GATES_OUT="loop/gates.sh fehlt (fail-closed: rot)."; return; fi
  GATES_OUT=$(cd "$PROJECT_DIR" && bash "$LOOP_DIR/gates.sh" 2>&1)
  if [ $? -eq 0 ]; then GATES_OK=0; else GATES_OK=1; fi
  printf '%s\n' "$GATES_OUT" > "$STATE_DIR/gates-output.log"
}

read_verdict() {  # → globale Variablen VERDICT_PASS / VERDICT_TEXT (fail-closed)
  local v="$STATE_DIR/verdict.md" erste kopf
  VERDICT_PASS=1
  if [ ! -f "$v" ]; then VERDICT_TEXT="Verifier hat kein verdict.md geschrieben (fail-closed: FAIL)."; return; fi
  # UTF-16 (etwa aus einer Umleitung in PowerShell 5.1) umwandeln — der
  # PowerShell-Runner liest so eine Datei dank BOM-Erkennung ebenfalls richtig.
  kopf=$(hex_anfang "$v" 2)
  if { [ "$kopf" = "fffe" ] || [ "$kopf" = "feff" ]; } && command -v iconv >/dev/null 2>&1; then
    iconv -f UTF-16 -t UTF-8 "$v" > "$v.utf8" 2>/dev/null && mv -f "$v.utf8" "$v"
  fi
  # UTF-8-BOM entfernen — sonst matcht ^VERDICT nicht, obwohl die Datei
  # inhaltlich korrekt ist (Parität zum PowerShell-Runner, der BOM strippt).
  entferne_bom "$v"
  erste=$(grep -m1 -v '^[[:space:]]*$' "$v")
  # Wortgrenze: "VERDICT: PASSED_WITH_CONCERNS" ist kein PASS (fail-closed).
  if printf '%s' "$erste" | grep -qiE '^VERDICT:[[:space:]]*PASS([^[:alnum:]_]|$)'; then
    VERDICT_PASS=0; VERDICT_TEXT=$(grep -v '^[[:space:]]*$' "$v" | tail -n +2 | tr '\n' ' ')
  elif printf '%s' "$erste" | grep -qiE '^VERDICT:[[:space:]]*FAIL([^[:alnum:]_]|$)'; then
    VERDICT_PASS=1; VERDICT_TEXT=$(grep -v '^[[:space:]]*$' "$v" | tail -n +2 | tr '\n' ' ')
  else
    VERDICT_TEXT="verdict.md ohne gültige VERDICT-Zeile (fail-closed: FAIL). Erste Zeile: $erste"
  fi
}

# Committet alles, falls es etwas gibt. Rückgabe 1 nur, wenn der Commit selbst
# scheitert (z. B. ein pre-commit-Hook lehnt ab) — Ausgabe dann in COMMIT_OUT.
git_commit_all() {  # $1 = Message
  COMMIT_OUT=""
  [ -n "$(g status --porcelain 2>/dev/null)" ] || return 0
  g add -A >/dev/null 2>&1
  COMMIT_OUT=$(g commit --quiet -m "$1" 2>&1) || return 1
  return 0
}

fremde_aenderungen() {  # nicht committete Änderungen außerhalb von loop/tasks/ → ein Pfad je Zeile
  local z p
  g status --porcelain 2>/dev/null | while IFS= read -r z; do
    p="${z:3}"
    case "$p" in *" -> "*) p="${p##* -> }" ;; esac
    p="${p#\"}"
    case "$p" in loop/tasks/*) ;; *) printf '%s\n' "$p" ;; esac
  done
}

# stderr jeweils verwerfen: Warnungen wie "LF will be replaced by CRLF" gehören
# weder in geparste Ausgaben noch ins Terminal.
arbeitsstand() { { g status --porcelain -uall; g diff HEAD; } 2>/dev/null | g hash-object --stdin; }

manual_step() {  # $1 = Rolle, $2 = Prompt-Pfad
  echo ""
  echo ">>> MANUELLER MODUS ($1) — für IDEs ohne Headless-CLI (z. B. Antigravity):"
  echo ">>> 1. Öffne: $2"
  echo ">>> 2. Füge den Inhalt als Prompt in deine IDE ein und lass den Agenten arbeiten."
  echo ">>> 3. Wenn der Agent fertig ist, hier Enter drücken."
  read -r -p "    Bereit? " _
}

# Prompt mit fest zugewiesener Task: Runner und Agent wählen die Task nicht mehr
# unabhängig voneinander. Die Rollenzeile bleibt vorn.
neuer_prompt() {  # $1 = Vorlage, $2 = Runner-Zeile → auf stdout
  local erste="${1%%$'\n'*}"
  if [ "$erste" = "$1" ]; then printf '%s\n\n%s' "$2" "$1"; else printf '%s\n\n%s\n%s' "$erste" "$2" "${1#*$'\n'}"; fi
}

kurz() { printf '%.8s' "$1"; }

# ------------------------------------------------------------ Vorprüfungen
if [ ! -f "$STATE_DIR/loop.enabled" ]; then
  echo "Agent Loop ist AUS (Standard). Aktivieren: loop/loop-on.sh (oder loop-on.cmd) — dann erneut starten."
  exit 3
fi
if ! g rev-parse HEAD >/dev/null 2>&1; then
  echo "FEHLER: '$PROJECT_DIR' ist kein Git-Repository mit mindestens einem Commit (oder git fehlt im PATH). Der Loop braucht Git (Diffs, Checkpoints)."
  exit 4
fi
if [ ! -f "$CFG" ]; then echo "FEHLER: loop.config.json fehlt."; exit 5; fi
if [ ! -f "$TODO" ]; then echo "FEHLER: $TODO fehlt."; exit 5; fi
# Gleiche Pflichtfeld-Prüfung wie im PowerShell-Runner (Exit 5 statt stiller
# Defaults bei kaputter Config). Zahlenfelder strikt: "2.5" oder "drei" dürfen
# kein Limit stillschweigend aushebeln.
if [ -z "$(cfg_scalar agent)" ]; then echo "FEHLER: Pflichtfeld 'agent' fehlt in loop.config.json"; exit 5; fi
for FELD in maxAttemptsPerTask maxIterationsPerRun agentTimeoutMinutes; do
  WERT=$(cfg_scalar "$FELD")
  case "$WERT" in
    '') echo "FEHLER: Pflichtfeld '$FELD' fehlt in loop.config.json"; exit 5 ;;
    *[!0-9]*) echo "FEHLER: Pflichtfeld '$FELD' muss eine ganze Zahl ≥ 1 sein (ist: '$WERT')"; exit 5 ;;
  esac
  [ "$WERT" -ge 1 ] || { echo "FEHLER: Pflichtfeld '$FELD' muss eine ganze Zahl ≥ 1 sein (ist: '$WERT')"; exit 5; }
done
grep -q '"agents"' "$CFG" || { echo "FEHLER: Pflichtfeld 'agents' fehlt in loop.config.json"; exit 5; }

AGENT_NAME="${AGENT:-$(cfg_scalar agent)}"
AGENT_CMD=$(extract_cmd "$AGENT_NAME")
if [ -z "$AGENT_CMD" ] && [ "$MANUAL" -eq 0 ]; then
  echo "FEHLER: Agent-Preset '$AGENT_NAME' fehlt oder hat kein cmd (loop.config.json). Alternativ: --manual verwenden."
  exit 5
fi
VERIFIER_NAME=$(cfg_scalar verifierAgent); VERIFIER_NAME="${VERIFIER_NAME:-$AGENT_NAME}"
VERIFIER_CMD=$(extract_cmd "$VERIFIER_NAME")
# Strikt true/false (Groß-/Kleinschreibung egal) — ein "True" oder "yes" schaltete
# den Verifier sonst still ab, und aus fail-closed würde fail-open.
VERIFIER_ENABLED=$(cfg_scalar verifierEnabled | tr '[:upper:]' '[:lower:]'); VERIFIER_ENABLED="${VERIFIER_ENABLED:-true}"
case "$VERIFIER_ENABLED" in
  true|false) ;;
  *) echo "FEHLER: verifierEnabled muss true oder false sein (ist: '$VERIFIER_ENABLED')."; exit 5 ;;
esac
if [ "$VERIFIER_ENABLED" = "true" ] && [ "$MANUAL" -eq 0 ] && [ -z "$VERIFIER_CMD" ]; then
  echo "FEHLER: Verifier-Preset '$VERIFIER_NAME' fehlt oder hat kein cmd (loop.config.json)."
  exit 5
fi
# {PROMPT_TEXT} ist nicht mehr unterstützt (Shell-Injection / Prompt-Verstümmelung).
case "$AGENT_CMD$VERIFIER_CMD" in
  *'{PROMPT_TEXT}'*)
    echo "FEHLER: Ein Preset verwendet {PROMPT_TEXT} — nicht mehr unterstützt. Bitte auf {PROMPT_FILE} umstellen, z. B.:  claude -p --permission-mode acceptEdits --allowedTools Bash,Read,Edit,Write,Glob,Grep --max-turns 80 < \"{PROMPT_FILE}\""
    exit 5 ;;
esac

MAX_ITER=$(cfg_scalar maxIterationsPerRun)
[ "$MAX_ITER_OVERRIDE" -gt 0 ] && MAX_ITER="$MAX_ITER_OVERRIDE"
MAX_ATTEMPTS=$(cfg_scalar maxAttemptsPerTask)
TIMEOUT_MIN=$(cfg_scalar agentTimeoutMinutes)

# Das Zeitlimit ist ein hartes Sicherheitsnetz, kein Komfort: ohne GNU timeout
# (auf macOS als gtimeout über coreutils) lieber gar nicht starten, als eine
# hängende Agent-CLI unbegrenzt laufen zu lassen.
TIMEOUT_BIN=""
if command -v timeout >/dev/null 2>&1; then TIMEOUT_BIN=timeout
elif command -v gtimeout >/dev/null 2>&1; then TIMEOUT_BIN=gtimeout
elif [ "$MANUAL" -eq 0 ]; then
  echo "FEHLER: Weder 'timeout' noch 'gtimeout' gefunden — ohne sie gäbe es kein Zeitlimit für die Agent-CLI. macOS: brew install coreutils"
  exit 5
fi

mkdir -p "$STATE_DIR"
INFLIGHT="$STATE_DIR/in-flight.txt"

# Stand der Loop-Definition zu Laufbeginn: Gates, Prompts, Config und Skripte
# unter loop/ pflegt der Mensch. Ändert ein Worker sie, wird das zurückgesetzt
# (siehe Prüfkette) — sonst könnte er im selben Versuch die Gates entschärfen
# und dem Verifier ein "PASS" in den Prompt schreiben. Festgehalten VOR dem
# Wiederanlauf: Die Reste eines abgebrochenen Versuchs dürfen keine
# Manipulation zur neuen Wahrheit machen. Die Prompts liest der Runner deshalb
# hier einmal und nicht erst nach dem Worker.
START_SHA=$(g rev-parse HEAD)
lies_in WORKER_VORLAGE "$LOOP_DIR/PROMPT.md"
lies_in VERIFIER_VORLAGE "$LOOP_DIR/VERIFIER.md"
entferne_bom "$TODO"

# Wiederanlauf nach einem abgebrochenen Lauf (Strg+C, Fenster geschlossen,
# Absturz): Die Marke in-flight.txt nennt die Task, deren Versuch nicht zu Ende
# kam. Ihre Reste gehören ihr — sie werden als WIP committet, sonst blockierte
# die Prüfung auf ein sauberes Arbeitsverzeichnis. Und steht die Task schon auf
# "done", hat der Worker sie abgehakt, aber niemand hat sie geprüft: Sie geht
# zurück auf "open" und wird erneut bearbeitet und verifiziert.
if [ -f "$INFLIGHT" ]; then
  OFFEN=$(tr -d '[:space:]' < "$INFLIGHT")
  case "$OFFEN" in
    T-[0-9]*)
      if ! git_commit_all "loop($OFFEN): Reste eines abgebrochenen Versuchs [wip]"; then
        echo "FEHLER: Reste des abgebrochenen Versuchs von $OFFEN ließen sich nicht committen: $COMMIT_OUT"; exit 5
      fi
      if [ "$(task_status "$OFFEN")" = "done" ]; then
        set_status "$OFFEN" open
        echo "HINWEIS: Der vorige Lauf wurde während $OFFEN abgebrochen — die Task war abgehakt, aber nie verifiziert. Sie wird erneut bearbeitet und geprüft."
      fi ;;
  esac
  rm -f "$INFLIGHT"
fi

# Sauberes Arbeitsverzeichnis verlangen: Worker und Runner committen mit
# "git add -A". Nicht committete Änderungen landeten sonst ungeprüft im Commit
# der ersten Task und in ihrem Verifier-Diff — etwa die frisch installierten
# loop/-Dateien (Scope-Verstoß, die Task eskaliert nach drei Versuchen) oder eine
# vergessene .env. Ausnahme loop/tasks/: Dort trägt der Mensch Tasks ein und
# schreibt der Runner sein Protokoll.
FREMD=$(fremde_aenderungen)
if [ -n "$FREMD" ]; then
  echo "FEHLER: Nicht committete Änderungen außerhalb von loop/tasks/. Der Loop committet mit 'git add -A' —"
  echo "sie landeten sonst ungeprüft im Commit und im Verifier-Diff der ersten Task:"
  printf '%s\n' "$FREMD" | head -10 | sed 's/^/  /'
  ANZ=$(printf '%s\n' "$FREMD" | wc -l | tr -d ' ')
  [ "$ANZ" -gt 10 ] && echo "  … und $((ANZ - 10)) weitere"
  echo "Bitte committen, verwerfen oder in .gitignore aufnehmen — dann erneut starten."
  exit 5
fi

[ -f "$STATE_DIR/last-verified-sha" ] || g rev-parse HEAD > "$STATE_DIR/last-verified-sha"

ATTEMPTS=""
for PAAR in $(grep -o '"T-[0-9][0-9]*"[[:space:]]*:[[:space:]]*[0-9][0-9]*' "$STATE_DIR/attempts.json" 2>/dev/null | tr -d ' \t"'); do
  ATTEMPTS="$ATTEMPTS${ATTEMPTS:+ }${PAAR%%:*}=$((10#${PAAR#*:}))"
done
BASEN=""
if [ -f "$STATE_DIR/task-base.txt" ]; then
  while read -r ID SHA; do
    case "$ID" in T-[0-9]*) BASEN="$BASEN${BASEN:+ }$ID=$(printf '%s' "$SHA" | tr -d '\r')" ;; esac
  done < "$STATE_DIR/task-base.txt"
fi

if [ "$VERIFIER_ENABLED" = "true" ]; then VER_ANZEIGE="$VERIFIER_NAME"; else VER_ANZEIGE="deaktiviert"; fi
# Report-Erzeugung: fail-open, darf den Lauf niemals beeinflussen. report.sh
# schreibt nur im Problemfall etwas — das soll man sehen, aber nur einmal.
REPORT_HINWEISE=""
update_report() {  # $1=Iteration $2=TaskId $3=Versuch $4=aktiv(true/false) $5=Phase
  [ -f "$LOOP_DIR/report.sh" ] || return 0
  local aus zeile aktiv=""
  [ "$4" = "true" ] && aktiv="--lauf-aktiv"
  aus=$(bash "$LOOP_DIR/report.sh" --project-dir "$PROJECT_DIR" --iteration "${1:-0}" \
          --aktuelle-task "${2:-}" --versuch "${3:-0}" --phase "${5:-}" $aktiv 2>/dev/null) \
    || aus="$aus
  - Hinweis: Report konnte nicht erzeugt werden."
  while IFS= read -r zeile; do
    [ -n "${zeile//[[:space:]]/}" ] || continue
    case "$REPORT_HINWEISE" in *"|$zeile|"*) continue ;; esac
    REPORT_HINWEISE="$REPORT_HINWEISE|$zeile|"
    printf '%s\n' "$zeile"
  done <<EOF
$aus
EOF
  return 0
}

echo "Agent Loop gestartet — Projekt: $PROJECT_DIR | Agent: $AGENT_NAME | Verifier: $VER_ANZEIGE | max. $MAX_ITER Iterationen"
if [ -f "$LOOP_DIR/gates.sh" ] && grep -q 'Platzhalter-Gates aktiv' "$LOOP_DIR/gates.sh"; then
  echo "WARNUNG: loop/gates.sh enthält noch die Platzhalter-Gates — geprüft wird dann nur vom Verifier. Checks eintragen (siehe loop/GATES.md)."
fi

# ------------------------------------------------------------ Hauptschleife
ITERATION=0; ERLEDIGT=""; ESKALIERT=""
# Läuft auf JEDEM Weg aus dem Lauf — regulär, Iterationslimit (exit 2), Strg+C
# oder Fehler. Sonst bliebe current-task.txt liegen, und die Übersichtsseite
# behauptete für immer einen aktiven Lauf. Die Marke in-flight.txt bleibt dagegen
# absichtlich stehen, falls ein Versuch nicht zu Ende kam — sie steuert den
# Wiederanlauf.
LAUF_ENDE_ERLEDIGT=0
lauf_ende() {
  [ "$LAUF_ENDE_ERLEDIGT" -eq 1 ] && return 0
  LAUF_ENDE_ERLEDIGT=1
  rm -f "$STATE_DIR/current-task.txt"
  update_report "$ITERATION" "" 0 false ""
}
trap lauf_ende EXIT
# Strg+C, kill oder ein geschlossenes Terminal: erst den laufenden Agenten beenden
# (siehe run_agent), dann über lauf_ende aufräumen.
trap 'agent_stoppen; exit 130' INT TERM HUP
update_report 0 "" 0 true ""

while true; do
  entferne_bom "$TODO"
  ZEILE=$(next_task)
  [ -z "$ZEILE" ] && break
  TASK_ID="${ZEILE%%|*}"; REST="${ZEILE#*|}"; TASK_TITEL="${REST%|*}"

  ITERATION=$((ITERATION + 1))
  if [ "$ITERATION" -gt "$MAX_ITER" ]; then
    echo "ABBRUCH: Iterationslimit ($MAX_ITER) erreicht — Sicherheitsnetz gegen Endlosschleifen."
    exit 2
  fi

  BISHER=$(liste_wert "$ATTEMPTS" "$TASK_ID"); BISHER="${BISHER:-0}"
  if [ "$BISHER" -ge "$MAX_ATTEMPTS" ]; then
    # Eine eskalierte Task öffnet nur ein Mensch wieder — nachdem er sie
    # nachgeschärft hat. Sie bekommt ein neues Versuchsbudget statt eines
    # einzigen Restversuchs ("Versuch 4/3").
    ATTEMPTS=$(liste_ohne "$ATTEMPTS" "$TASK_ID"); save_attempts
    echo "  (Versuchszähler für $TASK_ID zurückgesetzt — die Task wurde nach einer Eskalation wieder geöffnet)"
    BISHER=0
  fi
  VERSUCH=$((BISHER + 1))
  echo "[Iteration $ITERATION] $TASK_ID '$TASK_TITEL' — Versuch $VERSUCH"

  # Diff-Basis dieser Task: der Stand vor ihrem ersten Versuch. So sieht der
  # Verifier alle ihre Versuche — auch über Läufe hinweg —, aber keine Commits,
  # die der Mensch zwischen zwei Läufen gemacht hat.
  BASIS=$(liste_wert "$BASEN" "$TASK_ID")
  if [ -z "$BASIS" ]; then BASIS=$(g rev-parse HEAD); BASEN="$BASEN${BASEN:+ }$TASK_ID=$BASIS"; save_basen; fi

  # --- Worker ---
  printf '%s' "$TASK_ID" > "$INFLIGHT"
  printf '%s' "$TASK_ID" > "$STATE_DIR/current-task.txt"
  # Der Report zeigt ab jetzt, woran gerade gearbeitet wird — nicht erst, wenn
  # der Versuch vorbei ist.
  update_report "$ITERATION" "$TASK_ID" "$VERSUCH" true worker
  KOPF_VORHER=$(kopfzeilen)
  BLOCKER_VORHER=$(blocker_zahl "$TASK_ID")
  PROMPT_PATH="$STATE_DIR/current-prompt.md"
  neuer_prompt "$WORKER_VORLAGE" "**Runner:** Deine Task in diesem Durchlauf ist **$TASK_ID** („$TASK_TITEL“) — bearbeite genau diese eine Task." > "$PROMPT_PATH"
  TIMEOUT_HIT=0
  if [ "$MANUAL" -eq 1 ]; then
    manual_step "WORKER" "$PROMPT_PATH"
  else
    AGENT_LOOP_ROLLE=worker run_agent "$AGENT_CMD" "$PROMPT_PATH" "$STATE_DIR/worker-output.log"
    CODE=$?
    [ "$CODE" -eq 124 ] && TIMEOUT_HIT=1
    # Die Agent-CLI ließ sich gar nicht starten (127 = "command not found") oder
    # brach ohne jede Änderung mit Fehler ab (nicht eingeloggt, Limit erreicht,
    # Netz weg): Das liegt nicht an der Task. Jeder weitere Versuch verbrannte nur
    # den Backlog — Lauf abbrechen, Versuch nicht zählen.
    if [ "$CODE" -ne 0 ] && [ "$CODE" -ne 124 ] && { [ "$CODE" -eq 127 ] || [ -z "$(g status --porcelain 2>/dev/null)" ]; }; then
      echo "ABBRUCH: Die Agent-CLI '$AGENT_NAME' ist mit Exit-Code $CODE gescheitert, ohne etwas zu ändern — vermutlich nicht installiert, nicht angemeldet oder ein Limit erreicht. Der Versuch zählt nicht."
      LOG_ENDE=$(log_ende "$STATE_DIR/worker-output.log")
      [ -n "$LOG_ENDE" ] && { echo "Letzte Ausgabe:"; printf '%s\n' "$LOG_ENDE" | sed 's/^/  /'; }
      exit 5
    fi
  fi

  # Nicht committete Änderungen sichern — auch nach Timeout, damit History und
  # Diff vollständig bleiben (Parität zum PowerShell-Runner).
  WIP_OK=1; git_commit_all "loop($TASK_ID): Versuch $VERSUCH [wip]" || WIP_OK=0

  # --- Fehlversuch-Prüfkette (fail-closed) ---
  QUELLE=""; TEXT=""; BLOCKER=0

  if [ "$TIMEOUT_HIT" -eq 1 ]; then
    QUELLE="runner"; TEXT="Agent-Timeout nach $TIMEOUT_MIN Minuten — Prozess beendet."
  fi

  if [ -z "$QUELLE" ] && [ "$WIP_OK" -eq 0 ]; then
    QUELLE="runner"; TEXT="WIP-Commit fehlgeschlagen (z. B. pre-commit-Hook): $COMMIT_OUT"
  fi

  # Vertrauensgrenze 1: Die Loop-Definition gehört dem Menschen.
  if [ -z "$QUELLE" ]; then
    # core.quotePath=false: Pfade roh — sonst setzte git Namen mit Umlauten in Anführungszeichen.
    DEF=$(g -c core.quotePath=false diff --name-only "$START_SHA" HEAD -- loop ':(exclude)loop/tasks' 2>/dev/null)
    if [ -n "$DEF" ]; then
      while IFS= read -r D; do
        [ -n "$D" ] || continue
        if g cat-file -e "$START_SHA:$D" 2>/dev/null; then g checkout "$START_SHA" -- "$D" >/dev/null 2>&1
        else g rm -q -f -- "$D" >/dev/null 2>&1; fi
      done <<EOF
$DEF
EOF
      git_commit_all "loop($TASK_ID): Loop-Definition wiederhergestellt" || true
      QUELLE="runner"
      TEXT="Protokollverstoß: Der Worker hat die Loop-Definition verändert ($(printf '%s' "$DEF" | tr '\n' ',' | sed 's/,/, /g')) — zurückgesetzt. Gates, Prompts, Config und Skripte unter loop/ pflegt ausschließlich der Mensch."
    fi
  fi

  # Vertrauensgrenze 2: Fremde Tasks sind tabu — ein "nebenbei" abgehakter
  # Nachbar gälte sonst als erledigt, ohne je geprüft zu werden.
  if [ -z "$QUELLE" ]; then
    KOPF_NACHHER=$(kopfzeilen); VERLETZT=""; GESEHEN=" "
    while IFS= read -r K; do
      ID=$(printf '%s' "$K" | sed -nE 's/^##[[:blank:]]+(T-[0-9]+):.*/\1/p')
      case "$GESEHEN" in *" $ID "*) continue ;; esac
      GESEHEN="$GESEHEN$ID "
      [ -n "$ID" ] && [ "$ID" != "$TASK_ID" ] || continue
      if [ "$(kopf_von "$KOPF_NACHHER" "$ID")" != "$K" ]; then
        ersetze_kopf "$ID" "$K"
        VERLETZT="$VERLETZT${VERLETZT:+, }$ID"
      fi
    done <<EOF
$KOPF_VORHER
EOF
    if [ -n "$VERLETZT" ]; then
      QUELLE="runner"; TEXT="Protokollverstoß: Der Worker hat fremde Task(s) verändert ($VERLETZT) — Kopfzeilen zurückgesetzt. Bearbeite ausschließlich die zugewiesene Task."
    fi
  fi

  if [ -z "$QUELLE" ]; then
    STATUS_JETZT=$(task_status "$TASK_ID")
    if [ "$STATUS_JETZT" != "done" ]; then
      QUELLE="runner"; TEXT="Task wurde nicht abgeschlossen (Status ist '$STATUS_JETZT' statt 'done'). Entweder Blocker oder Abbruch — siehe loop/state/worker-output.log (Fehlerausgabe: worker-output.log.err)."
      # PROMPT.md, Regel 10: Mit einer neuen **Blocker:**-Notiz gibt der Worker die
      # Task ab. Derselbe Auftrag scheiterte wieder — sie geht sofort an den Menschen.
      if [ "$(blocker_zahl "$TASK_ID")" -gt "$BLOCKER_VORHER" ]; then
        BLOCKER=1; TEXT="Der Worker hat einen Blocker gemeldet (siehe **Blocker:** im Task-Block). Kein neuer Versuch."
      fi
      LOG_ENDE=$(log_ende "$STATE_DIR/worker-output.log")
      [ -n "$LOG_ENDE" ] && TEXT="$TEXT
Letzte Ausgabe des Agenten:
$LOG_ENDE"
    fi
  fi

  if [ -z "$QUELLE" ]; then
    update_report "$ITERATION" "$TASK_ID" "$VERSUCH" true gates
    run_gates
    if [ "$GATES_OK" -ne 0 ]; then QUELLE="gates"; TEXT="$GATES_OUT"; fi
  fi

  if [ -z "$QUELLE" ]; then
    # Fail-closed: Ein scheiternder git diff darf nie einen veralteten Diff an den
    # Verifier durchreichen. "Leer" heißt: außerhalb von loop/tasks/ nichts
    # geändert — den Statuswechsel in todo.md enthält jeder WIP-Commit.
    if ! g diff "$BASIS" HEAD > "$STATE_DIR/current-diff.patch" 2> "$STATE_DIR/git-diff.err"; then
      rm -f "$STATE_DIR/current-diff.patch"
      QUELLE="runner"; TEXT="git diff fehlgeschlagen (fail-closed): $(cat "$STATE_DIR/git-diff.err")"
    else
      g diff --quiet "$BASIS" HEAD -- . ':(exclude)loop/tasks' 2>/dev/null
      case $? in
        0) QUELLE="runner"; TEXT="Leerer Diff — außerhalb von loop/tasks/ wurde nichts geändert. Eine Task ohne Änderung kann nicht 'done' sein." ;;
        1) ;;
        *) QUELLE="runner"; TEXT="git diff fehlgeschlagen (fail-closed)." ;;
      esac
    fi
  fi

  if [ -z "$QUELLE" ] && [ "$VERIFIER_ENABLED" = "true" ]; then
    rm -f "$STATE_DIR/verdict.md"
    # current-task.txt erneut schreiben — der Worker hätte sie verändern können.
    printf '%s' "$TASK_ID" > "$STATE_DIR/current-task.txt"
    neuer_prompt "$VERIFIER_VORLAGE" "**Runner:** Zu prüfen ist **$TASK_ID** („$TASK_TITEL“); der Diff liegt in loop/state/current-diff.patch." > "$PROMPT_PATH"
    update_report "$ITERATION" "$TASK_ID" "$VERSUCH" true verifier
    STAND_VORHER=$(arbeitsstand)
    if [ "$MANUAL" -eq 1 ]; then
      manual_step "VERIFIER" "$PROMPT_PATH"
    else
      # Der Stop-Hook erkennt daran die Verifier-Session und fordert dort keine
      # Nacharbeit am Code (siehe stop-gate.sh).
      AGENT_LOOP_ROLLE=verifier run_agent "$VERIFIER_CMD" "$PROMPT_PATH" "$STATE_DIR/verifier-output.log"
    fi
    if [ "$(arbeitsstand)" != "$STAND_VORHER" ]; then
      # Der Verifier darf nur sein Urteil schreiben. Seine Änderungen landeten
      # sonst im Commit der nächsten Task — gesichert, nicht verworfen.
      g stash push --include-untracked -m "loop($TASK_ID): Änderungen des Verifiers" >/dev/null 2>&1
      QUELLE="runner"; TEXT="Der Verifier hat Dateien verändert (fail-closed) — sein Urteil zählt nicht. Die Änderungen liegen in 'git stash list'."
    else
      read_verdict
      if [ "$VERDICT_PASS" -ne 0 ]; then QUELLE="verifier"; TEXT="$VERDICT_TEXT"; fi
    fi
  fi

  # --- Ergebnis ---
  if [ -z "$QUELLE" ]; then
    HEAD_SHA=$(g rev-parse HEAD)
    printf '%s' "$HEAD_SHA" > "$STATE_DIR/last-verified-sha"
    printf -- '- %s | %s | %s | %s\n' "$TASK_ID" "$TASK_TITEL" "$HEAD_SHA" "$(date '+%Y-%m-%d %H:%M')" >> "$DONE_LOG"
    ATTEMPTS=$(liste_ohne "$ATTEMPTS" "$TASK_ID"); save_attempts
    BASEN=$(liste_ohne "$BASEN" "$TASK_ID"); save_basen
    ERLEDIGT="$ERLEDIGT $TASK_ID"
    if [ "$VERIFIER_ENABLED" = "true" ]; then V_TEXT="Verifier PASS"; else V_TEXT="Verifier deaktiviert"; fi
    echo "  -> ERFOLG: Gates grün, $V_TEXT — verifiziert bei $(kurz "$HEAD_SHA")"
  else
    add_feedback "$TASK_ID" "$VERSUCH" "$QUELLE" "$TEXT"
    # Ein Blocker verbraucht das ganze Versuchsbudget: Nach dem Wiederöffnen durch
    # den Menschen beginnt die Task wie nach jeder Eskalation von vorn.
    ZAEHLER="$VERSUCH"; [ "$BLOCKER" -eq 1 ] && ZAEHLER="$MAX_ATTEMPTS"
    ATTEMPTS=$(liste_ohne "$ATTEMPTS" "$TASK_ID"); ATTEMPTS="$ATTEMPTS${ATTEMPTS:+ }$TASK_ID=$ZAEHLER"; save_attempts
    KOPF_EIGEN=$(kopf_von "$KOPF_VORHER" "$TASK_ID")
    if [ "$ZAEHLER" -ge "$MAX_ATTEMPTS" ]; then
      set_status "$TASK_ID" "escalated" "$KOPF_EIGEN"
      HEAD_SHA=$(g rev-parse HEAD)
      printf '%s' "$HEAD_SHA" > "$STATE_DIR/last-verified-sha"
      {
        echo ""
        echo "---"
        echo "Eskaliert am $(date '+%Y-%m-%d %H:%M') (Quelle: $QUELLE):"
        echo "Nicht verifizierte Reste in Commits $(kurz "$BASIS")..$(kurz "$HEAD_SHA") — bei Bedarf zurücksetzen."
        echo ""
        task_block "$TASK_ID"
      } >> "$STATE_DIR/escalations.md"
      BASEN=$(liste_ohne "$BASEN" "$TASK_ID"); save_basen
      ESKALIERT="$ESKALIERT $TASK_ID"
      echo "  -> FEHLVERSUCH ($QUELLE), Versuch $VERSUCH/$MAX_ATTEMPTS — ESKALIERT"
    else
      set_status "$TASK_ID" "open" "$KOPF_EIGEN"
      echo "  -> FEHLVERSUCH ($QUELLE), Versuch $VERSUCH/$MAX_ATTEMPTS — Feedback in todo.md geschrieben"
    fi
  fi
  # Versuch regulär zu Ende — erst jetzt fällt die Marke für den Wiederanlauf.
  rm -f "$INFLIGHT"
done

# ------------------------------------------------------------ Zusammenfassung
echo ""
echo "=============================================="
echo " Agent Loop beendet nach $ITERATION Iteration(en)"
echo "   Verifiziert erledigt:${ERLEDIGT:- keine}"
echo "   Eskaliert (deine Inbox: loop/state/escalations.md):${ESKALIERT:- keine}"
echo "=============================================="
exit 0
