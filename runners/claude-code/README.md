# Claude-Code-Adapter

Was Claude Code gegenüber dem generischen Runner zusätzlich bekommt:

| Komponente | Wirkung |
|---|---|
| `stop-gate.ps1` (→ `<projekt>/loop/`) | **Stop-Hook**: Claude Code kann eine Session nicht beenden, solange die Quality Gates rot sind (Exit-Code 2 blockiert das Ende). Bei Loop AUS vollständig transparent. |
| `settings-template.json` (→ `.claude/settings.json`) | Registriert den Stop-Hook projektweit. Der Installer merged vorsichtig (Backup, nie blind überschreiben). |
| `agents/loop-verifier.md` (→ `.claude/agents/`) | Subagent für adversariale Reviews — nutzbar im Loop und interaktiv („nutze loop-verifier auf den letzten Diff"). |

Der Loop selbst läuft über den generischen Runner mit dem Preset `claude-code`
(`claude -p … --permission-mode acceptEdits --max-turns 80`). Der Verifier wird
als separater `claude -p`-Aufruf mit frischem Kontext gestartet — echte
Unabhängigkeit vom Worker.

**Sicherheits-Design:** Der Stop-Hook prüft als Allererstes die Flag-Datei
`loop/state/loop.enabled`. Fehlt sie (Standard), ist der Hook ein No-Op —
deine normale interaktive Arbeit wird nie blockiert.
