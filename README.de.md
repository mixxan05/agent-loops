# Agent Loop

> Schluss mit dem Auditieren jedes einzelnen Agenten-Outputs. Du definierst Tasks und Quality Gates einmal — ein deterministischer Loop orchestriert Worker- und Verifier-Agenten, bis die Arbeit nachweislich korrekt ist oder an dich eskaliert.

**🇬🇧 [English version → README.md](README.md)**

Funktioniert nativ mit **Claude Code** und generisch mit **jeder Agent-CLI** (OpenAI Codex, Cursor, Kimi, custom) — gleiche Dateien, gleiches Protokoll, austauschbarer Agent. Reine IDE-Agenten (z. B. Antigravity) werden über einen halbautomatischen Manual-Modus unterstützt.

---

## Das Problem

Wer mehrere Coding-Agenten parallel betreibt, wird selbst zum Engpass: Jeder Output braucht ein Review, jede Session Orchestrierung. Agent Loop dreht das um:

| Heute | Mit Agent Loop |
|---|---|
| Du orchestrierst jede Agenten-Session | Ein deterministischer Runner orchestriert Worker + Verifier |
| Du reviewst jeden Diff von Hand | Harte Gates (Tests/Lint/Build) + adversarialer KI-Verifier prüfen zuerst |
| Fehler landen sofort bei dir | Fehler erzeugen präzises Feedback und automatische neue Versuche (max. 3 Versuche pro Task) |
| Deine Aufmerksamkeit skaliert linear mit | Du prüfst nur noch **Eskalationen, Commits und die Loop-Definition** |

Grundprinzip: **Loop-Logik in Skripten (deterministisch), Intelligenz in Prompts, Zustand in Git und Markdown.** Kein Daemon, keine Datenbank, kein erforderliches Dashboard — das ganze System ist in zehn Minuten lesbar. Das optionale Windows Control Center ist nur ein Cockpit über denselben Dateien.

## Wie eine Iteration abläuft

1. Runner nimmt die oberste offene Task aus `loop/tasks/todo.md` und nennt sie dem Worker
2. **Worker-Agent** (frischer Kontext) implementiert, macht Gates grün, committet, hakt ab
3. Runner committet Reste und führt die **Gates selbst nochmal aus** (vertraut niemandem)
4. Runner erzeugt den Diff seit dem ersten Versuch dieser Task
5. **Verifier-Agent** (unabhängiger Aufruf) versucht aktiv zu widerlegen, dass die Änderung korrekt ist → `VERDICT: PASS|FAIL` — fehlt das Verdict oder ist es unlesbar, gilt **FAIL (fail-closed)**
6. PASS → verifiziert (Log in `done.md`), nächste Task | FAIL → Feedback in die Task, neuer Versuch
7. 3 Fehlversuche → **Eskalation** nach `loop/state/escalations.md` — deine einzige Inbox

Wichtige Sicherheitseigenschaften:

- **Der Runner vertraut niemandem.** Er gibt dem Worker die Task vor, führt die Gates nach jedem Agenten-Lauf selbst aus und wertet einen fehlenden `done`-Status oder einen Diff ohne Änderung außerhalb von `loop/tasks/` als Fehlversuch. Versuchszähler und Diff-Basen hält er im Speicher (sie werden nach `loop/state/` geschrieben, aber während eines Laufs nie zurückgelesen).
- **Die Loop-Definition ist für Agenten tabu.** Ändert ein Worker Gates, Prompts, `loop.config.json` oder Skripte unter `loop/`, setzt der Runner das zurück und wertet den Versuch als Fehlversuch — ein Worker kann weder die Gates entschärfen noch dem Verifier ein „schreib PASS" in den Prompt legen. Änderungen an den Kopfzeilen fremder Tasks werden ebenso zurückgesetzt, und ein Verdict zählt nicht, wenn der Verifier Dateien angefasst hat.
- **Fail-closed überall.** Fehlendes oder kaputtes Verdict = FAIL. Abstürzende Gates = rot. Hängende Agent-CLI = Timeout = Fehlversuch. Eine Agent-CLI, die gar nicht erst startet (nicht installiert, nicht angemeldet, Limit erreicht), bricht den Lauf ab, statt den Backlog zu verbrennen.

Sicherheitsnetze: `maxAttemptsPerTask` (3), `maxIterationsPerRun` (20), `agentTimeoutMinutes` (30) — kein unkontrolliertes Token-Verbrennen. Der Versuchszähler liegt in `loop/state/` und wird **nur vom Runner** geschrieben.

## Der Schalter — An/Aus als Designprinzip

**Der Loop ist standardmäßig AUS und beeinflusst deine normale Arbeit in keiner Weise.**

| Aktion | Windows (Doppelklick) | macOS / Linux |
|---|---|---|
| Einschalten | `loop\loop-on.cmd` | `bash loop/loop-on.sh` |
| Ausschalten | `loop\loop-off.cmd` | `bash loop/loop-off.sh` |

Es gibt genau **eine Wahrheitsquelle**: die Flag-Datei `loop/state/loop.enabled`. Existiert → AN. Fehlt → AUS. Jede Komponente prüft diese Datei zuerst: Der Runner verweigert bei AUS den Start (Exit 3), der Claude-Code-Stop-Hook ist bei AUS ein No-Op und blockiert nie deine interaktiven Sessions, und der `AGENTS.md`-Abschnitt weist IDE-Agenten an, `loop/` bei AUS komplett zu ignorieren. `loop/state/` ist gitignored — der Schaltzustand bleibt lokal pro Maschine.

## Quickstart (tokenfreie Demo)

Die Demo spielt den kompletten Loop mit einem **Mock-Agenten** durch — ohne API-Keys, ohne Kosten (nur unter Windows):

```powershell
.\demo\setup-demo.ps1 -Force
.\demo-run\loop\loop-on.cmd
powershell -NoProfile -ExecutionPolicy Bypass -File .\demo-run\loop\run-loop.ps1 -ProjectDir .\demo-run
```

Erwartetes Ergebnis (6 Iterationen): T-001 verifiziert (Happy Path) · T-002 scheitert an den Gates, bekommt Feedback, besteht im zweiten Versuch · T-003 wird dreimal vom Verifier abgelehnt und eskaliert. Danach `demo-run\loop\report.html` öffnen — die Übersichtsseite zeigt alles auf einen Blick — oder direkt ansehen: `demo-run\loop\tasks\done.md`, `demo-run\loop\state\escalations.md`, `git -C demo-run log --oneline`. Details: [demo/README.md](demo/README.md).

## Installation in dein Projekt

**Voraussetzung:** Git-Repository mit mindestens einem Commit. Windows PowerShell 5.1+ (oder PowerShell 7) — oder Bash (macOS/Linux/Git-Bash). Der Bash-Runner braucht zusätzlich `timeout` (GNU coreutils; unter macOS liefert `brew install coreutils` ein `gtimeout`).

```powershell
# Windows
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -Target C:\pfad\zu\deinem\projekt -Agent claude-code
```

```bash
# macOS / Linux / Git-Bash
bash install.sh --target /pfad/zu/deinem/projekt --agent claude-code
```

Der Installer ist bewusst konservativ: überschreibt **nie** bestehende Dateien (Abbruch, wenn `loop/` existiert; vorhandene `loop-verifier.md` wird übersprungen), ergänzt deine Dateien ausschließlich — marker-begrenzte Abschnitte in `AGENTS.md`/`CLAUDE.md`, Einträge in `.gitignore` und `.gitattributes` (Zeilenenden der Loop-Skripte) — und lässt den Loop **AUS**. Unbekannte Agent-Namen und eine unlesbare `.claude/settings.json` werden abgewiesen, bevor irgendetwas angefasst wird. Hinweis zu `.claude/settings.json`: Nur `install.ps1` merged in eine bestehende Datei (Backup in `loop/state/settings.json.bak`; die Datei wird dabei neu formatiert) — `install.sh` legt sie nur an, wenn sie fehlt, und merged nie.

Danach die Dinge tun, die über den Wert des Loops entscheiden:

1. **Gates befüllen** — `loop/gates.ps1` + `loop/gates.sh` (Tests, Typecheck, Lint, Build; Anleitung in `loop/GATES.md`) und die Platzhalterzeile löschen. *Der Loop ist exakt so gut wie diese Checks.* Bis dahin warnen Runner und Übersichtsseite vor Platzhalter-Gates.
2. **Tasks schreiben** — `loop/tasks/todo.md`: präzises Ziel, prüfbare Akzeptanzkriterien, enger Scope.
3. **Installation committen** — zusammen mit den Gates (`git add -A`, danach `git commit -m "Agent Loop installiert"`). Der Runner startet nicht mit nicht committeten Änderungen außerhalb von `loop/tasks/`: Er committet mit `git add -A`, sie landeten sonst ungeprüft im Commit und im Verifier-Diff der ersten Task (eine vergessene `.env` inklusive).

Dann einschalten, laufen lassen, nur Eskalationen prüfen:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File <projekt>\loop\run-loop.ps1 -ProjectDir <projekt>
```

```bash
bash <projekt>/loop/run-loop.sh --project-dir <projekt>
```

## Agent-Presets

Der Agent ist reine Konfiguration in `loop/loop.config.json` — Tool-Wechsel = ein String:

| Preset | Befehl | Anmerkung |
|---|---|---|
| `claude-code` | `claude -p --permission-mode acceptEdits --allowedTools Bash,Read,Edit,Write,Glob,Grep --max-turns 80 < "{PROMPT_FILE}"` | volle native Integration (Stop-Hook, Verifier-Subagent). **`--allowedTools` ist Pflicht** — siehe unten |
| `codex` | `codex exec --full-auto - < "{PROMPT_FILE}"` | **Flags gegen die installierte Version prüfen** (`codex exec --help`) |
| `cursor` | `cursor-agent -p --force < "{PROMPT_FILE}"` | **Flags gegen die installierte Version prüfen** (`cursor-agent --help`) |
| `kimi` | `kimi < "{PROMPT_FILE}"` | **Flags gegen die installierte Version prüfen** (`kimi --help`) |
| `mock` | Demo-Drehbuch | tokenfreier E2E-Test — der Preset-Eintrag steht in jeder Config, `mock-agent.ps1` kopiert aber nur `demo/setup-demo.ps1`; in echten Installationen scheitert er |
| `custom` | frei | jede aktuelle oder zukünftige CLI |

Platzhalter: `{PROMPT_FILE}`, `{PROJECT_DIR}`, `{LOOP_DIR}`. Prompts werden immer als **Datei** übergeben — meist per stdin-Redirect, das Preset `mock` nimmt den Pfad als Argument. Ein `{PROMPT_TEXT}`-Platzhalter wird bewusst nicht unterstützt: `cmd.exe` verwirft bei mehrzeiligen Argumenten stillschweigend alles ab Zeile 2, und `bash -c` würde Backticks im Prompt ausführen. Der Runner verweigert mit Exit 5 den Start, wenn das aktive Worker- oder Verifier-Preset ihn noch verwendet.

**Warum `--allowedTools` bei Claude Code Pflicht ist.** Ein Permission-Mode allein genügt nicht. Laut [Claude-Code-Dokumentation](https://code.claude.com/docs/en/headless#auto-approve-tools) schreibt `acceptEdits` Dateien ohne Rückfrage und winkt gängige Dateisystem-Befehle durch, aber: *„Apart from the read-only command set, other shell commands and network requests still need an `--allowedTools` entry or a `permissions.allow` rule."* Genau dazu gehören deine Gates (`pytest`, `npm test`, ein Build). Ohne das Flag kann der Worker Schritt 6 aus `PROMPT.md` nicht ausführen, erreicht nie den Commit in Schritt 7 — und **jede Task eskaliert nach drei Versuchen**. Der Loop produziert dann ausschließlich Eskalationen.

`--allowedTools` ist einer `permissions.allow`-Regel in `.claude/settings.json` aus einem zweiten Grund vorzuziehen: Allow-Regeln aus einer Projekt-Settings-Datei werden **ignoriert, solange der Workspace nicht als vertrauenswürdig markiert ist** (`Ignoring N permissions.allow entries […] this workspace has not been trusted`) — und eine `-p`-Sitzung zeigt nie einen Trust-Dialog. Das CLI-Flag hat diese Abhängigkeit nicht und funktioniert in einem frisch geklonten Repo.

**Gemischte Flotten:** Worker und Verifier laufen als getrennte, frische Aufrufe und können verschiedene Presets nutzen (`verifierAgent`) — z. B. Codex implementiert, Claude verifiziert.

**Antigravity & IDEs ohne Headless-CLI:** (1) Der Installer legt einen `AGENTS.md`-Abschnitt an (lesen Antigravity, Codex, Cursor, Kimi u. a.) mit Protokoll + Schalter-Regel. (2) **Manual-Modus** — `run-loop.ps1 -Manual` (bzw. `--manual`) hält an beiden Agenten-Schritten an: Er fordert dich auf, `loop/state/current-prompt.md` zu öffnen und in die IDE einzufügen — erst den Worker-, dann den Verifier-Prompt — und wartet jeweils auf Enter. Gates, Verdict-Auswertung (fail-closed), Feedback und Eskalation laufen weiterhin automatisch. Im Manual-Modus wird `verifierAgent` ignoriert.

## Konfigurations-Referenz

| Feld | Default | Bedeutung |
|---|---|---|
| `agent` | `claude-code` | aktives Preset aus `agents` |
| `maxAttemptsPerTask` | `3` | Fehlversuche bis zur Eskalation |
| `maxIterationsPerRun` | `20` | harte Obergrenze pro Runner-Lauf |
| `agentTimeoutMinutes` | `30` | Timeout pro Aufruf; hängende CLI wird beendet = Fehlversuch. Der Bash-Runner braucht dafür `timeout` oder `gtimeout` und startet ohne nicht |
| `verifierEnabled` | `true` | adversariales KI-Review nach grünen Gates — strikt `true` oder `false`; alles andere wird abgewiesen (Exit 5), statt den Verifier still abzuschalten |
| `verifierAgent` | `""` | anderes Preset für den Verifier (leer = wie Worker) |
| `agents.<name>.cmd` | — | Befehls-Template mit Platzhaltern. `"cmd"` als ersten Schlüssel jedes Presets und einzeilig lassen — der Bash-Runner parst zeilenbasiert. Windows-Pfade mit Forward-Slashes schreiben |

Die drei Zahlenwerte müssen ganze Zahlen ≥ 1 sein.

Runner-Exit-Codes: `0` fertig (keine offene Task mehr — Eskalationen prüfen) · `2` Iterationslimit · `3` Loop AUS · `4` kein Git-Repo · `5` Konfig-/Protokollfehler — auch nicht committete Änderungen außerhalb von `loop/tasks/` oder eine Agent-CLI, die nicht startet · `130` abgebrochen (Bash, Strg+C).

Runner-Parameter (überschreiben die Config für einen Lauf):

| PowerShell | Bash | Bedeutung |
|---|---|---|
| `-ProjectDir <pfad>` | `--project-dir <pfad>` | Projekt-Root (Standard: aktuelles Verzeichnis) |
| `-Agent <preset>` | `--agent <preset>` | Worker-Preset für diesen Lauf — auch für den Verifier, wenn `verifierAgent` leer ist |
| `-MaxIterations <n>` | `--max-iterations <n>` | überschreibt `maxIterationsPerRun` |
| `-Manual` | `--manual` | Manual-Modus (siehe [Agent-Presets](#agent-presets)) |

## Dateistruktur

Nach der Installation liegt alles unter `<projekt>/loop/`:

```
loop/
├── PROMPT.md            # stehender Arbeitsauftrag für den Worker
├── VERIFIER.md          # Prüfauftrag für den adversarialen Verifier
├── PROMPT.en.md         # englische Varianten — bei Bedarf
├── VERIFIER.en.md       #   über PROMPT.md / VERIFIER.md kopieren
├── GATES.md             # menschenlesbare Definition of Done
├── gates.ps1 / gates.sh # harte Checks: Exit 0 = grün (pro Projekt befüllen!)
├── loop.config.json     # Presets und Grenzwerte
├── run-loop.ps1 / .sh   # der Runner (eigenständige Kopie)
├── stop-gate.sh         # Claude-Code-Stop-Hook (nur mit -Agent claude-code)
├── report.ps1 / .sh     # erzeugt die Übersichtsseite
├── report-template.html # Vorlage dafür (gesamte Darstellung)
├── report.html          # erzeugt, gitignored — per Doppelklick öffnen
├── loop-on/off.cmd/.sh  # der Schalter
├── tasks/
│   ├── todo.md          # Backlog: Task-Blöcke mit Ziel/Akzeptanz/Scope
│   ├── done.md          # Log verifizierter Tasks (ID | Titel | SHA | Datum)
│   └── lessons.md       # Regeln aus Fehlern (Selbstverbesserung)
└── state/               # gitignored: An/Aus-Flag, Versuchszähler, Diff-Basen
                         # je Task, Marke für den Wiederanlauf, Verdicts,
                         # Diffs, Eskalationen, Logs
```

Task-Blöcke (strikt geparst):

```markdown
## T-001: Kurztitel [status: open] [critical: no]
**Ziel:** Was erreicht werden soll — eine testbare Aussage.
**Akzeptanz:**
- [ ] prüfbares Kriterium
**Scope:** Welche Dateien/Verzeichnisse angefasst werden dürfen.
```

Statuswerte: `open | in-progress | done | escalated` (kleingeschrieben). Bei Fehlern fügt der Runner `**Feedback Versuch N (Quelle: gates|verifier|runner):**`-Blöcke ein — der nächste Versuch liest sie automatisch, und sie behalten Anfang und Ende langer Gate-Ausgaben (der eigentliche Fehler steht meist zuletzt). `[critical: yes|no]` ist rein informativ: Der Runner wertet es nicht aus, die Übersichtsseite zeigt ein Badge. Kopfzeilen `## T-…:` nur für echte Tasks verwenden (auch nicht in Codeblöcken).

**Eine eskalierte Task erneut anstoßen:** Task nachschärfen, dann ihren Status zurück auf `open` setzen — der Runner startet sie mit neuem Versuchsbudget. Ihr Diff für den Verifier umfasst immer die eigenen Versuche seit dem ersten, nicht aber Commits, die du zwischendurch gemacht hast.

## Übersichtsseite

Jeder Lauf schreibt `loop/report.html` — eine einzelne, in sich geschlossene Datei, die Backlog, die gerade laufende Task samt Phase (Worker, Gates oder Verifier), verifizierte Arbeit, die letzten Commits und Eskalationen zusammenführt. Der Runner schreibt sie zu Beginn jeder Phase neu, die Seite hinkt also keinem Agenten-Aufruf hinterher. Öffne sie per Doppelklick: Während eines Laufs aktualisiert sie sich alle drei Sekunden, sonst alle zehn — eine Seite, die du *vor* dem Start des Loops geöffnet hast, wird von selbst live. Beim Neuladen bleiben aufgeklappte Bereiche, die Scrollposition und ein angefangener Task-Entwurf erhalten, und nachgeladen wird nie, während du tippst oder Text markierst. Das Selbstnachladen ist in der Seite abschaltbar.

Kein Server, kein Port, keine Abhängigkeiten: Die Daten stecken *in* der Datei, deshalb genügt `file://`. Ohne laufenden Loop erzeugst du sie selbst im Projekt-Root mit `powershell -NoProfile -ExecutionPolicy Bypass -File loop\report.ps1 -ProjectDir .` bzw. in Git Bash / macOS / Linux mit `bash loop/report.sh --project-dir .`.

Die Seite ist reine Anzeige. Sie schreibt nichts — das Formular „Neue Task formulieren" erzeugt einen fertigen Markdown-Block für die Zwischenablage, den du selbst in `loop/tasks/todo.md` einfügst; es schlägt die nächste freie ID vor (auch aus `todo.md` schon aufgeräumte Tasks zählen mit) und warnt vor falsch geformten oder schon vergebenen IDs. Damit bleibt der Runner alleiniger Besitzer des Zustands.

Eskalationen stehen ganz oben — jede Karte nennt Zeitpunkt, Ursache und den Commit-Bereich der nicht verifizierten Reste —, und der Block entfällt vollständig, wenn nichts eskaliert ist: Eine Seite ohne ihn bedeutet, dass es für dich nichts zu tun gibt. Darüber warnt die Seite vor dem, was sonst unbemerkt bliebe: Platzhalter-Gates, Kopfzeilen, die der Runner nicht lesen kann (und still übergehen würde), und ein Lauf, der als aktiv gilt, sich aber länger als das Agent-Timeout nicht gemeldet hat.

## Windows Control Center

Das Toolkit enthält ein optionales natives Windows-Cockpit unter `ui/windows/AgentLoopControlCenter.ps1` — eine WPF-Anwendung ohne externe Abhängigkeiten für PowerShell 5.1+ mit streng monochromem Schwarz-Weiß-Control-Studio-CI mit umschaltbarem Hell- und Dunkelmodus, eigenem hexagonalem Loop-Core-Markenzeichen und individuell gezeichneten Strich-Icons. Start per `ui/windows/Start-AgentLoopControlCenter.cmd` oder:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\ui\windows\AgentLoopControlCenter.ps1 -ProjectDir C:\pfad\zum\projekt
```

Es installiert Agent Loop in ein ausgewähltes Git-Projekt, schaltet den Loop ein/aus, startet und stoppt `run-loop.ps1`, führt die Gates aus, erzeugt und öffnet `report.html`, zeigt Backlog, Verifier und Eskalationen nahezu live und öffnet `loop.config.json` zur Bearbeitung. Der Autopilot führt eine kleine lokale Zustandshistorie in `loop/state/control-center-health.json`, lernt daraus wiederkehrende Befunde, priorisiert Empfehlungen und repariert nur nicht-destruktive Infrastruktur. Er verändert bewusst **keine** Gates, Prompts, Tasks oder Projektquellen — das bleiben explizite menschliche oder agentische Entscheidungen.

### Native Rust-Umsetzung (Windows)

Für maximale Laufzeiteffizienz sind Windows-Runner, Installer, Report-Generator und Control Center zusätzlich in Rust unter `rust/` implementiert. Einmalig bauen:

```powershell
cd rust
cargo build --release
```

Die Binaries sind `rust/target/release/agent-loop.exe` (CLI: `install`, `run`, `report`, `selftest`) und `rust/target/release/agent-loop-control-center.exe` (native UI). `ui/windows/Start-AgentLoopControlCenter.cmd` bevorzugt automatisch die Rust-UI, wenn das Release-Binary existiert, und nutzt sonst weiterhin die PowerShell/WPF-Umsetzung. Beispiel:

```powershell
rust/target/release/agent-loop.exe install --target C:/pfad/zum/projekt --agent claude-code --toolkit-root .
rust/target/release/agent-loop.exe run --project-dir C:/pfad/zum/projekt
```

Die Rust-Umsetzung nutzt dasselbe Dateiprotokoll und wird gegen dieselbe Demo mit Gate-Retry, Eskalation und gerendertem Report validiert. Projekt-eigene `gates.ps1`/`gates.sh` und externe Agent-CLIs bleiben bewusst externe Kommandos: Sie sind Projektcode, keine fest verdrahtete Runner-Logik. Die PowerShell- und Bash-Umsetzungen bleiben als Kompatibilitäts- und Referenzimplementierungen im Repository.

Das Control Center ist optional. Das dateibasierte Protokoll bleibt die Wahrheitsquelle; Runner, HTML-Übersicht und manuelle Bedienung funktionieren ohne es unverändert weiter.

## Native Claude-Code-Integration

Mit `-Agent claude-code` installiert der Installer zusätzlich:

- **Stop-Hook** (`loop/stop-gate.sh`, registriert in `.claude/settings.json`; cross-platform — unter Windows ist Git for Windows inkl. Git Bash nötig, über das Claude Code Hook-Kommandos ausführt; der Installer warnt, wenn er sie nicht findet): Rote Gates blockieren das Session-Ende (Exit-Code 2) für **bis zu 3 Nacharbeitsrunden in Folge**, danach Freigabe mit Warnung — keine Endlos-Blockade. Der Schalter-Check kommt vor allem anderen (No-Op bei AUS). Aus den Verifier-Sessions des Runners hält sich der Hook heraus: Ein Prüfer darf nicht zur Nacharbeit am Code aufgefordert werden.
- **Verifier-Subagent** (`.claude/agents/loop-verifier.md`): adversarialer Reviewer für interaktive Sessions („nutze loop-verifier auf T-003 und den letzten Commit"). Der Loop selbst ruft ihn nicht auf — sein Verifier ist ein eigener `claude -p`-Aufruf mit `VERIFIER.md`.

## Gute Tasks und Gates schreiben

**Gates:** zustandslos, projektweit, auf frischer Installation grün. Tests, Typechecks, Linter, Builds, Projektregeln. Rutscht eine Fehlerklasse durch den Loop: nicht nur den Einzelfall fixen, sondern **ein Gate oder eine Lesson (`loop/tasks/lessons.md`) ergänzen** — so wird der Loop über Zeit besser. Gates, Prompts und Config gehören allein dir: Der Loop setzt jede Änderung eines Workers daran zurück, eine Task kann den Loop also nie seine eigenen Gates ändern lassen. Auch selbst nicht während eines Laufs bearbeiten — solche Änderungen zwischen zwei Läufen committen.

**Tasks:** ein klares Ziel, maschinell prüfbare Akzeptanz, enger Scope. Ambiguität ist die häufigste Ursache für schlechten Agenten-Output. Reihenfolge zählt: Der Runner nimmt immer die oberste offene Task.

**Empfehlung:** Loop auf eigenem Branch laufen lassen — auch eskalierte Versuche hinterlassen (absichtlich, zur Nachvollziehbarkeit) ihre WIP-Commits.

## Sprachen

Das Projekt ist **deutsch-first** (Prompts, Runner-Meldungen, Doku — mit echten Umlauten, siehe [CONTRIBUTING.md](CONTRIBUTING.md#ground-rules)). Für internationale Nutzung liegen jeder Installation englische Prompt-Varianten bei: `loop/PROMPT.en.md` und `loop/VERIFIER.en.md` — über `loop/PROMPT.md` / `loop/VERIFIER.md` kopieren, fertig. Die deutschen Schlüsselwörter `**Ziel:**`, `**Akzeptanz:**` und `**Scope:**` im Backlog bleiben auch dann, die Übersichtsseite liest sie. Englische Runner-Meldungen stehen auf der Roadmap ([CONTRIBUTING.md](CONTRIBUTING.md)).

## Grenzen (ehrlich)

- **Die Gates sind der Hebel.** Leere Gates = kein Schutz. Hier zuerst investieren.
- **Git ist Pflicht** (Diffs, Checkpoints), und vor einem Lauf muss alles außerhalb von `loop/tasks/` committet sein. Ein Loop pro Repo/Worktree — Parallelität über mehrere Worktrees. Noch verhindert nichts einen zweiten Runner im selben Verzeichnis; er hielte den laufenden Versuch des ersten für abgebrochen und übernähme ihn.
- **Tokenkosten:** frischer Kontext pro Versuch + Verifier ≈ grob doppelte Tokens pro Task — dafür fast null Aufmerksamkeit.
- **Kein Release-Gate:** Der Verifier ersetzt kein finales menschliches Review für Architektur-, Produkt- und sicherheitskritische Entscheidungen.
- Das Preset `kimi` ist eine begründete Annahme — Flags gegen die installierte Kimi-CLI prüfen.

## FAQ

**Blockiert der Stop-Hook meine normale Claude-Code-Arbeit?**
Nein. Er prüft `loop/state/loop.enabled` vor allem anderen und endet bei AUS (Standard) sofort mit Exit 0. Bei AN blockieren rote Gates höchstens 3 Nacharbeitsrunden in Folge (Zähler in `loop/state/stop-block-count`, bei grünen Gates zurückgesetzt) — nie unbegrenzt.

**Läuft die Demo unter Linux/macOS?**
Nein. Die tokenfreie Demo läuft nur unter Windows: `demo/setup-demo.ps1`, `install.ps1` und `run-loop.ps1` rufen `cmd.exe` auf, und das Preset `mock` startet Windows PowerShell (`powershell`) — ein installiertes `pwsh` genügt nicht. Das Toolkit selbst (`install.sh`, `run-loop.sh`, `report.sh`, `stop-gate.sh`) läuft dort. Unter Windows funktioniert die Demo mit `run-loop.ps1` und aus Git Bash mit `run-loop.sh`.

**Was, wenn der Agent „fertig" behauptet, es aber nicht ist?**
Der Runner prüft den Task-Status, führt die Gates selbst aus und lässt den Diff unabhängig verifizieren. Kein Diff außerhalb von `loop/tasks/`, rote Gates oder ein fehlendes Verdict = Fehlversuch. Den Versuchszähler schreibt nur der Runner.

**Wie wechsle ich das Agent-Tool?**
`"agent"` in `loop/loop.config.json` ändern. Sonst nichts.

**Wie stoppe ich einen laufenden Loop?**
`Strg+C` im Runner-Fenster, dann `loop-off`. Der ganze Zustand liegt in Git und `loop/` — nichts geht verloren, der nächste Lauf macht dort weiter: Er committet die Reste des abgebrochenen Versuchs zu dessen Task, und hatte der Worker die Task schon als `done` abgehakt, geht sie zurück auf `open` und wird ordentlich verifiziert, statt ungeprüft durchzurutschen. Die Übersichtsseite zeigt auch nach `Strg+C` oder dem Iterationslimit „kein Lauf aktiv".

**Windows-Eigenheiten?**
Alle `.ps1`-Dateien sind UTF-8 *mit* BOM (Windows PowerShell 5.1 braucht das für Umlaute); Markdown/JSON sind UTF-8 ohne BOM. Zeilenenden legt die [.gitattributes](.gitattributes) fest. Die Erfahrungen dazu: [tasks/lessons.md](tasks/lessons.md).

## Projekt-Doku, Beiträge, Lizenz

Spec-first gebaut; die Design-Dokumente halten den ursprünglichen Vertrag fest, spätere Änderungen stehen im CHANGELOG (maßgeblich). Toolkit: [Design-Spec](docs/superpowers/specs/2026-07-02-agent-loop-toolkit-design.md) · [Implementierungsplan](docs/superpowers/plans/2026-07-02-agent-loop-toolkit.md) · Übersichtsseite: [Design-Spec](docs/superpowers/specs/2026-08-30-agent-loop-report-design.md) · [Implementierungsplan](docs/superpowers/plans/2026-08-30-agent-loop-report.md) · [CHANGELOG](CHANGELOG.md). Alle E2E-Abnahmekriterien (AUS-Pfad, Happy Path, Gate-Feedback-Loop, Verifier-Eskalation, fail-closed) liefen vor dem ersten Release gegen die Mock-Demo.

Beiträge willkommen — besonders englische Runner-Meldungen, weitere Agent-Presets und Gate-Rezepte für gängige Stacks: [CONTRIBUTING.md](CONTRIBUTING.md). Lizenz: [MIT](LICENSE).
