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

Aus Git Bash läuft dieselbe Demo auch mit dem Bash-Runner:
`bash demo-run/loop/run-loop.sh --project-dir demo-run`.

Danach ansehen:

- `demo-run\loop\report.html` — die Übersichtsseite mit allem auf einen Blick
  (Posteingang mit T-003, verifizierte Tasks, Feedback-Historie)
- `demo-run\loop\tasks\todo.md` — Feedback-Historie und Status
- `demo-run\loop\tasks\done.md` — verifizierte Tasks mit Commit-SHA
- `demo-run\loop\state\escalations.md` — T-003 mit kompletter Begründung
- `git -C demo-run log --oneline` — die Arbeit des „Agenten" als Commits

Prüfen, ob die Übersichtsseite stimmt (Daten und — mit Edge oder Chrome — die
gerenderte Seite):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\demo\verify-report.ps1 -ProjectDir .\demo-run -NachVollemLauf
```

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
# Erwartung: 9 Iterationen, alle drei Tasks eskalieren (T-002 scheitert im
# 1. Versuch an den Gates, alle übrigen Versuche am fehlenden Verdict)
Remove-Item Env:MOCK_NO_VERDICT
```

## Blocker-Test

`MOCK_BLOCKER=1` lässt den Mock-Worker bei T-001 einen Blocker melden. Der Runner
muss die Task sofort eskalieren, statt denselben Auftrag noch zweimal zu starten:

```powershell
.\demo\setup-demo.ps1 -Force          # frisches Backlog
.\demo-run\loop\loop-on.cmd           # Schalter wieder AN
$env:MOCK_BLOCKER = "1"
powershell -NoProfile -ExecutionPolicy Bypass -File .\demo-run\loop\run-loop.ps1 -ProjectDir .\demo-run
# Erwartung: 6 Iterationen, T-001 eskaliert nach Versuch 1/3 (T-002 und T-003 wie im normalen Lauf)
Remove-Item Env:MOCK_BLOCKER
```

**Voraussetzung:** Die Demo läuft nur unter Windows — `setup-demo.ps1`,
`install.ps1` und `run-loop.ps1` rufen `cmd.exe` auf, und das Preset `mock`
startet Windows PowerShell (`powershell`); ein unter macOS/Linux installiertes
`pwsh` genügt nicht. Das Toolkit selbst (`install.sh`, `run-loop.sh`,
`report.sh`) läuft auch dort. Mit echter Agent-CLI statt Mock: in
`demo-run\loop\loop.config.json` das Feld `"agent"` auf `claude-code` (oder
`codex`, `cursor`, …) stellen.
