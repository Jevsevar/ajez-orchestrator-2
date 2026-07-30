# Agent Distro

**Turn any terminal coding agent into a crew orchestrator.**

Clone this repo (or drop it into a project), start your lead agent, and it will spawn a crew of autonomous workers — each in its own **tmux** pane and **git worktree** — coordinated entirely through JSON and Markdown on disk.

Inspired by the idea of a "firstmate": you talk to one lead; the lead runs the crew.

```
                    ┌─────────────────────────┐
                    │     Human (you)         │
                    └───────────┬─────────────┘
                                │ chat
                    ┌───────────▼─────────────┐
                    │   Lead coding agent     │
                    │   (reads AGENTS.md)     │
                    └───────────┬─────────────┘
                                │ scripts/*
          ┌─────────────────────┼─────────────────────┐
          │                     │                     │
          ▼                     ▼                     ▼
   ┌─────────────┐       ┌─────────────┐       ┌─────────────┐
   │  Worker A   │       │  Worker B   │       │  Worker C   │
   │  tmux pane  │       │  tmux pane  │       │  tmux pane  │
   │  worktree   │       │  worktree   │       │  worktree   │
   │  ship/scout │       │  ship/scout │       │  ship/scout │
   └──────┬──────┘       └──────┬──────┘       └──────┬──────┘
          │                     │                     │
          └─────────────────────┼─────────────────────┘
                                │
                    ┌───────────▼─────────────┐
                    │  .orchestrator/ on disk │
                    │  manifests · logs · out │
                    └─────────────────────────┘
```

## Features

- **Lead + crew model** — one agent you chat with; N workers in parallel
- **Isolated git worktrees** — no branch checkout fights
- **tmux panes/windows** — attach anytime and watch agents work
- **Restart-proof state** — pure JSON + Markdown under `.orchestrator/`
- **Zero runtime deps** — Bash scripts only (plus `git` + `tmux`)
- **Pluggable adapters** — Claude Code today, any CLI via `generic`
- **Two task types** — `ship` (code) and `scout` (investigation reports)

## Quickstart

### 1. Clone and enter

```bash
git clone <this-repo-url> my-crew && cd my-crew
# Or: copy these files into an existing git project
```

### 2. Setup

```bash
./setup.sh
# optional: ./setup.sh --adapter claude-code
```

Checks for `git` / `tmux`, creates `.orchestrator/**`, writes `config.local.env`.

### 3. Start your lead agent

Open your usual terminal coding agent **in this repo** (Claude Code, etc.). It should read `AGENTS.md` automatically or you can `@AGENTS.md`.

Say something like:

> Spawn two scout workers: one mapping the auth flow, one listing flaky tests. Then propose ship tasks.

### 4. Or drive it yourself from the shell

```bash
./scripts/spawn-worker.sh \
  --title "Map repo layout" \
  --type scout \
  --goal "Summarize top-level architecture and key entrypoints." \
  --adapter generic

./scripts/watcher.sh
./scripts/collect-output.sh --all
```

Attach to the crew session:

```bash
tmux ls
tmux attach -t agent-crew-<repo-name>
```

## Architecture

### Directory layout

```
.
├── AGENTS.md                 # Lead agent brain
├── README.md
├── LICENSE                   # MIT
├── setup.sh
├── adapters/
│   ├── claude-code.sh
│   └── generic.sh
├── scripts/
│   ├── lib.sh                # Shared helpers (JSON, tmux, git)
│   ├── spawn-worker.sh       # Create worktree + pane + agent
│   ├── watcher.sh            # Poll status, advance lifecycle
│   └── collect-output.sh     # Roll up results → inbox/
├── skills/                   # Markdown skills for the lead
│   ├── orchestrate.md
│   ├── ship-task.md
│   ├── scout-task.md
│   └── worker-protocol.md
├── templates/
│   ├── task-ship.md
│   ├── task-scout.md
│   └── manifest.schema.md
└── .orchestrator/            # Runtime state (mostly gitignored)
    ├── config.local.env
    ├── crew/<worker-id>/
    │   ├── manifest.json
    │   ├── task.md
    │   ├── output.md
    │   ├── worker.log
    │   └── status.*
    ├── worktrees/<worker-id>/
    ├── logs/
    │   ├── orchestrator.log
    │   └── events.log
    └── inbox/rollup-*.md
```

### Lifecycle

```
PENDING → SPAWNING → RUNNING → DONE
                           ↘ BLOCKED  (recoverable)
                           ↘ FAILED
```

| Stage | Who sets it | Notes |
|-------|-------------|--------|
| PENDING | `spawn-worker.sh` | Manifest created |
| SPAWNING | `spawn-worker.sh` | Worktree + tmux coming up |
| RUNNING | `spawn-worker.sh` | Adapter command running in pane |
| DONE / BLOCKED / FAILED | Worker markers + `watcher.sh` | See protocol below |

### Filesystem protocol

Workers receive env:

- `AGENT_DISTRO_CREW_DIR`
- `AGENT_DISTRO_TASK_FILE`
- `AGENT_DISTRO_OUTPUT_FILE`

They write `output.md` and one of:

| Marker file | Meaning |
|-------------|---------|
| `status.done` | Success |
| `status.blocked` | Needs lead/human |
| `status.failed` | Hard failure |

`watcher.sh` folds markers into `manifest.json`. Adapters also write markers on process exit.

### Data flow

```
lead → spawn-worker.sh → git worktree add -b crew/…
                       → tmux new-window → adapter → agent CLI
worker → output.md + status.* → watcher.sh → manifest status
lead → collect-output.sh → .orchestrator/inbox/rollup-*.md
lead → review branches → merge / PR
```

## Scripts reference

### `./scripts/spawn-worker.sh`

```bash
./scripts/spawn-worker.sh \
  --title "Add dark mode" \
  --type ship \
  --goal "…" \
  --adapter claude-code \
  [--base main] \
  [--branch crew/custom-name] \
  [--task path/to/brief.md] \
  [--no-tmux] \
  [--dry-run]
```

Prints `worker-id` on stdout.

### `./scripts/watcher.sh`

```bash
./scripts/watcher.sh                 # single scan
./scripts/watcher.sh --watch -i 5    # loop every 5s
./scripts/watcher.sh --json
./scripts/watcher.sh --worker w-…
```

### `./scripts/collect-output.sh`

```bash
./scripts/collect-output.sh
./scripts/collect-output.sh --all --merge-ship
./scripts/collect-output.sh --worker w-… --out /tmp/one.md
./scripts/collect-output.sh --json
```

## Adapters

### `claude-code`

```bash
# .orchestrator/config.local.env
DEFAULT_ADAPTER=claude-code
CLAUDE_BIN=claude
CLAUDE_ARGS=--permission-mode acceptEdits
# CLAUDE_PRINT_MODE=1   # non-interactive -p mode
```

### `generic`

```bash
DEFAULT_ADAPTER=generic
AGENT_BIN=my-agent
AGENT_ARGS=--yolo
# AGENT_PROMPT_FLAG=-p
```

`adapter_launch_command` must print a single shell command. See existing adapters for the DONE/FAILED marker contract.

### Writing a new adapter

1. Copy `adapters/generic.sh` → `adapters/myagent.sh`
2. Implement `adapter_launch_command worktree task_file log_file crew_dir`
3. Spawn with `--adapter myagent`

## Configuration

`.orchestrator/config.local.env` (created by `setup.sh`, gitignored):

| Variable | Default | Purpose |
|----------|---------|---------|
| `DEFAULT_ADAPTER` | `generic` | Adapter stem name |
| `DEFAULT_BASE_BRANCH` | auto (`main`/`master`/HEAD) | Worktree base |
| `TMUX_SESSION_PREFIX` | `agent-crew` | Session name prefix |
| `WATCH_INTERVAL_SECS` | `5` | `--watch` interval |

## Examples

**Full walkthrough:** [`examples/demo-task.md`](./examples/demo-task.md) — spawn 3 workers on a sample repo, monitor, collect, with exact commands and expected state files.

### Parallel scouts, then ships

```bash
./scripts/spawn-worker.sh --title "Auth map" --type scout \
  --goal "Document authentication entrypoints with file:line evidence."

./scripts/spawn-worker.sh --title "Test inventory" --type scout \
  --goal "List test runners and flaky suites; recommend fixes."

./scripts/watcher.sh --watch
# … later …
./scripts/collect-output.sh --all
```

### One ship worker

```bash
./scripts/spawn-worker.sh --title "Fix null deref in parser" --type ship \
  --adapter claude-code \
  --goal "Fix the NPE in Parser.parse when input is empty. Add a unit test. Commit on the worker branch."

./scripts/watcher.sh --worker "$(ls .orchestrator/crew | tail -1)"
./scripts/collect-output.sh --merge-ship
```

### Lead agent prompt (copy-paste)

```
Read AGENTS.md and skills/orchestrate.md.

Goal: <describe outcome>.

1. Run ./setup.sh if needed
2. Decompose into scout/ship workers
3. Spawn with ./scripts/spawn-worker.sh
4. Monitor with ./scripts/watcher.sh until terminal states
5. Collect with ./scripts/collect-output.sh --merge-ship
6. Summarize branches and residual risks for me
```

## Design constraints

| Constraint | Implementation |
|------------|----------------|
| State = JSON + Markdown | `.orchestrator/**` |
| Bash only | `scripts/`, `adapters/`, `setup.sh` |
| Lifecycle enum | `PENDING\|SPAWNING\|RUNNING\|DONE\|BLOCKED\|FAILED` |
| Task types | `ship`, `scout` |
| Lead ↔ worker I/O | `manifest.json`, `task.md`, `output.md`, markers |

## Safety notes

- Workers inherit the **tmux server environment** (credentials, tokens).
- Ship workers may run with elevated agent permissions (`acceptEdits`, etc.) — review adapter args.
- Do not force-push or delete human branches from automation without confirmation.
- Remove worktrees only after accepting results:
  ```bash
  git worktree remove .orchestrator/worktrees/<id>
  ```

## Troubleshooting

| Symptom | Fix |
|---------|-----|
| `tmux: command not found` | Install tmux; re-run `./setup.sh` |
| `Unknown adapter` | Use `claude-code` or `generic`, or add `adapters/NAME.sh` |
| Worker stuck RUNNING | `tmux attach`; check `worker.log`; run `watcher.sh` |
| Pane dead → FAILED | Expected if agent crashed without markers; read log, respawn |
| Worktree add fails | Ensure clean base branch exists; `git worktree prune` |
| Agent binary missing | Set `CLAUDE_BIN` / `AGENT_BIN` in `config.local.env` |

## Contributing

PRs welcome. Keep the surface area small:

- No compulsory language runtimes beyond Bash
- Adapters stay thin wrappers
- Skills stay short and operational

## License

[MIT](./LICENSE)
