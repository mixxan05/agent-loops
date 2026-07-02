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
