# Git Hooks

## Pre-commit Hook

The actual hook lives in `scripts/ci/pre-commit` (all helper scripts live under
`scripts/`). This directory only keeps a thin forwarder so the existing
`core.hooksPath` setup keeps working:

```bash
chmod +x .githooks/pre-commit
git config core.hooksPath .githooks
```

The hook runs the same `moon check --deny-warn` / `moon test` checks as CI
before each commit.
