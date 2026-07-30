# Skill: Author a good SHIP task

Ship workers deliver code. Ambiguous prompts produce thrash; sharp prompts produce PRs.

## Template

```bash
./scripts/spawn-worker.sh \
  --title "Add rate limit to /api/search" \
  --type ship \
  --goal "$(cat <<'EOF'
## Context
/api/search is unthrottled and was abused in staging.

## Requirements
- Token bucket per API key, 60 req/min default
- Return 429 with Retry-After
- Config via env SEARCH_RPM
- Unit tests for the limiter

## Out of scope
- UI changes
- Global WAF rules

## Acceptance
- Tests pass
- curl demo in output.md
EOF
)"
```

## Quality bar for `--goal`

| Include | Avoid |
|---------|--------|
| Concrete acceptance checks | "Make it better" |
| In/out of scope | Touching unrelated modules |
| File/area hints if known | Mandating exact line edits unless necessary |
| Test expectations | "Full coverage" with no harness info |

## After DONE

1. `./scripts/collect-output.sh --worker <id> --merge-ship`
2. Review diff in the worker worktree.
3. Merge or open a PR; do not leave ship branches unreviewed.
