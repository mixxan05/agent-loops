# Lessons — Regeln aus Fehlern

Der Worker-Agent liest diese Datei **vor jeder Task** und muss die Regeln befolgen.

So entsteht der Selbstverbesserungs-Loop: Rutscht ein Fehlertyp durch
(Gate rot, Verifier-FAIL, Eskalation), wird hier eine Regel ergänzt —
vom Menschen kuratiert, gern vom Agenten vorgeschlagen. Ziel: **Die ganze
Fehlerklasse kommt nie wieder vor**, nicht nur der Einzelfall.

Format: eine Regel pro Punkt — konkret, mit Ursache. Vage Regeln („sei sorgfältig")
sind wertlos.

## Regeln

- Beispiel (löschen): Vor jedem Commit `git status` prüfen — beim Task T-042
  wurden generierte Dateien mit committet, weil `.gitignore` unvollständig war.
