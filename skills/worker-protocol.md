# Skill: Worker filesystem protocol

Lead ↔ worker communication is **files only**. No sockets, no shared chat.

## Directory layout per worker

```
.orchestrator/crew/<worker-id>/
  manifest.json      # lead + scripts; source of truth for status
  task.md            # instructions given at spawn
  output.md          # worker deliverable
  worker.log         # adapter stdout/stderr tail
  status.done        # marker (optional if output header set)
  status.blocked
  status.failed
  lead-reply.md      # optional lead → worker note
  WORKER.md          # also copied into worktree root
```

## Status machine

```
PENDING → SPAWNING → RUNNING → DONE
                           ↘ BLOCKED (recoverable)
                           ↘ FAILED
```

Scripts set PENDING/SPAWNING/RUNNING. Workers (or adapters on exit) set terminal markers. `watcher.sh` copies markers into `manifest.json`.

## output.md header

```markdown
Status: DONE
Worker: w-...
Type: ship

## Summary
...
```

## Environment variables inside the pane

| Variable | Meaning |
|----------|---------|
| `AGENT_DISTRO_CREW_DIR` | Absolute path to crew dir |
| `AGENT_DISTRO_TASK_FILE` | Absolute path to task.md |
| `AGENT_DISTRO_OUTPUT_FILE` | Absolute path to output.md |

## Adapter exit behavior

If the agent process exits 0 and no marker exists, adapters write `status.done`.
If exit ≠ 0, adapters write `status.failed`. Prefer explicit markers from the agent for BLOCKED.
