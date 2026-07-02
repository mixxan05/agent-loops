---
name: Bug report
about: Something in the loop, runner, installer or hook misbehaves
title: ""
labels: bug
assignees: ""
---

**What happened?**
A clear description of the bug. English or German — both fine.

**Reproduction**
1. Environment: Windows PowerShell 5.1 / PowerShell 7 / Bash (which OS?)
2. Command(s) run:
3. Relevant `loop/loop.config.json` (agent preset, limits):

**Expected behavior**

**Actual output**
Runner console output and, if relevant, the contents of
`loop/state/worker-output.log` / `verifier-output.log` / `verdict.md`.

**Loop switch state**
Does `loop/state/loop.enabled` exist? (ON/OFF)

**Does the token-free demo still pass?**
`.\demo\setup-demo.ps1 -Force` → loop-on → run-loop (see CONTRIBUTING.md)
