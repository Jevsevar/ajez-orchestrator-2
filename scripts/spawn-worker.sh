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
#   --allow-dirty         Allow spawn when the git worktree has local changes
#   --dry-run             Print plan, write nothing
#   -h, --help            Show help
#
# Prerequisites (fail fast with clear errors):
#   - git installed, repo present, HEAD exists
#   - working tree clean (unless --allow-dirty / ALLOW_DIRTY_WORKTREE=1)
#   - tmux installed and session started (unless --no-tmux)
#   - adapter file exists; task source provided
#
# On success always creates:
#   .orchestrator/crew/<id>/manifest.json  (PENDING → SPAWNING → RUNNING)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib.sh"

usage() {
  sed -n '2,28p' "$0" | sed 's/^# \?//'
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
ALLOW_DIRTY=0

# Cleanup bookkeeping — set as resources are created so ERR trap can unwind.
_SPAWN_CREW_PATH=""
_SPAWN_WORKTREE_PATH=""
_SPAWN_BRANCH=""
_SPAWN_REPO_ROOT=""
_SPAWN_MANIFEST_WRITTEN=0
_SPAWN_WORKTREE_ADDED=0
_SPAWN_SUCCEEDED=0

spawn_fail() {
  # Mark the worker FAILED if we already wrote a manifest, then exit.
  local msg="$*"
  log_error "$msg"
  if [[ "${_SPAWN_MANIFEST_WRITTEN}" -eq 1 && -n "${WORKER_ID}" ]]; then
    set_worker_status "$WORKER_ID" "FAILED" "$msg" 2>/dev/null || true
    log_event "worker_failed" "worker=${WORKER_ID} reason=spawn_error"
  fi
  exit 1
}

spawn_cleanup_on_err() {
  # ERR trap: best-effort rollback of partial spawn (not used after success).
  local ec=$?
  [[ "${_SPAWN_SUCCEEDED}" -eq 1 ]] && return 0
  [[ $ec -eq 0 ]] && return 0

  log_error "Spawn aborted (exit ${ec}); attempting cleanup"

  if [[ "${_SPAWN_WORKTREE_ADDED}" -eq 1 && -n "${_SPAWN_WORKTREE_PATH}" && -n "${_SPAWN_REPO_ROOT}" ]]; then
    git -C "${_SPAWN_REPO_ROOT}" worktree remove --force "${_SPAWN_WORKTREE_PATH}" 2>/dev/null || true
    if [[ -n "${_SPAWN_BRANCH}" ]]; then
      git -C "${_SPAWN_REPO_ROOT}" branch -D "${_SPAWN_BRANCH}" 2>/dev/null || true
    fi
    _SPAWN_WORKTREE_ADDED=0
  fi

  if [[ "${_SPAWN_MANIFEST_WRITTEN}" -eq 1 && -n "${WORKER_ID}" ]]; then
    set_worker_status "$WORKER_ID" "FAILED" "spawn aborted (exit ${ec})" 2>/dev/null || true
    log_event "worker_failed" "worker=${WORKER_ID} reason=spawn_aborted exit=${ec}"
  fi
}

trap spawn_cleanup_on_err ERR

while [[ $# -gt 0 ]]; do
  case "$1" in
    --title)       TITLE="${2-}"; shift 2 ;;
    --type)        TASK_TYPE="${2-}"; shift 2 ;;
    --task)        TASK_PATH="${2-}"; shift 2 ;;
    --goal)        GOAL="${2-}"; shift 2 ;;
    --adapter)     ADAPTER="${2-}"; shift 2 ;;
    --base)        BASE_BRANCH="${2-}"; shift 2 ;;
    --branch)      BRANCH="${2-}"; shift 2 ;;
    --id)          WORKER_ID="${2-}"; shift 2 ;;
    --no-tmux)     NO_TMUX=1; shift ;;
    --allow-dirty) ALLOW_DIRTY=1; shift ;;
    --dry-run)     DRY_RUN=1; shift ;;
    -h|--help)     usage 0 ;;
    *) die "Unknown argument: $1 (try --help)" ;;
  esac
done

# ── Argument validation (clear, immediate) ───────────────────────────────────

if [[ -z "$TITLE" ]]; then
  die_prereq "Missing required flag: --title" \
    "Example: ./scripts/spawn-worker.sh --title \"Fix login bug\" --type ship --goal \"…\""
fi

case "$TASK_TYPE" in
  ship|scout) ;;
  *)
    die_prereq "Invalid --type '${TASK_TYPE}'" \
      "Allowed values: ship, scout" \
      "  ship  — deliver code changes on a worker branch" \
      "  scout — investigation report only"
    ;;
esac

if [[ -z "$TASK_PATH" && -z "$GOAL" ]]; then
  die_prereq "No task content provided." \
    "Pass --goal \"…\" and/or --task path/to/brief.md" \
    "Example: --type scout --goal \"Map the auth middleware\""
fi

if [[ -n "$TASK_PATH" && ! -f "$TASK_PATH" ]]; then
  die_prereq "Task file not found: ${TASK_PATH}" \
    "Check the path, or omit --task and pass --goal instead."
fi

if [[ -z "$ADAPTER" ]]; then
  die_prereq "Adapter name is empty." \
    "Set DEFAULT_ADAPTER in .orchestrator/config.local.env or pass --adapter NAME"
fi

ADAPTER_FILE="${ADAPTERS_DIR}/${ADAPTER}.sh"
if [[ ! -f "$ADAPTER_FILE" ]]; then
  local_available=""
  if [[ -d "$ADAPTERS_DIR" ]]; then
    local_available="$(find "$ADAPTERS_DIR" -maxdepth 1 -name '*.sh' -exec basename {} .sh \; 2>/dev/null | sort | tr '\n' ' ')"
  fi
  die_prereq "Unknown adapter '${ADAPTER}'." \
    "Expected file: ${ADAPTER_FILE}" \
    "Available: ${local_available:-none}" \
    "Fix: pass --adapter claude-code|generic, or add adapters/${ADAPTER}.sh"
fi

# ── Prerequisites: git ───────────────────────────────────────────────────────

log_info "Checking prerequisites…"
REPO_ROOT="$(require_git_ready)"
_SPAWN_REPO_ROOT="$REPO_ROOT"

if [[ "$ALLOW_DIRTY" -eq 1 ]]; then
  ALLOW_DIRTY_WORKTREE=1
fi
require_clean_worktree "$REPO_ROOT"

ensure_orch_dirs || die_prereq "Failed to create .orchestrator state directories." \
  "Check permissions on ${ORCH_DIR}"

# ── Prerequisites: tmux (start session if needed) ────────────────────────────

TMUX_SESSION="$(tmux_session_name)"
if [[ "$NO_TMUX" -eq 0 ]]; then
  if ! TMUX_SESSION="$(require_tmux_ready "$TMUX_SESSION")"; then
    # require_tmux_ready already died with a message; defensive
    die_prereq "tmux is not ready." \
      "Install tmux, or re-run with --no-tmux to skip pane launch."
  fi
else
  log_info "Skipping tmux prerequisite (--no-tmux)"
fi

# ── Identity / paths ─────────────────────────────────────────────────────────

if [[ -z "$WORKER_ID" ]]; then
  WORKER_ID="$(generate_worker_id)"
fi

# Conservative id charset — keeps paths and tmux window names safe
if ! printf '%s' "$WORKER_ID" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]*$'; then
  die_prereq "Invalid --id '${WORKER_ID}'." \
    "Use letters, digits, dot, underscore, hyphen; must start alphanumeric."
fi

CREW_PATH="$(worker_dir "$WORKER_ID")"
_SPAWN_CREW_PATH="$CREW_PATH"

if [[ -e "$CREW_PATH" ]]; then
  die_prereq "Worker already exists: ${WORKER_ID}" \
    "Path: ${CREW_PATH}" \
    "Pick a new --id, or remove the old crew dir after collecting output."
fi

if [[ -z "$BASE_BRANCH" ]]; then
  BASE_BRANCH="$(detect_base_branch)"
fi
require_base_branch "$REPO_ROOT" "$BASE_BRANCH"

if [[ -z "$BRANCH" ]]; then
  slug="$(printf '%s' "$TITLE" | tr '[:upper:]' '[:lower:]' | tr -cs 'a-z0-9' '-' | sed -e 's/^-//' -e 's/-$//' | cut -c1-40)"
  [[ -n "$slug" ]] || slug="task"
  BRANCH="crew/${WORKER_ID}-${slug}"
fi

if git -C "$REPO_ROOT" show-ref --verify --quiet "refs/heads/${BRANCH}"; then
  die_prereq "Branch already exists: ${BRANCH}" \
    "Pass a unique --branch name, or delete the old branch after merging."
fi

WORKTREE_PATH="$(worker_worktree "$WORKER_ID")"
if [[ -e "$WORKTREE_PATH" ]]; then
  die_prereq "Worktree path already exists: ${WORKTREE_PATH}" \
    "Remove it with: git worktree remove --force ${WORKTREE_PATH}" \
    "Or: rm -rf ${WORKTREE_PATH} && git worktree prune"
fi

log_info "Planning worker ${WORKER_ID}"
log_info "  title=${TITLE}"
log_info "  type=${TASK_TYPE} adapter=${ADAPTER}"
log_info "  base=${BASE_BRANCH} branch=${BRANCH}"
log_info "  worktree=${WORKTREE_PATH}"
log_info "  tmux_session=${TMUX_SESSION} no_tmux=${NO_TMUX}"

if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "DRY RUN — would spawn ${WORKER_ID}"
  echo "  crew_dir=${CREW_PATH}"
  echo "  manifest=${CREW_PATH}/manifest.json"
  echo "  worktree=${WORKTREE_PATH}"
  echo "  branch=${BRANCH} (from ${BASE_BRANCH})"
  echo "  tmux=${TMUX_SESSION} (skip=${NO_TMUX})"
  _SPAWN_SUCCEEDED=1
  exit 0
fi

# ── Create crew dir + initial PENDING manifest (before heavier work) ─────────

if ! mkdir -p "$CREW_PATH"; then
  die_prereq "Failed to create crew directory: ${CREW_PATH}" \
    "Check permissions under ${CREW_DIR}"
fi

STATUS="PENDING"
CREATED_AT="$(_ts)"
TASK_FILE="task.md"
OUTPUT_FILE="output.md"
LOG_FILE="worker.log"
STARTED_AT=""
FINISHED_AT=""
ERROR_MESSAGE=""
PANE_ID=""
WORKTREE_PATH_FOR_MF=""  # filled after worktree add
# write_manifest reads WORKTREE_PATH from env — keep empty until created
_SAVED_WT="$WORKTREE_PATH"
WORKTREE_PATH=""
if ! write_manifest; then
  rm -rf "$CREW_PATH" 2>/dev/null || true
  die_prereq "Failed to write initial manifest.json for ${WORKER_ID}" \
    "Target: $(worker_manifest "$WORKER_ID")"
fi
WORKTREE_PATH="$_SAVED_WT"
_SPAWN_MANIFEST_WRITTEN=1
log_event "worker_created" "worker=${WORKER_ID} type=${TASK_TYPE} status=PENDING"
log_info "Created ${CREW_PATH}/manifest.json (status=PENDING)"

# ── SPAWNING ─────────────────────────────────────────────────────────────────

set_worker_status "$WORKER_ID" "SPAWNING" || spawn_fail "Could not update status to SPAWNING"

# Materialize task.md
if [[ -n "$TASK_PATH" ]]; then
  if ! cp "$TASK_PATH" "${CREW_PATH}/task.md"; then
    spawn_fail "Failed to copy task file from ${TASK_PATH}"
  fi
else
  local_template="${TEMPLATES_DIR}/task-${TASK_TYPE}.md"
  if [[ -f "$local_template" ]]; then
    # Escape sed replacement delimiters in user text
    _sed_escape() { printf '%s' "$1" | sed -e 's/[\/&|]/g'; }
    if ! sed \
      -e "s|{{TITLE}}|$(_sed_escape "$TITLE")|g" \
      -e "s|{{GOAL}}|$(_sed_escape "$GOAL")|g" \
      -e "s|{{WORKER_ID}}|$(_sed_escape "$WORKER_ID")|g" \
      -e "s|{{TASK_TYPE}}|$(_sed_escape "$TASK_TYPE")|g" \
      -e "s|{{BRANCH}}|$(_sed_escape "$BRANCH")|g" \
      "$local_template" > "${CREW_PATH}/task.md"; then
      spawn_fail "Failed to render task template ${local_template}"
    fi
  else
    cat > "${CREW_PATH}/task.md" <<EOF || spawn_fail "Failed to write task.md"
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

cat >> "${CREW_PATH}/task.md" <<EOF || spawn_fail "Failed to append worker protocol to task.md"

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

# ── git worktree ─────────────────────────────────────────────────────────────

# Re-check cleanliness immediately before worktree add (race with other writers)
require_clean_worktree "$REPO_ROOT"

log_info "Creating worktree at ${WORKTREE_PATH} (branch ${BRANCH} from ${BASE_BRANCH})"
wt_err=""
if ! wt_err="$(git -C "$REPO_ROOT" worktree add -b "$BRANCH" "$WORKTREE_PATH" "$BASE_BRANCH" 2>&1)"; then
  spawn_fail "git worktree add failed: ${wt_err}"
fi
_SPAWN_WORKTREE_PATH="$WORKTREE_PATH"
_SPAWN_BRANCH="$BRANCH"
_SPAWN_WORKTREE_ADDED=1

if [[ ! -d "$WORKTREE_PATH" ]]; then
  spawn_fail "Worktree path missing after git worktree add: ${WORKTREE_PATH}"
fi

cat > "${WORKTREE_PATH}/WORKER.md" <<EOF || spawn_fail "Failed to write WORKER.md in worktree"
# Worker ${WORKER_ID}

- Title: ${TITLE}
- Type: ${TASK_TYPE}
- Branch: ${BRANCH}
- Crew dir: ${CREW_PATH}
- Task: ${CREW_PATH}/task.md
- Output: ${CREW_PATH}/output.md

Read the task file and follow the Agent Distro worker protocol at the bottom of it.
EOF

: > "${CREW_PATH}/worker.log" || spawn_fail "Failed to create worker.log"
printf '' > "${CREW_PATH}/.spawned" || true

# Refresh manifest with worktree / branch / session now that they exist
STATUS="SPAWNING"
TMUX_SESSION="$TMUX_SESSION"
PANE_ID=""
STARTED_AT=""
write_manifest || spawn_fail "Failed to update manifest after worktree create"
json_set_string "$(worker_manifest "$WORKER_ID")" "worktree" "$WORKTREE_PATH"
json_set_string "$(worker_manifest "$WORKER_ID")" "branch" "$BRANCH"
json_set_string "$(worker_manifest "$WORKER_ID")" "base_branch" "$BASE_BRANCH"
json_set_string "$(worker_manifest "$WORKER_ID")" "tmux_session" "$TMUX_SESSION"

if [[ "$NO_TMUX" -eq 1 ]]; then
  set_worker_status "$WORKER_ID" "RUNNING" || spawn_fail "Could not set RUNNING"
  log_warn "Spawned without tmux (--no-tmux). Launch the agent manually in ${WORKTREE_PATH}"
  log_event "worker_running" "worker=${WORKER_ID} pane=none session=none mode=no-tmux"
  _SPAWN_SUCCEEDED=1
  trap - ERR
  echo "$WORKER_ID"
  exit 0
fi

# ── Launch agent in tmux ─────────────────────────────────────────────────────

# Session may have died between prereq check and now — ensure again.
ensure_tmux_session "$TMUX_SESSION" || spawn_fail "tmux session '${TMUX_SESSION}' is not available"

# shellcheck disable=SC1090
if ! source "$ADAPTER_FILE"; then
  spawn_fail "Failed to source adapter: ${ADAPTER_FILE}"
fi

if ! declare -f adapter_launch_command >/dev/null 2>&1; then
  spawn_fail "Adapter '${ADAPTER}' does not define adapter_launch_command()"
fi

launch_cmd="$(adapter_launch_command "$WORKTREE_PATH" "${CREW_PATH}/task.md" "${CREW_PATH}/worker.log" "$CREW_PATH")" \
  || spawn_fail "adapter_launch_command failed for adapter '${ADAPTER}'"

if [[ -z "${launch_cmd//[[:space:]]/}" ]]; then
  spawn_fail "Adapter '${ADAPTER}' returned an empty launch command"
fi

window_name="$(printf '%s' "$WORKER_ID" | cut -c1-20)"
tmux_err=""
if ! tmux_err="$(tmux new-window -t "${TMUX_SESSION}" -n "$window_name" -c "$WORKTREE_PATH" \
    "bash -lc $(printf '%q' "$launch_cmd")" 2>&1)"; then
  spawn_fail "tmux new-window failed: ${tmux_err:-unknown error}"
fi

PANE_ID="$(tmux list-panes -t "${TMUX_SESSION}:${window_name}" -F '#{pane_id}' 2>/dev/null | head -n1 || true)"
if [[ -z "$PANE_ID" ]]; then
  PANE_ID="$(tmux list-panes -t "${TMUX_SESSION}" -F '#{pane_id} #{pane_start}' 2>/dev/null | sort -k2 -n | tail -n1 | awk '{print $1}')"
fi

if [[ -z "$PANE_ID" ]]; then
  log_warn "Could not resolve tmux pane id for ${WORKER_ID}; watcher may not detect pane death"
fi

STARTED_AT="$(_ts)"
STATUS="RUNNING"
write_manifest || spawn_fail "Failed to write RUNNING manifest"
json_set_string "$(worker_manifest "$WORKER_ID")" "pane_id" "${PANE_ID:-}"
json_set_string "$(worker_manifest "$WORKER_ID")" "tmux_session" "$TMUX_SESSION"
json_set_string "$(worker_manifest "$WORKER_ID")" "worktree" "$WORKTREE_PATH"
json_set_string "$(worker_manifest "$WORKER_ID")" "branch" "$BRANCH"
json_set_string "$(worker_manifest "$WORKER_ID")" "status" "RUNNING"
json_set_string "$(worker_manifest "$WORKER_ID")" "started_at" "$STARTED_AT"
json_set_string "$(worker_manifest "$WORKER_ID")" "updated_at" "$(_ts)"

# Verify manifest landed
if [[ ! -f "$(worker_manifest "$WORKER_ID")" ]]; then
  spawn_fail "manifest.json missing after spawn: $(worker_manifest "$WORKER_ID")"
fi

log_event "worker_running" "worker=${WORKER_ID} pane=${PANE_ID:-unknown} session=${TMUX_SESSION}"
log_info "Worker ${WORKER_ID} is RUNNING (tmux attach -t ${TMUX_SESSION})"

_SPAWN_SUCCEEDED=1
trap - ERR
echo "$WORKER_ID"
