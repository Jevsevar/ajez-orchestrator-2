#!/usr/bin/env bash
# adapters/claude-code.sh — launch Anthropic Claude Code CLI as a worker
#
# Config (env or .orchestrator/config.local.env):
#   CLAUDE_BIN          — executable (default: claude)
#   CLAUDE_ARGS         — extra args (default: --permission-mode acceptEdits)
#   CLAUDE_PRINT_MODE   — if "1", use `claude -p` non-interactive print mode
#
# Claude Code reads CLAUDE.md / project instructions from the worktree.
# We drop a WORKER.md brief and feed the task file as the initial prompt.

set -euo pipefail

ADAPTER_NAME="claude-code"

adapter_resolve_bin() {
  local bin="${CLAUDE_BIN:-claude}"
  if command -v "$bin" >/dev/null 2>&1; then
    command -v "$bin"
    return 0
  fi
  if [[ -x "$bin" ]]; then
    printf '%s\n' "$bin"
    return 0
  fi
  printf '%s\n' "$bin"
}

adapter_launch_command() {
  local worktree="$1"
  local task_file="$2"
  local log_file="$3"
  local crew_dir="$4"

  local bin args print_mode
  bin="$(adapter_resolve_bin)"
  args="${CLAUDE_ARGS:---permission-mode acceptEdits}"
  print_mode="${CLAUDE_PRINT_MODE:-0}"

  # Build a launch that:
  # 1. cds into the isolated worktree
  # 2. exports crew paths for the worker protocol
  # 3. runs claude with the task file as the prompt
  # 4. records DONE/FAILED markers for the watcher
  cat <<EOF
cd $(printf '%q' "$worktree") && \
export AGENT_DISTRO_CREW_DIR=$(printf '%q' "$crew_dir") && \
export AGENT_DISTRO_TASK_FILE=$(printf '%q' "$task_file") && \
export AGENT_DISTRO_OUTPUT_FILE=$(printf '%q' "${crew_dir}/output.md") && \
printf '%s\n' "[agent-distro] claude-code adapter starting" | tee -a $(printf '%q' "$log_file") && \
if ! command -v $(printf '%q' "$bin") >/dev/null 2>&1 && [[ ! -x $(printf '%q' "$bin") ]]; then \
  printf '%s\n' "[agent-distro] ERROR: claude binary not found: ${bin}" | tee -a $(printf '%q' "$log_file"); \
  printf '%s\n' "claude binary not found: ${bin}" > $(printf '%q' "${crew_dir}/status.failed"); \
  exit 127; \
fi && \
{ \
  if [[ $(printf '%q' "$print_mode") == "1" ]]; then \
    $(printf '%q' "$bin") -p ${args} "\$(cat $(printf '%q' "$task_file"))"; \
  else \
    $(printf '%q' "$bin") ${args} "\$(cat $(printf '%q' "$task_file"))"; \
  fi; \
} 2>&1 | tee -a $(printf '%q' "$log_file"); \
ec=\${PIPESTATUS[0]:-\$?}; \
if [[ \$ec -eq 0 ]]; then \
  if [[ ! -f $(printf '%q' "${crew_dir}/status.done") && ! -f $(printf '%q' "${crew_dir}/status.failed") && ! -f $(printf '%q' "${crew_dir}/status.blocked") ]]; then \
    printf 'done\n' > $(printf '%q' "${crew_dir}/status.done"); \
  fi; \
else \
  printf 'exit=%s\n' "\$ec" > $(printf '%q' "${crew_dir}/status.failed"); \
fi; \
exit \$ec
EOF
}

adapter_describe() {
  cat <<EOF
adapter: claude-code
binary:  \${CLAUDE_BIN:-claude}
args:    \${CLAUDE_ARGS:---permission-mode acceptEdits}
notes:   Set CLAUDE_PRINT_MODE=1 for non-interactive -p mode.
         Ensure 'claude' is on PATH inside the tmux environment.
EOF
}
