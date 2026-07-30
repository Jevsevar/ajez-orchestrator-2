#!/usr/bin/env bash
# watcher.sh — poll crew workers and advance lifecycle from filesystem signals
#
# Usage:
#   ./scripts/watcher.sh              # one-shot status scan
#   ./scripts/watcher.sh --watch      # loop forever (Ctrl-C to stop)
#   ./scripts/watcher.sh --watch --interval 3
#   ./scripts/watcher.sh --json       # machine-readable summary
#   ./scripts/watcher.sh --worker ID  # only one worker
#
# Lifecycle transitions performed here:
#   RUNNING → DONE     when status.done (or output.md Status: DONE)
#   RUNNING → BLOCKED  when status.blocked
#   RUNNING → FAILED   when status.failed, or pane died with no success signal
#   BLOCKED stays BLOCKED until lead clears the marker / sets a new status
#
# The lead agent should run this periodically (or keep --watch in a pane).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib.sh"

WATCH=0
INTERVAL="${WATCH_INTERVAL_SECS}"
JSON_OUT=0
ONLY_ID=""

usage() {
  sed -n '2,16p' "$0" | sed 's/^# \?//'
  exit 0
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --watch|-w)     WATCH=1; shift ;;
    --interval|-i)  INTERVAL="${2-}"; shift 2 ;;
    --json)         JSON_OUT=1; shift ;;
    --worker)       ONLY_ID="${2-}"; shift 2 ;;
    -h|--help)      usage ;;
    *) die "Unknown argument: $1" ;;
  esac
done

ensure_orch_dirs

scan_once() {
  local ids id mf status new_status pane session alive
  local counts_pending=0 counts_spawning=0 counts_running=0
  local counts_done=0 counts_blocked=0 counts_failed=0 counts_other=0
  local lines=()

  if [[ -n "$ONLY_ID" ]]; then
    ids="$ONLY_ID"
  else
    ids="$(list_worker_ids || true)"
  fi

  if [[ -z "${ids//[$'\n']/}" ]]; then
    if [[ "$JSON_OUT" -eq 1 ]]; then
      echo '{"workers":[],"counts":{}}'
    else
      echo "No workers under ${CREW_DIR}"
    fi
    return 0
  fi

  while IFS= read -r id; do
    [[ -n "$id" ]] || continue
    mf="$(worker_manifest "$id")"
    if [[ ! -f "$mf" ]]; then
      log_warn "Missing manifest for $id"
      continue
    fi

    status="$(json_get "$mf" "status")"
    pane="$(json_get "$mf" "pane_id")"
    session="$(json_get "$mf" "tmux_session")"
    alive="no"
    if pane_alive "$pane"; then
      alive="yes"
    fi

    new_status=""
    # Only auto-advance non-terminal states (BLOCKED is non-terminal: lead may resume)
    if [[ "$status" == "RUNNING" || "$status" == "SPAWNING" || "$status" == "BLOCKED" ]]; then
      if signal="$(detect_worker_signal "$id")"; then
        new_status="$signal"
      elif [[ "$status" == "RUNNING" || "$status" == "SPAWNING" ]]; then
        # Pane death without a success marker → FAILED
        if [[ "$alive" == "no" && -n "$pane" ]]; then
          # Give a grace moment: if status.done raced us, detect again
          sleep 0.2
          if signal="$(detect_worker_signal "$id")"; then
            new_status="$signal"
          else
            new_status="FAILED"
            set_worker_status "$id" "FAILED" "tmux pane exited without status signal"
            log_event "worker_failed" "worker=${id} reason=pane_exit"
          fi
        fi
      fi

      if [[ -n "$new_status" && "$new_status" != "$status" ]]; then
        if [[ "$new_status" != "FAILED" || "$(json_get "$mf" "status")" != "FAILED" ]]; then
          # set_worker_status for non-FAILED-already cases; FAILED may already be set above
          if [[ "$(json_get "$(worker_manifest "$id")" "status")" != "$new_status" ]]; then
            case "$new_status" in
              DONE)    set_worker_status "$id" "DONE" ;;
              BLOCKED) set_worker_status "$id" "BLOCKED" "worker requested attention" ;;
              FAILED)  set_worker_status "$id" "FAILED" "worker signaled failure" ;;
            esac
            log_event "worker_${new_status}" "worker=${id}"
          fi
        fi
        status="$new_status"
      fi
    fi

    # Refresh after possible writes
    status="$(json_get "$(worker_manifest "$id")" "status")"
    title="$(json_get "$(worker_manifest "$id")" "title")"
    task_type="$(json_get "$(worker_manifest "$id")" "task_type")"

    case "$status" in
      PENDING)  counts_pending=$((counts_pending + 1)) ;;
      SPAWNING) counts_spawning=$((counts_spawning + 1)) ;;
      RUNNING)  counts_running=$((counts_running + 1)) ;;
      DONE)     counts_done=$((counts_done + 1)) ;;
      BLOCKED)  counts_blocked=$((counts_blocked + 1)) ;;
      FAILED)   counts_failed=$((counts_failed + 1)) ;;
      *)        counts_other=$((counts_other + 1)) ;;
    esac

    lines+=("$(printf '%-28s %-8s %-6s pane=%-10s alive=%-3s %s' \
      "$id" "$status" "$task_type" "${pane:--}" "$alive" "$title")")

    if [[ "$JSON_OUT" -eq 1 ]]; then
      :
    fi
  done <<< "$ids"

  if [[ "$JSON_OUT" -eq 1 ]]; then
    # Build JSON array without jq
    echo -n '{"counts":{'
    printf '"pending":%d,"spawning":%d,"running":%d,"done":%d,"blocked":%d,"failed":%d,"other":%d' \
      "$counts_pending" "$counts_spawning" "$counts_running" \
      "$counts_done" "$counts_blocked" "$counts_failed" "$counts_other"
    echo -n '},"workers":['
    local first=1
    while IFS= read -r id; do
      [[ -n "$id" ]] || continue
      mf="$(worker_manifest "$id")"
      [[ -f "$mf" ]] || continue
      [[ $first -eq 1 ]] || echo -n ','
      first=0
      printf '{"id":"%s","status":"%s","type":"%s","title":"%s","pane_id":"%s","branch":"%s"}' \
        "$(json_escape "$(json_get "$mf" id)")" \
        "$(json_escape "$(json_get "$mf" status)")" \
        "$(json_escape "$(json_get "$mf" task_type)")" \
        "$(json_escape "$(json_get "$mf" title)")" \
        "$(json_escape "$(json_get "$mf" pane_id)")" \
        "$(json_escape "$(json_get "$mf" branch)")"
    done <<< "$ids"
    echo ']}'
  else
    echo "=== crew status @ $(_ts) ==="
    local line
    for line in "${lines[@]+"${lines[@]}"}"; do
      printf '%s\n' "$line"
    done
    echo "---"
    printf 'pending=%d spawning=%d running=%d done=%d blocked=%d failed=%d\n' \
      "$counts_pending" "$counts_spawning" "$counts_running" \
      "$counts_done" "$counts_blocked" "$counts_failed"
  fi
}

if [[ "$WATCH" -eq 1 ]]; then
  log_info "Watcher loop started (interval=${INTERVAL}s)"
  while true; do
    scan_once
    sleep "$INTERVAL"
  done
else
  scan_once
fi
