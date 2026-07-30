#!/usr/bin/env bash
# lib.sh — shared helpers for agent-distro scripts (bash 3.2+ / macOS compatible)
# shellcheck disable=SC2034

set -euo pipefail

# Resolve repo root from any script under scripts/
# BASH_SOURCE is reliable under bash; fall back when sourced from other shells.
_LIB_SRC="${BASH_SOURCE[0]:-$0}"
_LIB_DIR="$(cd "$(dirname "${_LIB_SRC}")" && pwd)"
ROOT_DIR="$(cd "${_LIB_DIR}/.." && pwd)"
ORCH_DIR="${ROOT_DIR}/.orchestrator"
CREW_DIR="${ORCH_DIR}/crew"
LOG_DIR="${ORCH_DIR}/logs"
INBOX_DIR="${ORCH_DIR}/inbox"
WORKTREE_ROOT="${ORCH_DIR}/worktrees"
ADAPTERS_DIR="${ROOT_DIR}/adapters"
SKILLS_DIR="${ROOT_DIR}/skills"
TEMPLATES_DIR="${ROOT_DIR}/templates"

# Defaults (overridable via .orchestrator/config.local.env)
DEFAULT_ADAPTER="${DEFAULT_ADAPTER:-generic}"
DEFAULT_BASE_BRANCH="${DEFAULT_BASE_BRANCH:-}"
TMUX_SESSION_PREFIX="${TMUX_SESSION_PREFIX:-agent-crew}"
WATCH_INTERVAL_SECS="${WATCH_INTERVAL_SECS:-5}"
WORKER_IDLE_TIMEOUT_SECS="${WORKER_IDLE_TIMEOUT_SECS:-0}" # 0 = disabled

if [[ -f "${ORCH_DIR}/config.local.env" ]]; then
  # shellcheck disable=SC1091
  source "${ORCH_DIR}/config.local.env"
fi

# ── logging ──────────────────────────────────────────────────────────────────

_ts() { date -u +"%Y-%m-%dT%H:%M:%SZ"; }

log() {
  local level="$1"; shift
  local msg="$*"
  local line
  line="$(_ts) [${level}] ${msg}"
  printf '%s\n' "$line" >&2
  mkdir -p "${LOG_DIR}"
  printf '%s\n' "$line" >> "${LOG_DIR}/orchestrator.log"
}

log_info()  { log "INFO"  "$*"; }
log_warn()  { log "WARN"  "$*"; }
log_error() { log "ERROR" "$*"; }
log_event() {
  # Structured event log for the watcher / lead agent
  local event="$1"; shift
  local line
  line="$(_ts) event=${event} $*"
  mkdir -p "${LOG_DIR}"
  printf '%s\n' "$line" >> "${LOG_DIR}/events.log"
  printf '%s\n' "$line" >&2
}

die() { log_error "$*"; exit 1; }

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Missing required command: $1"
}

# ── ids / paths ──────────────────────────────────────────────────────────────

generate_worker_id() {
  local stamp rand
  stamp="$(date -u +"%Y%m%d-%H%M%S")"
  # Prefer od (portable); fall back to pid.
  rand="$(od -An -N2 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')"
  if [[ -z "$rand" || "${#rand}" -lt 4 ]]; then
    rand="$(printf '%04x' "$$")"
  fi
  printf 'w-%s-%s\n' "$stamp" "$rand"
}

worker_dir() {
  printf '%s/%s\n' "${CREW_DIR}" "$1"
}

worker_manifest() {
  printf '%s/%s/manifest.json\n' "${CREW_DIR}" "$1"
}

worker_worktree() {
  printf '%s/%s\n' "${WORKTREE_ROOT}" "$1"
}

ensure_orch_dirs() {
  mkdir -p "${CREW_DIR}" "${LOG_DIR}" "${INBOX_DIR}" "${WORKTREE_ROOT}"
}

# ── JSON helpers (no jq required) ────────────────────────────────────────────

json_escape() {
  # Escape a string for inclusion in a JSON string value.
  local s="${1-}"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\r'/\\r}"
  s="${s//$'\t'/\\t}"
  printf '%s' "$s"
}

# Read a top-level JSON string/number/bool/null field from a file.
# Usage: json_get FILE KEY
# Returns empty string if missing. Does not support nested objects/arrays.
json_get() {
  local file="$1" key="$2"
  [[ -f "$file" ]] || return 0
  # Match "key": "value" | number | true|false|null
  local line
  line="$(grep -E "\"${key}\"[[:space:]]*:" "$file" 2>/dev/null | head -n1 || true)"
  [[ -n "$line" ]] || return 0

  # String value
  if printf '%s' "$line" | grep -qE "\"${key}\"[[:space:]]*:[[:space:]]*\""; then
    printf '%s' "$line" \
      | sed -E "s/.*\"${key}\"[[:space:]]*:[[:space:]]*\"(([^\"]|\\\\.)*)\".*/\1/" \
      | sed -e 's/\\n/\n/g' -e 's/\\t/\t/g' -e 's/\\"/"/g' -e 's/\\\\/\\/g'
    return 0
  fi

  # Bare value
  printf '%s' "$line" \
    | sed -E "s/.*\"${key}\"[[:space:]]*:[[:space:]]*([^,}\"]+).*/\1/" \
    | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//'
}

# Set/replace a top-level string field in a flat-ish JSON object file.
# Rewrites the whole manifest via write_manifest helpers preferred; this is a
# lightweight in-place status updater.
json_set_string() {
  local file="$1" key="$2" value="$3"
  local esc tmp
  esc="$(json_escape "$value")"
  tmp="${file}.tmp.$$"
  if [[ ! -f "$file" ]]; then
    printf '{\n  "%s": "%s"\n}\n' "$key" "$esc" > "$tmp"
    mv "$tmp" "$file"
    return 0
  fi
  if grep -qE "\"${key}\"[[:space:]]*:" "$file"; then
    sed -E "s/(\"${key}\"[[:space:]]*:[[:space:]]*)\"(([^\"]|\\\\.)*)\"/\1\"${esc}\"/" "$file" > "$tmp"
  else
    # Insert before final closing brace
    sed -E "\$s/}/,\n  \"${key}\": \"${esc}\"\n}/" "$file" > "$tmp"
  fi
  mv "$tmp" "$file"
}

# ── git helpers ──────────────────────────────────────────────────────────────

git_repo_root() {
  git -C "${ROOT_DIR}" rev-parse --show-toplevel 2>/dev/null \
    || die "Not inside a git repository. Run from a cloned project with git init, or nest this distro inside a repo."
}

detect_base_branch() {
  if [[ -n "${DEFAULT_BASE_BRANCH}" ]]; then
    printf '%s\n' "${DEFAULT_BASE_BRANCH}"
    return 0
  fi
  local root
  root="$(git_repo_root)"
  if ! git -C "$root" rev-parse --verify HEAD >/dev/null 2>&1; then
    die "Repository has no commits yet. Create an initial commit before spawning workers."
  fi
  if git -C "$root" show-ref --verify --quiet refs/heads/main; then
    echo "main"
  elif git -C "$root" show-ref --verify --quiet refs/heads/master; then
    echo "master"
  else
    git -C "$root" rev-parse --abbrev-ref HEAD
  fi
}

# ── tmux helpers ─────────────────────────────────────────────────────────────

tmux_session_name() {
  # One tmux session per host repo so panes stay grouped.
  local repo leaf
  repo="$(git_repo_root 2>/dev/null || echo "$ROOT_DIR")"
  # BSD tr treats some char-class ranges oddly; keep alnum only, squeeze.
  leaf="$(basename "$repo" | tr -cs 'A-Za-z0-9' '-' | sed -e 's/^-//' -e 's/-$//')"
  [[ -n "$leaf" ]] || leaf="repo"
  printf '%s-%s\n' "${TMUX_SESSION_PREFIX}" "$leaf"
}

tmux_session_exists() {
  tmux has-session -t "$1" 2>/dev/null
}

ensure_tmux_session() {
  local session="$1"
  if ! tmux_session_exists "$session"; then
    # Detached session with a harmless holding pane
    tmux new-session -d -s "$session" -n "lead" "bash -lc 'echo \"[agent-distro] lead session ready\"; exec bash'"
    log_info "Created tmux session: ${session}"
  fi
}

pane_alive() {
  local pane_id="${1-}"
  [[ -n "$pane_id" ]] || return 1
  tmux list-panes -a -F '#{pane_id}' 2>/dev/null | grep -qx "$pane_id"
}

# ── lifecycle ────────────────────────────────────────────────────────────────

VALID_STATUSES="PENDING SPAWNING RUNNING DONE BLOCKED FAILED"

is_valid_status() {
  case " $VALID_STATUSES " in
    *" $1 "*) return 0 ;;
    *) return 1 ;;
  esac
}

is_terminal_status() {
  case "$1" in
    DONE|FAILED) return 0 ;;
    *) return 1 ;;
  esac
}

# Write a full worker manifest. Callers pass env-style vars.
write_manifest() {
  local id="${WORKER_ID:?}"
  local dir
  dir="$(worker_dir "$id")"
  mkdir -p "$dir"

  local task_type="${TASK_TYPE:-ship}"
  local status="${STATUS:-PENDING}"
  local adapter="${ADAPTER:-$DEFAULT_ADAPTER}"
  local title="${TITLE:-}"
  local branch="${BRANCH:-}"
  local base_branch="${BASE_BRANCH:-}"
  local worktree="${WORKTREE_PATH:-}"
  local pane_id="${PANE_ID:-}"
  local tmux_session="${TMUX_SESSION:-}"
  local created_at="${CREATED_AT:-$(_ts)}"
  local updated_at="$(_ts)"
  local started_at="${STARTED_AT:-}"
  local finished_at="${FINISHED_AT:-}"
  local task_file="${TASK_FILE:-task.md}"
  local output_file="${OUTPUT_FILE:-output.md}"
  local log_file="${LOG_FILE:-worker.log}"
  local error_message="${ERROR_MESSAGE:-}"
  local pid="${WORKER_PID:-}"
  local goal="${GOAL:-}"

  cat > "${dir}/manifest.json" <<EOF
{
  "id": "$(json_escape "$id")",
  "title": "$(json_escape "$title")",
  "goal": "$(json_escape "$goal")",
  "task_type": "$(json_escape "$task_type")",
  "status": "$(json_escape "$status")",
  "adapter": "$(json_escape "$adapter")",
  "branch": "$(json_escape "$branch")",
  "base_branch": "$(json_escape "$base_branch")",
  "worktree": "$(json_escape "$worktree")",
  "tmux_session": "$(json_escape "$tmux_session")",
  "pane_id": "$(json_escape "$pane_id")",
  "pid": "$(json_escape "$pid")",
  "task_file": "$(json_escape "$task_file")",
  "output_file": "$(json_escape "$output_file")",
  "log_file": "$(json_escape "$log_file")",
  "created_at": "$(json_escape "$created_at")",
  "updated_at": "$(json_escape "$updated_at")",
  "started_at": "$(json_escape "$started_at")",
  "finished_at": "$(json_escape "$finished_at")",
  "error_message": "$(json_escape "$error_message")",
  "schema_version": "1"
}
EOF
}

set_worker_status() {
  local id="$1"
  local status="$2"
  local err="${3-}"
  is_valid_status "$status" || die "Invalid status: $status"

  local mf
  mf="$(worker_manifest "$id")"
  [[ -f "$mf" ]] || die "No manifest for worker: $id"

  json_set_string "$mf" "status" "$status"
  json_set_string "$mf" "updated_at" "$(_ts)"

  case "$status" in
    RUNNING)
      local started
      started="$(json_get "$mf" "started_at")"
      if [[ -z "$started" || "$started" == "null" ]]; then
        json_set_string "$mf" "started_at" "$(_ts)"
      fi
      ;;
    DONE|FAILED|BLOCKED)
      if [[ "$status" == "DONE" || "$status" == "FAILED" ]]; then
        json_set_string "$mf" "finished_at" "$(_ts)"
      fi
      ;;
  esac

  if [[ -n "$err" ]]; then
    json_set_string "$mf" "error_message" "$err"
  fi

  log_event "status_change" "worker=${id} status=${status}"
}

list_worker_ids() {
  ensure_orch_dirs
  local d
  shopt -s nullglob 2>/dev/null || true
  for d in "${CREW_DIR}"/w-*; do
    [[ -d "$d" ]] || continue
    [[ -f "${d}/manifest.json" ]] || continue
    basename "$d"
  done | sort
  shopt -u nullglob 2>/dev/null || true
}

# Detect DONE/BLOCKED/FAILED signals from the worker filesystem protocol.
# Workers (or adapters) write these marker files under the crew dir:
#   status.done | status.blocked | status.failed | output.md with front matter
detect_worker_signal() {
  local id="$1"
  local dir
  dir="$(worker_dir "$id")"

  if [[ -f "${dir}/status.done" ]]; then
    echo "DONE"
    return 0
  fi
  if [[ -f "${dir}/status.failed" ]]; then
    echo "FAILED"
    return 0
  fi
  if [[ -f "${dir}/status.blocked" ]]; then
    echo "BLOCKED"
    return 0
  fi

  # output.md may declare status in a simple header line: Status: DONE
  if [[ -f "${dir}/output.md" ]]; then
    local hdr
    hdr="$(grep -iE '^status:[[:space:]]*' "${dir}/output.md" 2>/dev/null | head -n1 || true)"
    if [[ -n "$hdr" ]]; then
      local s
      s="$(printf '%s' "$hdr" | sed -E 's/^[Ss]tatus:[[:space:]]*//' | tr '[:lower:]' '[:upper:]' | tr -d '[:space:]')"
      case "$s" in
        DONE|FAILED|BLOCKED) echo "$s"; return 0 ;;
      esac
    fi
  fi

  return 1
}
