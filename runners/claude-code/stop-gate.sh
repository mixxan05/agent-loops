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
# =====================================================================
DIR="$(cd "$(dirname "$0")" && pwd)"

# Garantie 1: Schalter-Check als allererste Aktion
[ -f "$DIR/state/loop.enabled" ] || exit 0

# Hook-Eingabe (JSON auf stdin) leeren — wird nicht benötigt, der
# Blockade-Deckel läuft über den eigenen Zähler.
cat >/dev/null 2>&1 || true

MAX_RUNDEN=3
COUNT_FILE="$DIR/state/stop-block-count"

case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*)
    AUSGABE=$(cd "$DIR/.." && powershell -NoProfile -ExecutionPolicy Bypass -File "$DIR/gates.ps1" 2>&1); CODE=$? ;;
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
  printf '%s\n' "$AUSGABE" | tail -c 1500
} >&2
exit 2
