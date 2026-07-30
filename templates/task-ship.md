# SHIP: {{TITLE}}

| Field | Value |
|-------|-------|
| Worker ID | `{{WORKER_ID}}` |
| Type | `ship` |
| Branch | `{{BRANCH}}` |

## Goal

{{GOAL}}

## What "done" means

1. Implement the change in this worktree only.
2. Keep the diff focused — no drive-by refactors.
3. Add/update tests when the repo already has a test pattern for this area.
4. Commit your work on `{{BRANCH}}` with a clear message.
5. Write `output.md` (see protocol below) describing:
   - Summary of changes
   - Files touched
   - How to verify (commands)
   - Risks / follow-ups

## Constraints

- Do **not** push to remote unless the lead explicitly asked.
- Do **not** merge to main/master.
- Prefer small, reviewable commits.
- If you are blocked (missing secrets, ambiguous requirements, failing baseline tests you did not cause), write `status.blocked` and explain in `output.md`.
