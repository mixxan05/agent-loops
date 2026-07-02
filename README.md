# Agent Loop — Toolkit

Du schreibst Tasks und Qualitätskriterien, der Loop erledigt den Rest: Ein
deterministischer **Runner** startet pro Task einen frischen **Worker-Agenten**,
prüft dessen Arbeit selbst mit harten **Gates** (Tests/Lint/Build), lässt einen
unabhängigen **Verifier-Agenten** den Diff adversarial prüfen und schreibt bei
Fehlern präzises **Feedback** zurück in die Task — bis sie sitzt oder nach 3
Versuchen an dich **eskaliert**. Du auditierst nicht mehr jeden Output, sondern
nur noch Eskalationen, Commits und die Loop-Definition selbst.

Funktioniert nativ mit **Claude Code** und generisch mit **jeder Agent-CLI**
(Codex, Cursor, Kimi, …) — gleiche Dateien, gleiches Protokoll, austauschbarer
Agent.

## Der Schalter (wichtigste Eigenschaft)

**Der Loop ist standardmäßig AUS und beeinflusst deine normale Arbeit in
keiner Weise.**

| Aktion | Windows (Doppelklick) | macOS/Linux |
|---|---|---|
| Einschalten | `loop\loop-on.cmd` | `loop/loop-on.sh` |
| Ausschalten | `loop\loop-off.cmd` | `loop/loop-off.sh` |

Technisch: Existiert `loop/state/loop.enabled`, ist der Loop AN — fehlt die
Datei, ist er AUS. **Alle** Komponenten (Runner, Claude-Code-Stop-Hook,
AGENTS.md-Protokoll) prüfen genau diese eine Datei zuerst. Bei AUS verweigert
der Runner den Start und der Stop-Hook ist ein No-Op.

## Quickstart

```powershell
# 1. In dein Projekt installieren (Projekt muss ein Git-Repo sein)
.\install.ps1 -Target C:\pfad\zu\deinem\projekt -Agent claude-code

# 2. Einmalig: Gates befüllen (dein "Definition of Done")
#    <projekt>\loop\gates.ps1  (+ gates.sh)  — Tests, Lint, Build …
#    Anleitung: <projekt>\loop\GATES.md

# 3. Tasks schreiben: <projekt>\loop\tasks\todo.md
#    (präzises Ziel, prüfbare Akzeptanz, enger Scope)

# 4. Einschalten und laufen lassen
<projekt>\loop\loop-on.cmd
powershell -NoProfile -ExecutionPolicy Bypass -File <projekt>\loop\run-loop.ps1 -ProjectDir <projekt>
```

Danach: `loop\tasks\done.md` (verifiziert erledigt), `loop\state\escalations.md`
(deine Inbox), `git log` (die Arbeit). Bash-Pendants: `install.sh`,
`loop/run-loop.sh --project-dir <projekt>`.

**Erst ausprobieren?** `.\demo\setup-demo.ps1 -Force` baut eine komplette,
tokenfreie Demo mit Mock-Agent — siehe [demo/README.md](demo/README.md).

## Agent-Presets (`loop/loop.config.json`)

| Preset | Befehl | Anmerkung |
|---|---|---|
| `claude-code` | `claude -p … --permission-mode acceptEdits` | volle Integration: Stop-Hook erzwingt grüne Gates, Subagent `loop-verifier` |
| `codex` | `codex exec --full-auto …` | headless |
| `cursor` | `cursor-agent -p … --force` | headless |
| `kimi` | `kimi --prompt …` | **Flags gegen deine installierte Version prüfen** (`kimi --help`) und ggf. im Preset anpassen |
| `mock` | Demo-Drehbuch | tokenfreier E2E-Test |
| `custom` | frei | jede zukünftige CLI — Platzhalter: `{PROMPT_FILE}` `{PROMPT_TEXT}` `{PROJECT_DIR}` `{LOOP_DIR}` |

Worker und Verifier laufen als **getrennte Aufrufe mit frischem Kontext** —
der Verifier kann ein anderes Preset sein (`verifierAgent`), z. B. Codex
implementiert, Claude verifiziert.

**Antigravity & andere IDEs ohne Headless-CLI:** Der Installer legt eine
`AGENTS.md` an (lesen Antigravity, Codex, Cursor, Kimi u. a.), die das
Loop-Protokoll samt Schalter-Regel erklärt. Zusätzlich gibt es
`run-loop.ps1 -Manual`: Der Runner zeigt dir den fertigen Prompt zum Einfügen
in die IDE und übernimmt danach trotzdem Gates, Verifier, Feedback und
Eskalation — halbautomatisch, gleiche Qualitätssicherung.

## Wie eine Iteration abläuft

1. Runner nimmt die oberste offene Task aus `loop/tasks/todo.md`
2. Worker-Agent (frischer Kontext) implementiert, macht Gates grün, committet, hakt ab
3. Runner committet Reste, führt die **Gates selbst nochmal aus** (vertraut niemandem)
4. Runner erzeugt den Diff seit dem letzten verifizierten Stand
5. Verifier-Agent prüft adversarial → `VERDICT: PASS|FAIL` (fehlt/kaputt = FAIL, **fail-closed**)
6. PASS → verifiziert, nächste Task | FAIL → Feedback in die Task, neuer Versuch
7. 3 Fehlversuche → **Eskalation** an dich; Iterations-Limit + Timeout als Sicherheitsnetze

## Grenzen (ehrlich)

- **Die Gates sind der Hebel.** Leere Gates = kein Schutz; der Loop ist so gut wie deine Checks. Rutscht ein Fehlertyp durch: Gate oder Lesson (`loop/tasks/lessons.md`) ergänzen — so wird der Loop über Zeit besser.
- **Git ist Pflicht** (Diffs, Checkpoints). Empfehlung: Loop auf eigenem Branch laufen lassen — auch eskalierte Versuche hinterlassen Commits.
- **Ein Loop pro Repo/Worktree.** Parallelität über mehrere Git-Worktrees, nicht über zwei Runner im selben Verzeichnis.
- **Tokenkosten:** Frischer Kontext pro Versuch + Verifier ≈ grob doppelte Tokens pro Task — dafür fast null Aufmerksamkeit von dir.
- Architektur- und Produktentscheidungen bleiben bei dir; der Verifier ersetzt kein finales menschliches Review vor einem Release.

## FAQ

**Blockiert der Stop-Hook meine normale Claude-Code-Arbeit?**
Nein. Er prüft zuerst `loop/state/loop.enabled` — bei AUS (Standard) beendet er
sich sofort mit Exit 0. Zusätzlich respektiert er `stop_hook_active` (keine
Endlos-Blockade).

**Was, wenn der Agent behauptet, fertig zu sein, es aber nicht ist?**
Der Runner wertet den Task-Status, führt die Gates selbst aus und lässt den
Diff unabhängig verifizieren. Leerer Diff, roter Gate-Lauf oder fehlendes
Verdict = Fehlversuch. Der Versuchszähler liegt in `loop/state/` — der Agent
darf ihn laut Protokoll nicht anfassen, und nur der Runner schreibt ihn.

**Wie wechsle ich das Agent-Tool?**
`"agent"` in `loop/loop.config.json` umstellen — sonst ändert sich nichts.

**Wie stoppe ich einen laufenden Loop?**
`Strg+C` im Runner-Fenster; danach `loop-off.cmd`. Der Zustand liegt in Git +
`loop/`-Dateien, nichts geht verloren.
