# Changelog

All notable changes to this project are documented here.
Format based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versioning follows [SemVer](https://semver.org/).

## [0.1.0] — 2026-07-02

Initial public release.

### Added

- **File-based loop protocol** (`template/loop/`): task backlog (`todo.md`) with strict, machine-parsed task blocks; worker prompt (`PROMPT.md`), adversarial verifier prompt (`VERIFIER.md`); `lessons.md` self-improvement file; `done.md` verified-work log.
- **Generic runner** (`run-loop.ps1` for PowerShell 5.1+, functionally identical `run-loop.sh` for Bash): orchestrates worker → gates → diff → verifier → feedback → escalation with fail-closed verdict handling, per-call timeouts, WIP auto-commits, attempt tracking owned exclusively by the runner, and hard iteration limits. Exit codes: 0/2/3/4/5.
- **One-click switch**, OFF by default: `loop-on.cmd|sh` / `loop-off.cmd|sh` toggling the single source of truth `loop/state/loop.enabled`; checked first by every component.
- **Agent presets** (`loop.config.json`): `claude-code`, `codex`, `cursor`, `kimi`, `mock`, `custom` with `{PROMPT_FILE}`/`{PROMPT_TEXT}`/`{PROJECT_DIR}`/`{LOOP_DIR}` placeholders; separate `verifierAgent` for mixed fleets.
- **Manual mode** (`-Manual` / `--manual`) for IDE-only agents (e.g. Antigravity): paste-prompt workflow with fully automatic gates/verifier/escalation afterwards.
- **Claude Code native integration**: stop hook (`stop-gate.ps1`) that blocks session end while gates are red (flag-checked, `stop_hook_active`-safe), plus `loop-verifier` subagent.
- **Conservative installer** (`install.ps1` / `install.sh`): never overwrites, marker-based `AGENTS.md`/`CLAUDE.md` sections, `.claude/settings.json` merge with backup, `.gitignore` handling, leaves the loop OFF.
- **Token-free demo** (`demo/`): scripted mock agent covering happy path, gate-feedback retry, verifier escalation and fail-closed verdict handling (`MOCK_NO_VERDICT=1`).
- **English prompt variants** (`PROMPT.en.md`, `VERIFIER.en.md`) shipped with every installation.
- Documentation: English + German READMEs, design spec and implementation plan in `docs/superpowers/`, contributor guide with Windows encoding rules.

### Verified

- End-to-end against the mock demo: off-path (runner exit 3, stop hook exit 0), 6-iteration script (T-001 verified, T-002 verified after gate feedback, T-003 escalated after 3 verifier FAILs), fail-closed verdict handling, iteration limit (exit 2), installer idempotency (exit 5) and Git requirement (exit 4).
