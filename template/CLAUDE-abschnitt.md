<!-- agent-loop:start -->
## Agent Loop

Dieses Projekt hat ein Agent-Loop-System unter `loop/` (Backlog:
`loop/tasks/todo.md`, Gates: `loop/gates.ps1|sh`, Doku: `loop/GATES.md`).

**Schalter-Regel (wichtig):** Das Loop-Protokoll gilt **nur**, wenn die Datei
`loop/state/loop.enabled` existiert. Fehlt sie (Standard), arbeite ganz normal
und ignoriere das `loop/`-Verzeichnis, außer der Mensch bittet ausdrücklich darum.
Der Stop-Hook (`loop/stop-gate.ps1`) ist bei ausgeschaltetem Loop ein No-Op.

Bei aktivem Loop: Arbeitsauftrag ist `loop/PROMPT.md` — genau eine Task,
Gates grün, committen, abhaken. Nie `loop/state/` oder fremde Tasks anfassen.
Für adversariale Reviews steht der Subagent `loop-verifier` bereit.
<!-- agent-loop:end -->
