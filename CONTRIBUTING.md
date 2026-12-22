# Contributing to Agent Loop

Thanks for considering a contribution! This project is deliberately small and dependency-free — please keep it that way.

## Ground Rules

- **No new runtime dependencies.** The toolkit runs on stock Windows PowerShell 5.1, Bash and Git. No Node, no Python, no jq in the core.
- **Both runners stay functionally identical.** If you change loop behavior in `runners/generic/run-loop.ps1`, mirror it in `run-loop.sh` (and vice versa).
- **Fail-closed is non-negotiable.** Missing verdicts, crashing gates, hung CLIs and unset task statuses must always count as failures, never as passes.
- **The switch is sacred.** Every component must check `loop/state/loop.enabled` before doing anything. OFF (file missing) must always mean: zero interference.
- **Conservative installer.** Never overwrite user files; append with markers, back up before merging, abort instead of guessing.
- **German texts use real umlauts.** Prompts, runner messages, comments and docs in German use ä, ö, ü, ß — never ae/oe/ue/ss. Identifiers (variables, functions, CSS classes, JSON keys) may stay ASCII; `.cmd` files stay ASCII-only (see the encoding rules) and avoid words that need umlauts.

## Dev Setup

```bash
git clone https://github.com/mixxan05/agent-loops.git
cd agent-loops
```

That's it — there is nothing to install.

## Testing: the Demo IS the Test Suite

Every change must pass the token-free end-to-end demo:

```powershell
.\demo\setup-demo.ps1 -Force          # also exercises the installer
.\demo-run\loop\loop-on.cmd
powershell -NoProfile -ExecutionPolicy Bypass -File .\demo-run\loop\run-loop.ps1 -ProjectDir .\demo-run
```

Required outcome (exit code 0, 6 iterations):

| Task | Expected |
|---|---|
| T-001 | verified on attempt 1 (happy path) |
| T-002 | gate FAIL on attempt 1 → feedback written → verified on attempt 2 |
| T-003 | verifier FAIL ×3 → `[status: escalated]` + entry in `loop/state/escalations.md` |

Also verify the off-path: without the flag file, `run-loop.ps1` must exit `3` and `loop/stop-gate.sh` must exit `0` (pipe something into it, e.g. `echo '{}' | bash demo-run/loop/stop-gate.sh`). For fail-closed changes, rebuild the demo and switch it on again first (a finished demo has no open task left): `.\demo\setup-demo.ps1 -Force`, `.\demo-run\loop\loop-on.cmd`, then run with `$env:MOCK_NO_VERDICT = "1"` — all three tasks must escalate (9 iterations; T-002 fails its first attempt at the gates, every other attempt at the verifier stage). Remove the variable afterwards (`Remove-Item Env:MOCK_NO_VERDICT`). For changes to attempt counting or escalation, do the same with `$env:MOCK_BLOCKER = "1"`: T-001 must escalate after attempt 1/3. Note: the demo is Windows-only — the setup and the PowerShell runner call `cmd.exe`, and the `mock` preset starts Windows PowerShell. From Git Bash, the same demo also runs with the Bash runner: `bash demo-run/loop/run-loop.sh --project-dir demo-run`.

After a demo run, also verify the overview page:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\demo\verify-report.ps1 -ProjectDir .\demo-run -NachVollemLauf
```

Exit 0 = all checks passed — on the data level and, with headless Edge or Chrome, on the page as rendered. Without `-NachVollemLauf` the end-state checks are skipped while still reporting exit 0, so pass the switch whenever a full run has just finished. If you touched `report.ps1`, `report.sh` or `report-template.html`, prove that both generators emit identical data for hostile input — the critical parity point, because escaping differs between PowerShell and Bash:

```bash
bash demo/verify-parity.sh ./demo-run    # from Git Bash; needs python on the PATH, works on a copy
```

## Windows Encoding Rules (learned the hard way)

These are enforced conventions, not suggestions — see [tasks/lessons.md](tasks/lessons.md):

1. `.ps1` files: **UTF-8 with BOM** (PowerShell 5.1 parses BOM-less files as ANSI; non-ASCII text breaks strings).
2. Markdown / JSON / `.cmd`: **UTF-8 without BOM**. Keep `.cmd` content ASCII-only (cmd.exe mis-parses UTF-8 batch files).
3. In scripts, never use `Get-Content`/`Out-File` without explicit encoding — use `[System.IO.File]` APIs.
4. Never let native stderr hit a pipeline under `$ErrorActionPreference = "Stop"` — PS 5.1 turns harmless warnings (git's CRLF notices) into terminating errors. The runner and `report.ps1` start git via `System.Diagnostics.ProcessStartInfo` with stdout and stderr read separately (UTF-8, no `cmd /c` parsing of `%`, `^`, `&`, `|`).
5. Resolve paths yourself: `Test-Path`/`Resolve-Path` treat `[` `]` as wildcards and `[System.IO.File]` resolves relative paths against the process directory, not `$PWD` — use `[System.IO.File]`/`[System.IO.Directory]` with absolute paths.
6. Call gates/hooks as **subprocesses** (`powershell -File`), never in-process via `&` — their `exit` would kill the caller.
7. Line endings are governed by [.gitattributes](.gitattributes) (`.sh` = LF, `.ps1`/`.cmd` = CRLF).

Quick syntax check for PowerShell changes:

```powershell
$t = $e = $null
[System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path "path\to\file.ps1").Path, [ref]$t, [ref]$e)
$e.Count   # must be 0
```

## Good First Contributions

- **English runner messages** (currently German) — ideally via a small message table so both languages live side by side.
- **Additional agent presets** with verified flags (Gemini CLI, Aider, OpenCode, …).
- **Gate recipes** for common stacks (Node, Python, .NET, Go, Rust) as documented snippets in `template/loop/GATES.md`.
- **CI workflow** (GitHub Actions) that runs the demo E2E on push.

## Pull Requests

1. Fork, create a feature branch.
2. Make the change; keep diffs minimal and focused.
3. Run the demo E2E (see above) and paste the summary output into the PR description.
4. PRs and issues can be written in English or German — both are welcome.
