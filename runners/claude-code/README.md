# Claude-Code-Adapter

Was Claude Code gegenüber dem generischen Runner zusätzlich bekommt:

| Komponente | Wirkung |
|---|---|
| `stop-gate.sh` (→ `<projekt>/loop/`) | **Stop-Hook** (cross-platform, läuft via Git Bash auch unter Windows): Rote Quality Gates blockieren das Session-Ende (Exit-Code 2) für **bis zu 3 Nacharbeitsrunden in Folge**, danach Freigabe mit Warnung. Bei Loop AUS vollständig transparent. |
| `settings-template.json` (→ `.claude/settings.json`) | Registriert den Stop-Hook projektweit. `install.ps1` merged vorsichtig in bestehende Settings (Backup, nie blind überschreiben); `install.sh` legt die Datei nur an, wenn sie fehlt, und merged **nicht**. |
| `agents/loop-verifier.md` (→ `.claude/agents/`) | Subagent für adversariale Reviews — nutzbar im Loop und interaktiv („nutze loop-verifier auf den letzten Diff"). Eine bereits vorhandene Datei wird nie überschrieben. |

Der Loop selbst läuft über den generischen Runner mit dem Preset `claude-code`
(`claude -p … --permission-mode acceptEdits --max-turns 80`). Der Verifier wird
als separater `claude -p`-Aufruf mit frischem Kontext gestartet — echte
Unabhängigkeit vom Worker.

**Sicherheits-Design:** Der Stop-Hook prüft als Allererstes (noch vor dem
stdin-Read) die Flag-Datei `loop/state/loop.enabled`. Fehlt sie (Standard),
ist der Hook ein No-Op — deine normale interaktive Arbeit wird nie blockiert.
Der Nacharbeits-Zähler liegt in `loop/state/stop-block-count` und wird bei
grünen Gates automatisch zurückgesetzt.
