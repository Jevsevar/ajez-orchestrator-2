# SCOUT: {{TITLE}}

| Field | Value |
|-------|-------|
| Worker ID | `{{WORKER_ID}}` |
| Type | `scout` |
| Branch | `{{BRANCH}}` |

## Goal

{{GOAL}}

## What "done" means

1. Investigate thoroughly in this worktree (read code, run read-only commands).
2. **Do not** ship product code changes unless the goal explicitly requires a tiny probe.
3. Write `output.md` with:
   - Executive summary (5–10 lines)
   - Findings (bullets with file:line evidence)
   - Open questions
   - Recommended next actions (for a future **ship** worker)
4. Signal completion with `status.done`.

## Constraints

- Prefer evidence over opinion. Quote paths and symbols.
- If the codebase is too large, scope to the highest-signal areas and say what you skipped.
- If blocked (no access, missing deps), write `status.blocked` and explain.
