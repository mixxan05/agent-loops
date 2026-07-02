# Demo — der komplette Loop, tokenfrei

Die Demo spielt alle Loop-Pfade mit einem **Mock-Agenten** durch (fixes Drehbuch,
keine echte Agent-CLI, keine Kosten):

| Task | Drehbuch | Getesteter Pfad |
|---|---|---|
| T-001 | korrekt gelöst | Happy Path: Gates grün → Verifier PASS → verifiziert |
| T-002 | Versuch 1 mit Konventionsfehler, Versuch 2 korrekt | Gate-FAIL → Feedback in todo.md → Retry → Erfolg |
| T-003 | Gates grün, aber inhaltlich falsch | Verifier-FAIL ×3 → Eskalation |

## Ablauf

```powershell
# 1. Demo-Projekt frisch aufbauen (inkl. Installer-Test)
.\demo\setup-demo.ps1 -Force

# 2. Loop einschalten (Ein-Klick)
.\demo-run\loop\loop-on.cmd

# 3. Loop laufen lassen
powershell -NoProfile -ExecutionPolicy Bypass -File .\demo-run\loop\run-loop.ps1 -ProjectDir .\demo-run
```

Danach ansehen:

- `demo-run\loop\tasks\todo.md` — Feedback-Historie und Status
- `demo-run\loop\tasks\done.md` — verifizierte Tasks mit Commit-SHA
- `demo-run\loop\state\escalations.md` — T-003 mit kompletter Begründung
- `git -C demo-run log --oneline` — die Arbeit des „Agenten" als Commits

## Fail-closed-Test

`MOCK_NO_VERDICT=1` lässt den Mock-Verifier **kein** verdict.md schreiben —
der Runner muss das als FAIL werten. Wichtig: Nach einem normalen Demo-Lauf
sind alle Tasks erledigt/eskaliert, und `setup-demo.ps1 -Force` setzt auch den
Schalter zurück — deshalb beide Schritte wiederholen:

```powershell
.\demo\setup-demo.ps1 -Force          # frisches Backlog
.\demo-run\loop\loop-on.cmd           # Schalter wieder AN
$env:MOCK_NO_VERDICT = "1"
powershell -NoProfile -ExecutionPolicy Bypass -File .\demo-run\loop\run-loop.ps1 -ProjectDir .\demo-run
# Erwartung: jede Task scheitert am Verifier (fail-closed) und eskaliert
Remove-Item Env:MOCK_NO_VERDICT
```

**Voraussetzung:** Der Mock-Agent ist ein PowerShell-Skript — die Demo braucht
Windows oder ein installiertes PowerShell (`pwsh`). Das Toolkit selbst läuft
auch ohne. Mit echter Agent-CLI statt Mock: in `demo-run\loop\loop.config.json`
das Feld `"agent"` auf `claude-code` (oder `codex`, `cursor`, …) stellen.
