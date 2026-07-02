# Agent-Loop-Toolkit — Design-Spezifikation

**Datum:** 2026-07-02
**Status:** Vom Nutzer freigegeben (inkl. Ergänzung: Ein-Klick-An/Aus, Standard AUS)

## 1. Problem und Ziel

Der Nutzer betreibt heute mehrere Claude-Code-Instanzen parallel und verifiziert/auditiert jeden Agenten-Output manuell — anstrengend und ineffizient. Ziel ist ein **Agent-Loop-System**: Der Entwickler definiert Aufgaben (Backlog) und Qualitätskriterien (Gates), eine deterministische Schleife orchestriert Worker- und Verifier-Agenten automatisch. Der Entwickler prüft nur noch Eskalationen und fertige, mehrfach verifizierte Commits.

Gefordert sind zwei Ausprägungen mit gemeinsamem Kern:

1. **Nativ für Claude Code** (nutzt Hooks, Subagents, Headless-Mode voll aus)
2. **Generisch/interkompatibel** für alle anderen Agent-CLIs und IDEs

## 2. Leitprinzipien

- **Loop-Logik in Skripten (deterministisch), Intelligenz in Prompts, Zustand in Git + Markdown.** Kein Daemon, keine Datenbank, kein Dashboard.
- **Fail-closed:** Im Zweifel (Verdict fehlt/unlesbar, Gate-Skript crasht) gilt das Ergebnis als FAIL.
- **Der Runner vertraut dem Agenten nicht:** Gates werden nach jedem Agenten-Lauf vom Runner selbst erneut ausgeführt; Versuchszähler pflegt der Runner, nie der Agent.
- **Ein Kommunikationskanal:** Task-Zustand, Feedback und Eskalationen leben in `loop/tasks/todo.md` bzw. `loop/state/` — für jedes Tool lesbar.
- **Standard AUS:** Das System ist nach Installation inaktiv und beeinflusst normale Arbeit im Projekt in keiner Weise, bis es explizit aktiviert wird.

## 3. An/Aus-Schalter (kritische Anforderung)

- **Eine einzige Wahrheitsquelle:** Flag-Datei `loop/state/loop.enabled`. Existiert sie → Loop AN. Fehlt sie → Loop AUS. Kein anderer Mechanismus (keine Env-Vars, keine Registry).
- **Ein-Klick-Bedienung:** `loop-on.cmd` / `loop-off.cmd` (Windows, doppelklickbar, zeigen resultierenden Status an und pausieren kurz) sowie `loop-on.sh` / `loop-off.sh` (Unix).
- **Alle Komponenten prüfen die Flag-Datei zuerst:**
  - Claude-Code-Stop-Hook: bei AUS sofort `exit 0` (vollständig transparent, blockiert nie normale Sessions).
  - Runner: bei AUS Startverweigerung mit klarer Meldung („Loop ist AUS — aktivieren mit loop-on.cmd").
  - `CLAUDE.md`/`AGENTS.md`-Einträge weisen Agenten an, das Loop-Protokoll nur bei existierender Flag-Datei zu befolgen.
- `loop/state/` ist gitignored → der Schaltzustand ist eine lokale Maschinen-Eigenschaft und wandert nie ins Repo.
- Der E2E-Test verifiziert beide Zustände (AUS: Hook transparent + Runner verweigert; AN: Loop läuft).

## 4. Loop-Ablauf (eine Iteration)

```
1. Runner: Flag prüfen (AUS → Abbruch mit Hinweis), Git-Repo prüfen.
2. Runner liest loop/tasks/todo.md → keine offene Task? → Ende (DONE).
3. Worker-Agent (headless, frischer Kontext) erhält PROMPT.md:
   oberste offene Task nehmen, Status auf in-progress, implementieren,
   Gates lokal ausführen, bei Grün committen, Status auf done.
4. Runner committet ggf. nicht committete Änderungen selbst (WIP-Commit),
   damit Diff und History vollständig sind.
5. Runner führt gates.ps1|sh SELBST aus.
   Rot → Feedback-Block in die Task schreiben, Versuch++ → zurück zu 3.
6. Runner erzeugt Diff (last-verified-sha → HEAD) nach state/current-diff.patch.
   Verifier-Agent (zweiter frischer Aufruf) erhält VERIFIER.md, prüft
   adversarial, schreibt „VERDICT: PASS|FAIL + Begründung" nach state/verdict.md.
7. PASS → last-verified-sha = HEAD, Logzeile in done.md, nächste Iteration.
   FAIL (oder Verdict fehlt/unlesbar) → Begründung als Feedback in die Task,
   Versuch++ → zurück zu 3.
8. Versuche ≥ maxAttemptsPerTask (Default 3) → Task-Status „escalated",
   Eintrag in state/escalations.md, weiter mit nächster Task.
9. Sicherheitsnetze: maxIterationsPerRun (Default 20) und
   agentTimeoutMinutes (Default 30, hängende CLI wird beendet = Fehlversuch).
```

**Voraussetzung:** Zielprojekt ist ein Git-Repo (Diffs für Verifier, Commits als Checkpoints). Empfehlung in Doku: Loop auf eigenem Branch laufen lassen.

## 5. Der tool-agnostische Kern (`template/loop/` → wird ins Zielprojekt kopiert)

```
<projekt>/loop/
├── PROMPT.md            # Stehende Worker-Anweisung (deutsch)
├── VERIFIER.md          # Adversarialer Review-Prompt („versuche zu widerlegen")
├── GATES.md             # Menschenlesbar: Definition of Done des Projekts
├── loop.config.json     # Agent-Presets, Limits, Verifier-Konfiguration
├── gates.ps1 / gates.sh # Harte Checks (Tests/Lint/Build), Platzhalter + Beispiele
├── loop-on.cmd / loop-off.cmd / loop-on.sh / loop-off.sh
├── tasks/
│   ├── todo.md          # Backlog (Task-Blöcke, Format s.u.)
│   ├── done.md          # Verlaufs-LOG verifizierter Tasks (Zeile je Task + Commit-SHA)
│   └── lessons.md       # Regeln aus Fehlern; Loop ergänzt, Mensch kuratiert
└── state/               # gitignored: loop.enabled, attempts.json, verdict.md,
                         # current-diff.patch, escalations.md, last-verified-sha,
                         # letzte Agenten-Logs
```

**Task-Format in `todo.md`** (strikt, damit Runner-Regex zuverlässig greift):

```markdown
## T-001: Kurztitel [status: open] [critical: no]
**Ziel:** Was erreicht werden soll.
**Akzeptanz:**
- [ ] prüfbares Kriterium 1
- [ ] prüfbares Kriterium 2
**Scope:** Nur diese Dateien/Verzeichnisse anfassen.
```

Statuswerte: `open | in-progress | done | escalated`. Feedback aus Gates/Verifier wird vom Runner als `**Feedback Versuch N:** …` in den Task-Block eingefügt; der nächste Worker-Lauf liest es automatisch. Erledigte Tasks bleiben (als `done`) in `todo.md` stehen; `done.md` ist reines Log — kein fehleranfälliges Block-Verschieben.

## 6. Claude-Code-Adapter (`runners/claude-code/`)

- **Stop-Hook** (`stop-gate.ps1`, via `.claude/settings.json` im Zielprojekt): prüft zuerst die Flag-Datei (AUS → exit 0). Bei AN: führt `gates.ps1` aus; rot → Exit-Code 2 = Session-Ende wird blockiert, der Agent muss nacharbeiten. Damit kann der Worker physisch nicht „fertig" melden, solange Gates rot sind.
- **Subagent** `.claude/agents/loop-verifier.md`: adversarialer Reviewer für interaktive Nutzung.
- **Runner-Aufrufe:** Worker via `claude -p` mit `--permission-mode acceptEdits --max-turns N`; Verifier als separater `claude -p`-Aufruf mit frischem Kontext (Unabhängigkeit vom Worker).
- Installer merged Hooks/Agents vorsichtig in bestehende `.claude/`-Struktur (Backup, nie blind überschreiben).

## 7. Generischer Runner (`runners/generic/run-loop.ps1` + funktionsgleich `.sh`)

Agent = reine Konfiguration. `loop.config.json` enthält Presets mit Befehls-Templates (Platzhalter `{PROMPT_FILE}` / `{PROMPT_TEXT}`):

| Preset | Befehl (anpassbar) | Anmerkung |
|---|---|---|
| `claude-code` | `claude -p … --permission-mode acceptEdits` | voller Funktionsumfang |
| `codex` | `codex exec --full-auto …` | headless |
| `cursor` | `cursor-agent -p … --force` | headless |
| `kimi` | `kimi …` | Flags gegen installierte Version prüfen (Hinweis im Preset) |
| `mock` | `demo/mock-agent.ps1` | tokenfreier E2E-Test |
| `custom` | frei | jede zukünftige CLI |

**Antigravity / IDEs ohne Headless-Modus:**
1. Installer legt `AGENTS.md` im Zielprojekt an (Standard, den Antigravity, Codex, Cursor, KimiCode lesen) mit dem Loop-Protokoll und dem Flag-Datei-Verhalten.
2. Runner-Modus `-Manual`: zeigt den fertigen Prompt zum Einfügen in die IDE, wartet auf Bestätigung, führt danach Gates + Verifier trotzdem automatisch aus (halbautomatisch, gleiche Qualitätssicherung).

CLI-Parameter des Runners: `-ProjectDir` (Default: aktuelles Verzeichnis), `-Agent <preset>`, `-MaxIterations`, `-Manual`, `-Verbose`-artige Logs nach `loop/state/`.

## 8. Installer (`install.ps1` / `install.sh`)

`install.ps1 -Target <projektpfad> [-Agent <preset>]`:

1. Prüft: Zielpfad existiert; Git-Repo (sonst Hinweis + Angebot `git init`-Anleitung).
2. Kopiert `template/loop/` → `<ziel>/loop/` (existiert `loop/` bereits → Abbruch mit Hinweis, kein Überschreiben).
3. Legt `AGENTS.md` an bzw. hängt Loop-Abschnitt an (append, mit Marker-Kommentaren).
4. Ergänzt `CLAUDE.md` um Loop-Abschnitt (append, mit Markern).
5. Bei `-Agent claude-code`: merged Stop-Hook + Verifier-Agent in `.claude/` (Backup bestehender `settings.json` als `.bak`).
6. Ergänzt `.gitignore` um `loop/state/`.
7. Standardzustand nach Installation: **AUS** (keine `loop.enabled`).

## 9. Demo und Verifikation (`demo/`)

- `demo/setup-demo.ps1` kopiert ein Mini-Projekt in einen frischen Ordner (`demo-run/`, gitignored), macht dort `git init` und installiert das Toolkit hinein — testet damit zugleich den Installer.
- **Mock-Agent** (`demo/mock-agent.ps1`): verhält sich wie eine Agent-CLI (liest Prompt-Datei, editiert Dateien, aktualisiert todo.md). Deterministisches Drehbuch:
  - **T-001:** korrekt gelöst → Gates grün, Verifier PASS (Happy Path).
  - **T-002:** Versuch 1 verletzt Gates (Gate-Fehlerpfad + Feedback-Loop), Versuch 2 korrekt.
  - **T-003:** Gates grün, aber inhaltlich falsch → Verifier-Mock antwortet FAIL → nach 3 Versuchen Eskalation (Verifier-Fehlerpfad + Eskalationspfad).
  - Mock erkennt an einer Marker-Zeile im Prompt, ob er als Worker oder Verifier aufgerufen wurde.
- Demo-Gates: reine Datei-Checks (keine Runtime-Abhängigkeit wie Node/Python nötig).
- **Abnahmekriterien E2E (müssen alle nachweislich erfüllt sein):**
  - [ ] Loop AUS: Runner verweigert Start; Stop-Hook-Skript liefert exit 0.
  - [ ] Loop AN: T-001 wird done + verifiziert, `last-verified-sha` aktualisiert, Log in done.md.
  - [ ] T-002: Gate-FAIL erzeugt Feedback in todo.md, Versuch 2 besteht.
  - [ ] T-003: Verifier-FAIL 3× → Status escalated + Eintrag in escalations.md.
  - [ ] Loop endet selbstständig (keine offenen Tasks / nur eskalierte) mit Zusammenfassung.
  - [ ] Fehlendes/kaputtes verdict.md wird als FAIL gewertet (fail-closed, Testfall).

## 10. Technische Festlegungen

- **Sprache:** Alle Prompts, Docs, Meldungen, Kommentare auf Deutsch mit echten Umlauten.
- **Encoding:** Alle Skripte schreiben UTF-8 ohne BOM (`[System.IO.File]::WriteAllText`), nie PowerShell-Default UTF-16.
- **PowerShell 5.1-kompatibel** (kein `&&`, kein Ternary); Bash-Runner POSIX-nah für Git-Bash/macOS/Linux.
- **Toolkit-Struktur im Repo „Agent Loop":** `README.md`, `template/loop/`, `runners/claude-code/`, `runners/generic/`, `install.ps1|sh`, `demo/`, `docs/superpowers/specs/`.
- **Nicht im Scope (YAGNI):** Dashboard/UI, Parallelbetrieb mehrerer Worker in einem Projekt (Doku: ein Loop pro Repo/Worktree; Parallelität über mehrere Worktrees), Token-/Kosten-Tracking, Routines/CI-Integration (Doku erwähnt den Weg, Umsetzung später).

## 11. Risiken und Gegenmaßnahmen

| Risiko | Gegenmaßnahme |
|---|---|
| Agent behauptet „fertig", ist es nicht | Runner re-prüft Gates selbst; Claude-Code-Stop-Hook erzwingt Gates zusätzlich |
| Verifier-Output nicht parsebar | fail-closed: gilt als FAIL |
| Hängende Agent-CLI | Timeout pro Aufruf, Prozess wird beendet, zählt als Fehlversuch |
| Endlosschleife / Token-Verbrennen | maxAttemptsPerTask + maxIterationsPerRun |
| Hook stört normale Arbeit | Flag-Datei-Check als allererste Zeile; Standard AUS |
| Installer zerstört bestehende Configs | Append-only mit Markern, Backups, Abbruch statt Überschreiben |
| todo.md-Manipulation durch Regex fehlerhaft | striktes Task-Format, dokumentiert; E2E-Test deckt Statusübergänge ab |
