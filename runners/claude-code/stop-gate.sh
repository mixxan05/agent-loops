#!/usr/bin/env bash
# =====================================================================
#  Agent Loop — Claude-Code-Stop-Hook (wird nach <projekt>/loop/ installiert)
#
#  Cross-platform: Claude Code führt Hook-Kommandos unter Windows via
#  Git Bash aus, auf macOS/Linux via sh/bash — dieses eine Skript deckt
#  alle Plattformen ab.
#
#  Zuverlässigkeits-Garantien:
#  1. Loop AUS (loop/state/loop.enabled fehlt) -> sofort exit 0,
#     noch VOR jedem stdin-Zugriff. Der Hook ist bei normaler Arbeit
#     vollständig unsichtbar.
#  2. Rote Gates blockieren das Session-Ende (exit 2) für bis zu
#     3 Nacharbeitsrunden in Folge (Zähler in state/stop-block-count),
#     danach Freigabe mit Warnung — keine Endlos-Blockade.
#  3. Gates laufen als eigener Prozess: gates.ps1 unter Windows,
#     gates.sh sonst.
#  4. Die Verifier-Session des Runners (AGENT_LOOP_ROLLE=verifier) bleibt
#     unberührt: Der Verifier ändert keinen Code, eine Aufforderung zur
#     Nacharbeit widerspräche seinem Auftrag — und die Gates hat der Runner
#     unmittelbar vorher selbst geprüft.
# =====================================================================
DIR="$(cd "$(dirname "$0")" && pwd)"

# Garantie 1: Schalter-Check als allererste Aktion
[ -f "$DIR/state/loop.enabled" ] || exit 0
# Garantie 4
[ "${AGENT_LOOP_ROLLE:-}" = "verifier" ] && exit 0

# Hook-Eingabe (JSON auf stdin) leeren — wird nicht benötigt, der
# Blockade-Deckel läuft über den eigenen Zähler.
cat >/dev/null 2>&1 || true

MAX_RUNDEN=3
COUNT_FILE="$DIR/state/stop-block-count"

case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*)
    # Windows-Pfad per cygpath: MSYS wandelt POSIX-Pfade mit ' [ ] * ? ; oder :
    # nicht um — in "O'Brien" oder "app[v2]" fände PowerShell die Gates sonst
    # nie, und jede Session bekäme drei sinnlose Nacharbeitsrunden.
    GATES_WIN="$DIR/gates.ps1"
    command -v cygpath >/dev/null 2>&1 && GATES_WIN="$(cygpath -w "$DIR/gates.ps1")"
    # Die Gate-Ausgabe als UTF-8-Bytes durchreichen: PowerShell schriebe sonst in
    # der Konsolen-Codepage (CP850), und Claude läse Umlaute als Zeichensalat.
    # Die Codepage selbst umzustellen verbietet sich — sie gilt für die ganze
    # Konsole und verstümmelte die Ausgabe des PowerShell-Runners.
    AUSGABE=$(cd "$DIR/.." && AGENT_LOOP_GATES="$GATES_WIN" \
      powershell -NoProfile -ExecutionPolicy Bypass -Command '
        $o = & $env:AGENT_LOOP_GATES 2>&1 | Out-String; $c = $LASTEXITCODE
        if ($null -eq $c) { $c = 0 }
        $b = [System.Text.Encoding]::UTF8.GetBytes($o)
        $s = [Console]::OpenStandardOutput(); $s.Write($b, 0, $b.Length); $s.Flush()
        exit $c'); CODE=$? ;;
  *)
    AUSGABE=$(cd "$DIR/.." && bash "$DIR/gates.sh" 2>&1); CODE=$? ;;
esac

if [ "$CODE" -eq 0 ]; then
  rm -f "$COUNT_FILE"
  exit 0
fi

N=$(cat "$COUNT_FILE" 2>/dev/null || echo 0)
case "$N" in ''|*[!0-9]*) N=0 ;; esac
N=$((N + 1))

if [ "$N" -gt "$MAX_RUNDEN" ]; then
  rm -f "$COUNT_FILE"
  echo "Agent Loop: Gates nach $MAX_RUNDEN erzwungenen Nacharbeitsrunden weiterhin ROT — gebe frei. Bitte manuell prüfen (loop/gates.*)." >&2
  exit 0
fi

printf '%s' "$N" > "$COUNT_FILE"
{
  echo "Agent Loop: Quality Gates sind ROT — Session-Ende blockiert (Nacharbeitsrunde $N/$MAX_RUNDEN). Behebe die folgenden Fehler und beende erneut:"
  LAENGE=$(printf '%s\n' "$AUSGABE" | wc -c | tr -d ' ')
  if [ "$LAENGE" -gt 1500 ]; then
    echo "(gekürzt: die letzten 1500 von $LAENGE Bytes; die ganze Ausgabe zeigen die Gates selbst: loop/gates.ps1 bzw. loop/gates.sh)"
  fi
  # Die letzten 1500 Bytes — ein Schnitt mitten in einem Umlaut hinterließe am
  # Anfang verwaiste UTF-8-Folgebytes (10xxxxxx); sed entfernt sie. Die
  # Bytegrenzen kommen aus printf, weil BSD-sed (macOS) kein \x kennt.
  printf '%s\n' "$AUSGABE" | tail -c 1500 | LC_ALL=C sed "1s/^[$(printf '\200-\277')]*//"
} >&2
exit 2
