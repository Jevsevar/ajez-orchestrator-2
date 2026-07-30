#!/usr/bin/env bash
# spawn-worker.sh — create a worker: worktree + tmux pane + agent process
#
# Usage:
#   ./scripts/spawn-worker.sh --title "Add dark mode" --type ship --task ./path/to/task.md
#   ./scripts/spawn-worker.sh --title "Find auth bugs" --type scout --goal "..." --adapter claude-code
#
# Options:
#   --title TEXT          Short title (required)
#   --type ship|scout     Task type (default: ship)
#   --task FILE           Path to task markdown (copied into crew dir)
#   --goal TEXT           Inline goal; used to generate task.md if --task omitted
#   --adapter NAME        Adapter stem under adapters/ (default: $DEFAULT_ADAPTER)
#   --base BRANCH         Base branch for the worktree (default: auto)
#   --branch NAME         Worker branch name (default: auto from id)
#   --id ID               Explicit worker id (default: generated)
#   --no-tmux             Create worktree + files only (no pane / no launch)
#   --dry-run             Print plan, write nothing
#   -h, --help            Show help

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib.sh"

usage() {
  sed -n '2,20p' "$0" | sed 's/^# \?//'
  exit "${1:-0}"
}

TITLE=""
TASK_TYPE="ship"
TASK_PATH=""
GOAL=""
ADAPTER="$DEFAULT_ADAPTER"
BASE_BRANCH=""
BRANCH=""
WORKER_ID=""
NO_TMUX=0
DRY_RUN=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --title)   TITLE="${2-}"; shift 2 ;;
    --type)    TASK_TYPE="${2-}"; shift 2 ;;
    --task)    TASK_PATH="${2-}"; shift 2 ;;
    --goal)    GOAL="${2-}"; shift 2 ;;
    --adapter) ADAPTER="${2-}"; shift 2 ;;
    --base)    BASE_BRANCH="${2-}"; shift 2 ;;
    --branch)  BRANCH="${2-}"; shift 2 ;;
    --id)      WORKER_ID="${2-}"; shift 2 ;;
    --no-tmux) NO_TMUX=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage 0 ;;
    *) die "Unknown argument: $1 (try --help)" ;;
  esac
done

[[ -n "$TITLE" ]] || die "--title is required"
case "$TASK_TYPE" in
  ship|scout) ;;
  *) die "--type must be 'ship' or 'scout'" ;;
esac
[[ -n "$TASK_PATH" || -n "$GOAL" ]] || die "Provide --task FILE and/or --goal TEXT"

need_cmd git
ensure_orch_dirs

ADAPTER_FILE="${ADAPTERS_DIR}/${ADAPTER}.sh"
[[ -f "$ADAPTER_FILE" ]] || die "Unknown adapter '${ADAPTER}' (expected ${ADAPTER_FILE})"

if [[ -z "$WORKER_ID" ]]; then
  WORKER_ID="$(generate_worker_id)"
fi

if [[ -d "$(worker_dir "$WORKER_ID")" ]]; then
  die "Worker already exists: $WORKER_ID"
fi

if [[ -z "$BASE_BRANCH" ]]; then
  BASE_BRANCH="$(detect_base_branch)"
fi

if [[ -z "$BRANCH" ]]; then
  # Branch-safe slug from title + id suffix
  slug="$(printf '%s' "$TITLE" | tr '[:upper:]' '[:lower:]' | tr -cs 'a-z0-9' '-' | sed -e 's/^-//' -e 's/-$//' | cut -c1-40)"
  [[ -n "$slug" ]] || slug="task"
  BRANCH="crew/${WORKER_ID}-${slug}"
fi

REPO_ROOT="$(git_repo_root)"
WORKTREE_PATH="$(worker_worktree "$WORKER_ID")"
CREW_PATH="$(worker_dir "$WORKER_ID")"
TMUX_SESSION="$(tmux_session_name)"

log_info "Planning worker ${WORKER_ID}"
log_info "  title=${TITLE}"
log_info "  type=${TASK_TYPE} adapter=${ADAPTER}"
log_info "  base=${BASE_BRANCH} branch=${BRANCH}"
log_info "  worktree=${WORKTREE_PATH}"

if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "DRY RUN — would spawn ${WORKER_ID}"
  exit 0
fi

# ── PENDING ──────────────────────────────────────────────────────────────────
STATUS="PENDING"
CREATED_AT="$(_ts)"
TASK_FILE="task.md"
OUTPUT_FILE="output.md"
LOG_FILE="worker.log"
write_manifest
log_event "worker_created" "worker=${WORKER_ID} type=${TASK_TYPE}"

# ── SPAWNING ─────────────────────────────────────────────────────────────────
set_worker_status "$WORKER_ID" "SPAWNING"

# Materialize crew directory files
mkdir -p "$CREW_PATH"

if [[ -n "$TASK_PATH" ]]; then
  [[ -f "$TASK_PATH" ]] || die "Task file not found: $TASK_PATH"
  cp "$TASK_PATH" "${CREW_PATH}/task.md"
else
  # Generate from template + goal
  local_template="${TEMPLATES_DIR}/task-${TASK_TYPE}.md"
  if [[ -f "$local_template" ]]; then
    sed \
      -e "s|{{TITLE}}|${TITLE}|g" \
      -e "s|{{GOAL}}|${GOAL}|g" \
      -e "s|{{WORKER_ID}}|${WORKER_ID}|g" \
      -e "s|{{TASK_TYPE}}|${TASK_TYPE}|g" \
      -e "s|{{BRANCH}}|${BRANCH}|g" \
      "$local_template" > "${CREW_PATH}/task.md"
  else
    cat > "${CREW_PATH}/task.md" <<EOF
# ${TITLE}

Worker ID: ${WORKER_ID}
Type: ${TASK_TYPE}
Branch: ${BRANCH}

## Goal

${GOAL}

## Protocol

When finished, write \`.orchestrator/crew/${WORKER_ID}/output.md\` and create
\`status.done\` (or \`status.blocked\` / \`status.failed\`) in that same directory.
EOF
  fi
fi

# Append standard worker protocol footer so every agent knows the handshake.
cat >> "${CREW_PATH}/task.md" <<EOF

---

## Agent Distro — Worker Protocol (do not ignore)

You are a **crew worker** (\`${WORKER_ID}\`), not the lead. Work only in this git worktree.

### Lifecycle signals (filesystem)

Write these files under the crew directory (already exported as \`\$AGENT_DISTRO_CREW_DIR\`):

| Signal | File | When |
|--------|------|------|
| Done | \`\$AGENT_DISTRO_CREW_DIR/status.done\` | Task complete |
| Blocked | \`\$AGENT_DISTRO_CREW_DIR/status.blocked\` | Need human/lead input |
| Failed | \`\$AGENT_DISTRO_CREW_DIR/status.failed\` | Unrecoverable error |

### Required deliverable

Write **\`\$AGENT_DISTRO_OUTPUT_FILE\`** (or \`\$AGENT_DISTRO_CREW_DIR/output.md\`) before signaling done.

**ship** tasks: summarize files changed, how to test, residual risks. Commit on branch \`${BRANCH}\` if you made code changes.

**scout** tasks: write findings, evidence paths, and recommended next actions. Do not ship product code unless asked.

### Status header

Start \`output.md\` with:

\`\`\`
Status: DONE
Worker: ${WORKER_ID}
Type: ${TASK_TYPE}
\`\`\`

(Use BLOCKED or FAILED instead of DONE when appropriate.)
EOF

# Create isolated git worktree
if git -C "$REPO_ROOT" rev-parse --verify "$BASE_BRANCH" >/dev/null 2>&1; then
  base_ref="$BASE_BRANCH"
else
  die "Base branch not found: $BASE_BRANCH"
fi

if git -C "$REPO_ROOT" show-ref --verify --quiet "refs/heads/${BRANCH}"; then
  die "Branch already exists: $BRANCH"
fi

log_info "Creating worktree at ${WORKTREE_PATH} (branch ${BRANCH} from ${base_ref})"
git -C "$REPO_ROOT" worktree add -b "$BRANCH" "$WORKTREE_PATH" "$base_ref"

# Drop a small WORKER.md into the worktree so agents that auto-read markdown see context.
cat > "${WORKTREE_PATH}/WORKER.md" <<EOF
# Worker ${WORKER_ID}

- Title: ${TITLE}
- Type: ${TASK_TYPE}
- Branch: ${BRANCH}
- Crew dir: ${CREW_PATH}
- Task: ${CREW_PATH}/task.md
- Output: ${CREW_PATH}/output.md

Read the task file and follow the Agent Distro worker protocol at the bottom of it.
EOF

# Seed empty log / output placeholders
: > "${CREW_PATH}/worker.log"
printf '' > "${CREW_PATH}/.spawned"

# Update manifest with paths
STATUS="SPAWNING"
WORKTREE_PATH="$WORKTREE_PATH"
TMUX_SESSION="$TMUX_SESSION"
PANE_ID=""
write_manifest

if [[ "$NO_TMUX" -eq 1 ]]; then
  set_worker_status "$WORKER_ID" "RUNNING"
  log_warn "Spawned without tmux (--no-tmux). Launch the agent manually in ${WORKTREE_PATH}"
  echo "$WORKER_ID"
  exit 0
fi

need_cmd tmux
ensure_tmux_session "$TMUX_SESSION"

# shellcheck disable=SC1090
source "$ADAPTER_FILE"
launch_cmd="$(adapter_launch_command "$WORKTREE_PATH" "${CREW_PATH}/task.md" "${CREW_PATH}/worker.log" "$CREW_PATH")"

# Open a new window named after the worker (more reliable than split for many workers)
window_name="$(printf '%s' "$WORKER_ID" | cut -c1-20)"
# tmux new-window returns nothing useful for pane id; query afterwards.
tmux new-window -t "${TMUX_SESSION}" -n "$window_name" -c "$WORKTREE_PATH" \
  "bash -lc $(printf '%q' "$launch_cmd")"

# Resolve pane id for the new window
PANE_ID="$(tmux list-panes -t "${TMUX_SESSION}:${window_name}" -F '#{pane_id}' 2>/dev/null | head -n1 || true)"
if [[ -z "$PANE_ID" ]]; then
  # Fallback: most recently created pane in the session
  PANE_ID="$(tmux list-panes -t "${TMUX_SESSION}" -F '#{pane_id} #{pane_start}' 2>/dev/null | sort -k2 -n | tail -n1 | awk '{print $1}')"
fi

STATUS="RUNNING"
STARTED_AT="$(_ts)"
write_manifest
# Re-apply pane id after write_manifest (uses env PANE_ID)
json_set_string "$(worker_manifest "$WORKER_ID")" "pane_id" "${PANE_ID:-}"
json_set_string "$(worker_manifest "$WORKER_ID")" "tmux_session" "$TMUX_SESSION"
json_set_string "$(worker_manifest "$WORKER_ID")" "worktree" "$WORKTREE_PATH"
json_set_string "$(worker_manifest "$WORKER_ID")" "branch" "$BRANCH"
json_set_string "$(worker_manifest "$WORKER_ID")" "status" "RUNNING"
json_set_string "$(worker_manifest "$WORKER_ID")" "started_at" "$STARTED_AT"

log_event "worker_running" "worker=${WORKER_ID} pane=${PANE_ID:-unknown} session=${TMUX_SESSION}"
log_info "Worker ${WORKER_ID} is RUNNING (tmux attach -t ${TMUX_SESSION})"

# Print id for scripting
echo "$WORKER_ID"
