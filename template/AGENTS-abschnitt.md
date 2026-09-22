<!-- agent-loop:start -->
## Agent Loop

Dieses Projekt hat ein Agent-Loop-System unter `loop/`.

**Schalter-Regel (wichtig):** Das Loop-Protokoll gilt **nur**, wenn die Datei
`loop/state/loop.enabled` existiert. Fehlt sie (Standard), arbeitest du ganz
normal und ignorierst das `loop/`-Verzeichnis, außer der Mensch bittet dich
ausdrücklich darum.

Wenn der Loop aktiv ist und der Runner dich gestartet hat, nennt die erste
Zeile deines Prompts deine Rolle. Als Worker (`LOOP-ROLLE: WORKER`) gilt
ausschließlich dein Arbeitsauftrag aus `loop/PROMPT.md` (eine Task aus
`loop/tasks/todo.md`, Gates grün machen, committen, abhaken); als Verifier
(`LOOP-ROLLE: VERIFIER`) ausschließlich `loop/VERIFIER.md` (prüfen, Urteil
schreiben, keinen Code ändern). `loop/state/` gehört dem Runner, einzige
Ausnahme ist das Urteil des Verifiers (`loop/state/verdict.md`); fremde Tasks
nie anfassen.
<!-- agent-loop:end -->
