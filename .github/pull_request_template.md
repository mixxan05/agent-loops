## What does this PR change?

<!-- Short description. English or German — both welcome. -->

## Checklist

- [ ] Token-free demo E2E passes (`demo/setup-demo.ps1 -Force` → loop-on → run-loop; summary output pasted below)
- [ ] Off-path still works: without `loop/state/loop.enabled` the runner exits 3, `stop-gate.ps1` exits 0
- [ ] `run-loop.ps1` and `run-loop.sh` remain functionally identical (if loop behavior changed)
- [ ] Encoding rules respected (`.ps1` UTF-8 **with** BOM, Markdown/JSON without; see CONTRIBUTING.md)
- [ ] No new runtime dependencies

## Demo E2E summary output

```
(paste the "Agent Loop beendet nach N Iteration(en) …" block here)
```
