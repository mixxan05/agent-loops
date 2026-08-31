#!/usr/bin/env bash
# =====================================================================
#  Agent Loop — Generischer Runner (Bash: Git-Bash, macOS, Linux)
#  Funktionsgleich zu run-loop.ps1. Prompts werden IMMER als Datei
#  übergeben ({PROMPT_FILE}, z. B. per stdin-Redirect) — {PROMPT_TEXT}
#  ist absichtlich nicht unterstützt (Shell würde Prompt-Inhalte
#  interpretieren bzw. ausführen).
#
#  Exit-Codes: 0 = fertig | 2 = Iterationslimit | 3 = Loop ist AUS
#              4 = kein Git-Repo | 5 = Konfigurations-/Protokollfehler
# =====================================================================
set -u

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

LOOP_DIR="$PROJECT_DIR/loop"
STATE_DIR="$LOOP_DIR/state"
TODO="$LOOP_DIR/tasks/todo.md"
DONE_LOG="$LOOP_DIR/tasks/done.md"
CFG="$LOOP_DIR/loop.config.json"

# ---------------------------------------------------------------- Helfer
cfg_scalar() {  # $1 = Key → Wert (Zahl/bool/String ohne Quotes), leer wenn fehlt
  grep -m1 -o "\"$1\"[[:space:]]*:[[:space:]]*[^,}]*" "$CFG" 2>/dev/null \
    | sed -E "s/\"$1\"[[:space:]]*:[[:space:]]*//; s/^\"//; s/\"?[[:space:]]*$//"
}

extract_cmd() {  # $1 = Preset-Name → cmd-Template (Konvention: Preset einzeilig)
  local line rest out c prev i
  line=$(grep -m1 "\"$1\"[[:space:]]*:[[:space:]]*{" "$CFG") || return 1
  case "$line" in *'"cmd"'*) ;; *) return 1 ;; esac
  rest="${line#*\"cmd\"}"; rest="${rest#*\"}"
  out=""; prev=""
  for (( i=0; i<${#rest}; i++ )); do
    c="${rest:$i:1}"
    if [ "$c" = '"' ] && [ "$prev" != '\' ]; then break; fi
    out="$out$c"; prev="$c"
  done
  printf '%s' "$out" | sed 's/\\"/"/g'
}

# Statuszeile ist am ZEILENENDE verankert und whitespace-tolerant —
# identische Semantik wie der PowerShell-Runner: ein "[status: …]" mitten
# im Titel kann weder Parsing noch Ersetzung treffen.
CRIT_REST='[[:space:]]*(\[critical:[^]]*\])?[[:space:]]*$'

next_task() {  # → "ID|Titel|Status" der obersten offenen Task, leer wenn keine
  sed -nE "s/^##[[:space:]]+(T-[0-9]+):[[:space:]]*(.*[^[:space:]])[[:space:]]*\[status:[[:space:]]*(open|in-progress)\]$CRIT_REST/\1|\2|\3/p" "$TODO" | head -1
}

task_status() {  # $1 = ID → aktueller Status
  sed -nE "s/^##[[:space:]]+$1:.*\[status:[[:space:]]*([a-zA-Z-]+)\]$CRIT_REST/\1/p" "$TODO" | head -1
}

set_status() {  # $1 = ID, $2 = neuer Status
  # [a-zA-Z-]+ statt Status-Alternation: repariert auch Protokollverstöße
  # des Workers (z. B. "DONE"), statt die Task unsichtbar zu machen.
  sed -i.bak -E "s/^(##[[:space:]]+$1:.*\[status:[[:space:]]*)[a-zA-Z-]+(\]$CRIT_REST)/\1$2\2/" "$TODO" && rm -f "$TODO.bak"
}

task_block() {  # $1 = ID → kompletter Task-Block
  awk -v id="$1" '
    $0 ~ ("^## " id ":") { drin=1 }
    drin && $0 ~ /^## T-[0-9]+:/ && $0 !~ ("^## " id ":") { exit }
    drin { print }
  ' "$TODO"
}

add_feedback() {  # $1 = ID, $2 = Versuch, $3 = Quelle, $4 = Text
  local text="$4"
  if [ ${#text} -gt 4000 ]; then text="${text:0:4000}
... (gekürzt)"; fi
  FEEDBACK="
**Feedback Versuch $2 (Quelle: $3):**
$(printf '%s\n' "$text" | sed 's/^/  /')
" ID="$1" awk '
    BEGIN { drin=0; fertig=0 }
    /^## T-[0-9]+:/ {
      if (drin && !fertig) { printf "%s", ENVIRON["FEEDBACK"]; fertig=1 }
      drin = ($0 ~ ("^## " ENVIRON["ID"] ":"))
    }
    { print }
    END { if (drin && !fertig) printf "%s", ENVIRON["FEEDBACK"] }
  ' "$TODO" > "$TODO.tmp" && mv "$TODO.tmp" "$TODO"
}

attempts_get() {  # $1 = ID → Zahl (0 wenn nicht vorhanden)
  local n
  n=$(grep -o "\"$1\"[[:space:]]*:[[:space:]]*[0-9]*" "$STATE_DIR/attempts.json" 2>/dev/null | grep -o '[0-9]*$' | head -1)
  echo "${n:-0}"
}

attempts_write() {  # $1 = ID, $2 = Zahl (0 = Eintrag entfernen); attempts.json neu aufbauen
  local paare neu="" p id
  paare=$(grep -o '"T-[0-9]*"[[:space:]]*:[[:space:]]*[0-9]*' "$STATE_DIR/attempts.json" 2>/dev/null | sed 's/"//g; s/[[:space:]]*:[[:space:]]*/=/')
  for p in $paare; do
    id="${p%%=*}"
    [ "$id" = "$1" ] && continue
    neu="$neu\"$id\": ${p##*=}, "
  done
  [ "$2" -gt 0 ] && neu="$neu\"$1\": $2, "
  neu="${neu%, }"
  printf '{%s}' "$neu" > "$STATE_DIR/attempts.json"
}

run_agent() {  # $1 = cmd-Template, $2 = Prompt-Pfad, $3 = Logdatei → Exit-Code (124 = Timeout)
  local cmd="$1"
  cmd="${cmd//\{PROMPT_FILE\}/$2}"
  cmd="${cmd//\{PROJECT_DIR\}/$PROJECT_DIR}"
  cmd="${cmd//\{LOOP_DIR\}/$LOOP_DIR}"
  if command -v timeout >/dev/null 2>&1; then
    ( cd "$PROJECT_DIR" && timeout "${TIMEOUT_MIN}m" bash -c "$cmd" ) > "$3" 2>&1
  else
    echo "WARNUNG: 'timeout' nicht verfügbar — Agent läuft ohne Zeitlimit." >&2
    ( cd "$PROJECT_DIR" && bash -c "$cmd" ) > "$3" 2>&1
  fi
}

run_gates() {  # → globale Variablen GATES_OK / GATES_OUT
  if [ ! -f "$LOOP_DIR/gates.sh" ]; then GATES_OK=1; GATES_OUT="loop/gates.sh fehlt (fail-closed: rot)."; return; fi
  GATES_OUT=$(cd "$PROJECT_DIR" && bash "$LOOP_DIR/gates.sh" 2>&1)
  if [ $? -eq 0 ]; then GATES_OK=0; else GATES_OK=1; fi
}

read_verdict() {  # → globale Variablen VERDICT_PASS / VERDICT_TEXT (fail-closed)
  local v="$STATE_DIR/verdict.md" erste
  VERDICT_PASS=1
  if [ ! -f "$v" ]; then VERDICT_TEXT="Verifier hat kein verdict.md geschrieben (fail-closed: FAIL)."; return; fi
  # UTF-8-BOM entfernen — sonst matcht ^VERDICT nicht, obwohl die Datei
  # inhaltlich korrekt ist (Parität zum PowerShell-Runner, der BOM strippt).
  sed -i.bak '1s/^\xEF\xBB\xBF//' "$v" 2>/dev/null && rm -f "$v.bak"
  erste=$(grep -m1 -v '^[[:space:]]*$' "$v")
  if printf '%s' "$erste" | grep -qiE '^VERDICT:[[:space:]]*PASS'; then
    VERDICT_PASS=0; VERDICT_TEXT=$(grep -v '^[[:space:]]*$' "$v" | tail -n +2 | tr '\n' ' ')
  elif printf '%s' "$erste" | grep -qiE '^VERDICT:[[:space:]]*FAIL'; then
    VERDICT_PASS=1; VERDICT_TEXT=$(grep -v '^[[:space:]]*$' "$v" | tail -n +2 | tr '\n' ' ')
  else
    VERDICT_TEXT="verdict.md ohne gültige VERDICT-Zeile (fail-closed: FAIL). Erste Zeile: $erste"
  fi
}

git_commit_all() {  # $1 = Message; committet nur, wenn es Änderungen gibt
  if [ -n "$(git -C "$PROJECT_DIR" status --porcelain)" ]; then
    git -C "$PROJECT_DIR" add -A >/dev/null 2>&1
    git -C "$PROJECT_DIR" commit --quiet -m "$1" >/dev/null 2>&1
  fi
}

manual_step() {  # $1 = Rolle, $2 = Prompt-Pfad
  echo ""
  echo ">>> MANUELLER MODUS ($1) — für IDEs ohne Headless-CLI (z. B. Antigravity):"
  echo ">>> 1. Öffne: $2"
  echo ">>> 2. Füge den Inhalt als Prompt in deine IDE ein und lass den Agenten arbeiten."
  echo ">>> 3. Wenn der Agent fertig ist, hier Enter drücken."
  read -r -p "    Bereit? " _
}

escalate() {  # $1 = ID, $2 = Quelle
  set_status "$1" "escalated"
  # Nicht verifizierte Reste der eskalierten Task würden sonst im Diff der
  # NÄCHSTEN Task auftauchen und deren Verifier-Urteil vergiften — deshalb
  # rückt last-verified-sha dokumentiert vor (Parität zum PowerShell-Runner).
  local kopf alt
  kopf=$(git -C "$PROJECT_DIR" rev-parse HEAD)
  alt=$(cat "$STATE_DIR/last-verified-sha" 2>/dev/null | tr -d '[:space:]')
  printf '%s' "$kopf" > "$STATE_DIR/last-verified-sha"
  {
    echo ""
    echo "---"
    echo "Eskaliert am $(date '+%Y-%m-%d %H:%M') (Quelle: $2):"
    echo "Nicht verifizierte Reste in Commits $(printf '%.8s' "$alt")..$(printf '%.8s' "$kopf") — bei Bedarf zurücksetzen."
    echo ""
    task_block "$1"
  } >> "$STATE_DIR/escalations.md"
}

# ------------------------------------------------------------ Vorprüfungen
if [ ! -f "$STATE_DIR/loop.enabled" ]; then
  echo "Agent Loop ist AUS (Standard). Aktivieren: loop/loop-on.sh (oder loop-on.cmd) — dann erneut starten."
  exit 3
fi
if ! git -C "$PROJECT_DIR" rev-parse HEAD >/dev/null 2>&1; then
  echo "FEHLER: '$PROJECT_DIR' ist kein Git-Repository mit mindestens einem Commit. Der Loop braucht Git (Diffs, Checkpoints)."
  exit 4
fi
if [ ! -f "$CFG" ]; then echo "FEHLER: loop.config.json fehlt."; exit 5; fi
if [ ! -f "$TODO" ]; then echo "FEHLER: $TODO fehlt."; exit 5; fi
# Gleiche Pflichtfeld-Prüfung wie im PowerShell-Runner (Exit 5 statt
# stiller Defaults bei kaputter Config).
for FELD in agent maxAttemptsPerTask maxIterationsPerRun agentTimeoutMinutes; do
  if [ -z "$(cfg_scalar "$FELD")" ]; then echo "FEHLER: Pflichtfeld '$FELD' fehlt in loop.config.json"; exit 5; fi
done
grep -q '"agents"' "$CFG" || { echo "FEHLER: Pflichtfeld 'agents' fehlt in loop.config.json"; exit 5; }

AGENT_NAME="${AGENT:-$(cfg_scalar agent)}"
AGENT_CMD=$(extract_cmd "$AGENT_NAME")
if [ -z "$AGENT_CMD" ] && [ "$MANUAL" -eq 0 ]; then
  echo "FEHLER: Agent-Preset '$AGENT_NAME' fehlt oder hat kein cmd (loop.config.json). Alternativ: --manual verwenden."
  exit 5
fi
VERIFIER_NAME=$(cfg_scalar verifierAgent); VERIFIER_NAME="${VERIFIER_NAME:-$AGENT_NAME}"
[ -z "$VERIFIER_NAME" ] && VERIFIER_NAME="$AGENT_NAME"
VERIFIER_CMD=$(extract_cmd "$VERIFIER_NAME")
VERIFIER_ENABLED=$(cfg_scalar verifierEnabled); VERIFIER_ENABLED="${VERIFIER_ENABLED:-true}"
if [ "$VERIFIER_ENABLED" = "true" ] && [ "$MANUAL" -eq 0 ] && [ -z "$VERIFIER_CMD" ]; then
  echo "FEHLER: Verifier-Preset '$VERIFIER_NAME' fehlt oder hat kein cmd (loop.config.json)."
  exit 5
fi
# {PROMPT_TEXT} ist nicht mehr unterstützt (Shell-Injection / Prompt-Verstümmelung).
case "$AGENT_CMD$VERIFIER_CMD" in
  *'{PROMPT_TEXT}'*)
    echo "FEHLER: Ein Preset verwendet {PROMPT_TEXT} — nicht mehr unterstützt. Bitte auf {PROMPT_FILE} umstellen, z. B.:  claude -p ... < \"{PROMPT_FILE}\""
    exit 5 ;;
esac

MAX_ITER=$(cfg_scalar maxIterationsPerRun); MAX_ITER="${MAX_ITER:-20}"
[ "$MAX_ITER_OVERRIDE" -gt 0 ] && MAX_ITER="$MAX_ITER_OVERRIDE"
MAX_ATTEMPTS=$(cfg_scalar maxAttemptsPerTask); MAX_ATTEMPTS="${MAX_ATTEMPTS:-3}"
TIMEOUT_MIN=$(cfg_scalar agentTimeoutMinutes); TIMEOUT_MIN="${TIMEOUT_MIN:-30}"

[ -f "$STATE_DIR/last-verified-sha" ] || git -C "$PROJECT_DIR" rev-parse HEAD > "$STATE_DIR/last-verified-sha"

if [ "$VERIFIER_ENABLED" = "true" ]; then VER_ANZEIGE="$VERIFIER_NAME"; else VER_ANZEIGE="deaktiviert"; fi
# Report-Erzeugung: fail-open, darf den Lauf niemals beeinflussen.
update_report() {  # $1=Iteration $2=TaskId $3=Versuch $4=aktiv(true/false)
  [ -f "$LOOP_DIR/report.sh" ] || return 0
  local zusatz=""
  [ "$4" = "true" ] && zusatz="--lauf-aktiv"
  bash "$LOOP_DIR/report.sh" --project-dir "$PROJECT_DIR"        --iteration "${1:-0}" --aktuelle-task "${2:-}" --versuch "${3:-0}" $zusatz >/dev/null 2>&1     || echo "  - Hinweis: Report konnte nicht erzeugt werden."
  return 0
}

echo "Agent Loop gestartet — Projekt: $PROJECT_DIR | Agent: $AGENT_NAME | Verifier: $VER_ANZEIGE | max. $MAX_ITER Iterationen"
update_report 0 "" 0 true

# ------------------------------------------------------------ Hauptschleife
ITERATION=0; ERLEDIGT=""; ESKALIERT=""

while true; do
  ZEILE=$(next_task)
  [ -z "$ZEILE" ] && break
  TASK_ID="${ZEILE%%|*}"; REST="${ZEILE#*|}"; TASK_TITEL="${REST%|*}"

  ITERATION=$((ITERATION + 1))
  if [ "$ITERATION" -gt "$MAX_ITER" ]; then
    echo "ABBRUCH: Iterationslimit ($MAX_ITER) erreicht — Sicherheitsnetz gegen Endlosschleifen."
    exit 2
  fi

  VERSUCH=$(( $(attempts_get "$TASK_ID") + 1 ))
  echo "[Iteration $ITERATION] $TASK_ID '$TASK_TITEL' — Versuch $VERSUCH"

  # --- Worker ---
  printf '%s' "$TASK_ID" > "$STATE_DIR/current-task.txt"
  PROMPT_PATH="$STATE_DIR/current-prompt.md"
  cat "$LOOP_DIR/PROMPT.md" > "$PROMPT_PATH"
  TIMEOUT_HIT=0
  if [ "$MANUAL" -eq 1 ]; then
    manual_step "WORKER" "$PROMPT_PATH"
  else
    run_agent "$AGENT_CMD" "$PROMPT_PATH" "$STATE_DIR/worker-output.log"
    [ $? -eq 124 ] && TIMEOUT_HIT=1
  fi

  git_commit_all "loop($TASK_ID): Versuch $VERSUCH [wip]"

  # --- Fehlversuch-Prüfkette (fail-closed) ---
  QUELLE=""; TEXT=""

  if [ "$TIMEOUT_HIT" -eq 1 ]; then
    QUELLE="runner"; TEXT="Agent-Timeout nach $TIMEOUT_MIN Minuten — Prozess beendet."
  fi

  if [ -z "$QUELLE" ]; then
    STATUS_JETZT=$(task_status "$TASK_ID")
    if [ "$STATUS_JETZT" != "done" ]; then
      QUELLE="runner"; TEXT="Task wurde nicht abgeschlossen (Status ist '$STATUS_JETZT' statt 'done'). Entweder Blocker oder Abbruch — siehe loop/state/worker-output.log."
    fi
  fi

  if [ -z "$QUELLE" ]; then
    run_gates
    if [ "$GATES_OK" -ne 0 ]; then QUELLE="gates"; TEXT="$GATES_OUT"; fi
  fi

  if [ -z "$QUELLE" ]; then
    SHA_ALT=$(cat "$STATE_DIR/last-verified-sha" | tr -d '[:space:]')
    git -C "$PROJECT_DIR" diff "$SHA_ALT" HEAD > "$STATE_DIR/current-diff.patch"
    if [ ! -s "$STATE_DIR/current-diff.patch" ]; then
      QUELLE="runner"; TEXT="Leerer Diff — es wurden keine Änderungen committet. Eine Task ohne Änderung kann nicht 'done' sein."
    fi
  fi

  if [ -z "$QUELLE" ] && [ "$VERIFIER_ENABLED" = "true" ]; then
    rm -f "$STATE_DIR/verdict.md"
    cat "$LOOP_DIR/VERIFIER.md" > "$PROMPT_PATH"
    if [ "$MANUAL" -eq 1 ]; then
      manual_step "VERIFIER" "$PROMPT_PATH"
    else
      run_agent "$VERIFIER_CMD" "$PROMPT_PATH" "$STATE_DIR/verifier-output.log"
    fi
    read_verdict
    if [ "$VERDICT_PASS" -ne 0 ]; then QUELLE="verifier"; TEXT="$VERDICT_TEXT"; fi
  fi

  # --- Ergebnis ---
  if [ -z "$QUELLE" ]; then
    HEAD_SHA=$(git -C "$PROJECT_DIR" rev-parse HEAD)
    printf '%s' "$HEAD_SHA" > "$STATE_DIR/last-verified-sha"
    printf -- '- %s | %s | %s | %s\n' "$TASK_ID" "$TASK_TITEL" "$HEAD_SHA" "$(date '+%Y-%m-%d %H:%M')" >> "$DONE_LOG"
    attempts_write "$TASK_ID" 0
    ERLEDIGT="$ERLEDIGT $TASK_ID"
    echo "  -> ERFOLG: Gates grün, Verifier PASS — verifiziert bei $(printf '%.8s' "$HEAD_SHA")"
    update_report "$ITERATION" "" 0 true
  else
    add_feedback "$TASK_ID" "$VERSUCH" "$QUELLE" "$TEXT"
    attempts_write "$TASK_ID" "$VERSUCH"
    if [ "$VERSUCH" -ge "$MAX_ATTEMPTS" ]; then
      escalate "$TASK_ID" "$QUELLE"
      ESKALIERT="$ESKALIERT $TASK_ID"
      echo "  -> FEHLVERSUCH ($QUELLE), Versuch $VERSUCH/$MAX_ATTEMPTS — ESKALIERT"
      update_report "$ITERATION" "$TASK_ID" "$VERSUCH" true
    else
      set_status "$TASK_ID" "open"
      echo "  -> FEHLVERSUCH ($QUELLE), Versuch $VERSUCH/$MAX_ATTEMPTS — Feedback in todo.md geschrieben"
      update_report "$ITERATION" "$TASK_ID" "$VERSUCH" true
    fi
  fi
done

# ------------------------------------------------------------ Zusammenfassung
echo ""
echo "=============================================="
# Laufende Task ist beendet — sonst zeigt ein späterer manueller Report-Aufruf
# die letzte Task als vermeintlich aktiv ("Versuch 0/3").
rm -f "$STATE_DIR/current-task.txt"
update_report "$ITERATION" "" 0 false
echo " Agent Loop beendet nach $ITERATION Iteration(en)"
echo "   Verifiziert erledigt:${ERLEDIGT:- keine}"
echo "   Eskaliert (deine Inbox: loop/state/escalations.md):${ESKALIERT:- keine}"
echo "=============================================="
exit 0
