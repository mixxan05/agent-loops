#!/usr/bin/env bash
# =====================================================================
#  Agent Loop — Installer (Bash: Git-Bash, macOS, Linux)
#    bash install.sh --target /pfad/zum/projekt [--agent claude-code]
#
#  Exit-Codes: 0 = ok | 4 = kein Git-Repo / git fehlt | 5 = bereits
#              installiert, Zielpfad fehlt oder unbekannter Agent
#  Nach der Installation ist der Loop AUS (Standard).
# =====================================================================
set -u
QUELLE="$(cd "$(dirname "$0")" && pwd)"
TARGET=""; AGENT=""

while [ $# -gt 0 ]; do
  case "$1" in
    --target) TARGET="$2"; shift 2 ;;
    --agent)  AGENT="$2"; shift 2 ;;
    *) echo "Unbekannter Parameter: $1 (erlaubt: --target --agent)"; exit 5 ;;
  esac
done

[ -z "$TARGET" ] && { echo "FEHLER: --target <projektpfad> fehlt."; exit 5; }
[ -d "$TARGET" ] || { echo "FEHLER: Zielpfad '$TARGET' existiert nicht."; exit 5; }
# Absolut machen: Ein relativer Pfad landete sonst im ausgegebenen Startbefehl,
# und der Runner wechselt zum Arbeiten ins Projekt — dort liefe er ins Leere.
TARGET="$(cd "$TARGET" && pwd)" || { echo "FEHLER: Zielpfad nicht zugreifbar."; exit 5; }

# Agent VOR jeder Änderung prüfen: Ein Tippfehler ("claude") oder Zeichen wie
# "/" und "&" landeten sonst über sed ungeprüft in loop.config.json.
if [ -n "$AGENT" ]; then
  PRESETS=$(sed -nE 's/^[[:space:]]*"([^"]+)"[[:space:]]*:[[:space:]]*\{[[:space:]]*"cmd".*/\1/p' "$QUELLE/template/loop/loop.config.json")
  if ! printf '%s\n' "$PRESETS" | grep -qxF -- "$AGENT"; then
    echo "FEHLER: Unbekannter Agent '$AGENT'. Verfügbar: $(printf '%s ' $PRESETS)"
    exit 5
  fi
fi

if ! command -v git >/dev/null 2>&1; then
  echo "FEHLER: git wurde nicht gefunden (PATH). Der Loop braucht Git (Diffs für den Verifier, Commits als Checkpoints)."
  exit 4
fi
# git per cd im Ziel starten statt mit "git -C <pfad>": Git Bash wandelt einen
# POSIX-Pfad mit ' [ ] * ? ; oder : für native Programme nicht um — git.exe
# fände "O'Brien" oder "app[v2]" sonst nie. Das Arbeitsverzeichnis erbt es immer.
if ! (cd "$TARGET" && git rev-parse HEAD) >/dev/null 2>&1; then
  echo "FEHLER: '$TARGET' ist kein Git-Repository mit mindestens einem Commit."
  echo "Der Loop braucht Git (Diffs für den Verifier, Commits als Checkpoints)."
  echo "Einrichten mit:  git -C \"$TARGET\" init  und einem ersten Commit — dann erneut ausführen."
  exit 4
fi

ZIEL_LOOP="$TARGET/loop"
if [ -e "$ZIEL_LOOP" ]; then
  echo "FEHLER: '$ZIEL_LOOP' existiert bereits — Installation abgebrochen (nichts überschrieben)."
  exit 5
fi

echo "Agent Loop wird installiert nach: $TARGET"

# 1) Kern + Runner kopieren
cp -R "$QUELLE/template/loop" "$ZIEL_LOOP"
cp "$QUELLE/runners/generic/run-loop.ps1" "$ZIEL_LOOP/run-loop.ps1"
cp "$QUELLE/runners/generic/run-loop.sh"  "$ZIEL_LOOP/run-loop.sh"
chmod +x "$ZIEL_LOOP"/*.sh 2>/dev/null
echo "  - loop/ mit Protokoll, Gates, Toggle und Runnern angelegt."

# 2) Default-Agent setzen (Name ist oben gegen die Presets geprüft)
if [ -n "$AGENT" ]; then
  sed -i.bak -E "s/(\"agent\"[[:space:]]*:[[:space:]]*\")[^\"]*(\")/\1$AGENT\2/" "$ZIEL_LOOP/loop.config.json" \
    && rm -f "$ZIEL_LOOP/loop.config.json.bak"
  echo "  - Standard-Agent auf '$AGENT' gesetzt."
fi

# 3) AGENTS.md / CLAUDE.md (Marker-idempotent anhängen)
abschnitt_anhaengen() {  # $1 = Zieldatei, $2 = Abschnittsdatei
  if [ -f "$1" ] && grep -q "agent-loop:start" "$1"; then
    echo "  - $(basename "$1"): Agent-Loop-Abschnitt existiert bereits — übersprungen."
    return
  fi
  if [ -f "$1" ]; then printf '\n\n' >> "$1"; fi
  cat "$2" >> "$1"
  echo "  - $(basename "$1"): Agent-Loop-Abschnitt ergänzt."
}
abschnitt_anhaengen "$TARGET/AGENTS.md" "$QUELLE/template/AGENTS-abschnitt.md"
abschnitt_anhaengen "$TARGET/CLAUDE.md" "$QUELLE/template/CLAUDE-abschnitt.md"

# 4) .gitignore ergänzen (idempotent; erkennt auch "/loop/state/" und "loop/state")
GI="$TARGET/.gitignore"
if [ -f "$GI" ] && grep -qE '^/?loop/state/?[[:space:]]*$' "$GI"; then
  if grep -qE '^/?loop/report\.html[[:space:]]*$' "$GI"; then
    echo "  - .gitignore: Einträge bereits vorhanden."
  else
    printf '\n# Agent Loop — erzeugte Übersichtsseite\nloop/report.html\n' >> "$GI"
    echo "  - .gitignore: loop/report.html ergänzt."
  fi
else
  [ -f "$GI" ] && printf '\n' >> "$GI"
  cat "$QUELLE/template/gitignore-snippet.txt" >> "$GI"
  echo "  - .gitignore: loop/state/ und loop/report.html ergänzt."
fi

# 5) .gitattributes ergänzen: Zeilenenden der Loop-Skripte festschreiben —
#    Windows-Klone bekämen die .sh-Dateien sonst mit CRLF (core.autocrlf), und
#    eine Bash außerhalb von Git Bash bricht daran ab, auch im Stop-Hook.
GA="$TARGET/.gitattributes"
if [ -f "$GA" ] && grep -qE '^/?loop/\*\.sh[[:space:]]' "$GA"; then
  echo "  - .gitattributes: Einträge bereits vorhanden."
else
  [ -f "$GA" ] && printf '\n' >> "$GA"
  cat "$QUELLE/template/gitattributes-snippet.txt" >> "$GA"
  echo "  - .gitattributes: Zeilenenden der Loop-Skripte ergänzt."
fi

# 6) Claude-Code-Extras
if [ "$AGENT" = "claude-code" ]; then
  cp "$QUELLE/runners/claude-code/stop-gate.sh" "$ZIEL_LOOP/stop-gate.sh"
  chmod +x "$ZIEL_LOOP/stop-gate.sh" 2>/dev/null
  mkdir -p "$TARGET/.claude/agents"
  if [ -f "$TARGET/.claude/agents/loop-verifier.md" ]; then
    echo "  - HINWEIS: .claude/agents/loop-verifier.md existiert bereits — NICHT überschrieben."
  else
    cp "$QUELLE/runners/claude-code/agents/loop-verifier.md" "$TARGET/.claude/agents/loop-verifier.md"
    echo "  - Subagent loop-verifier nach .claude/agents/ installiert."
  fi
  SETTINGS="$TARGET/.claude/settings.json"
  if [ ! -f "$SETTINGS" ]; then
    cp "$QUELLE/runners/claude-code/settings-template.json" "$SETTINGS"
    echo "  - .claude/settings.json mit Stop-Hook angelegt."
  else
    echo "  - HINWEIS: .claude/settings.json existiert — bitte Stop-Hook manuell ergänzen"
    echo "    (Vorlage: runners/claude-code/settings-template.json; der PowerShell-Installer kann automatisch mergen)."
  fi
fi

echo ""
echo "Installation abgeschlossen. Der Agent Loop ist AUS (Standard)."
echo "  Nächste Schritte:"
echo "  1. loop/gates.sh + gates.ps1 mit deinen Projekt-Checks befüllen (siehe loop/GATES.md)"
echo "  2. Tasks in loop/tasks/todo.md eintragen"
echo "  3. Installation committen — der Runner startet nur mit sauberem Arbeitsverzeichnis:"
echo "       git -C \"$TARGET\" add -A && git -C \"$TARGET\" commit -m \"Agent Loop installiert\""
echo "  4. Einschalten:  bash \"$ZIEL_LOOP/loop-on.sh\"   (Ausschalten: loop-off.sh)"
echo "     Starten:      bash \"$ZIEL_LOOP/run-loop.sh\" --project-dir \"$TARGET\""
exit 0
