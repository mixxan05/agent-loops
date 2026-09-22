# Claude-Code-Adapter

Was Claude Code gegenüber dem generischen Runner zusätzlich bekommt:

| Komponente | Wirkung |
|---|---|
| `stop-gate.sh` (→ `<projekt>/loop/`) | **Stop-Hook** (cross-platform; unter Windows ist Git for Windows inkl. Git Bash nötig, über das Claude Code Hook-Kommandos ausführt): Rote Quality Gates blockieren das Session-Ende (Exit-Code 2) für **bis zu 3 Nacharbeitsrunden in Folge**, danach Freigabe mit Warnung. Bei Loop AUS vollständig transparent; in den Verifier-Sessions des Runners (`AGENT_LOOP_ROLLE=verifier`) ebenfalls. |
| `settings-template.json` (→ `.claude/settings.json`) | Registriert den Stop-Hook projektweit. `install.ps1` merged vorsichtig in bestehende Settings (Backup in `loop/state/settings.json.bak`, nie blind überschreiben, eine unlesbare Datei wird vorab abgewiesen); `install.sh` legt die Datei nur an, wenn sie fehlt, und merged **nicht**. |
| `agents/loop-verifier.md` (→ `.claude/agents/`) | Subagent für adversariale Reviews in interaktiven Sessions („nutze loop-verifier auf T-003 und den letzten Commit" — Task-ID nennen, `loop/state/current-task.txt` existiert nur während eines Laufs). Der Loop ruft ihn nicht auf. Eine bereits vorhandene Datei wird nie überschrieben. |

Der Loop selbst läuft über den generischen Runner mit dem Preset `claude-code`
(`claude -p --permission-mode acceptEdits --allowedTools Bash,Read,Edit,Write,Glob,Grep --max-turns 80 < "{PROMPT_FILE}"`
— `--allowedTools` ist Pflicht, siehe README). Der Verifier wird als separater
`claude -p`-Aufruf mit frischem Kontext und `VERIFIER.md` gestartet — echte
Unabhängigkeit vom Worker.

**Sicherheits-Design:** Der Stop-Hook prüft als Allererstes (noch vor dem
stdin-Read) die Flag-Datei `loop/state/loop.enabled`. Fehlt sie (Standard),
ist der Hook ein No-Op — deine normale interaktive Arbeit wird nie blockiert.
Der Nacharbeits-Zähler liegt in `loop/state/stop-block-count` und wird bei
grünen Gates automatisch zurückgesetzt. Die Gate-Diagnose erreicht Claude als
UTF-8, auch wenn der Projektpfad Apostrophe oder eckige Klammern enthält.
