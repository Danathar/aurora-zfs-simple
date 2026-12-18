# Auto-fix attempt 4/6, PR #604

- Reworded tests/test-claude-settings.sh grouped-redirection rationale: hook now refuses it (9e-group, #603); the settings assertion is defence in depth.
- Not changed: shell-function call redirection (`f() { git diff HEAD; }; f >.env`). Review marks it pre-existing and out of scope, yet also asks for a fleet-wide fix. Needs a human decision and its own PR.
- PR body gap: EXEC_TRAP_EXPANSION_MSG (gate-git-diff.sh) is not listed under Blast radius.
