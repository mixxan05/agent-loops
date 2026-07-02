<!-- agent-loop:start -->
## Agent Loop

Dieses Projekt hat ein Agent-Loop-System unter `loop/`.

**Schalter-Regel (wichtig):** Das Loop-Protokoll gilt **nur**, wenn die Datei
`loop/state/loop.enabled` existiert. Fehlt sie (Standard), arbeitest du ganz
normal und ignorierst das `loop/`-Verzeichnis, außer der Mensch bittet dich
ausdrücklich darum.

Wenn der Loop aktiv ist und du als Loop-Worker gestartet wurdest, gilt
ausschließlich dein Arbeitsauftrag aus `loop/PROMPT.md` (eine Task aus
`loop/tasks/todo.md`, Gates grün machen, committen, abhaken). Fasse nie
`loop/state/` oder fremde Tasks an.
<!-- agent-loop:end -->
