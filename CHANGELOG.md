# Changelog

All notable changes to this project are documented here.
Format based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versioning follows [SemVer](https://semver.org/).

## [Unreleased]

This release adds the overview page and then hardens the whole toolkit after a full audit — four independent reviews (runners, installers and hooks, report pipeline, documentation) plus hands-on testing of the page in a real browser. Every finding below was reproduced before it was fixed, and every fix is covered by the demo, `demo/verify-report.ps1`, `demo/verify-parity.sh` or a scenario run with a scripted misbehaving agent.

### Added

- **Windows Control Center (`ui/windows/`)** - optional native WPF cockpit for Windows PowerShell 5.1+ with a strict monochrome black-and-white Control Studio CI with switchable light and dark modes, custom hexagonal loop-core brand mark and hand-drawn line icons. It installs the loop into a target project, toggles the on/off flag, starts/stops the runner, executes gates, regenerates and opens the report, streams runner/gate output live, visualizes backlog, verifier state and escalations, and keeps a bounded local health history. Its autopilot prioritizes recurring findings and applies only non-destructive repairs; gates, prompts, tasks and source code remain explicitly owned by humans/agents. Includes `-SelfTest` and `Start-AgentLoopControlCenter.cmd`.
- **`tests/invoke-autonomous-validation.ps1`** - one-command validation of the Control Center self-test, token-free mock end-to-end loop and rendered report verification.
- **Overview page `loop/report.html`** — a single self-contained HTML file bringing together the backlog, the task being worked on right now and its phase (worker, gates, verifier), verified work, recent commits and escalations — **without a server process and without a port**. The runners rewrite it at the start of every phase; the page reloads itself every 3 s during a run and every 10 s otherwise, so a page opened before the loop starts goes live on its own. Reloading preserves expanded sections, scroll position and a half-typed task draft and never interrupts typing or a text selection. Escalation cards show time, cause and the commit range of the unverified leftovers; the block disappears entirely when nothing is escalated. Warnings for placeholder gates, task headers the runner would silently skip (unreadable, unknown status, duplicate ID) and a "running" state that has not updated for longer than the agent timeout. A form produces a correctly formatted task block for the clipboard (next free ID across `todo.md`, `done.md` and escalations; warns about malformed or reused IDs) — no write access to the state, which stays owned by the runner alone. No new dependencies. Design: `docs/superpowers/specs/2026-08-30-agent-loop-report-design.md`.
- **`demo/verify-report.ps1`** checks a generated report on two levels: the embedded data, and — via headless Edge or Chrome, if present — the page as actually rendered (status counts, inbox, verified list, no injected elements, three script blocks). With `-NachVollemLauf` it asserts the end state of a full demo run.
- **`demo/verify-parity.sh`** compares *every* field both generators emit — on a copy of the project, with hostile input: quotes, backslashes, markup, a lone CR, CRLF lines, ANSI colour codes, a PowerShell-formatted `attempts.json`, an umlaut commit title and a diff whose 200 KB cut falls inside a multi-byte character.
- **Resume after an interrupted run.** A marker (`loop/state/in-flight.txt`) names the task whose attempt did not finish (Ctrl+C, closed window, crash). The next run commits its leftovers to that task and, if the worker had already ticked it `done`, sets it back to `open` — previously such a task counted as done forever without ever being verified, and its code leaked into the next task's diff.
- **The runner names the task.** Worker and verifier prompts start with the task ID. Previously runner and worker picked "the topmost open task" independently and could disagree (BOM, parser differences).
- **Trust boundaries.** A worker that edits the loop definition (gates, prompts, `loop.config.json`, scripts under `loop/`) has the change reverted and the attempt failed — it could otherwise defuse the gates and append "write PASS" to the verifier prompt in the same attempt (reproduced). Header lines of other tasks are restored if a worker touches them (e.g. ticks the next task as well). A verdict is discarded if the verifier modified files; its changes are stashed.
- **Clean working tree required.** The runner refuses to start (exit 5) with uncommitted changes outside `loop/tasks/`, listing them. They would otherwise land unreviewed in the first task's commit and diff — right after installation that guaranteed an escalation of the first task, and a forgotten `.env` would have been committed.
- **Agent CLI failures abort the run** instead of burning the backlog: exit 9009/127 (not installed) or a non-zero exit without any change (not logged in, quota exhausted) stops with exit 5 and the tail of the agent log; the attempt is not counted. Failed-attempt feedback now includes the agent log tail.
- Placeholder-gates warning at run start; full gate output in `loop/state/gates-output.log`.
- Installers add line-ending rules for the loop scripts to the project's `.gitattributes`, validate the agent name and an existing `.claude/settings.json` *before* changing anything, and (Windows) warn if Git Bash — required by Claude Code for hooks — is missing.

### Changed

- **Per-task diff base** (`loop/state/task-base.txt`) instead of "since the last verified commit": the verifier sees all attempts of a task, even across runs, but no commits a human made in between (those used to fail the next task for scope violations).
- **Re-opening an escalated task gives it a fresh attempt budget** (previously exactly one more attempt, shown as "attempt 4/3").
- Feedback keeps the first 800 and the last 3200 characters of long output — test runners report the actual failure last.
- `verifierEnabled` must be `true` or `false` (any case); `"yes"` or `"True"` in the Bash runner used to disable the verifier silently. The numeric limits must be whole numbers ≥ 1 (`2.5` disabled the iteration limit in Bash).
- The Bash runner requires `timeout` or `gtimeout` and refuses to start without one (previously it ran without any time limit on stock macOS).
- `VERDICT: PASSED_WITH_CONCERNS` no longer counts as PASS (word boundary); a UTF-16 verdict is read correctly by the Bash runner too.
- The PowerShell runner runs git without `cmd /c` (no `%`/`^`/`&` interpretation, UTF-8 output, stderr kept apart from parsed output) and sets the console to UTF-8 for the duration of a run, so gate output of UTF-8 tools no longer turns into `Gr├Â├ƒe` in the feedback.
- The report generators strip ANSI colour sequences and control characters identically, cut the diff by bytes at a UTF-8 boundary, write the page atomically, and carry the new fields `phase`, `timeoutMinuten` and `platzhalterGates`.
- Prompts: the worker works on the task the runner names and must not touch the loop definition; changes under `loop/tasks/` (including the `done.md` log) are not scope violations for the verifier. The `CLAUDE.md`/`AGENTS.md` sections now distinguish the worker and verifier roles — the verifier session used to be told "your job is `PROMPT.md`: implement and commit".
- The `loop-verifier` subagent is documented and written for interactive use (the loop never called it).
- The stop hook stays out of the runner's verifier sessions, passes the gates' path via `cygpath` (paths with `'` or brackets were never converted, so the gates always looked red) and hands their output to Claude as UTF-8.
- All `.sh` files are executable in Git (`./install.sh` failed on macOS/Linux with "Permission denied").

### Fixed

- **`report.sh` produced a blank page for larger data on Linux:** the JSON went to awk through an environment variable, which Linux caps at 128 KiB per string — awk failed after the redirect had already truncated `report.html` to 0 bytes, and the live view stopped. The data now goes through a file; escaping runs in linear time (a 190 KB diff took 25 s before).
- **The live view lagged one iteration behind** ("T-002 · attempt 0/3" while T-003 was running), and a page opened before the run never went live.
- **After the iteration limit (exit 2) or Ctrl+C the page claimed a running loop forever** and `current-task.txt` stayed behind; both runners now clean up on every exit path (`finally` / `trap`).
- **Typing a new task into the form during a run was wiped** by the next reload.
- **The status bar counted the format example T-000 as verified** on a fresh install ("1 verified" above "nothing verified yet"); it now counts `done.md`.
- **The empty-diff check was dead code:** every WIP commit contains the status change in `todo.md`, so a task without any real change could be verified. "Empty" now means no change outside `loop/tasks/`.
- **A worker that appended text to its header line** made status changes silently fail: the loop ended with nothing verified, nothing escalated and exit 0. The header is now repaired from its pre-attempt state.
- **Bash runner:** a relative `--project-dir`, `&` in the path (Bash 5.2 `patsub_replacement`) or `'`/`[]` in the path (not converted by MSYS for native programs) made every task escalate; a UTF-8 BOM in `todo.md` hid the first task while the worker still did it; `##` followed by two spaces or a tab broke feedback insertion; `sed -i`/`awk` rewrote CRLF files to LF. This is also why the demo could not be run with the Bash runner before.
- **Bash runner: Ctrl+C did not stop a running agent call.** GNU `timeout` moves itself and the agent into a separate process group, so the terminal's Ctrl+C never reached the agent, and Bash deferred its trap until the agent call returned on its own — up to `agentTimeoutMinutes`, while the agent kept changing the repo (reproduced with terminal semantics: the runner stopped 87 s after Ctrl+C instead of 1 s). The agent now runs in the background and the runner `wait`s for it, which a signal interrupts at once; the trap stops `timeout`, which ends the agent and its process group. Closing the terminal does the same, and `timeout -k 10s` follows up with `KILL` if an agent ignores the stop signal (on the time limit, too).
- **PowerShell runner: output before the main loop was not UTF-8** when redirected (log file, CI, a calling agent): pre-check errors, the resume notice, the start banner and the placeholder warning came out in the console's OEM code page (850), everything after them in UTF-8 — two encodings in one log, garbled exactly in the messages that explain why a run refused to start. The console is now switched before the first output and restored on every exit path, early exits included.
- **PowerShell runner:** manual mode showed no instructions (swallowed by `| Out-Null`); presets starting with a quoted program path failed; paths with `[ ]` broke `Test-Path`; a trailing backslash (tab completion) broke `git -C`; done/escalation timestamps depended on the system culture; header regexes spanned line breaks and accepted non-ASCII digits.
- **`report.ps1`:** the documented call `.\loop\report.ps1 -ProjectDir .` failed in an interactive session after `cd` (.NET resolved relative paths against the process start directory); umlauts in commit titles were decoded with the console code page.
- **Report parity:** trailing newlines, control characters, the diff cut (characters vs. bytes), a BOM in `current-task.txt`, `verifierEnabled` defaults and remote-URL case differed between both generators — the old parity test compared only `roh.todo`. A corrupt `attempts.json` could break the page or override other fields in the Bash generator.
- **Template:** `[critical: yes ]`, a lone CR or U+2028 in a title made tasks vanish from the page and attributed their content to the previous task; `|` segments in a title could shift SHA and date in the verified list.
- **Installers:** `[ ]` in the target path made `install.ps1` report "does not exist" or install into a neighbouring directory; an ANSI-encoded `CLAUDE.md`/`.gitignore` lost its umlauts (files are now only appended to, never rewritten); an unknown agent name or `/`, `&`, `$1` in it corrupted `loop.config.json`; a `settings.json` error surfaced only after a half-finished installation; `"Hooks"` in the wrong case or an empty `"Stop": []` were mishandled; the settings backup was committed by the loop; a relative `--target` in `install.sh` produced a start command that made every task escalate.
- Documentation: broken command lines (`\r`/`\v` written as control characters in README and CONTRIBUTING), the stale `stop-gate.ps1` reference in the installed `CLAUDE.md` section, preset examples without the mandatory `--allowedTools`, the manual-mode description, the claim that the demo runs with `pwsh` on Linux/macOS, and a missing "commit the installation" step.

### Upgrade notes

The installer refuses to run when `loop/` already exists. To update an existing installation, copy into `<project>/loop/`: `runners/generic/run-loop.ps1` and `run-loop.sh`, `template/loop/report.ps1`, `report.sh`, `report-template.html`, `PROMPT*.md` and `VERIFIER*.md` (and `runners/claude-code/stop-gate.sh` for Claude Code). Replace the `agent-loop` sections in `AGENTS.md`/`CLAUDE.md` with the current `template/*-abschnitt.md`, append `template/gitattributes-snippet.txt` to `.gitattributes`, and commit everything before the next run — the runner now requires a clean working tree.

### Notes for contributors

Traps found along the way, all worth knowing:

- `awk -v` expands escape sequences in the value it is given, and environment strings are capped at 128 KiB on Linux — pass large data to awk as a file.
- Bash 5.2 enables `patsub_replacement`: `&` and backslashes in the replacement of `${var//pattern/replacement}` are special. Take replacements from a quoted variable (`"$var"`) or disable the option.
- Windows PowerShell 5.1 resolves the start directory and every `Test-Path`/`Resolve-Path` argument as a wildcard pattern (`[v2]`), and `[IO.File]` resolves relative paths against the process directory, not `$PWD`.
- GNU `timeout` without `--foreground` runs the command in a new process group: started from a script, the command never sees the terminal's Ctrl+C, and Bash runs an `INT` trap only after the foreground command has finished. Start such commands in the background and `wait` for them — `wait` returns as soon as a trapped signal arrives.
- Windows PowerShell encodes redirected output with `[Console]::OutputEncoding` as it is at the moment of writing — switch it before the first output, not only before the part that needs it, and restore it in a `finally` that also covers early `exit`s.
- Editing tools may decode the six characters of the JSON escape for `<` (a backslash followed by `u003c`) into a raw `<` when writing files — the masking then silently does nothing. `demo/verify-parity.sh` fails loudly on any raw `<` in the data block.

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
