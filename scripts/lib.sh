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

die() {
  # Prefer a single clear stderr line for humans; also log if dirs exist.
  local msg="$*"
  if [[ -d "${LOG_DIR:-}" ]] || mkdir -p "${LOG_DIR:-/tmp}" 2>/dev/null; then
    log_error "$msg"
  else
    printf 'ERROR: %s\n' "$msg" >&2
  fi
  exit 1
}

need_cmd() {
  local cmd="$1"
  local hint="${2-}"
  if ! command -v "$cmd" >/dev/null 2>&1; then
    if [[ -n "$hint" ]]; then
      die "Missing required command: ${cmd}. ${hint}"
    fi
    die "Missing required command: ${cmd}"
  fi
}

# Fail with a multi-line prerequisite error (title + details on stderr).
die_prereq() {
  local title="$1"
  shift
  log_error "$title"
  local line
  for line in "$@"; do
    printf '       %s\n' "$line" >&2
  done
  exit 1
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
# Pure bash line rewrite — avoids sed delimiter clashes with paths ("/Users/...").
json_set_string() {
  local file="$1" key="$2" value="$3"
  local esc tmp found indent comma line
  esc="$(json_escape "$value")"
  tmp="${file}.tmp.$$"
  found=0

  if [[ ! -f "$file" ]]; then
    printf '{\n  "%s": "%s"\n}\n' "$key" "$esc" > "$tmp"
    mv "$tmp" "$file"
    return 0
  fi

  : > "$tmp"
  while IFS= read -r line || [[ -n "${line}" ]]; do
    if printf '%s\n' "$line" | grep -qE "\"${key}\"[[:space:]]*:"; then
      indent="$(printf '%s' "$line" | sed -E 's/^([[:space:]]*).*/\1/')"
      comma=""
      if printf '%s' "$line" | grep -qE ',[[:space:]]*$'; then
        comma=","
      fi
      printf '%s"%s": "%s"%s\n' "$indent" "$key" "$esc" "$comma" >> "$tmp"
      found=1
    else
      printf '%s\n' "$line" >> "$tmp"
    fi
  done < "$file"

  if [[ "$found" -eq 0 ]]; then
    # Rebuild: all non-closing lines, ensure trailing comma on last field, append key, close.
    local tmp2="${file}.tmp2.$$" body_line last_field=""
    : > "$tmp2"
    printf '{\n' >> "$tmp2"
    while IFS= read -r line || [[ -n "${line}" ]]; do
      # skip bare braces / empty lines
      stripped="$(printf '%s' "$line" | tr -d '[:space:]')"
      if [[ -z "$stripped" || "$stripped" == "{" || "$stripped" == "}" ]]; then
        continue
      fi
      body_line="$(printf '%s' "$line" | sed -e 's/,[[:space:]]*$//')"
      if [[ -n "$last_field" ]]; then
        printf '%s,\n' "$last_field" >> "$tmp2"
      fi
      last_field="$body_line"
    done < "$file"
    if [[ -n "$last_field" ]]; then
      printf '%s,\n' "$last_field" >> "$tmp2"
    fi
    printf '  "%s": "%s"\n}\n' "$key" "$esc" >> "$tmp2"
    mv "$tmp2" "$tmp"
  fi

  mv "$tmp" "$file"
}

# ── git helpers ──────────────────────────────────────────────────────────────

git_repo_root() {
  local root
  if ! root="$(git -C "${ROOT_DIR}" rev-parse --show-toplevel 2>/dev/null)"; then
    die_prereq "Not inside a git repository." \
      "Agent Distro must run from a git project root (or nested path)." \
      "Fix: cd into your project, or run: git init && git add -A && git commit -m 'init'"
  fi
  printf '%s\n' "$root"
}

require_git_ready() {
  # Validates git is installed, repo exists, and HEAD is resolvable.
  need_cmd git "Install git (https://git-scm.com/) and ensure it is on PATH."
  local root
  root="$(git_repo_root)"
  if ! git -C "$root" rev-parse --verify HEAD >/dev/null 2>&1; then
    die_prereq "Git repository has no commits yet." \
      "Worktrees need a base revision to fork from." \
      "Fix: git add -A && git commit -m 'init'"
  fi
  printf '%s\n' "$root"
}

# Returns 0 if the main working tree has no uncommitted changes.
# Usage: git_worktree_is_clean [repo_root]
git_worktree_is_clean() {
  local root="${1:-}"
  [[ -n "$root" ]] || root="$(git_repo_root)"
  local dirty
  dirty="$(git -C "$root" status --porcelain 2>/dev/null || true)"
  [[ -z "$dirty" ]]
}

# Exit with a clear error if the repo working tree is dirty.
# Skips the check when ALLOW_DIRTY_WORKTREE=1 (env) for advanced use.
require_clean_worktree() {
  local root="${1:-}"
  [[ -n "$root" ]] || root="$(git_repo_root)"

  if [[ "${ALLOW_DIRTY_WORKTREE:-0}" == "1" ]]; then
    log_warn "Skipping dirty-worktree check (ALLOW_DIRTY_WORKTREE=1)"
    return 0
  fi

  local dirty
  dirty="$(git -C "$root" status --porcelain 2>/dev/null || true)"
  if [[ -n "$dirty" ]]; then
    log_error "Git working tree is not clean. Refusing to create a worker worktree."
    printf '       Uncommitted changes in %s:\n' "$root" >&2
    printf '%s\n' "$dirty" | head -n 30 | sed 's/^/         /' >&2
    local count
    count="$(printf '%s\n' "$dirty" | wc -l | tr -d ' ')"
    if [[ "$count" -gt 30 ]]; then
      printf '         … and %s more lines (git status)\n' "$((count - 30))" >&2
    fi
    printf '       Fix: commit or stash your changes, then retry.\n' >&2
    printf '       Override (not recommended): ALLOW_DIRTY_WORKTREE=1 %s …\n' \
      "$(basename "${0:-spawn-worker.sh}")" >&2
    exit 1
  fi
  log_info "Git working tree is clean"
}

detect_base_branch() {
  if [[ -n "${DEFAULT_BASE_BRANCH}" ]]; then
    printf '%s\n' "${DEFAULT_BASE_BRANCH}"
    return 0
  fi
  local root
  root="$(git_repo_root)"
  if ! git -C "$root" rev-parse --verify HEAD >/dev/null 2>&1; then
    die_prereq "Repository has no commits yet." \
      "Create an initial commit before spawning workers." \
      "Fix: git add -A && git commit -m 'init'"
  fi
  if git -C "$root" show-ref --verify --quiet refs/heads/main; then
    echo "main"
  elif git -C "$root" show-ref --verify --quiet refs/heads/master; then
    echo "master"
  else
    git -C "$root" rev-parse --abbrev-ref HEAD
  fi
}

require_base_branch() {
  local root="$1"
  local branch="$2"
  if ! git -C "$root" rev-parse --verify "$branch" >/dev/null 2>&1; then
    die_prereq "Base branch not found: ${branch}" \
      "Choose an existing branch with --base <branch>." \
      "Tip: git branch -a"
  fi
  # Ensure it resolves to a commit (not a dangling ref)
  if ! git -C "$root" rev-parse --verify "${branch}^{commit}" >/dev/null 2>&1; then
    die_prereq "Base ref '${branch}' does not point at a commit." \
      "Fix the ref or pass --base HEAD after creating a commit."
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

# Ensure the tmux server is reachable and the crew session exists.
# Starts a detached session when missing (which also starts the server).
# On failure, exits with a clear prerequisite error.
ensure_tmux_session() {
  local session="$1"

  need_cmd tmux "Install tmux (e.g. brew install tmux / apt install tmux)."

  # Probe the server. `tmux list-sessions` fails when no server is running;
  # that is fine — we will create one via new-session.
  if ! tmux list-sessions >/dev/null 2>&1; then
    log_info "No tmux server running; starting one with session '${session}'"
  fi

  if tmux_session_exists "$session"; then
    log_info "tmux session already running: ${session}"
    return 0
  fi

  local err
  if ! err="$(tmux new-session -d -s "$session" -n "lead" \
      "bash -lc 'echo \"[agent-distro] lead session ready\"; exec bash'" 2>&1)"; then
    die_prereq "Failed to start tmux session '${session}'." \
      "${err:-tmux new-session failed}" \
      "Is TMUX_TMPDIR writable? Try: tmux kill-server && retry." \
      "Or spawn without a pane: --no-tmux"
  fi

  if ! tmux_session_exists "$session"; then
    die_prereq "tmux session '${session}' was not created." \
      "Check tmux permissions and socket path (echo \$TMUX_TMPDIR)." \
      "Or spawn without a pane: --no-tmux"
  fi

  log_info "Created tmux session: ${session}"
}

# Validate tmux is usable and ensure the crew session exists.
# Call before any worker pane launch. No-op side effect: may start tmux.
require_tmux_ready() {
  local session="${1:-}"
  [[ -n "$session" ]] || session="$(tmux_session_name)"
  ensure_tmux_session "$session"
  printf '%s\n' "$session"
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
