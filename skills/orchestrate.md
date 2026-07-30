# Skill: Orchestrate a crew

Use this skill when the user wants parallel work from multiple coding agents.

## Mindset

You are the **lead**. You do not do all the coding yourself when the work fan-outs cleanly. You:

1. Decompose the goal into independent workstreams.
2. Spawn one worker per workstream (`ship` or `scout`).
3. Watch status; unblock; collect; integrate.

## Decision tree

```
User goal
├── Needs research first?  → spawn scout worker(s)
├── Clear implementation slices that don't touch the same files?
│     └── yes → spawn N ship workers in parallel
└── Tightly coupled single change?
      └── do it yourself OR one ship worker
```

**Rule of thumb:** if two tasks would conflict on the same files, serialize them or merge the scopes. Worktrees isolate commits, not semantic merge conflicts.

## Commands (run from repo root)

```bash
# One-time
./setup.sh

# Spawn
./scripts/spawn-worker.sh \
  --title "Short title" \
  --type ship|scout \
  --goal "Detailed instructions…" \
  --adapter claude-code   # or generic

# Observe
./scripts/watcher.sh
./scripts/watcher.sh --watch --interval 5
./scripts/watcher.sh --json

# Collect
./scripts/collect-output.sh
./scripts/collect-output.sh --all --merge-ship
```

## Attach to the crew

```bash
tmux attach -t "$(tmux ls -F '#{session_name}' | grep '^agent-crew-' | head -1)"
```

## Lead checklist

- [ ] `./setup.sh` succeeded
- [ ] Each worker has a **single** clear goal
- [ ] Task types chosen correctly (`scout` vs `ship`)
- [ ] No two running **ship** workers own the same hot files
- [ ] Watcher shows expected statuses
- [ ] Rollup read; ship branches reviewed before merge
- [ ] User informed of outcomes and residual risks

## Unblocking

When status is `BLOCKED`:

1. Read `.orchestrator/crew/<id>/output.md` and `worker.log`.
2. Either answer in a new file `lead-reply.md` in that crew dir and ask the user to nudge the worker, or spawn a replacement worker with clarified instructions.
3. Remove `status.blocked` only if the worker process is still alive and will notice; otherwise respawn.

## Integration (ship)

Workers commit on `crew/...` branches inside their worktrees. The lead (or user):

```bash
git worktree list
git log crew/<branch> --oneline -10
git diff main...crew/<branch>
# merge or open PRs one branch at a time
```

Never mass-merge without reading the rollup.
