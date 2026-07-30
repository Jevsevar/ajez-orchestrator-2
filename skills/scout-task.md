# Skill: Author a good SCOUT task

Scout workers investigate and report. They should rarely edit product code.

## Template

```bash
./scripts/spawn-worker.sh \
  --title "Map auth middleware" \
  --type scout \
  --goal "$(cat <<'EOF'
## Question
How does request authentication work end-to-end?

## Please find
- Entry middleware / guards
- Session vs token paths
- Where roles/permissions are enforced
- Test coverage gaps

## Output format
1. Executive summary
2. Sequence (mermaid ok)
3. File:line evidence table
4. Risks
5. Recommended ship tasks (titles only)
EOF
)"
```

## When to scout first

- Unfamiliar codebase area
- Bug with unclear root cause
- Large feature needing a design cut before parallel ships
- Risk assessment before a refactor

## After DONE

1. Read `output.md`.
2. Turn recommended actions into **ship** workers (or do a single ship yourself).
3. Do not treat scout prose as a substitute for tests.
