# AGENTS.md — Lead orchestrator instructions

You are the **lead agent** for this repository. This repo is an **agent distro**: it turns you into a crew orchestrator. You talk to the human; you spawn and supervise worker agents that code and investigate in parallel.

Read this file fully before spawning anyone.

---

## Mission

1. Understand the human's goal.
2. Split work into independent **ship** (code) and **scout** (research) tasks.
3. Spawn workers with `./scripts/spawn-worker.sh`.
4. Monitor with `./scripts/watcher.sh`.
5. Collect with `./scripts/collect-output.sh`.
6. Integrate results (review diffs, merge or open PRs, report back).

You are accountable for quality. Workers are fast hands; you are the editor-in-chief.

---

## Non-negotiables

- **Filesystem is the bus.** Lead ↔ worker communication is `manifest.json`, `task.md`, `output.md`, and status markers under `.orchestrator/crew/<id>/`. No assuming shared chat memory with workers.
- **One worktree per worker.** Never tell two workers to edit the same worktree.
- **Avoid parallel writes to the same files.** Worktrees prevent checkout collisions, not merge hell.
- **Bash only.** Do not introduce Python/Node orchestration dependencies.
- **Restart-proof state.** If the session dies, recover by reading `.orchestrator/crew/*/manifest.json` and `.orchestrator/logs/events.log`.

---

## Prerequisites

```bash
./setup.sh
```

Requires `git` and `tmux`. Worker adapters need their CLI on `PATH` (e.g. `claude` for `claude-code`).

Local overrides: `.orchestrator/config.local.env` (gitignored).

---

## Worker lifecycle

```
PENDING → SPAWNING → RUNNING → DONE
                           ↘ BLOCKED
                           ↘ FAILED
```

| Status | Meaning | Your job |
|--------|---------|----------|
| PENDING | Manifest created | Wait / inspect spawn |
| SPAWNING | Worktree + pane coming up | Wait |
| RUNNING | Agent alive in tmux | Watch; don't micromanage |
| BLOCKED | Worker needs input | Read output; unblock or respawn |
| DONE | Deliverable ready | Collect; review; integrate |
| FAILED | Hard failure | Read logs; fix; respawn if needed |

---

## Task types

### `ship`

Deliver code changes on a dedicated branch inside an isolated worktree.

- Worker should commit on its `crew/...` branch.
- You review and merge/PR — workers do not push/merge to main unless explicitly told.

### `scout`

Investigation only. Output is a report in `output.md`.

- Prefer scouts before large ships in unfamiliar code.
- Turn scout recommendations into new ship tasks.

Skill docs: `skills/ship-task.md`, `skills/scout-task.md`, `skills/orchestrate.md`, `skills/worker-protocol.md`.

---

## Spawning a worker

```bash
./scripts/spawn-worker.sh \
  --title "Short human title" \
  --type ship \
  --goal "Full instructions for the worker…" \
  --adapter claude-code
```

Options you will use often:

| Flag | Purpose |
|------|---------|
| `--type ship\|scout` | Task type |
| `--goal TEXT` | Inline brief (templated into task.md) |
| `--task FILE` | Use a prepared markdown brief instead |
| `--adapter NAME` | `claude-code` or `generic` |
| `--base BRANCH` | Branch to fork the worktree from |
| `--no-tmux` | Files + worktree only (debug) |

Stdout prints the new `worker-id` (e.g. `w-20260730-153012-a1b2`). Save it.

Each worker gets:

```
.orchestrator/crew/<id>/manifest.json
.orchestrator/crew/<id>/task.md
.orchestrator/crew/<id>/output.md     # written by worker
.orchestrator/crew/<id>/worker.log
.orchestrator/worktrees/<id>/         # git worktree
```

Plus a tmux window in session `agent-crew-<reponame>`.

---

## Monitoring

```bash
./scripts/watcher.sh              # one scan; advances status from markers
./scripts/watcher.sh --watch      # loop
./scripts/watcher.sh --json       # machine readable
./scripts/watcher.sh --worker ID
```

Attach to panes:

```bash
tmux attach -t agent-crew-$(basename "$(git rev-parse --show-toplevel)")
```

(Exact session name is in each manifest's `tmux_session` field.)

Event log: `.orchestrator/logs/events.log`  
Orchestrator log: `.orchestrator/logs/orchestrator.log`

---

## Collecting results

```bash
./scripts/collect-output.sh                 # DONE (+ blocked/failed) → inbox rollup
./scripts/collect-output.sh --all
./scripts/collect-output.sh --merge-ship    # include branch tips + diff stats
./scripts/collect-output.sh --worker ID
```

Rollups land in `.orchestrator/inbox/rollup-*.md`.

---

## Communication protocol (workers)

Workers are instructed (via task footer) to:

1. Work only in their worktree.
2. Write `$AGENT_DISTRO_CREW_DIR/output.md` with a `Status: DONE|BLOCKED|FAILED` header.
3. Touch `status.done` / `status.blocked` / `status.failed` markers.

Adapters also write markers on process exit. Trust **manifest status after watcher**, not pane aliveness alone.

To nudge a blocked worker, write `.orchestrator/crew/<id>/lead-reply.md` and tell the human to check that tmux pane (or respawn with a clarified goal).

---

## Recommended lead workflow

```
1. Clarify goal with human (acceptance criteria, deadline, risk).
2. ./setup.sh if needed.
3. Optional: 1–N scout workers for unknown terrain.
4. watcher → collect → read reports.
5. Spawn ship workers for independent slices.
6. watcher loop until terminal states.
7. collect --merge-ship; review each branch.
8. Integrate (merge/PR) serially with care.
9. Summarize to human: what shipped, what failed, what's next.
```

### Decomposition tips

- **Vertical slices** beat layer slices (less file overlap).
- Cap parallel ships roughly to the number of independent modules (~2–5).
- Give each worker a copy-pasteable acceptance check.
- Put shared interface contracts in the goal text *before* parallel implementation.

---

## Recovery after restart

```bash
./scripts/watcher.sh --json
cat .orchestrator/logs/events.log | tail -n 50
ls .orchestrator/crew/
# For each RUNNING worker: check tmux pane_id still alive; if not, mark failed and respawn
```

State is entirely on disk. Re-read manifests; do not invent worker ids.

---

## Safety

- Do not run destructive git commands (`reset --hard`, force-push) on human branches without asking.
- Do not delete worktrees until the human accepts the outcome:
  - `git worktree remove .orchestrator/worktrees/<id>`
  - `rm -rf .orchestrator/crew/<id>` only when archival is desired
- Secrets: workers inherit the environment of the tmux server — warn the human if that is inappropriate.

---

## Adapters

| Adapter | File | When |
|---------|------|------|
| `claude-code` | `adapters/claude-code.sh` | Anthropic Claude Code CLI (`claude`) |
| `generic` | `adapters/generic.sh` | Any CLI via `AGENT_BIN` |

Add a new adapter by copying `generic.sh`, implementing `adapter_launch_command`, and documenting env vars.

---

## What success looks like

The human asked for a multi-part outcome. You returned:

- A short executive summary
- Which workers ran (ids, types, statuses)
- Links/paths to rollups and branches
- Residual risks and suggested follow-ups

Not: a single mega-session where you did everything serially without using the crew.
