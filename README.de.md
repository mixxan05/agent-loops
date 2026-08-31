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
| Fehler landen sofort bei dir | Fehler erzeugen präzises Feedback und automatische Retries (max. 3) |
| Deine Aufmerksamkeit skaliert linear mit | Du prüfst nur noch **Eskalationen, Commits und die Loop-Definition** |

Grundprinzip: **Loop-Logik in Skripten (deterministisch), Intelligenz in Prompts, Zustand in Git und Markdown.** Kein Daemon, keine Datenbank, kein Dashboard — das ganze System ist in zehn Minuten lesbar.

## Wie eine Iteration abläuft

1. Runner nimmt die oberste offene Task aus `loop/tasks/todo.md`
2. **Worker-Agent** (frischer Kontext) implementiert, macht Gates grün, committet, hakt ab
3. Runner committet Reste und führt die **Gates selbst nochmal aus** (vertraut niemandem)
4. Runner erzeugt den Diff seit dem letzten verifizierten Stand
5. **Verifier-Agent** (unabhängiger Aufruf) versucht aktiv zu widerlegen, dass die Änderung korrekt ist → `VERDICT: PASS|FAIL` — fehlt das Verdict oder ist es unlesbar, gilt **FAIL (fail-closed)**
6. PASS → verifiziert (Log in `done.md`), nächste Task | FAIL → Feedback in die Task, neuer Versuch
7. 3 Fehlversuche → **Eskalation** nach `loop/state/escalations.md` — deine einzige Inbox

Sicherheitsnetze: `maxAttemptsPerTask` (3), `maxIterationsPerRun` (20), `agentTimeoutMinutes` (30) — kein unkontrolliertes Token-Verbrennen. Der Versuchszähler liegt in `loop/state/` und wird **nur vom Runner** geschrieben.

## Der Schalter — An/Aus als Designprinzip

**Der Loop ist standardmäßig AUS und beeinflusst deine normale Arbeit in keiner Weise.**

| Aktion | Windows (Doppelklick) | macOS / Linux |
|---|---|---|
| Einschalten | `loop\loop-on.cmd` | `loop/loop-on.sh` |
| Ausschalten | `loop\loop-off.cmd` | `loop/loop-off.sh` |

Es gibt genau **eine Wahrheitsquelle**: die Flag-Datei `loop/state/loop.enabled`. Existiert → AN. Fehlt → AUS. Jede Komponente prüft diese Datei zuerst: Der Runner verweigert bei AUS den Start (Exit 3), der Claude-Code-Stop-Hook ist bei AUS ein No-Op und blockiert nie deine interaktiven Sessions, und der `AGENTS.md`-Abschnitt weist IDE-Agenten an, `loop/` bei AUS komplett zu ignorieren. `loop/state/` ist gitignored — der Schaltzustand bleibt lokal pro Maschine.

## Quickstart (tokenfreie Demo)

Die Demo spielt den kompletten Loop mit einem **Mock-Agenten** durch — ohne API-Keys, ohne Kosten:

```powershell
.\demo\setup-demo.ps1 -Force
.\demo-run\loop\loop-on.cmd
powershell -NoProfile -ExecutionPolicy Bypass -File .\demo-run\loop\run-loop.ps1 -ProjectDir .\demo-run
```

Erwartetes Ergebnis (6 Iterationen): T-001 verifiziert (Happy Path) · T-002 scheitert an den Gates, bekommt Feedback, besteht im zweiten Versuch · T-003 wird dreimal vom Verifier abgelehnt und eskaliert. Danach ansehen: `demo-run\loop\tasks\done.md`, `demo-run\loop\state\escalations.md`, `git -C demo-run log --oneline`. Details: [demo/README.md](demo/README.md).

## Installation in dein Projekt

**Voraussetzung:** Git-Repository mit mindestens einem Commit. Windows PowerShell 5.1+ oder Bash (macOS/Linux/Git-Bash).

```powershell
.\install.ps1 -Target C:\pfad\zu\deinem\projekt -Agent claude-code
```

```bash
./install.sh --target /pfad/zu/deinem/projekt --agent claude-code
```

Der Installer ist bewusst konservativ: überschreibt **nie** bestehende Dateien (Abbruch, wenn `loop/` existiert; vorhandene `loop-verifier.md` wird übersprungen), hängt marker-begrenzte Abschnitte an `AGENTS.md`/`CLAUDE.md` an und lässt den Loop **AUS**. Hinweis zu `.claude/settings.json`: Nur `install.ps1` merged in eine bestehende Datei (mit `.bak`-Backup; die Datei wird dabei neu formatiert) — `install.sh` legt sie nur an, wenn sie fehlt, und merged nie.

Danach die zwei Dinge tun, die über den Wert des Loops entscheiden:

1. **Gates befüllen** — `loop/gates.ps1` + `loop/gates.sh` (Tests, Typecheck, Lint, Build; Anleitung in `loop/GATES.md`). *Der Loop ist exakt so gut wie diese Checks.*
2. **Tasks schreiben** — `loop/tasks/todo.md`: präzises Ziel, prüfbare Akzeptanzkriterien, enger Scope.

Dann einschalten, laufen lassen, nur Eskalationen prüfen:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File <projekt>\loop\run-loop.ps1 -ProjectDir <projekt>
# oder:  bash <projekt>/loop/run-loop.sh --project-dir <projekt>
```

## Agent-Presets

Der Agent ist reine Konfiguration in `loop/loop.config.json` — Tool-Wechsel = ein String:

| Preset | Befehl | Anmerkung |
|---|---|---|
| `claude-code` | `claude -p --permission-mode acceptEdits --allowedTools Bash,Read,Edit,Write,Glob,Grep --max-turns 80 < "{PROMPT_FILE}"` | volle native Integration (Stop-Hook, Verifier-Subagent). **`--allowedTools` ist Pflicht** — siehe unten |
| `codex` | `codex exec --full-auto - < "{PROMPT_FILE}"` | **Flags gegen die installierte Version prüfen** (`codex exec --help`) |
| `cursor` | `cursor-agent -p --force < "{PROMPT_FILE}"` | **Flags gegen die installierte Version prüfen** (`cursor-agent --help`) |
| `kimi` | `kimi < "{PROMPT_FILE}"` | **Flags gegen die installierte Version prüfen** (`kimi --help`) |
| `mock` | Demo-Drehbuch | tokenfreier E2E-Test — **nur in der Demo enthalten**, nicht in echten Installationen |
| `custom` | frei | jede aktuelle oder zukünftige CLI |

Platzhalter: `{PROMPT_FILE}`, `{PROJECT_DIR}`, `{LOOP_DIR}`. Prompts werden immer als **Datei** übergeben (stdin-Redirect) — ein `{PROMPT_TEXT}`-Platzhalter wird bewusst nicht unterstützt: `cmd.exe` verwirft bei mehrzeiligen Argumenten stillschweigend alles ab Zeile 2, und `bash -c` würde Backticks im Prompt ausführen. Der Runner verweigert mit Exit 5 den Start, wenn ein Preset ihn noch verwendet.

**Warum `--allowedTools` bei Claude Code Pflicht ist.** Ein Permission-Mode allein genügt nicht. Laut [Claude-Code-Dokumentation](https://code.claude.com/docs/en/headless#auto-approve-tools) schreibt `acceptEdits` Dateien ohne Rückfrage und winkt gängige Dateisystem-Befehle durch, aber: *„Apart from the read-only command set, other shell commands and network requests still need an `--allowedTools` entry or a `permissions.allow` rule."* Genau dazu gehören deine Gates (`pytest`, `npm test`, ein Build). Ohne das Flag kann der Worker Schritt 6 aus `PROMPT.md` nicht ausführen, erreicht nie den Commit in Schritt 7 — und **jede Task eskaliert nach drei Versuchen**. Der Loop produziert dann ausschließlich Eskalationen.

`--allowedTools` ist einer `permissions.allow`-Regel in `.claude/settings.json` aus einem zweiten Grund vorzuziehen: Allow-Regeln aus einer Projekt-Settings-Datei werden **ignoriert, solange der Workspace nicht als vertrauenswürdig markiert ist** (`Ignoring N permissions.allow entries […] this workspace has not been trusted`) — und eine `-p`-Sitzung zeigt nie einen Trust-Dialog. Das CLI-Flag hat diese Abhängigkeit nicht und funktioniert in einem frisch geklonten Repo.

**Gemischte Flotten:** Worker und Verifier laufen als getrennte, frische Aufrufe und können verschiedene Presets nutzen (`verifierAgent`) — z. B. Codex implementiert, Claude verifiziert.

**Antigravity & IDEs ohne Headless-CLI:** (1) Der Installer legt einen `AGENTS.md`-Abschnitt an (lesen Antigravity, Codex, Cursor, Kimi u. a.) mit Protokoll + Schalter-Regel. (2) **Manual-Modus** — `run-loop.ps1 -Manual` zeigt dir den fertigen Prompt zum Einfügen in die IDE und übernimmt danach trotzdem Gates, Verifier, Feedback und Eskalation.

## Konfigurations-Referenz

| Feld | Default | Bedeutung |
|---|---|---|
| `agent` | `claude-code` | aktives Preset aus `agents` |
| `maxAttemptsPerTask` | `3` | Fehlversuche bis zur Eskalation |
| `maxIterationsPerRun` | `20` | harte Obergrenze pro Runner-Lauf |
| `agentTimeoutMinutes` | `30` | Timeout pro Aufruf; hängende CLI wird beendet = Fehlversuch |
| `verifierEnabled` | `true` | adversariales KI-Review nach grünen Gates |
| `verifierAgent` | `""` | anderes Preset für den Verifier (leer = wie Worker) |
| `agents.<name>.cmd` | — | Befehls-Template mit Platzhaltern (einzeilig lassen — der Bash-Runner parst zeilenbasiert) |

Runner-Exit-Codes: `0` fertig · `2` Iterationslimit · `3` Loop AUS · `4` kein Git-Repo · `5` Konfig-/Protokollfehler.

## Dateistruktur

Nach der Installation liegt alles unter `<projekt>/loop/` — Struktur und Task-Format siehe [englisches README](README.md#file-layout). Task-Blöcke (strikt geparst):

```markdown
## T-001: Kurztitel [status: open] [critical: no]
**Ziel:** Was erreicht werden soll — eine testbare Aussage.
**Akzeptanz:**
- [ ] prüfbares Kriterium
**Scope:** Welche Dateien/Verzeichnisse angefasst werden dürfen.
```

Statuswerte: `open | in-progress | done | escalated`. Bei Fehlern fügt der Runner `**Feedback Versuch N (Quelle: gates|verifier|runner):**`-Blöcke ein — der nächste Versuch liest sie automatisch.

## Übersichtsseite

Jeder Lauf schreibt `loop/report.html` — eine einzelne, in sich geschlossene Datei, die Backlog, laufende Task, verifizierte Arbeit und Eskalationen zusammenführt. Öffne sie per Doppelklick; während ein Lauf aktiv ist, aktualisiert sie sich alle drei Sekunden von selbst (in der Seite abschaltbar).

Kein Server, kein Port, keine Abhängigkeiten: Die Daten stecken *in* der Datei, deshalb genügt `file://`. Ohne laufenden Loop erzeugst du sie selbst mit `loop
eport.ps1 -ProjectDir .` bzw. `bash loop/report.sh --project-dir .`.

Die Seite ist reine Anzeige. Sie schreibt nichts — das Formular „Neue Task formulieren" erzeugt einen fertigen Markdown-Block für die Zwischenablage, den du selbst in `loop/tasks/todo.md` einfügst. Damit bleibt der Runner alleiniger Besitzer des Zustands.

Eskalationen stehen ganz oben, und der Block entfällt vollständig, wenn nichts eskaliert ist: Eine Seite ohne ihn bedeutet, dass es für dich nichts zu tun gibt.

## Native Claude-Code-Integration

Mit `-Agent claude-code` installiert der Installer zusätzlich:

- **Stop-Hook** (`loop/stop-gate.sh`, registriert in `.claude/settings.json`; cross-platform — Claude Code führt Hooks unter Windows via Git Bash aus): Rote Gates blockieren das Session-Ende (Exit-Code 2) für **bis zu 3 Nacharbeitsrunden in Folge**, danach Freigabe mit Warnung — keine Endlos-Blockade. Der Schalter-Check kommt vor allem anderen (No-Op bei AUS).
- **Verifier-Subagent** (`.claude/agents/loop-verifier.md`): adversarialer Reviewer, auch interaktiv nutzbar.

## Gute Tasks und Gates schreiben

**Gates:** zustandslos, projektweit, auf frischer Installation grün. Tests, Typechecks, Linter, Builds, Projektregeln. Rutscht eine Fehlerklasse durch den Loop: nicht nur den Einzelfall fixen, sondern **ein Gate oder eine Lesson (`loop/tasks/lessons.md`) ergänzen** — so wird der Loop über Zeit besser.

**Tasks:** ein klares Ziel, maschinell prüfbare Akzeptanz, enger Scope. Ambiguität ist die häufigste Ursache für schlechten Agenten-Output. Reihenfolge zählt: Der Runner nimmt immer die oberste offene Task.

**Empfehlung:** Loop auf eigenem Branch laufen lassen — auch eskalierte Versuche hinterlassen (absichtlich, zur Nachvollziehbarkeit) ihre WIP-Commits.

## Sprachen

Das Projekt ist **deutsch-first** (Prompts, Runner-Meldungen, Doku — mit echten Umlauten). Für internationale Nutzung liegen jeder Installation englische Prompt-Varianten bei: `loop/PROMPT.en.md` und `loop/VERIFIER.en.md` — über `loop/PROMPT.md` / `loop/VERIFIER.md` kopieren, fertig. Englische Runner-Meldungen stehen auf der Roadmap ([CONTRIBUTING.md](CONTRIBUTING.md)).

## Grenzen (ehrlich)

- **Die Gates sind der Hebel.** Leere Gates = kein Schutz. Hier zuerst investieren.
- **Git ist Pflicht** (Diffs, Checkpoints). Ein Loop pro Repo/Worktree — Parallelität über mehrere Worktrees.
- **Tokenkosten:** frischer Kontext pro Versuch + Verifier ≈ grob doppelte Tokens pro Task — dafür fast null Aufmerksamkeit.
- **Kein Release-Gate:** Der Verifier ersetzt kein finales menschliches Review für Architektur-, Produkt- und sicherheitskritische Entscheidungen.

## FAQ

Siehe [englisches README](README.md#faq) — inhaltsgleich. Kurzfassung: Der Stop-Hook blockiert normale Arbeit nie (Schalter-Check zuerst) · „fertig"-Behauptungen ohne Substanz scheitern an Status-/Gate-/Diff-/Verdict-Prüfung · Tool-Wechsel = ein Config-Feld · Loop stoppen = `Strg+C` + `loop-off`, Zustand liegt in Git.

## Projekt-Doku, Beiträge, Lizenz

Spec-first gebaut: [Design-Spec](docs/superpowers/specs/2026-07-02-agent-loop-toolkit-design.md) · [Implementierungsplan](docs/superpowers/plans/2026-07-02-agent-loop-toolkit.md) · [CHANGELOG](CHANGELOG.md). Alle E2E-Abnahmekriterien (AUS-Pfad, Happy Path, Gate-Feedback-Loop, Verifier-Eskalation, fail-closed) liefen vor dem ersten Release gegen die Mock-Demo.

Beiträge willkommen — besonders englische Runner-Meldungen, weitere Agent-Presets und Gate-Rezepte für gängige Stacks: [CONTRIBUTING.md](CONTRIBUTING.md). Lizenz: [MIT](LICENSE).
