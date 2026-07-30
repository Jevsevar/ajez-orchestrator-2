#!/usr/bin/env bash
# adapters/generic.sh — launch any CLI coding agent via $AGENT_BIN
#
# Config (env or .orchestrator/config.local.env):
#   AGENT_BIN      — executable name or path (default: "agent")
#   AGENT_ARGS     — extra args before the prompt file (default: empty)
#   AGENT_PROMPT_FLAG — flag used to pass a prompt file, e.g. "" or "-p"
#                       If empty, the prompt file path is appended as a bare arg.
#   AGENT_WORKDIR_FLAG — flag for working directory (default: none; we cd instead)
#
# The adapter prints a single shell command on stdout that spawn-worker will
# run inside the worker's tmux pane / worktree.

set -euo pipefail

ADAPTER_NAME="generic"

adapter_resolve_bin() {
  local bin="${AGENT_BIN:-agent}"
  if command -v "$bin" >/dev/null 2>&1; then
    command -v "$bin"
    return 0
  fi
  if [[ -x "$bin" ]]; then
    printf '%s\n' "$bin"
    return 0
  fi
  # Soft-fail: still emit a command so the pane shows a clear error.
  printf '%s\n' "$bin"
}

# stdout: command line to exec (will be run under bash -lc in the worktree)
adapter_launch_command() {
  local worktree="$1"
  local task_file="$2"
  local log_file="$3"
  local crew_dir="$4"

  local bin args prompt_flag
  bin="$(adapter_resolve_bin)"
  args="${AGENT_ARGS:-}"
  prompt_flag="${AGENT_PROMPT_FLAG-}"

  # Bootstrap the worker protocol into the pane before the agent starts.
  # shellcheck disable=SC2016
  cat <<EOF
cd $(printf '%q' "$worktree") && \
export AGENT_DISTRO_CREW_DIR=$(printf '%q' "$crew_dir") && \
export AGENT_DISTRO_TASK_FILE=$(printf '%q' "$task_file") && \
export AGENT_DISTRO_OUTPUT_FILE=$(printf '%q' "${crew_dir}/output.md") && \
printf '%s\n' "[agent-distro] generic adapter starting: ${bin}" | tee -a $(printf '%q' "$log_file") && \
if ! command -v $(printf '%q' "$bin") >/dev/null 2>&1 && [[ ! -x $(printf '%q' "$bin") ]]; then \
  printf '%s\n' "[agent-distro] ERROR: agent binary not found: ${bin}" | tee -a $(printf '%q' "$log_file"); \
  printf '%s\n' "Agent binary not found: ${bin}" > $(printf '%q' "${crew_dir}/status.failed"); \
  exit 127; \
fi && \
{ \
  if [[ -n $(printf '%q' "$prompt_flag") ]]; then \
    $(printf '%q' "$bin") ${args} $(printf '%q' "$prompt_flag") $(printf '%q' "$task_file"); \
  else \
    $(printf '%q' "$bin") ${args} $(printf '%q' "$task_file"); \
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
adapter: generic
binary:  \${AGENT_BIN:-agent}
notes:   Pass AGENT_BIN / AGENT_ARGS / AGENT_PROMPT_FLAG to customize.
         On clean exit, writes status.done unless the agent already signaled.
EOF
}
