# Worker manifest schema (v1)

Path: `.orchestrator/crew/<worker-id>/manifest.json`

```json
{
  "id": "w-20260730-120000-ab12",
  "title": "Add dark mode toggle",
  "goal": "…",
  "task_type": "ship",
  "status": "RUNNING",
  "adapter": "claude-code",
  "branch": "crew/w-20260730-120000-ab12-add-dark-mode-toggle",
  "base_branch": "main",
  "worktree": "/path/to/.orchestrator/worktrees/w-…",
  "tmux_session": "agent-crew-myrepo",
  "pane_id": "%3",
  "pid": "",
  "task_file": "task.md",
  "output_file": "output.md",
  "log_file": "worker.log",
  "created_at": "2026-07-30T12:00:00Z",
  "updated_at": "2026-07-30T12:00:05Z",
  "started_at": "2026-07-30T12:00:05Z",
  "finished_at": "",
  "error_message": "",
  "schema_version": "1"
}
```

## Status enum

`PENDING` → `SPAWNING` → `RUNNING` → `DONE` | `BLOCKED` | `FAILED`

- **BLOCKED** is recoverable: lead unblocks, worker continues or is respawned.
- **DONE** / **FAILED** are terminal for that worker id.
