#!/usr/bin/env bash
# =====================================================================
#  Agent Loop — Harte Quality Gates (Bash)
#
#  Vertrag: Exit 0 = grün. Jeder andere Exit-Code = rot.
#  Diagnose auf stdout ausgeben — sie wird dem Agenten als Feedback
#  in die Task geschrieben.
#
#  WICHTIG: Diese Datei ist der Hebel des gesamten Loops.
#  Leere Gates = kein Schutz. Trage die Checks deines Projekts ein
#  und halte gates.ps1 funktionsgleich.
# =====================================================================
cd "$(dirname "$0")/.." || exit 1   # ins Projekt-Root wechseln

# --- Beispiel Node/TypeScript ----------------------------------------
# npm test --silent 2>&1 || { echo "GATE ROT: npm test fehlgeschlagen"; exit 1; }
# npx tsc --noEmit 2>&1  || { echo "GATE ROT: Typfehler (tsc)"; exit 1; }

# --- Beispiel Python ---------------------------------------------------
# python -m pytest -q 2>&1 || { echo "GATE ROT: pytest fehlgeschlagen"; exit 1; }

# Diese Zeile löschen, sobald echte Checks eingetragen sind — an ihr erkennen
# Runner und Übersichtsseite, dass die Gates noch Platzhalter sind.
echo "WARNUNG: Platzhalter-Gates aktiv — es sind noch keine Projekt-Checks eingetragen (loop/gates.sh)."
exit 0
