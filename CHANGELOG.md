# Changelog

All notable changes to this project are documented here.
Format based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versioning follows [SemVer](https://semver.org/).

## [Unreleased]

### Added

- **Overview page `loop/report.html`** — a single self-contained HTML file bringing together backlog, the task in progress, verified work and escalations. Both runners generate it at three points of every run; while a run is active the page reloads itself every three seconds, giving a live view **without a server process and without a port**. Escalations sit at the top and the block disappears entirely when nothing is escalated, so a page without it means there is nothing to do. Includes a form that produces a correctly formatted task block for the clipboard — no write access to the state, which stays owned by the runner alone. No new dependencies. Design: `docs/superpowers/specs/2026-08-30-agent-loop-report-design.md`.
- **`demo/verify-report.ps1`** checks a generated report against the design spec's criteria; with `-NachVollemLauf` it additionally asserts the expected end states of a full demo run. **`demo/verify-parity.sh`** proves that both generators emit structurally identical JSON — the critical point, since escaping differs between PowerShell and Bash.

### Fixed

- **Both runners now delete `loop/state/current-task.txt` when a run ends.** The file was written per iteration but never cleaned up, so a later manual report call showed the last task as if it were still active ("attempt 0/3").

### Notes for contributors

Two traps were found and fixed while building this, both worth knowing about:

- `awk -v` expands escape sequences in the value it is given. A `\u003c` passed that way silently becomes `u003c`, which destroys the embedded JSON. The Bash generator therefore hands its data to awk through the environment (`ENVIRON`), which interprets nothing.
- In Bash, the replacement string of `${var//pattern/replacement}` must come from a variable when it contains a backslash; written inline, the backslash is swallowed and the substitution silently does nothing.

## [0.1.2] — 2026-08-30

First release verified against a **real Claude Code agent** instead of the scripted mock. The run immediately exposed a production-blocking defect in the default preset that the mock demo structurally could not catch: the mock is a PowerShell script and never passes through Claude Code's permission layer.

### Fixed (critical)

- **`claude-code` preset could not execute quality gates — no task could ever reach `done`.** The shipped command used `--permission-mode acceptEdits` alone. Per the [Claude Code docs](https://code.claude.com/docs/en/headless#auto-approve-tools), that mode writes files and auto-approves common filesystem commands, but *"apart from the read-only command set, other shell commands and network requests still need an `--allowedTools` entry or a `permissions.allow` rule."* Gate commands (`pytest`, `npm test`, builds) are exactly those. The worker was therefore blocked at step 6 of `PROMPT.md`, never reached the commit in step 7, and every task escalated after three attempts. The preset now passes `--allowedTools Bash,Read,Edit,Write,Glob,Grep`.

  Measured on Claude Code 2.1.245, each via a real `claude -p` call:

  | Command | Configuration | Result |
  |---|---|---|
  | `git status --short` | `acceptEdits` only | allowed (read-only command set) |
  | `python -m pytest -q` | `acceptEdits` only | **denied** |
  | `python -m pytest -q` | `permissions.allow`, untrusted workspace | **denied** |
  | `python -m pytest -q` | `--allowedTools` | allowed |

### Documentation

- README (EN/DE): the preset table now carries the working command, plus a new section explaining why `--allowedTools` is mandatory and why it is preferable to a `permissions.allow` rule — allow-rules in a project's `.claude/settings.json` are **silently ignored until the workspace is trusted** (`Ignoring N permissions.allow entries […] this workspace has not been trusted`), and a `-p` session never displays a trust dialog. The CLI flag has no such dependency and works in a freshly cloned repo.
- `loop.config.json`: the `claude-code` preset carries an inline `_hinweis` stating that `--allowedTools` is mandatory, so the reason survives when someone edits the command.

## [0.1.1] — 2026-07-02

Hardening release after a full adversarial review (two independent reviewers + fresh-clone functional verification of every code path). All findings below were empirically reproduced before fixing.

### Fixed (critical)

- **`{PROMPT_TEXT}` placeholder removed — prompts now always pass as a file (stdin redirect).** `cmd.exe` silently truncated multi-line prompts to the first line, and `bash -c` executed backticks inside the prompt (shell injection — the default worker prompt even contains `` `git add -A` ``). All shipped presets now use `< "{PROMPT_FILE}"`; the runner refuses to start (exit 5) if a preset still uses `{PROMPT_TEXT}`.
- **Agent timeout now kills the whole process tree** (`taskkill /T /F`). Previously only the `cmd.exe` wrapper died and the orphaned agent kept mutating the repo while the loop moved on; the timeout path is also folded into the regular failed-attempt chain (WIP commit runs, escalation text unified).
- **PowerShell diff step made fail-closed:** a failing `git diff` no longer hands a stale patch from a previous iteration to the verifier (fail-open), and a missing patch file no longer crashes the runner mid-iteration; both now count as a failed attempt.
- **Claude Code stop hook rewritten as cross-platform `stop-gate.sh`** (replaces `stop-gate.ps1`; Claude Code runs hooks via Git Bash on Windows). The old PowerShell hook was broken on macOS/Linux and — worse — produced a hook error on every session end there **even with the loop OFF**, violating the zero-interference guarantee. The flag check now runs before any stdin access.
- **Honest stop-hook semantics:** red gates block the session end for up to 3 consecutive rework rounds (own counter in `loop/state/stop-block-count`, reset on green), then release with a warning. Previously `stop_hook_active` limited enforcement to a single round while the docs claimed indefinite blocking.

### Fixed (consistency and robustness)

- **Status-line parsing anchored to end-of-line in both runners** — a literal `[status: done]` inside a task title can no longer corrupt the title (PS) or make the runners disagree on which task is next (PS was whitespace-tolerant, Bash was not; now both are, identically).
- **Worker protocol violations are repaired instead of swallowed:** status replacement now matches any `[a-zA-Z-]+` value (e.g. `DONE`), and the done-check is case-sensitive — a mis-cased status becomes a failed attempt with feedback instead of a silently lost task.
- **Escalated tasks no longer poison subsequent diffs:** on escalation, `last-verified-sha` advances (documented in the escalation entry with the untrusted commit range) so the next task's verifier only sees its own changes; `VERIFIER.md` now also clarifies that `todo.md` protocol edits are not scope violations.
- **Bash runner validates required config fields** (exit 5) like the PowerShell runner instead of silently defaulting; `verifierEnabled` is parsed strictly on both sides (the string `"false"` no longer means *enabled* in PowerShell).
- **Verifier preset is validated at startup** — a typo in `verifierAgent` previously burned all worker attempts per task before failing with a misleading reason.
- **Gates always run in the project root** in the PowerShell runner (contract parity with Bash); verdict files with a UTF-8 BOM are now parsed correctly by the Bash runner; `cfg_scalar` tolerates whitespace before commas; installer regex no longer passes `RegexOptions.IgnoreCase` where a replace-count was intended.
- **Installer no longer overwrites an existing `.claude/agents/loop-verifier.md`** (skip + notice); `.bak` backups are only written in branches that actually modify `settings.json`.

### Documentation

- README (EN/DE): preset table updated to stdin-based commands, `install.sh` merge limitation documented, dead badge anchors fixed, `mock` preset marked demo-only, demo's PowerShell requirement stated, stop-hook semantics corrected ("up to 3 rework rounds").
- demo/README: fail-closed test instructions now include the required fresh setup + re-enable steps.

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
