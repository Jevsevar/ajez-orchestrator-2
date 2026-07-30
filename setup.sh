#!/usr/bin/env bash
# setup.sh — validate prerequisites and initialize orchestrator state dirs
#
# Usage:
#   ./setup.sh
#   ./setup.sh --adapter claude-code
#   ./setup.sh --check   # validate only, do not write

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ORCH_DIR="${ROOT_DIR}/.orchestrator"
CHECK_ONLY=0
PREFERRED_ADAPTER=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check)   CHECK_ONLY=1; shift ;;
    --adapter) PREFERRED_ADAPTER="${2-}"; shift 2 ;;
    -h|--help)
      sed -n '2,10p' "$0" | sed 's/^# \?//'
      exit 0
      ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

ok=0
warn=0
fail=0

pass() { printf '  [ok]   %s\n' "$*"; ok=$((ok + 1)); }
note() { printf '  [warn] %s\n' "$*"; warn=$((warn + 1)); }
bad()  { printf '  [FAIL] %s\n' "$*"; fail=$((fail + 1)); }

echo "Agent Distro — setup"
echo "Root: ${ROOT_DIR}"
echo

echo "Prerequisites"
if command -v bash >/dev/null 2>&1; then
  pass "bash $(bash --version | head -n1)"
else
  bad "bash not found"
fi

if command -v git >/dev/null 2>&1; then
  pass "git $(git --version | awk '{print $3}')"
else
  bad "git is required"
fi

if command -v tmux >/dev/null 2>&1; then
  pass "tmux $(tmux -V)"
else
  bad "tmux is required (brew install tmux / apt install tmux)"
fi

if git -C "$ROOT_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  pass "git repository detected"
  if git -C "$ROOT_DIR" rev-parse --verify HEAD >/dev/null 2>&1; then
    pass "git HEAD present (worktrees can fork a base branch)"
  else
    note "git repo has no commits yet — workers need: git add -A && git commit -m 'init'"
  fi
else
  note "not a git repo yet — run: git init && git add -A && git commit -m 'init'"
fi

echo
echo "Adapters"
if [[ -f "${ROOT_DIR}/adapters/generic.sh" ]]; then
  pass "adapters/generic.sh"
else
  bad "missing adapters/generic.sh"
fi
if [[ -f "${ROOT_DIR}/adapters/claude-code.sh" ]]; then
  pass "adapters/claude-code.sh"
else
  bad "missing adapters/claude-code.sh"
fi

if command -v claude >/dev/null 2>&1; then
  pass "claude CLI on PATH ($(command -v claude))"
else
  note "claude CLI not on PATH (only needed for --adapter claude-code)"
fi

# generic agent binary is optional
if command -v agent >/dev/null 2>&1; then
  pass "generic AGENT_BIN 'agent' on PATH"
else
  note "no default 'agent' binary — set AGENT_BIN in .orchestrator/config.local.env"
fi

echo
echo "Scripts"
for s in lib.sh spawn-worker.sh watcher.sh collect-output.sh; do
  if [[ -f "${ROOT_DIR}/scripts/${s}" ]]; then
    if [[ -x "${ROOT_DIR}/scripts/${s}" || "$s" == "lib.sh" ]]; then
      pass "scripts/${s}"
    else
      note "scripts/${s} not executable (will chmod)"
    fi
  else
    bad "missing scripts/${s}"
  fi
done

echo
echo "Docs / skills"
for f in AGENTS.md README.md LICENSE skills/orchestrate.md skills/ship-task.md skills/scout-task.md; do
  if [[ -f "${ROOT_DIR}/${f}" ]]; then
    pass "$f"
  else
    note "missing $f (may still be writing the repo)"
  fi
done

if [[ "$CHECK_ONLY" -eq 1 ]]; then
  echo
  echo "Check-only mode: no files written."
  echo "Result: ok=${ok} warn=${warn} fail=${fail}"
  [[ "$fail" -eq 0 ]] || exit 1
  exit 0
fi

echo
echo "Initializing state directories"
mkdir -p \
  "${ORCH_DIR}/crew" \
  "${ORCH_DIR}/logs" \
  "${ORCH_DIR}/inbox" \
  "${ORCH_DIR}/worktrees"

touch \
  "${ORCH_DIR}/crew/.gitkeep" \
  "${ORCH_DIR}/logs/.gitkeep" \
  "${ORCH_DIR}/inbox/.gitkeep"

chmod +x \
  "${ROOT_DIR}/setup.sh" \
  "${ROOT_DIR}/scripts/spawn-worker.sh" \
  "${ROOT_DIR}/scripts/watcher.sh" \
  "${ROOT_DIR}/scripts/collect-output.sh" \
  "${ROOT_DIR}/adapters/generic.sh" \
  "${ROOT_DIR}/adapters/claude-code.sh" 2>/dev/null || true

CONFIG_LOCAL="${ORCH_DIR}/config.local.env"
if [[ ! -f "$CONFIG_LOCAL" ]]; then
  adapter_default="generic"
  if [[ -n "$PREFERRED_ADAPTER" ]]; then
    adapter_default="$PREFERRED_ADAPTER"
  elif command -v claude >/dev/null 2>&1; then
    adapter_default="claude-code"
  fi
  cat > "$CONFIG_LOCAL" <<EOF
# Local orchestrator config (gitignored). Sourced by scripts/lib.sh.
DEFAULT_ADAPTER=${adapter_default}
# DEFAULT_BASE_BRANCH=main
# TMUX_SESSION_PREFIX=agent-crew
# WATCH_INTERVAL_SECS=5

# generic adapter
# AGENT_BIN=agent
# AGENT_ARGS=
# AGENT_PROMPT_FLAG=

# claude-code adapter
# CLAUDE_BIN=claude
# CLAUDE_ARGS=--permission-mode acceptEdits
# CLAUDE_PRINT_MODE=0
EOF
  pass "wrote ${CONFIG_LOCAL} (DEFAULT_ADAPTER=${adapter_default})"
else
  pass "kept existing ${CONFIG_LOCAL}"
fi

# Smoke-test lib load
# shellcheck disable=SC1091
source "${ROOT_DIR}/scripts/lib.sh"
pass "scripts/lib.sh loads"

echo
if [[ "$fail" -gt 0 ]]; then
  echo "Setup finished with FAILURES: ok=${ok} warn=${warn} fail=${fail}"
  exit 1
fi

echo "Setup complete: ok=${ok} warn=${warn} fail=${fail}"
echo
echo "Next steps:"
echo "  1. Read AGENTS.md (lead agent instructions)"
echo "  2. Start your coding agent in this repo"
echo "  3. Ask it to spawn a scout or ship worker"
echo "  4. Optional: tmux attach -t \$(basename \$(pwd) | sed 's/.*/agent-crew-&/')"
echo
echo "Quick test (no agent binary required for file layout):"
echo "  ./scripts/spawn-worker.sh --title 'Smoke test' --type scout --goal 'List repo layout' --no-tmux"
echo "  ./scripts/watcher.sh"
echo "  ./scripts/collect-output.sh --all"
