<!-- agent-loop:start -->
## Agent Loop

Dieses Projekt hat ein Agent-Loop-System unter `loop/` (Backlog:
`loop/tasks/todo.md`, Gates: `loop/gates.ps1|sh`, Doku: `loop/GATES.md`).

**Schalter-Regel (wichtig):** Das Loop-Protokoll gilt **nur**, wenn die Datei
`loop/state/loop.enabled` existiert. Fehlt sie (Standard), arbeite ganz normal
und ignoriere das `loop/`-Verzeichnis, außer der Mensch bittet ausdrücklich darum.

**Rollen bei aktivem Loop:** Startet dich der Runner, nennt die erste Zeile des
Prompts deine Rolle. Bei `LOOP-ROLLE: WORKER` gilt ausschließlich
`loop/PROMPT.md` — genau eine Task, Gates grün, committen, abhaken. Bei
`LOOP-ROLLE: VERIFIER` gilt ausschließlich `loop/VERIFIER.md` — prüfen, Urteil
schreiben, keinen Code ändern. Ohne Rollenzeile (interaktive Session) arbeitest
du normal. `loop/state/` gehört dem Runner, einzige Ausnahme ist das Urteil des
Verifiers (`loop/state/verdict.md`); fremde Tasks nie anfassen.

Bei Installation mit `-Agent claude-code` gibt es zusätzlich den Stop-Hook
(`loop/stop-gate.sh`, bei ausgeschaltetem Loop ein No-Op) und für adversariale
Reviews den Subagenten `loop-verifier`.
<!-- agent-loop:end -->
