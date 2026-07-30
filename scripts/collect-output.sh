#!/usr/bin/env bash
# collect-output.sh — gather results from completed (or all) workers
#
# Usage:
#   ./scripts/collect-output.sh                 # summary of DONE workers
#   ./scripts/collect-output.sh --all           # include non-DONE
#   ./scripts/collect-output.sh --worker ID     # one worker
#   ./scripts/collect-output.sh --out FILE      # write rollup markdown
#   ./scripts/collect-output.sh --merge-ship    # list ship branches ready to review
#   ./scripts/collect-output.sh --json
#
# Reads:
#   .orchestrator/crew/<id>/manifest.json
#   .orchestrator/crew/<id>/output.md
#
# Writes (optional):
#   .orchestrator/inbox/rollup-<timestamp>.md

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib.sh"

ALL=0
ONLY_ID=""
OUT_FILE=""
MERGE_SHIP=0
JSON_OUT=0

usage() {
  sed -n '2,14p' "$0" | sed 's/^# \?//'
  exit 0
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --all)         ALL=1; shift ;;
    --worker)      ONLY_ID="${2-}"; shift 2 ;;
    --out)         OUT_FILE="${2-}"; shift 2 ;;
    --merge-ship)  MERGE_SHIP=1; shift ;;
    --json)        JSON_OUT=1; shift ;;
    -h|--help)     usage ;;
    *) die "Unknown argument: $1" ;;
  esac
done

ensure_orch_dirs

if [[ -z "$OUT_FILE" && "$JSON_OUT" -eq 0 ]]; then
  OUT_FILE="${INBOX_DIR}/rollup-$(_ts | tr -d ':').md"
fi

collect_ids() {
  if [[ -n "$ONLY_ID" ]]; then
    echo "$ONLY_ID"
    return 0
  fi
  local id mf status
  while IFS= read -r id; do
    [[ -n "$id" ]] || continue
    mf="$(worker_manifest "$id")"
    [[ -f "$mf" ]] || continue
    status="$(json_get "$mf" "status")"
    if [[ "$ALL" -eq 1 || "$status" == "DONE" || "$status" == "BLOCKED" || "$status" == "FAILED" ]]; then
      echo "$id"
    fi
  done < <(list_worker_ids)
}

ids="$(collect_ids || true)"

if [[ -z "${ids//[$'\n']/}" ]]; then
  if [[ "$JSON_OUT" -eq 1 ]]; then
    echo '{"workers":[]}'
  else
    echo "No matching workers to collect."
  fi
  exit 0
fi

if [[ "$JSON_OUT" -eq 1 ]]; then
  echo -n '{"workers":['
  first=1
  while IFS= read -r id; do
    [[ -n "$id" ]] || continue
    mf="$(worker_manifest "$id")"
    dir="$(worker_dir "$id")"
    out="${dir}/output.md"
    has_output=false
    [[ -f "$out" ]] && has_output=true
    [[ $first -eq 1 ]] || echo -n ','
    first=0
    printf '{"id":"%s","status":"%s","type":"%s","title":"%s","branch":"%s","has_output":%s,"output_path":"%s"}' \
      "$(json_escape "$(json_get "$mf" id)")" \
      "$(json_escape "$(json_get "$mf" status)")" \
      "$(json_escape "$(json_get "$mf" task_type)")" \
      "$(json_escape "$(json_get "$mf" title)")" \
      "$(json_escape "$(json_get "$mf" branch)")" \
      "$has_output" \
      "$(json_escape "$out")"
  done <<< "$ids"
  echo ']}'
  exit 0
fi

{
  echo "# Crew rollup"
  echo
  echo "Generated: $(_ts)"
  echo
  echo "| Worker | Status | Type | Title | Branch | Output |"
  echo "|--------|--------|------|-------|--------|--------|"

  while IFS= read -r id; do
    [[ -n "$id" ]] || continue
    mf="$(worker_manifest "$id")"
    dir="$(worker_dir "$id")"
    status="$(json_get "$mf" "status")"
    ttype="$(json_get "$mf" "task_type")"
    title="$(json_get "$mf" "title")"
    branch="$(json_get "$mf" "branch")"
    if [[ -f "${dir}/output.md" ]]; then
      out_cell="yes"
    else
      out_cell="**missing**"
    fi
    printf '| `%s` | %s | %s | %s | `%s` | %s |\n' \
      "$id" "$status" "$ttype" "$title" "$branch" "$out_cell"
  done <<< "$ids"

  echo

  if [[ "$MERGE_SHIP" -eq 1 ]]; then
    echo "## Ship branches ready for review"
    echo
    while IFS= read -r id; do
      [[ -n "$id" ]] || continue
      mf="$(worker_manifest "$id")"
      [[ "$(json_get "$mf" "task_type")" == "ship" ]] || continue
      [[ "$(json_get "$mf" "status")" == "DONE" ]] || continue
      branch="$(json_get "$mf" "branch")"
      worktree="$(json_get "$mf" "worktree")"
      echo "### \`${branch}\` (${id})"
      echo
      if [[ -n "$worktree" && -d "$worktree" ]]; then
        echo '```'
        git -C "$worktree" log --oneline -5 2>/dev/null || echo "(no commits)"
        echo '```'
        echo
        echo '```'
        git -C "$worktree" diff --stat "$(json_get "$mf" "base_branch")"...HEAD 2>/dev/null \
          || git -C "$worktree" diff --stat HEAD~5..HEAD 2>/dev/null \
          || echo "(diff unavailable)"
        echo '```'
      else
        echo "_Worktree missing: ${worktree}_"
      fi
      echo
    done <<< "$ids"
  fi

  echo "## Worker outputs"
  echo

  while IFS= read -r id; do
    [[ -n "$id" ]] || continue
    mf="$(worker_manifest "$id")"
    dir="$(worker_dir "$id")"
    echo "### ${id} — $(json_get "$mf" "title")"
    echo
    echo "- Status: \`$(json_get "$mf" "status")\`"
    echo "- Type: \`$(json_get "$mf" "task_type")\`"
    echo "- Branch: \`$(json_get "$mf" "branch")\`"
    echo "- Adapter: \`$(json_get "$mf" "adapter")\`"
    err="$(json_get "$mf" "error_message")"
    if [[ -n "$err" ]]; then
      echo "- Error: ${err}"
    fi
    echo
    if [[ -f "${dir}/output.md" ]]; then
      echo "<details><summary>output.md</summary>"
      echo
      cat "${dir}/output.md"
      echo
      echo "</details>"
    else
      echo "_No output.md yet._"
      if [[ -f "${dir}/worker.log" ]]; then
        echo
        echo "<details><summary>worker.log (tail)</summary>"
        echo
        echo '```'
        tail -n 40 "${dir}/worker.log" 2>/dev/null || true
        echo '```'
        echo
        echo "</details>"
      fi
    fi
    echo
    echo "---"
    echo
  done <<< "$ids"
} > "$OUT_FILE"

log_event "collect_output" "path=${OUT_FILE}"
log_info "Wrote rollup: ${OUT_FILE}"
echo "$OUT_FILE"
