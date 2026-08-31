# Agent Loop

> Stop auditing every AI agent output. Define tasks and quality gates once — a deterministic loop orchestrates worker and verifier agents until the work is proven correct or escalated to you.

[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/platform-Windows%20%7C%20macOS%20%7C%20Linux-blue.svg)](#install-into-your-project)
[![PowerShell 5.1+](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE.svg)](#install-into-your-project)
[![PRs Welcome](https://img.shields.io/badge/PRs-welcome-brightgreen.svg)](CONTRIBUTING.md)

**🇩🇪 [Deutsche Version dieser Anleitung → README.de.md](README.de.md)**

Works natively with **Claude Code** and generically with **any agent CLI** (OpenAI Codex, Cursor, Kimi, custom) — same files, same protocol, swappable agent. IDE-only agents (e.g. Antigravity) are supported through a semi-automatic manual mode.

---

## Table of Contents

- [The Problem](#the-problem)
- [How It Works](#how-it-works)
- [The Switch — On/Off by Design](#the-switch--onoff-by-design)
- [Quickstart (Token-Free Demo)](#quickstart-token-free-demo)
- [Install Into Your Project](#install-into-your-project)
- [Agent Presets](#agent-presets)
- [Configuration Reference](#configuration-reference)
- [File Layout](#file-layout)
- [The Overview Page](#the-overview-page)
- [Claude Code Native Integration](#claude-code-native-integration)
- [Writing Good Tasks and Gates](#writing-good-tasks-and-gates)
- [Language Note](#language-note)
- [Limitations (Honest Ones)](#limitations-honest-ones)
- [FAQ](#faq)
- [Project Documentation](#project-documentation)
- [Contributing & License](#contributing--license)

---

## The Problem

If you run several coding agents in parallel, **you** become the bottleneck: every output needs your review, every session needs your orchestration. Agent Loop inverts this:

| Today | With Agent Loop |
|---|---|
| You orchestrate every agent session | A deterministic runner orchestrates worker + verifier agents |
| You review every diff by hand | Hard gates (tests/lint/build) + an adversarial AI verifier review first |
| Failures land on your desk immediately | Failures produce precise feedback and automatic retries (max. 3) |
| Your attention scales linearly with agents | You only review **escalations, commits, and the loop definition itself** |

The core principle: **loop logic lives in scripts (deterministic), intelligence lives in prompts, state lives in Git and Markdown files.** No daemon, no database, no dashboard — you can read the entire system in ten minutes.

## How It Works

```mermaid
flowchart TD
    A[Runner picks topmost open task<br/>from loop/tasks/todo.md] --> B[Worker agent - fresh context:<br/>implement, run gates, commit, mark done]
    B --> C{Runner re-runs gates itself<br/>tests / lint / build}
    C -- red --> F[Write feedback into the task<br/>attempt counter +1]
    C -- green --> D[Runner generates diff since<br/>last verified commit]
    D --> E{Independent verifier agent<br/>tries to REFUTE correctness<br/>VERDICT: PASS / FAIL}
    E -- PASS --> G[Task verified ✓<br/>log to done.md, advance SHA]
    E -- FAIL / missing verdict --> F
    F --> H{3 failed attempts?}
    H -- no --> A
    H -- yes --> I[Escalate to human:<br/>loop/state/escalations.md]
    G --> A
    I --> A
```

Key safety properties:

- **The runner trusts no one.** It re-runs the gates itself after every agent run, keeps the attempt counter in `loop/state/` (agents must not touch it), and treats an empty diff or an unset task status as a failed attempt.
- **Fail-closed everywhere.** Missing or malformed verifier verdict = FAIL. Crashing gates = red. Hanging agent CLI = timeout = failed attempt.
- **Fresh context per attempt.** Every worker/verifier call is a new headless agent session; all state lives in the repo, not in a chat window.
- **Hard safety nets.** `maxAttemptsPerTask` (default 3), `maxIterationsPerRun` (default 20) and `agentTimeoutMinutes` (default 30) prevent runaway token burn.

## The Switch — On/Off by Design

**The loop is OFF by default and never interferes with your normal work.**

| Action | Windows (double-click) | macOS / Linux |
|---|---|---|
| Turn ON | `loop\loop-on.cmd` | `loop/loop-on.sh` |
| Turn OFF | `loop\loop-off.cmd` | `loop/loop-off.sh` |

There is exactly **one source of truth**: the flag file `loop/state/loop.enabled`. Exists → ON. Missing → OFF. Every component checks this file first:

- The **runner** refuses to start when OFF (exit code 3).
- The **Claude Code stop hook** is a no-op when OFF — it will never block a regular interactive session.
- The **`AGENTS.md` protocol section** tells IDE agents to ignore `loop/` entirely when OFF.

`loop/state/` is gitignored — the switch is a local, per-machine property and never travels with the repo.

## Quickstart (Token-Free Demo)

The demo plays the entire loop with a scripted **mock agent** — no API keys, no cost:

```powershell
# 1. Build a fresh demo project (also exercises the installer)
.\demo\setup-demo.ps1 -Force

# 2. Turn the loop on (one click / one command)
.\demo-run\loop\loop-on.cmd

# 3. Run the loop
powershell -NoProfile -ExecutionPolicy Bypass -File .\demo-run\loop\run-loop.ps1 -ProjectDir .\demo-run
```

Expected outcome (6 iterations):

```
T-001  ✓ solved correctly        → gates green → verifier PASS → verified
T-002  ✗ violates a convention   → gate FAIL → feedback → retry → verified
T-003  ✓ gates green, but wrong  → verifier FAIL ×3 → escalated to you
```

Then inspect `demo-run/loop/tasks/done.md` (verified work), `demo-run/loop/state/escalations.md` (your inbox) and `git -C demo-run log --oneline` (the agent's commits). Details: [demo/README.md](demo/README.md).

## Install Into Your Project

**Requirements:** Git repository with at least one commit. Windows PowerShell 5.1+ (or PowerShell 7) — or Bash on macOS/Linux/Git-Bash.

```powershell
# Windows
.\install.ps1 -Target C:\path\to\your\project -Agent claude-code
```

```bash
# macOS / Linux / Git-Bash
./install.sh --target /path/to/your/project --agent claude-code
```

The installer is deliberately conservative: it **never overwrites** existing files (aborts if `loop/` exists, skips an existing `loop-verifier.md`), appends marker-delimited sections to `AGENTS.md`/`CLAUDE.md`, and leaves the loop **OFF**. Note on `.claude/settings.json`: only `install.ps1` merges into an existing file (with a `.bak` backup; the file gets reformatted by the JSON roundtrip) — `install.sh` creates it only if missing and never merges.

After installing, do the two things that make the loop worth anything:

1. **Fill your gates** — `loop/gates.ps1` and `loop/gates.sh` (tests, type-check, lint, build; see `loop/GATES.md`). *The loop is exactly as good as these checks.*
2. **Write tasks** — `loop/tasks/todo.md` with a precise goal, verifiable acceptance criteria and a tight scope per task.

Then: turn on, run, and review only what escalates.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File <project>\loop\run-loop.ps1 -ProjectDir <project>
# or:  bash <project>/loop/run-loop.sh --project-dir <project>
```

## Agent Presets

The agent is pure configuration in `loop/loop.config.json` — switching tools means changing one string:

| Preset | Command template | Notes |
|---|---|---|
| `claude-code` | `claude -p --permission-mode acceptEdits --allowedTools Bash,Read,Edit,Write,Glob,Grep --max-turns 80 < "{PROMPT_FILE}"` | Full native integration (stop hook, verifier subagent). **`--allowedTools` is mandatory** — see below |
| `codex` | `codex exec --full-auto - < "{PROMPT_FILE}"` | **Verify flags against your installed version** (`codex exec --help`) |
| `cursor` | `cursor-agent -p --force < "{PROMPT_FILE}"` | **Verify flags against your installed version** (`cursor-agent --help`) |
| `kimi` | `kimi < "{PROMPT_FILE}"` | **Verify flags against your installed version** (`kimi --help`) |
| `mock` | scripted demo agent | Token-free end-to-end testing — **shipped with the demo only**, not with real installations |
| `custom` | anything | Any current or future CLI |

Placeholders available in command templates: `{PROMPT_FILE}`, `{PROJECT_DIR}`, `{LOOP_DIR}`. Prompts are always passed as a **file** (stdin redirect) — a `{PROMPT_TEXT}` placeholder is deliberately not supported: `cmd.exe` silently truncates multi-line arguments and `bash -c` would execute backticks inside the prompt. The runner refuses to start (exit 5) if a preset still uses it.

**Why `--allowedTools` is mandatory for Claude Code.** A permission mode alone is not enough. Per the [Claude Code docs](https://code.claude.com/docs/en/headless#auto-approve-tools), `acceptEdits` writes files without prompting and auto-approves common filesystem commands, but *"apart from the read-only command set, other shell commands and network requests still need an `--allowedTools` entry or a `permissions.allow` rule."* Your gates (`pytest`, `npm test`, a build) are exactly such commands. Without the flag the worker cannot run step 6 of `PROMPT.md`, never reaches the commit in step 7, and **every task escalates after three attempts** — the loop produces nothing but escalations.

`--allowedTools` is preferred over a `permissions.allow` rule in `.claude/settings.json` for a second reason: allow-rules from a project settings file are **ignored until the workspace is trusted** (`Ignoring N permissions.allow entries […] this workspace has not been trusted`), and a `-p` session never shows a trust dialog. The CLI flag has no such dependency and works in a freshly cloned repo.

**Mixed fleets are supported:** worker and verifier run as separate fresh calls and can use different presets (`verifierAgent`) — e.g. Codex implements, Claude verifies.

**IDE-only agents (Antigravity & friends):** two mechanisms cover tools without a reliable headless CLI:

1. The installer writes an **`AGENTS.md`** section (read by Antigravity, Codex, Cursor, Kimi and others) that explains the loop protocol including the on/off rule.
2. **Manual mode** — `run-loop.ps1 -Manual` (or `--manual`) shows you the exact prompt to paste into your IDE, waits, and then still runs gates, verifier, feedback and escalation automatically. Semi-automatic, same quality guarantees.

## Configuration Reference

`loop/loop.config.json`:

| Field | Default | Meaning |
|---|---|---|
| `agent` | `claude-code` | Active preset from `agents` |
| `maxAttemptsPerTask` | `3` | Failed attempts before a task escalates |
| `maxIterationsPerRun` | `20` | Hard cap per runner invocation (runaway protection) |
| `agentTimeoutMinutes` | `30` | Per-call timeout; a hung CLI is killed and counted as a failed attempt |
| `verifierEnabled` | `true` | Adversarial AI review after green gates |
| `verifierAgent` | `""` | Different preset for the verifier (empty = same as worker) |
| `agents.<name>.cmd` | — | Command template with placeholders (keep single-line — the Bash runner parses line-based) |

Runner exit codes: `0` done · `2` iteration limit · `3` loop is OFF · `4` no Git repo · `5` config/protocol error.

## File Layout

After installation, everything lives under `<project>/loop/`:

```
loop/
├── PROMPT.md            # Standing worker instructions (the "job description")
├── VERIFIER.md          # Adversarial review instructions
├── PROMPT.en.md         # English variants — swap in if you prefer
├── VERIFIER.en.md       #   (copy over PROMPT.md / VERIFIER.md)
├── GATES.md             # Human-readable definition of done
├── gates.ps1 / gates.sh # Hard checks: exit 0 = green (fill per project!)
├── loop.config.json     # Presets and limits
├── run-loop.ps1 / .sh   # The runner (self-contained copy)
├── stop-gate.sh         # Claude Code stop hook (with -Agent claude-code)
├── report.ps1 / .sh     # builds the overview page
├── report-template.html # its template (all rendering lives here)
├── report.html          # generated, gitignored — open by double-click
├── loop-on/off.cmd/.sh  # The switch
├── tasks/
│   ├── todo.md          # Backlog: task blocks with goal/acceptance/scope
│   ├── done.md          # Log of verified tasks (ID | title | SHA | date)
│   └── lessons.md       # Rules learned from failures (self-improvement)
└── state/               # gitignored runtime state: the on/off flag,
                         # attempt counters, verdicts, diffs, escalations, logs
```

Task block format (parsed strictly by the runner):

```markdown
## T-001: Short title [status: open] [critical: no]
**Ziel:** What should be achieved (one testable statement).
**Akzeptanz:**
- [ ] verifiable criterion
**Scope:** Which files/directories may be touched.
```

Status values: `open | in-progress | done | escalated`. The runner injects `**Feedback Versuch N (Quelle: gates|verifier|runner):**` blocks on failures — the next attempt reads them automatically.

## The Overview Page

Every run writes `loop/report.html` — a single self-contained file that brings together the backlog, the task being worked on right now, verified work and escalations. Open it by double-clicking; while a run is active it refreshes itself every three seconds (switchable off in the page).

No server, no port, no dependencies: the data lives *inside* the file, so `file://` is enough. Without a running loop you can build it yourself with `loop
eport.ps1 -ProjectDir .` or `bash loop/report.sh --project-dir .`.

The page is read-only. It writes nothing — the "formulate a new task" form produces a ready-made Markdown block for your clipboard that you paste into `loop/tasks/todo.md` yourself. That keeps the runner the sole owner of the state.

Escalations sit at the top, and the block disappears entirely when nothing is escalated: a page without it means there is nothing for you to do.

## Claude Code Native Integration

With `-Agent claude-code` the installer adds two things the generic runner cannot provide:

- **Stop hook** (`loop/stop-gate.sh`, registered in `.claude/settings.json`; cross-platform — Claude Code runs hook commands via Git Bash on Windows): red gates block the session end (hook exit code 2) for **up to 3 consecutive rework rounds**, then release with a warning — no infinite blocking. The hook checks the on/off flag before anything else (including stdin) and is a strict no-op when the loop is OFF.
- **Verifier subagent** (`.claude/agents/loop-verifier.md`): adversarial reviewer available in interactive sessions too ("use loop-verifier on the last diff").

## Writing Good Tasks and Gates

The two levers that decide everything:

**Gates** (`loop/gates.ps1|sh`): stateless, project-wide, must be green on a fresh install. Tests, type checks, linters, builds, project rules ("no secrets in configs"). When a defect class slips through the loop, don't just fix the instance — **add a gate or a lesson** so the whole class can never pass again. That's how the loop improves over time.

**Tasks**: one clear goal, acceptance criteria a machine or a strict reviewer can check, tight scope. Ambiguity is the number-one cause of bad agent output. Order matters: the runner always picks the topmost open task.

**Recommended:** run the loop on a dedicated branch — escalated tasks leave their WIP commits in history (by design, for debuggability).

## Language Note

This project is **German-first**: the default prompts, runner messages and inline docs are written in German (with proper umlauts — a deliberate choice, see the maintainer's conventions). This does not limit functionality: all major LLMs follow German instructions reliably.

For international use, **English prompt variants ship with every installation**: `loop/PROMPT.en.md` and `loop/VERIFIER.en.md` — copy them over `loop/PROMPT.md` / `loop/VERIFIER.md` and you have an English-instructed loop. English runner messages are on the roadmap; PRs welcome ([CONTRIBUTING.md](CONTRIBUTING.md)).

## Limitations (Honest Ones)

- **The gates are the bottleneck.** Empty gates = no protection = you're automating the production of plausible-looking garbage. Invest here first.
- **Git is mandatory** (diffs for the verifier, commits as checkpoints).
- **One loop per repo/worktree.** Parallelism = multiple worktrees, not multiple runners in one directory.
- **Token cost:** fresh context per attempt plus a verifier call ≈ roughly 2× tokens per task — in exchange for near-zero attention cost.
- **Not a release gate.** The verifier catches a lot; it does not replace a final human review for architecture, product and security-critical decisions.
- The `kimi` preset ships as a sensible guess — verify the flags against your installed Kimi CLI version.

## FAQ

**Does the stop hook block my normal Claude Code work?**
No. It checks `loop/state/loop.enabled` before anything else and exits 0 immediately when the loop is OFF (the default). When ON, red gates block for at most 3 consecutive rework rounds (counter in `loop/state/stop-block-count`, reset on green gates) — never indefinitely.

**Does the demo run on Linux/macOS?**
The toolkit does; the mock demo needs PowerShell (`pwsh`) because the mock agent is a PowerShell script. On Windows and Git Bash it works out of the box.

**What if the agent claims "done" but isn't?**
The runner checks the task status, re-runs the gates itself, and has the diff independently verified. Empty diff, red gates or a missing verdict = failed attempt. Only the runner writes the attempt counter.

**How do I switch agent tools?**
Change `"agent"` in `loop/loop.config.json`. Nothing else.

**How do I stop a running loop?**
`Ctrl+C` in the runner window, then `loop-off`. All state lives in Git and `loop/` files — nothing is lost, the next run continues where it stopped.

**Windows quirks?**
All `.ps1` files ship UTF-8 *with* BOM (required by Windows PowerShell 5.1 for non-ASCII text); Markdown/JSON ship UTF-8 without BOM. Line endings are enforced via [.gitattributes](.gitattributes). See [tasks/lessons.md](tasks/lessons.md) for the war stories.

## Project Documentation

This toolkit was built spec-first; both documents live in the repo:

- **Design spec:** [docs/superpowers/specs/2026-07-02-agent-loop-toolkit-design.md](docs/superpowers/specs/2026-07-02-agent-loop-toolkit-design.md)
- **Implementation plan (with all contracts):** [docs/superpowers/plans/2026-07-02-agent-loop-toolkit.md](docs/superpowers/plans/2026-07-02-agent-loop-toolkit.md)
- **Changelog:** [CHANGELOG.md](CHANGELOG.md)

The end-to-end acceptance criteria (off-path, happy path, gate feedback loop, verifier escalation, fail-closed verdict handling) were all executed against the mock demo before the first release.

## Contributing & License

Contributions are welcome — especially English runner messages, additional agent presets and gate recipes for common stacks. Please read [CONTRIBUTING.md](CONTRIBUTING.md) (includes the demo-as-test-suite workflow and Windows encoding rules).

Licensed under the [MIT License](LICENSE).
