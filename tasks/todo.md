# Agent-Loop-Toolkit — Bauplan (2026-07-02)

Detailplan: [docs/superpowers/plans/2026-07-02-agent-loop-toolkit.md](../docs/superpowers/plans/2026-07-02-agent-loop-toolkit.md)
Spec: [docs/superpowers/specs/2026-07-02-agent-loop-toolkit-design.md](../docs/superpowers/specs/2026-07-02-agent-loop-toolkit-design.md)

- [x] Task 1: Kern-Templates (Protokoll, Gates, Config, Backlog-Format)
- [x] Task 2: Ein-Klick-Toggle loop-on/off (cmd + sh, Standard AUS)
- [x] Task 3: Worker- und Verifier-Prompts
- [x] Task 4: Generischer Runner (PowerShell)
- [x] Task 5: Generischer Runner (Bash)
- [x] Task 6: Claude-Code-Adapter (Stop-Gate, Settings, Subagent)
- [x] Task 7: Installer (ps1 + sh)
- [x] Task 8: Demo mit Mock-Agent
- [x] Task 9: E2E-Verifikation + README

## Review

Alle E2E-Abnahmekriterien der Spec (§9) nachweislich erfüllt:

- AUS-Pfad: Runner verweigert mit Exit 3; Stop-Hook transparent (Exit 0)
- AN-Pfad (6 Iterationen, exakt nach Drehbuch): T-001 verifiziert (Happy Path);
  T-002 Gate-FAIL → Feedback → Versuch 2 verifiziert; T-003 3× Verifier-FAIL → eskaliert
- Artefakte: done.md 2 Logzeilen mit SHAs, attempts.json {"T-003": 3},
  escalations.md mit Begründung, last-verified-sha = T-002-Commit
- Fail-closed: fehlendes verdict.md → Verifier-FAIL + Eskalation
- Bonus live getestet: Iterationslimit (Exit 2), Installer-Idempotenz (Exit 5),
  Git-Pflicht (Exit 4)

Gefundene und behobene Fallen während des Baus → [lessons.md](lessons.md)
(PS 5.1 BOM/ANSI, git-stderr unter ErrorActionPreference=Stop, cmd.exe-UTF-8,
Gates als Subprozess, CWD-Seiteneffekte).

# Agent-Loop-Report — Bauplan (2026-08-30)

Detailplan: [docs/superpowers/plans/2026-08-30-agent-loop-report.md](../docs/superpowers/plans/2026-08-30-agent-loop-report.md)
Spec: [docs/superpowers/specs/2026-08-30-agent-loop-report-design.md](../docs/superpowers/specs/2026-08-30-agent-loop-report-design.md)

- [x] Tasks 1–10: Prüfskript, Generator (PS), Template (Gerüst, Parser, Backlog,
      Posteingang, Formular, Lessons, Nachladen), Generator (Bash) mit Paritätstest,
      Runner-Anbindung, Installer, Dokumentation

# Gesamt-Audit und Härtung (2026-09-21)

Vier unabhängige Audits (Runner, Installer/Hooks, Report-Pipeline, Doku) plus
Praxistest der Übersichtsseite im Browser; Details im CHANGELOG unter *Unreleased*.

- [x] Übersichtsseite: Live-Ansicht je Phase, Zustand über das Neuladen,
      Hinweise (Platzhalter-Gates, unlesbare Kopfzeilen, veralteter Lauf)
- [x] Generatoren: 128-KiB-Grenze, lineares Escaping, volle Parität, atomar
- [x] Runner: Wiederanlauf nach Abbruch, Diff-Basis je Task, Vertrauensgrenzen,
      sauberes Arbeitsverzeichnis, CLI-Ausfall, Pfad- und Kodierungsfallen
- [x] Installer/Hook: Pfade, ANSI-Dateien, Validierung vorab, `.gitattributes`
- [x] Tests: Browserebene in `verify-report.ps1`, Vollvergleich in `verify-parity.sh`
- [x] Doku EN/DE, CHANGELOG, CONTRIBUTING, Demo, Lessons
- [x] Nachtrag (2026-09-22) aus dem Abschlusstest: Strg+C im Bash-Runner beendet
      den laufenden Agenten sofort (vorher erst nach dessen Ende, bis zu
      `agentTimeoutMinutes`); der PowerShell-Runner schreibt auch die Meldungen vor
      der Hauptschleife in UTF-8

Offen, bewusst nicht umgesetzt: Codeblock-bewusste Parser (Kopfzeilen in
Codeblöcken sind jetzt dokumentiert verboten), Git-Tags und Vergleichslinks im
CHANGELOG (erfordern einen Push), eine Sperre gegen zwei gleichzeitige Läufe im
selben Projekt (ein zweiter Runner hielte den laufenden Versuch des ersten für
abgebrochen und übernähme ihn — bis dahin in README/README.de als Grenze
dokumentiert).
