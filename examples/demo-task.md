# Demo: three parallel workers on a sample repo

This walkthrough shows a **lead** driving Agent Distro end-to-end:

1. Prepare a tiny sample git repo  
2. Spawn **3 workers** in parallel (2× scout, 1× ship)  
3. Monitor lifecycle with `watcher.sh`  
4. Collect results into an inbox rollup  
5. Inspect the exact state files on disk  

You can run the commands as-is after cloning this distro, or treat the sample paths/IDs as a reference when your lead agent orchestrates a real project.

---

## Scenario

You just inherited **widget-cli**, a small command-line tool. Before changing code you want:

| Worker | Type | Job |
|--------|------|-----|
| A | `scout` | Map entrypoints and module layout |
| B | `scout` | Find how tests are run and what’s covered |
| C | `ship` | Add a `--version` flag (independent of A/B file hotspots) |

Workers A and B only write reports. Worker C commits on its own branch in an isolated worktree. The lead never shares a checkout between them.

```
human
  └─ lead agent (reads AGENTS.md)
        ├─ spawn A ── tmux pane + worktree ── scout report
        ├─ spawn B ── tmux pane + worktree ── scout report
        └─ spawn C ── tmux pane + worktree ── ship commit
              │
              ▼
        .orchestrator/crew/<id>/{manifest.json,task.md,output.md}
```

---

## 0. One-time setup

From the Agent Distro repo root (or a project that vendors these files):

```bash
# Prerequisites: git, tmux, and (for this demo) a CLI agent or --no-tmux
./setup.sh

# Working tree must be clean before spawn (commit or stash first)
git status
```

Expected setup side effects:

```text
.orchestrator/
  config.local.env          # gitignored local defaults
  crew/.gitkeep
  logs/.gitkeep
  inbox/.gitkeep
  worktrees/                # empty until workers spawn
```

Optional: pin the generic adapter for a deterministic demo without Claude Code:

```bash
# .orchestrator/config.local.env
DEFAULT_ADAPTER=generic
AGENT_BIN=/usr/bin/true          # placeholder; real demos use your agent CLI
```

> For a **live** agent demo, set `DEFAULT_ADAPTER=claude-code` (or pass `--adapter claude-code`) and ensure `claude` is on `PATH`. The commands below use explicit `--adapter` flags and fixed `--id` values so paths stay predictable.

---

## 1. Sample repo (optional sandbox)

If you want an isolated playground instead of this distro itself:

```bash
mkdir -p /tmp/widget-cli && cd /tmp/widget-cli
git init -b main

# Vendor or clone Agent Distro alongside the sample app, e.g.:
#   git clone <agent-distro-url> .agent-distro
#   cp -R .agent-distro/{AGENTS.md,setup.sh,scripts,adapters,skills,templates,.orchestrator} .
# For brevity this demo assumes you run commands from a repo that already
# contains Agent Distro files and has at least one commit on main.

mkdir -p src tests
cat > src/main.sh <<'EOF'
#!/usr/bin/env bash
# widget-cli — sample entrypoint
echo "widget-cli: hello"
EOF
cat > tests/smoke.sh <<'EOF'
#!/usr/bin/env bash
set -e
out="$(bash src/main.sh)"
[[ "$out" == *"hello"* ]]
echo "ok"
EOF
chmod +x src/main.sh tests/smoke.sh
git add -A && git commit -m "feat: skeleton widget-cli"
./setup.sh
```

The rest of this doc uses **relative paths from the repo root** and fixed worker ids:

| Role | Worker id |
|------|-----------|
| Scout layout | `w-demo-scout-layout` |
| Scout tests | `w-demo-scout-tests` |
| Ship version | `w-demo-ship-version` |

---

## 2. Spawn three workers

Ensure the tree is clean, then spawn all three. Capture ids from stdout (here they are fixed via `--id`).

### Worker A — scout layout

```bash
./scripts/spawn-worker.sh \
  --id w-demo-scout-layout \
  --title "Map repo layout" \
  --type scout \
  --adapter generic \
  --goal "$(cat <<'EOF'
## Question
What is the top-level architecture of this repo?

## Please find
- Entrypoints (CLI, main modules)
- Important directories and what they own
- Any AGENTS.md / README orchestration notes

## Output format
1. Executive summary (5 lines)
2. Tree of key paths
3. Recommended ship tasks (titles only)
EOF
)"
```

**Stdout (example):**

```text
w-demo-scout-layout
```

**Stderr (abridged):**

```text
… [INFO] Checking prerequisites…
… [INFO] Git working tree is clean
… [INFO] Created tmux session: agent-crew-<repo>   # if none existed
… event=worker_created worker=w-demo-scout-layout type=scout status=PENDING
… [INFO] Created …/crew/w-demo-scout-layout/manifest.json (status=PENDING)
… event=status_change worker=w-demo-scout-layout status=SPAWNING
… [INFO] Creating worktree at …/worktrees/w-demo-scout-layout …
… event=worker_running worker=w-demo-scout-layout pane=%3 session=agent-crew-…
```

### Worker B — scout tests

```bash
./scripts/spawn-worker.sh \
  --id w-demo-scout-tests \
  --title "Inventory tests" \
  --type scout \
  --adapter generic \
  --goal "$(cat <<'EOF'
## Question
How is this project tested?

## Please find
- Test runner commands
- Existing test files
- Gaps that would block a safe --version change

## Output format
1. How to run tests (exact commands)
2. File:line evidence table
3. Risks
EOF
)"
```

### Worker C — ship `--version`

```bash
./scripts/spawn-worker.sh \
  --id w-demo-ship-version \
  --title "Add --version flag" \
  --type ship \
  --adapter generic \
  --goal "$(cat <<'EOF'
## Requirements
- When invoked with --version, print "widget-cli 0.1.0" and exit 0
- Leave default hello behavior unchanged
- Add/adjust a smoke check if a test harness exists
- Commit on this worker branch with a clear message

## Out of scope
- Packaging, installers, CHANGELOG

## Acceptance
- bash src/main.sh --version  →  widget-cli 0.1.0
- bash src/main.sh            →  still greets
EOF
)"
```

### Spawn without launching an agent (dry lab)

To exercise **only** filesystem state (no agent binary), add `--no-tmux` to each spawn. You will then simulate completion in §4.

```bash
./scripts/spawn-worker.sh … --no-tmux
```

### Immediately after a successful spawn

Each worker directory looks like this (paths abbreviated):

```text
.orchestrator/
  crew/
    w-demo-scout-layout/
      manifest.json          # status: RUNNING
      task.md                # goal + worker protocol footer
      worker.log             # adapter stdout/stderr (may be empty at t0)
      .spawned
    w-demo-scout-tests/
      … same shape …
    w-demo-ship-version/
      … same shape …
  worktrees/
    w-demo-scout-layout/     # git worktree on branch crew/w-demo-scout-layout-…
    w-demo-scout-tests/
    w-demo-ship-version/
  logs/
    orchestrator.log
    events.log
```

### Expected `manifest.json` right after spawn (Worker A)

```json
{
  "id": "w-demo-scout-layout",
  "title": "Map repo layout",
  "goal": "## Question\nWhat is the top-level architecture of this repo?\n\n## Please find\n- Entrypoints (CLI, main modules)\n- Important directories and what they own\n- Any AGENTS.md / README orchestration notes\n\n## Output format\n1. Executive summary (5 lines)\n2. Tree of key paths\n3. Recommended ship tasks (titles only)",
  "task_type": "scout",
  "status": "RUNNING",
  "adapter": "generic",
  "branch": "crew/w-demo-scout-layout-map-repo-layout",
  "base_branch": "main",
  "worktree": "/ABS/PATH/TO/REPO/.orchestrator/worktrees/w-demo-scout-layout",
  "tmux_session": "agent-crew-widget-cli",
  "pane_id": "%3",
  "pid": "",
  "task_file": "task.md",
  "output_file": "output.md",
  "log_file": "worker.log",
  "created_at": "2026-07-30T21:00:01Z",
  "updated_at": "2026-07-30T21:00:04Z",
  "started_at": "2026-07-30T21:00:04Z",
  "finished_at": "",
  "error_message": "",
  "schema_version": "1"
}
```

Notes:

- `branch` slug is derived from `--title` when you do not pass `--branch`.  
- `pane_id` is empty when you used `--no-tmux`.  
- `goal` is JSON-escaped (newlines → `\n`) inside the manifest.  
- Lifecycle so far: `PENDING` → `SPAWNING` → `RUNNING` (all recorded in `events.log`).

### Expected `task.md` head (Worker C)

```markdown
# SHIP: Add --version flag

| Field | Value |
|-------|-------|
| Worker ID | `w-demo-ship-version` |
| Type | `ship` |
| Branch | `crew/w-demo-ship-version-add-version-flag` |

## Goal

## Requirements
- When invoked with --version, print "widget-cli 0.1.0" and exit 0
…
```

A **Worker Protocol** section is always appended automatically (status markers, `output.md` contract).

### Expected `events.log` lines after three spawns

```text
2026-07-30T21:00:01Z event=worker_created worker=w-demo-scout-layout type=scout status=PENDING
2026-07-30T21:00:02Z event=status_change worker=w-demo-scout-layout status=SPAWNING
2026-07-30T21:00:04Z event=worker_running worker=w-demo-scout-layout pane=%3 session=agent-crew-widget-cli
2026-07-30T21:00:05Z event=worker_created worker=w-demo-scout-tests type=scout status=PENDING
2026-07-30T21:00:06Z event=status_change worker=w-demo-scout-tests status=SPAWNING
2026-07-30T21:00:08Z event=worker_running worker=w-demo-scout-tests pane=%4 session=agent-crew-widget-cli
2026-07-30T21:00:09Z event=worker_created worker=w-demo-ship-version type=ship status=PENDING
2026-07-30T21:00:10Z event=status_change worker=w-demo-ship-version status=SPAWNING
2026-07-30T21:00:12Z event=worker_running worker=w-demo-ship-version pane=%5 session=agent-crew-widget-cli
```

---

## 3. Monitor the crew

### One-shot status

```bash
./scripts/watcher.sh
```

**Expected while all three are still working:**

```text
=== crew status @ 2026-07-30T21:01:00Z ===
w-demo-scout-layout          RUNNING  scout  pane=%3         alive=yes Map repo layout
w-demo-scout-tests           RUNNING  scout  pane=%4         alive=yes Inventory tests
w-demo-ship-version          RUNNING  ship   pane=%5         alive=yes Add --version flag
---
pending=0 spawning=0 running=3 done=0 blocked=0 failed=0
```

### Machine-readable

```bash
./scripts/watcher.sh --json
```

**Expected:**

```json
{
  "counts": {
    "pending": 0,
    "spawning": 0,
    "running": 3,
    "done": 0,
    "blocked": 0,
    "failed": 0,
    "other": 0
  },
  "workers": [
    {
      "id": "w-demo-scout-layout",
      "status": "RUNNING",
      "type": "scout",
      "title": "Map repo layout",
      "pane_id": "%3",
      "branch": "crew/w-demo-scout-layout-map-repo-layout"
    },
    {
      "id": "w-demo-scout-tests",
      "status": "RUNNING",
      "type": "scout",
      "title": "Inventory tests",
      "pane_id": "%4",
      "branch": "crew/w-demo-scout-tests-inventory-tests"
    },
    {
      "id": "w-demo-ship-version",
      "status": "RUNNING",
      "type": "ship",
      "title": "Add --version flag",
      "pane_id": "%5",
      "branch": "crew/w-demo-ship-version-add-version-flag"
    }
  ]
}
```

### Continuous watch (lead pane or side terminal)

```bash
./scripts/watcher.sh --watch --interval 5
```

### Attach to live agent panes

```bash
tmux ls
tmux attach -t agent-crew-widget-cli
# Detach without killing agents: Ctrl-b then d
```

### Inspect one worker

```bash
./scripts/watcher.sh --worker w-demo-ship-version
cat .orchestrator/crew/w-demo-ship-version/manifest.json
tail -n 50 .orchestrator/crew/w-demo-ship-version/worker.log
git -C .orchestrator/worktrees/w-demo-ship-version status
git -C .orchestrator/worktrees/w-demo-ship-version log --oneline -5
```

---

## 4. Workers finish (filesystem protocol)

When a worker completes, it must:

1. Write `.orchestrator/crew/<id>/output.md`  
2. Create a marker file **or** put `Status: DONE` in the output header  

| Marker | Resulting manifest status |
|--------|---------------------------|
| `status.done` | `DONE` |
| `status.blocked` | `BLOCKED` |
| `status.failed` | `FAILED` |

Adapters also write `status.done` / `status.failed` on process exit if the agent did not.

### Lab simulation (no real agent)

If you spawned with `--no-tmux` (or the placeholder `AGENT_BIN` exited immediately), write the deliverables yourself:

```bash
# --- Worker A ---
cat > .orchestrator/crew/w-demo-scout-layout/output.md <<'EOF'
Status: DONE
Worker: w-demo-scout-layout
Type: scout

## Executive summary
Small bash CLI. Entrypoint is `src/main.sh`. Tests live under `tests/`.
Agent Distro orchestration files sit at repo root (`AGENTS.md`, `scripts/`).

## Key paths
- `src/main.sh` — CLI entry
- `tests/smoke.sh` — smoke test
- `AGENTS.md` — lead orchestrator instructions

## Recommended ship tasks
- Add --version flag
- Wire smoke test into CI
EOF
printf 'done\n' > .orchestrator/crew/w-demo-scout-layout/status.done

# --- Worker B ---
cat > .orchestrator/crew/w-demo-scout-tests/output.md <<'EOF'
Status: DONE
Worker: w-demo-scout-tests
Type: scout

## How to run tests
```bash
bash tests/smoke.sh
```

## Evidence
| Area | Path | Notes |
|------|------|-------|
| Smoke | tests/smoke.sh:1 | Invokes src/main.sh, greps hello |

## Risks
- No unit framework; regressions rely on smoke only.
EOF
printf 'done\n' > .orchestrator/crew/w-demo-scout-tests/status.done

# --- Worker C (also pretend a commit landed on its branch) ---
git -C .orchestrator/worktrees/w-demo-ship-version checkout -q \
  "$(python3 -c "import json;print(json.load(open('.orchestrator/crew/w-demo-ship-version/manifest.json'))['branch'])" 2>/dev/null || true)" 2>/dev/null || true

# Minimal code change in the ship worktree (illustrative)
if [[ -f .orchestrator/worktrees/w-demo-ship-version/src/main.sh ]]; then
  cat > .orchestrator/worktrees/w-demo-ship-version/src/main.sh <<'EOF'
#!/usr/bin/env bash
if [[ "${1-}" == "--version" ]]; then
  echo "widget-cli 0.1.0"
  exit 0
fi
echo "widget-cli: hello"
EOF
  git -C .orchestrator/worktrees/w-demo-ship-version add src/main.sh
  git -C .orchestrator/worktrees/w-demo-ship-version \
    -c user.email="worker@example.com" -c user.name="Ship Worker" \
    commit -m "feat: add --version flag"
fi

cat > .orchestrator/crew/w-demo-ship-version/output.md <<'EOF'
Status: DONE
Worker: w-demo-ship-version
Type: ship

## Summary
Added `--version` printing `widget-cli 0.1.0`. Default greeting unchanged.

## Files touched
- src/main.sh

## Verify
```bash
bash src/main.sh --version   # widget-cli 0.1.0
bash src/main.sh             # widget-cli: hello
bash tests/smoke.sh
```

## Risks
- Version string is hard-coded; consider a single VERSION source later.
EOF
printf 'done\n' > .orchestrator/crew/w-demo-ship-version/status.done
```

### Advance manifests with the watcher

```bash
./scripts/watcher.sh
```

**Expected after markers exist:**

```text
=== crew status @ 2026-07-30T21:10:00Z ===
w-demo-scout-layout          DONE     scout  pane=%3         alive=no  Map repo layout
w-demo-scout-tests           DONE     scout  pane=%4         alive=no  Inventory tests
w-demo-ship-version          DONE     ship   pane=%5         alive=no  Add --version flag
---
pending=0 spawning=0 running=0 done=3 blocked=0 failed=0
```

`alive=no` is normal once the agent process exited; status comes from markers, not pane liveness alone.

### Expected `manifest.json` after DONE (Worker C)

```json
{
  "id": "w-demo-ship-version",
  "title": "Add --version flag",
  "goal": "## Requirements\n- When invoked with --version…",
  "task_type": "ship",
  "status": "DONE",
  "adapter": "generic",
  "branch": "crew/w-demo-ship-version-add-version-flag",
  "base_branch": "main",
  "worktree": "/ABS/PATH/TO/REPO/.orchestrator/worktrees/w-demo-ship-version",
  "tmux_session": "agent-crew-widget-cli",
  "pane_id": "%5",
  "pid": "",
  "task_file": "task.md",
  "output_file": "output.md",
  "log_file": "worker.log",
  "created_at": "2026-07-30T21:00:09Z",
  "updated_at": "2026-07-30T21:10:00Z",
  "started_at": "2026-07-30T21:00:12Z",
  "finished_at": "2026-07-30T21:10:00Z",
  "error_message": "",
  "schema_version": "1"
}
```

### Expected crew dir at rest (per worker)

```text
.orchestrator/crew/w-demo-ship-version/
  manifest.json     # status DONE, finished_at set
  task.md
  output.md         # deliverable
  worker.log
  status.done       # marker consumed by watcher
  .spawned
```

### Expected new `events.log` lines

```text
2026-07-30T21:10:00Z event=status_change worker=w-demo-scout-layout status=DONE
2026-07-30T21:10:00Z event=worker_DONE worker=w-demo-scout-layout
2026-07-30T21:10:00Z event=status_change worker=w-demo-scout-tests status=DONE
2026-07-30T21:10:00Z event=worker_DONE worker=w-demo-scout-tests
2026-07-30T21:10:00Z event=status_change worker=w-demo-ship-version status=DONE
2026-07-30T21:10:00Z event=worker_DONE worker=w-demo-ship-version
```

---

## 5. Collect results

```bash
./scripts/collect-output.sh --all --merge-ship
```

**Stdout:**

```text
/ABS/PATH/TO/REPO/.orchestrator/inbox/rollup-2026-07-30T211005Z.md
```

### JSON summary

```bash
./scripts/collect-output.sh --json
```

**Expected:**

```json
{
  "workers": [
    {
      "id": "w-demo-scout-layout",
      "status": "DONE",
      "type": "scout",
      "title": "Map repo layout",
      "branch": "crew/w-demo-scout-layout-map-repo-layout",
      "has_output": true,
      "output_path": "/ABS/PATH/TO/REPO/.orchestrator/crew/w-demo-scout-layout/output.md"
    },
    {
      "id": "w-demo-scout-tests",
      "status": "DONE",
      "type": "scout",
      "title": "Inventory tests",
      "branch": "crew/w-demo-scout-tests-inventory-tests",
      "has_output": true,
      "output_path": "/ABS/PATH/TO/REPO/.orchestrator/crew/w-demo-scout-tests/output.md"
    },
    {
      "id": "w-demo-ship-version",
      "status": "DONE",
      "type": "ship",
      "title": "Add --version flag",
      "branch": "crew/w-demo-ship-version-add-version-flag",
      "has_output": true,
      "output_path": "/ABS/PATH/TO/REPO/.orchestrator/crew/w-demo-ship-version/output.md"
    }
  ]
}
```

### Expected rollup markdown (shape)

```markdown
# Crew rollup

Generated: 2026-07-30T21:10:05Z

| Worker | Status | Type | Title | Branch | Output |
|--------|--------|------|-------|--------|--------|
| `w-demo-scout-layout` | DONE | scout | Map repo layout | `crew/w-demo-scout-layout-map-repo-layout` | yes |
| `w-demo-scout-tests` | DONE | scout | Inventory tests | `crew/w-demo-scout-tests-inventory-tests` | yes |
| `w-demo-ship-version` | DONE | ship | Add --version flag | `crew/w-demo-ship-version-add-version-flag` | yes |

## Ship branches ready for review

### `crew/w-demo-ship-version-add-version-flag` (w-demo-ship-version)

```
abc1234 feat: add --version flag
```

```
 src/main.sh | 6 +++++-
 1 file changed, 5 insertions(+), 1 deletion(-)
```

## Worker outputs

### w-demo-scout-layout — Map repo layout
…
### w-demo-scout-tests — Inventory tests
…
### w-demo-ship-version — Add --version flag
…
```

---

## 6. Lead integrates the ship branch

Scouts do not need merging. For the ship worker:

```bash
# Review
git log main..crew/w-demo-ship-version-add-version-flag --oneline
git diff main...crew/w-demo-ship-version-add-version-flag

# Merge when satisfied (example: merge into main from repo root)
git merge --no-ff crew/w-demo-ship-version-add-version-flag -m "Merge crew: add --version flag"

# Optional cleanup after accept
git worktree remove .orchestrator/worktrees/w-demo-ship-version
git worktree remove .orchestrator/worktrees/w-demo-scout-layout
git worktree remove .orchestrator/worktrees/w-demo-scout-tests
# Keep or archive crew dirs — useful audit trail:
#   mv .orchestrator/crew/w-demo-* .orchestrator/inbox/archive/
```

---

## 7. Failure / blocked variants (what files look like)

### Blocked worker

Worker writes:

```bash
cat > .orchestrator/crew/w-demo-ship-version/output.md <<'EOF'
Status: BLOCKED
Worker: w-demo-ship-version
Type: ship

Need a product decision: should --version print to stdout or stderr?
EOF
printf 'blocked\n' > .orchestrator/crew/w-demo-ship-version/status.blocked
./scripts/watcher.sh --worker w-demo-ship-version
```

**Manifest fields of interest:**

```json
{
  "status": "BLOCKED",
  "finished_at": "",
  "error_message": "worker requested attention"
}
```

Lead responds by writing `.orchestrator/crew/w-demo-ship-version/lead-reply.md`, clearing the marker after the worker resumes, or respawning with a clarified `--goal`.

### Failed spawn / failed worker

```json
{
  "status": "FAILED",
  "finished_at": "2026-07-30T21:12:00Z",
  "error_message": "tmux pane exited without status signal"
}
```

Common causes: agent binary missing, pane crash, `git worktree add` failure (dirty tree, missing base branch). Spawn errors print multi-line `ERROR:` hints to stderr and leave the crew dir marked `FAILED` when a manifest was already written.

---

## 8. Cheat sheet (copy-paste)

```bash
./setup.sh
git status                                    # must be clean

./scripts/spawn-worker.sh --id w-demo-scout-layout  --title "Map repo layout"   --type scout --goal "…"
./scripts/spawn-worker.sh --id w-demo-scout-tests   --title "Inventory tests"   --type scout --goal "…"
./scripts/spawn-worker.sh --id w-demo-ship-version  --title "Add --version flag" --type ship  --goal "…"

./scripts/watcher.sh
./scripts/watcher.sh --watch --interval 5
tmux attach -t "$(tmux ls -F '#{session_name}' | grep '^agent-crew-' | head -1)"

./scripts/collect-output.sh --all --merge-ship
cat .orchestrator/inbox/rollup-*.md

git diff main...crew/w-demo-ship-version-add-version-flag
```

### State file map

| Path | Writer | Purpose |
|------|--------|---------|
| `.orchestrator/crew/<id>/manifest.json` | spawn + watcher | Source of truth for status |
| `.orchestrator/crew/<id>/task.md` | spawn | Instructions given to the agent |
| `.orchestrator/crew/<id>/output.md` | worker | Deliverable |
| `.orchestrator/crew/<id>/status.*` | worker / adapter | Lifecycle markers |
| `.orchestrator/crew/<id>/worker.log` | adapter | Process log |
| `.orchestrator/worktrees/<id>/` | `git worktree` | Isolated checkout |
| `.orchestrator/logs/events.log` | scripts | Append-only event stream |
| `.orchestrator/inbox/rollup-*.md` | collect-output | Lead-facing summary |

### Lifecycle reminder

```text
PENDING → SPAWNING → RUNNING → DONE
                           ↘ BLOCKED
                           ↘ FAILED
```

---

## 9. What the lead should report to the human

After collect + review:

1. **Scouts:** architecture + test inventory summaries (link `output.md` paths).  
2. **Ship:** branch name, diffstat, verify commands, merge status.  
3. **Residual risks:** from each `output.md`.  
4. **Cleanup:** whether worktrees were removed.

Example one-liner for the human:

> Three workers finished. Layout and test scouts are in  
> `.orchestrator/crew/w-demo-scout-*/output.md`.  
> `--version` shipped on `crew/w-demo-ship-version-add-version-flag`  
> (see inbox rollup). Ready to merge after your OK.

---

## See also

- [`AGENTS.md`](../AGENTS.md) — lead operating manual  
- [`skills/orchestrate.md`](../skills/orchestrate.md) — decomposition patterns  
- [`skills/worker-protocol.md`](../skills/worker-protocol.md) — marker contract  
- [`README.md`](../README.md) — architecture overview  
