#!/usr/bin/env bash
# Demo-Gates (Bash-Pendant): Datei-Checks, keine Runtime nötig.
CFG="$(cd "$(dirname "$0")/.." && pwd)/app/config.txt"
if [ ! -f "$CFG" ]; then
  echo "GATE ROT: app/config.txt fehlt."
  exit 1
fi
if grep -qE '^[A-ZÄÖÜ][^=]*=' "$CFG"; then
  echo "GATE ROT: Config-Key beginnt mit Großbuchstaben — Konvention dieses Projekts: Keys werden kleingeschrieben."
  exit 1
fi
echo "Gates grün: app/config.txt vorhanden, alle Keys kleingeschrieben."
exit 0
