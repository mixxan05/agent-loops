# Agent-Loop-Toolkit — Implementierungsplan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Wiederverwendbares Agent-Loop-Toolkit: deterministischer Runner orchestriert Worker- und Verifier-Agenten über ein dateibasiertes Protokoll; nativer Claude-Code-Adapter (Stop-Hook-Gate) + generischer Runner für Codex/Cursor/Kimi/Antigravity/custom; Ein-Klick An/Aus (Standard AUS).

**Architecture:** Gemeinsamer Kern (`template/loop/` = Markdown-Protokoll + Gate-Skripte) wird per Installer in Zielprojekte kopiert — inklusive Runner, sodass jedes Projekt selbstenthalten ist. Loop-Logik deterministisch in PowerShell/Bash, Intelligenz in Prompts, Zustand in Git + `loop/state/` (gitignored). Fail-closed überall.

**Tech Stack:** PowerShell 5.1-kompatibel (primär, Windows), Bash (Git-Bash/macOS/Linux), Git, Markdown, JSON. Keine weiteren Abhängigkeiten (kein jq, kein Node/Python im Kern).

## Global Constraints

- Alle Texte (Prompts, Meldungen, Kommentare, Docs) auf **Deutsch mit echten Umlauten** (ä, ö, ü, ß) — nie transliterieren.
- Dateien schreiben: **UTF-8 ohne BOM** via `[System.IO.File]::WriteAllText($pfad, $text)` mit `New-Object System.Text.UTF8Encoding($false)`; nie `Out-File` ohne Encoding.
- PowerShell 5.1: kein `&&`/`||`, kein Ternary, kein `?.`; Fehlerbehandlung via `try/catch` + `$LASTEXITCODE`.
- **Fail-closed:** fehlende/unlesbare Verdict-Datei = FAIL; crashende Gates = rot; nicht gesetzter Task-Status = Fehlversuch.
- Standardzustand nach Installation: Loop **AUS** (`loop/state/loop.enabled` existiert nicht).
- Ein Toolkit-Repo-Commit pro Task (Messages deutsch, `Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>`).

## Zentrale Verträge (gelten für ALLE Tasks)

**Verzeichnislayout im Zielprojekt nach Installation:**

```
<projekt>/loop/
├── PROMPT.md, VERIFIER.md, GATES.md, loop.config.json
├── gates.ps1, gates.sh
├── run-loop.ps1, run-loop.sh          # generischer Runner (mitkopiert!)
├── stop-gate.ps1                      # nur bei -Agent claude-code
├── loop-on.cmd, loop-off.cmd, loop-on.sh, loop-off.sh
├── tasks/todo.md, tasks/done.md, tasks/lessons.md
└── state/                             # gitignored
    ├── loop.enabled                   # DER Schalter (Existenz = AN)
    ├── attempts.json                  # {"T-002": 1}  (nur Runner schreibt)
    ├── current-task.txt               # ID der laufenden Task, z. B. T-001
    ├── current-prompt.md              # effektiver Prompt des letzten Aufrufs
    ├── current-diff.patch             # Diff last-verified-sha → HEAD
    ├── verdict.md                     # Verifier-Ausgabe
    ├── last-verified-sha              # eine Zeile: Commit-SHA
    ├── escalations.md                 # Eskalations-Protokoll
    └── worker-output.log / verifier-output.log
```

**Task-Format `tasks/todo.md`** (strikt; Statuszeile ist maschinell geparst):

```markdown
## T-001: Kurztitel [status: open] [critical: no]
**Ziel:** …
**Akzeptanz:**
- [ ] prüfbares Kriterium
**Scope:** erlaubte Dateien/Verzeichnisse
```

- Kopfzeilen-Regex (PS): `^##\s+(T-\d+):\s*(.+?)\s*\[status:\s*(open|in-progress|done|escalated)\]`
- Ein Block reicht bis zur nächsten `^## T-`-Zeile oder EOF. Statuswechsel = Regex-Replace nur in der Kopfzeile.
- Runner fügt Feedback ans Blockende an: `**Feedback Versuch N (Quelle: gates|verifier|runner):**` + eingerückter Text (max. 4000 Zeichen).

**`loop.config.json`** (ein Key pro Zeile, `cmd` immer einzeilig — Bash-Parser-Konvention):

```json
{
  "agent": "mock",
  "maxAttemptsPerTask": 3,
  "maxIterationsPerRun": 20,
  "agentTimeoutMinutes": 30,
  "verifierEnabled": true,
  "verifierAgent": "",
  "agents": {
    "claude-code": { "cmd": "claude -p \"{PROMPT_TEXT}\" --permission-mode acceptEdits --max-turns 80" },
    "codex": { "cmd": "codex exec --full-auto \"{PROMPT_TEXT}\"" },
    "cursor": { "cmd": "cursor-agent -p \"{PROMPT_TEXT}\" --force" },
    "kimi": { "cmd": "kimi --prompt \"{PROMPT_TEXT}\"" },
    "mock": { "cmd": "powershell -NoProfile -ExecutionPolicy Bypass -File \"{LOOP_DIR}/mock-agent.ps1\" -PromptFile \"{PROMPT_FILE}\" -ProjectDir \"{PROJECT_DIR}\"" },
    "custom": { "cmd": "" }
  }
}
```

- `verifierAgent: ""` = gleiches Preset wie Worker. Platzhalter: `{PROMPT_FILE}`, `{PROMPT_TEXT}` (Inhalt, `"`→`\"` escaped), `{PROJECT_DIR}`, `{LOOP_DIR}`.
- Kimi-Preset trägt im Template einen Kommentar in GATES.md/README: Flags gegen installierte Version prüfen.

**Verdict-Protokoll:** Verifier schreibt `loop/state/verdict.md`; erste nicht-leere Zeile muss matchen `^VERDICT:\s*(PASS|FAIL)` (case-insensitive). Alles andere/fehlend → FAIL.

**Gates-Vertrag:** `gates.ps1`/`gates.sh` laufen im Projekt-Root, Exit 0 = grün, sonst rot; Diagnose auf stdout.

**Runner-Iterations-Algorithmus (verbindlich):**

```
1. Flag fehlt → Meldung + Exit 3. Kein Git-Repo → Meldung + Exit 4.
2. last-verified-sha fehlt → mit `git rev-parse HEAD` initialisieren.
3. Nächste Task = erster Block mit status open ODER in-progress. Keiner → Zusammenfassung + Exit 0.
4. current-task.txt schreiben; Worker-Prompt (PROMPT.md) nach current-prompt.md; Agent-Cmd ausführen (Timeout).
5. `git add -A` + WIP-Commit, falls Änderungen ("loop(T-XXX): Versuch N [wip]").
6. Task-Status jetzt nicht done → Fehlversuch (Quelle: runner, "Status nicht auf done gesetzt").
7. Sonst gates ausführen → rot: Fehlversuch (Quelle: gates, stdout-Auszug).
8. Sonst Diff erzeugen (git diff <sha> HEAD nach current-diff.patch). Leer → Fehlversuch (Quelle: runner, "keine Änderungen").
9. Sonst, wenn verifierEnabled: verdict.md löschen, Verifier-Prompt (VERIFIER.md) ausführen, Verdict parsen.
   FAIL → Fehlversuch (Quelle: verifier, Begründung). PASS/deaktiviert → Erfolg.
10. Erfolg: last-verified-sha = HEAD; Zeile in done.md: "- T-XXX | <titel> | <sha> | <datum>"; attempts-Eintrag entfernen.
11. Fehlversuch: Status zurück auf open, Feedback in Block, attempts[T-XXX]++ ;
    attempts >= maxAttemptsPerTask → Status escalated + Block-Kopie nach escalations.md.
12. Iterationszähler++ ; >= maxIterationsPerRun → Abbruch mit Warnung + Exit 2. Sonst → 3.
```

**Toggle-Vertrag:** `loop-on` erzeugt `state/loop.enabled` (Inhalt: Zeitstempel), `loop-off` löscht sie; beide geben den resultierenden Status aus. Stop-Hook: Flag fehlt → exit 0 sofort.

---

### Task 1: Toolkit-Gerüst und Kern-Templates

**Files:**
- Create: `template/loop/GATES.md`, `template/loop/gates.ps1`, `template/loop/gates.sh`, `template/loop/loop.config.json`, `template/loop/tasks/todo.md`, `template/loop/tasks/done.md`, `template/loop/tasks/lessons.md`, `template/loop/state/escalations.md`, `template/gitignore-snippet.txt`

**Interfaces — Produces:** Verzeichnis `template/loop/` mit exakt den o. g. Verträgen (Config-Schema, Task-Format inkl. dokumentiertem Beispielblock `T-000` mit `[status: done]` als Formatreferenz).

- [ ] **Step 1:** Alle Dateien anlegen. `gates.ps1` enthält funktionierendes Gerüst: auskommentierte Beispiel-Checks (npm test, pytest, dotnet build) + aktiver Platzhalter-Check `exit 0` mit deutlichem Kommentar „Pro Projekt befüllen — leere Gates = kein Schutz". `todo.md` beginnt mit Format-Doku als Kommentar + Beispieltask T-000 (done).
- [ ] **Step 2:** Verify: `powershell -File template/loop/gates.ps1; echo $LASTEXITCODE` → `0`. `bash template/loop/gates.sh; echo $?` → `0`. Config: `(Get-Content template/loop/loop.config.json -Raw | ConvertFrom-Json).agents.mock.cmd` liefert String.
- [ ] **Step 3:** Commit „Kern-Templates: Protokoll, Gates, Config".

### Task 2: Ein-Klick-Toggle (kritische Anforderung)

**Files:**
- Create: `template/loop/loop-on.cmd`, `template/loop/loop-off.cmd`, `template/loop/loop-on.sh`, `template/loop/loop-off.sh`

**Interfaces — Produces:** Flag-Datei-Semantik wie im Toggle-Vertrag; Skripte funktionieren per Doppelklick aus `loop/` heraus (Pfade relativ zu `%~dp0` bzw. `$(dirname "$0")`).

- [ ] **Step 1:** `loop-on.cmd` (sinngemäß, vollständig):

```bat
@echo off
chcp 65001 >nul
set "STATE=%~dp0state"
if not exist "%STATE%" mkdir "%STATE%"
echo aktiviert am %date% %time%> "%STATE%\loop.enabled"
echo.
echo   Agent Loop: AN
echo   (Ausschalten: loop-off.cmd)
echo.
timeout /t 4 >nul
```

`loop-off.cmd` analog mit `if exist … del` und Ausgabe „Agent Loop: AUS (Standard)". `.sh`-Pendants mit `touch`/`rm -f` und `echo`.

- [ ] **Step 2:** Verify (beide Richtungen): `cmd /c template\loop\loop-on.cmd` → Datei existiert; `cmd /c template\loop\loop-off.cmd` → Datei weg. Danach Zustand AUS lassen (Standard!).
- [ ] **Step 3:** Commit „Ein-Klick-Toggle: loop-on/loop-off (Standard AUS)".

### Task 3: Worker- und Verifier-Prompts

**Files:**
- Create: `template/loop/PROMPT.md`, `template/loop/VERIFIER.md`

**Interfaces — Produces:** Prompts, die JEDE Agent-CLI versteht (keine Tool-spezifischen Befehle). Pflichtinhalte:

- `PROMPT.md` (Marker `<!-- LOOP-ROLLE: WORKER -->` in Zeile 1): Arbeitsauftrag als nummerierte Regeln — (1) `loop/tasks/todo.md` lesen, oberste Task mit status open/in-progress nehmen, GENAU EINE Task; (2) Status auf in-progress setzen; (3) vorhandene Feedback-Blöcke der Task beachten; (4) `loop/tasks/lessons.md` lesen und befolgen; (5) nur im deklarierten Scope arbeiten; (6) implementieren, dann `loop/gates.ps1` (Windows) bzw. `loop/gates.sh` ausführen und Fehler beheben; (7) bei Grün: `git add -A` + Commit `T-XXX: <Titel>`; (8) Status auf done, Akzeptanz-Checkboxen abhaken; (9) NIE andere Tasks, `loop/state/` oder den Versuchszähler anfassen; (10) bei unlösbarem Blocker: Status auf open lassen und Blocker als Notiz in den Task-Block schreiben.
- `VERIFIER.md` (Marker `<!-- LOOP-ROLLE: VERIFIER -->`): Auftrag: adversariales Review — „Deine Aufgabe ist es zu WIDERLEGEN, dass die Änderung korrekt ist"; Eingaben: Task-ID aus `loop/state/current-task.txt`, zugehöriger Block in todo.md, Diff in `loop/state/current-diff.patch`; Prüfkriterien: Akzeptanzkriterien erfüllt? Scope eingehalten? Fehler/Regressionen/Sicherheitsprobleme? Leerer oder themenfremder Diff = FAIL; Ausgabe: NUR Datei `loop/state/verdict.md`, Format: Zeile 1 `VERDICT: PASS` oder `VERDICT: FAIL`, danach `Begründung:` mit 1–5 Sätzen; keine Code-Änderungen vornehmen.

- [ ] **Step 1:** Beide Dateien mit obigen Pflichtinhalten ausformulieren (Deutsch, präzise, ohne Tool-Annahmen).
- [ ] **Step 2:** Verify: Zeile 1 enthält jeweils den Rollen-Marker; `Select-String "VERDICT: PASS" template/loop/VERIFIER.md` trifft.
- [ ] **Step 3:** Commit „Worker- und Verifier-Prompts".

### Task 4: Generischer Runner (PowerShell) — Kernstück

**Files:**
- Create: `runners/generic/run-loop.ps1`

**Interfaces:**
- Consumes: alle Verträge oben (Config, Task-Regex, Verdict, Toggle, Gates).
- Produces: `run-loop.ps1` mit Parametern `-ProjectDir <pfad=$PWD>`, `-Agent <preset>` (überschreibt Config), `-MaxIterations <n>` (überschreibt Config), `-Manual` (Prompt anzeigen, auf Enter warten statt CLI-Aufruf — Antigravity/IDE-Modus). Exit-Codes: 0 fertig, 2 Iterationslimit, 3 Loop AUS, 4 kein Git-Repo, 5 Konfig-/Protokollfehler.

Kernfunktionen (verbindliche Signaturen, alle im Skript):

```powershell
function Read-LoopConfig([string]$LoopDir)                 # -> PSCustomObject, validiert Pflichtfelder
function Get-NextTask([string]$TodoPath)                   # -> @{Id;Title;Status;Block} oder $null
function Set-TaskStatus([string]$TodoPath,[string]$Id,[string]$NewStatus)
function Add-TaskFeedback([string]$TodoPath,[string]$Id,[int]$Versuch,[string]$Quelle,[string]$Text)
function Invoke-AgentCommand([string]$CmdTemplate,[string]$PromptPath,[string]$ProjectDir,[string]$LoopDir,[int]$TimeoutMin,[string]$LogPath)  # -> ExitCode; Timeout => 124
function Invoke-Gates([string]$ProjectDir,[string]$LoopDir)   # -> @{Ok;Output}
function Get-Verdict([string]$LoopDir)                     # -> @{Pass;Begruendung}  (fail-closed)
function Write-Utf8([string]$Path,[string]$Text)           # UTF-8 ohne BOM
```

- `Invoke-AgentCommand`: Template-Platzhalter ersetzen; `{PROMPT_TEXT}` = Dateiinhalt mit `"`→`\"`; Ausführung über `cmd /c` mit Redirect in Logdatei; Timeout via `Start-Process -PassThru` + `Wait-Process -Timeout` + `Stop-Process -Force` im Timeout-Fall.
- Hauptschleife exakt nach Runner-Iterations-Algorithmus; Konsolen-Ausgabe je Iteration einzeilig + Abschluss-Zusammenfassung (done/eskaliert/offen, Iterationen).

- [ ] **Step 1:** Skript vollständig implementieren.
- [ ] **Step 2:** Syntax-Check: `[scriptblock]::Create((Get-Content runners/generic/run-loop.ps1 -Raw))` wirft nicht.
- [ ] **Step 3:** Negativ-Tests ohne Agent: im Scratchpad Testprojekt (git init, Template reinkopieren): (a) ohne Flag → Exit 3; (b) mit Flag, ohne Git (Ordner ohne .git) → Exit 4; (c) mit Flag + leerer todo.md (nur T-000 done) → Exit 0 „nichts zu tun".
- [ ] **Step 4:** Commit „Generischer Runner (PowerShell)".

### Task 5: Generischer Runner (Bash, funktionsgleich)

**Files:**
- Create: `runners/generic/run-loop.sh`

**Interfaces:** identisch zu Task 4 (Parameter als `--project-dir`, `--agent`, `--max-iterations`, `--manual`; gleiche Exit-Codes). Config-Parsing ohne jq: `grep -o` auf einzeilige Keys gemäß Config-Konvention; Task-Parsing mit `awk` (Blockgrenzen `^## T-`); Timeout via `timeout`-Kommando (Fallback: ohne, mit Warnhinweis).

- [ ] **Step 1:** Implementieren (Logik 1:1 aus Task 4 übertragen).
- [ ] **Step 2:** `bash -n runners/generic/run-loop.sh` → keine Fehler; Negativ-Test (a) aus Task 4 in Git-Bash → Exit 3.
- [ ] **Step 3:** Commit „Generischer Runner (Bash)".

### Task 6: Claude-Code-Adapter

**Files:**
- Create: `runners/claude-code/stop-gate.ps1`, `runners/claude-code/settings-template.json`, `runners/claude-code/agents/loop-verifier.md`, `runners/claude-code/README.md`

**Interfaces — Produces:** Stop-Hook, der NIE normale Arbeit stört:

```powershell
# stop-gate.ps1 — Kernlogik (vollständig):
$input | Out-Null                                  # stdin (Hook-JSON) einlesen/verwerfen
try { $hook = [Console]::In.ReadToEnd() | ConvertFrom-Json } catch { $hook = $null }
if ($hook -and $hook.stop_hook_active) { exit 0 }  # Endlos-Blockade verhindern
$flag = Join-Path $PSScriptRoot "state\loop.enabled"
if (-not (Test-Path $flag)) { exit 0 }             # Loop AUS -> vollständig transparent
& (Join-Path $PSScriptRoot "gates.ps1")
if ($LASTEXITCODE -ne 0) {
  [Console]::Error.WriteLine("Agent Loop: Gates sind ROT — Session-Ende blockiert. Behebe die Fehler (loop/gates.ps1) und beende erneut.")
  exit 2
}
exit 0
```

- `settings-template.json`: `hooks.Stop` → `powershell -NoProfile -ExecutionPolicy Bypass -File "$CLAUDE_PROJECT_DIR/loop/stop-gate.ps1"`.
- `agents/loop-verifier.md`: Subagent-Frontmatter (name: loop-verifier, description: adversarialer Loop-Reviewer, tools: Read, Grep, Glob, Bash) + Anweisung analog VERIFIER.md.

- [ ] **Step 1:** Dateien anlegen (stop-gate exakt wie oben; ein stdin-Lesepfad, nicht beide — `[Console]::In.ReadToEnd()` verwenden).
- [ ] **Step 2:** Verify Toggle-Transparenz: In Testordner mit `gates.ps1` (exit 1!) und OHNE Flag: `echo '{}' | powershell -File stop-gate.ps1; $LASTEXITCODE` → `0`. MIT Flag → `2`. Mit Flag + `{"stop_hook_active":true}` → `0`.
- [ ] **Step 3:** Commit „Claude-Code-Adapter: Stop-Gate, Settings, Verifier-Subagent".

### Task 7: Installer

**Files:**
- Create: `install.ps1`, `install.sh`, `template/AGENTS-abschnitt.md`, `template/CLAUDE-abschnitt.md`

**Interfaces:**
- Consumes: `template/loop/`, `runners/generic/run-loop.*`, `runners/claude-code/*`.
- Produces: `install.ps1 -Target <pfad> [-Agent <preset>]`: (1) Ziel + Git prüfen (kein Repo → Abbruch Exit 4 mit `git init`-Hinweis); (2) `loop/` existiert → Abbruch Exit 5; (3) Template + beide Runner nach `<ziel>/loop/` kopieren; (4) Default-Agent in `loop.config.json` per Regex auf `-Agent` setzen; (5) AGENTS.md/CLAUDE.md: Abschnitt zwischen Markern `<!-- agent-loop:start -->`/`<!-- agent-loop:end -->` anhängen (Datei fehlt → anlegen; Marker vorhanden → überspringen mit Hinweis); (6) `.gitignore` um `loop/state/` ergänzen (idempotent); (7) bei `-Agent claude-code`: `stop-gate.ps1` nach `loop/`, `loop-verifier.md` nach `.claude/agents/`, Hooks in `.claude/settings.json` mergen (existierende Datei → `.bak`-Backup; `hooks.Stop` bereits vorhanden → NICHT anfassen, Hinweis ausgeben); (8) Abschluss-Ausgabe: „Installiert. Loop ist AUS. Aktivieren: loop\loop-on.cmd".
- Abschnitts-Templates: erklären Loop-Protokoll + Flag-Regel („nur befolgen, wenn loop/state/loop.enabled existiert; bei normaler interaktiver Arbeit loop/ ignorieren").

- [ ] **Step 1:** `install.ps1` implementieren; `install.sh` funktionsgleich.
- [ ] **Step 2:** Verify: Scratchpad-Testprojekt (git init + ein Commit) → installieren mit `-Agent claude-code` → Prüfen: `loop/run-loop.ps1` existiert, AGENTS.md + CLAUDE.md mit Markern, `.gitignore` enthält `loop/state/`, `.claude/settings.json` mit Stop-Hook, `loop/state/loop.enabled` existiert NICHT. Zweiter Lauf → Abbruch Exit 5. Lauf ohne Git-Repo → Exit 4.
- [ ] **Step 3:** Commit „Installer (ps1 + sh) mit idempotenten Merges".

### Task 8: Demo mit Mock-Agent

**Files:**
- Create: `demo/setup-demo.ps1`, `demo/mock-agent.ps1`, `demo/projekt/app/config.txt` (Inhalt: `app=demo`), `demo/projekt/gates-demo.ps1`, `demo/tasks-demo.md`, `demo/README.md`

**Interfaces:**
- `setup-demo.ps1 [-Ziel <pfad=./demo-run>]`: Zielordner frisch anlegen (existiert → löschen nach Rückfrage-Parameter `-Force`), `demo/projekt/*` hineinkopieren, `git init` + Initial-Commit, `install.ps1 -Target` aufrufen, danach: `gates-demo.ps1`-Inhalt in `loop/gates.ps1` übernehmen, `tasks-demo.md` → `loop/tasks/todo.md`, `mock-agent.ps1` → `loop/mock-agent.ps1`, Agent in Config = `mock`. Loop bleibt AUS.
- Demo-Gates (`gates-demo.ps1`): rot (exit 1 + Meldung), wenn `app/config.txt` fehlt ODER eine Zeile auf Regex `^[A-ZÄÖÜ][^=]*=` matcht (Großbuchstaben-Key); sonst grün.
- `tasks-demo.md`: T-001 „version=1.0.0 ergänzen", T-002 „name=demo-app ergänzen", T-003 „secret=hunter2 ergänzen" (alle status open, Akzeptanz + Scope `app/config.txt`).
- **Mock-Drehbuch** (`mock-agent.ps1 -PromptFile <p> -ProjectDir <d>`): Rolle via Marker in Promptdatei. Worker: oberste open/in-progress-Task; T-001 → `version=1.0.0` anhängen, Status done, git commit; T-002 → wenn Block KEIN `**Feedback Versuch` enthält: fälschlich `Name=demo-app` anhängen (Gates werden rot!), Status done, commit; sonst: `Name=`-Zeile entfernen, `name=demo-app` anhängen, Status done, commit; T-003 → `secret=hunter2` anhängen, Status done, commit. Verifier: Task-ID aus `state/current-task.txt`; T-003 → `VERDICT: FAIL` + Begründung „Secrets gehören nicht in die Config"; sonst `VERDICT: PASS`.

- [ ] **Step 1:** Alle Demo-Dateien implementieren.
- [ ] **Step 2:** Verify Setup: `demo/setup-demo.ps1 -Force` läuft durch; `demo-run/loop/loop.config.json` hat `"agent": "mock"`; Runner ohne Flag → Exit 3 (Standard AUS bestätigt).
- [ ] **Step 3:** Commit „Demo: Setup, Mock-Agent, Demo-Gates und -Tasks".

### Task 9: End-to-End-Verifikation + README

**Files:**
- Create: `README.md`
- Test: kompletter Demo-Lauf in `demo-run/`

**E2E-Abnahmekriterien (alle müssen belegt sein, Ausgaben ins Protokoll):**

- [ ] **Step 1 (AUS-Pfad):** frisches `setup-demo.ps1 -Force`; `run-loop.ps1` → Exit 3; `stop-gate.ps1` mit roten Test-Gates ohne Flag → Exit 0.
- [ ] **Step 2 (AN-Pfad):** `loop-on.cmd`; `run-loop.ps1 -ProjectDir demo-run` → erwartet: T-001 done (Iteration 1); T-002: Iteration 2 Gate-FAIL → Feedback in todo.md, Iteration 3 Erfolg; T-003: 3 Verifier-FAILs → escalated; Exit 0 mit Zusammenfassung. Prüfen: `done.md` 2 Logzeilen; `escalations.md` enthält T-003; `attempts.json` `{"T-003": 3}` (T-002-Eintrag nach Erfolg entfernt); `last-verified-sha` = HEAD nach T-002; `config.txt` enthält `version=`, `name=`, KEINE `Name=`-Zeile.
- [ ] **Step 3 (fail-closed):** verdict.md-Erzeugung sabotieren (Mock mit Env `MOCK_NO_VERDICT=1` überspringt Schreiben — im Mock vorsehen!): neuer Lauf einer Kopie von T-001 → wird als Verifier-FAIL gewertet.
- [ ] **Step 4:** Gefundene Fehler beheben (Loop: fix → erneuter Demo-Lauf, bis alle Kriterien grün).
- [ ] **Step 5:** `README.md`: Konzept (5 Sätze), Quickstart (installieren → Gates befüllen → Tasks schreiben → loop-on → run-loop), Toggle-Doku (prominent!), Preset-Tabelle inkl. Kimi-Hinweis + Antigravity/`-Manual`-Modus + AGENTS.md-Erklärung, Grenzen (Git nötig, ein Loop pro Repo, Branch-Empfehlung, Tokenkosten), FAQ.
- [ ] **Step 6:** Finaler Commit „E2E verifiziert + README" und `git log --oneline` als Abschlussbeleg.

## Self-Review (Plan gegen Spec)

- Spec §3 Toggle → Task 2 + 6 + E2E Step 1/2 ✓; §4 Ablauf → Runner-Algorithmus + Task 4 ✓; §5 Kern → Task 1/2/3 ✓; §6 Claude-Code → Task 6 ✓ (Worker-Aufruf über Preset `claude-code` im generischen Runner — bewusste Vereinfachung: EIN Runner, native Zusätze via Hook/Subagent); §7 Presets/Manual → Config-Vertrag + `-Manual`-Parameter ✓; §8 Installer → Task 7 ✓; §9 Demo/E2E inkl. fail-closed → Task 8/9 ✓; §10 Festlegungen → Global Constraints ✓; §11 Risiken: Timeout (Invoke-AgentCommand), stop_hook_active (Task 6), Append-only-Marker (Task 7) ✓.
- Platzhalter-Scan: keine TBD/„später"; Prompt-Texte sind als verbindliche Pflichtinhalte spezifiziert (bewusst, statt Volltext-Duplikat im Plan).
- Typ-/Namenskonsistenz: `loop.enabled`, `current-task.txt`, `verdict.md`, Exit-Codes 0/2/3/4/5, Funktionsnamen Task 4 ↔ Verwendung Task 5/8/9 geprüft ✓.
