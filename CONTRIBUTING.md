# Contributing to Agent Loop

Thanks for considering a contribution! This project is deliberately small and dependency-free — please keep it that way.

## Ground Rules

- **No new runtime dependencies.** The toolkit runs on stock Windows PowerShell 5.1, Bash and Git. No Node, no Python, no jq in the core.
- **Both runners stay functionally identical.** If you change loop behavior in `runners/generic/run-loop.ps1`, mirror it in `run-loop.sh` (and vice versa).
- **Fail-closed is non-negotiable.** Missing verdicts, crashing gates, hung CLIs and unset task statuses must always count as failures, never as passes.
- **The switch is sacred.** Every component must check `loop/state/loop.enabled` before doing anything. OFF (file missing) must always mean: zero interference.
- **Conservative installer.** Never overwrite user files; append with markers, back up before merging, abort instead of guessing.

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

Also verify the off-path: without the flag file, `run-loop.ps1` must exit `3` and `loop/stop-gate.sh` must exit `0` (pipe something into it, e.g. `echo '{}' | bash demo-run/loop/stop-gate.sh`). For fail-closed changes, run with `$env:MOCK_NO_VERDICT = "1"` — every task must then fail at the verifier stage. Note: the mock agent is a PowerShell script, so the demo needs Windows or `pwsh`.

After a demo run, also verify the overview page: `.\demoerify-report.ps1 -ProjectDir .\demo-run -NachVollemLauf` (exit 0 = all checks passed). Without `-NachVollemLauf` two of the five spec criteria are skipped while still reporting exit 0, so pass the switch whenever a full run has just finished. To prove that both generators emit structurally identical JSON — the critical parity point, because escaping differs between PowerShell and Bash — run `bash demo/verify-parity.sh ./demo-run`.

## Windows Encoding Rules (learned the hard way)

These are enforced conventions, not suggestions — see [tasks/lessons.md](tasks/lessons.md):

1. `.ps1` files: **UTF-8 with BOM** (PowerShell 5.1 parses BOM-less files as ANSI; non-ASCII text breaks strings).
2. Markdown / JSON / `.cmd`: **UTF-8 without BOM**. Keep `.cmd` content ASCII-only (cmd.exe mis-parses UTF-8 batch files).
3. In scripts, never use `Get-Content`/`Out-File` without explicit encoding — use `[System.IO.File]` APIs.
4. Wrap git calls in `cmd /c "git … 2>&1"` inside PowerShell scripts running under `$ErrorActionPreference = "Stop"` (stderr warnings otherwise become terminating errors).
5. Call gates/hooks as **subprocesses** (`powershell -File`), never in-process via `&` — their `exit` would kill the caller.
6. Line endings are governed by [.gitattributes](.gitattributes) (`.sh` = LF, `.ps1`/`.cmd` = CRLF).

Quick syntax check for PowerShell changes:

```powershell
$t = $e = $null
[System.Management.Automation.Language.Parser]::ParseFile("path\to\file.ps1", [ref]$t, [ref]$e)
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
