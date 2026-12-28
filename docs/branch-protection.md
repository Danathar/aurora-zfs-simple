# Branch protection

`main` is what the Sunday build signs and publishes. This file says what
protects it, why each rule is there, and how to check that GitHub is really
enforcing it.

## Status

The ruleset below has been active on `main` since 2026-09-24, as ruleset
`23944694`. It was applied from this file after #243 merged (issue #242).
Check it yourself; neither call needs admin rights:

```bash
gh api repos/Danathar/aurora-zfs-simple/branches/main --jq .protected
gh api repos/Danathar/aurora-zfs-simple/rulesets
```

The first prints `true` and the second lists `protect main`. `false` and `[]`
mean someone has removed it, and `main` is unprotected again.

## Why it matters here

Every other gate in this repository sits behind a pull request. The shell
suite, the reviewer, and the rule that a pull request cannot publish or sign are
all about pull requests. Nothing makes anyone open one. Any token that holds
`contents: write` can push to `main` directly.

One such token is the `fix` job in
[`.github/workflows/ai-fix.yml`](../.github/workflows/ai-fix.yml). Its prompt
tells the agent never to push to `main`. That is an instruction to a model that
reads issue bodies written by strangers. It is not a control. A push by
`GITHUB_TOKEN` does not start `build.yml` itself, but the next scheduled or
manual build signs whatever `main` holds.

## The ruleset

[`.github/rulesets/main.json`](../.github/rulesets/main.json) is the agreed
definition. It is in GitHub's import format, so it applies as-is. What each rule
does:

- **Targets `~DEFAULT_BRANCH`**, so it follows a rename of `main`. The `status`
  branch that `status-badges.yml` pushes to is not covered, and does not need
  to be.
- **No bypass actors.** A bypass for Actions or for an App hands back the direct
  push this exists to stop.
- **`deletion` and `non_fast_forward`** stop `main` being deleted or rewritten.
- **`pull_request` with 0 approvals.** GitHub does not let anyone approve their
  own pull request. On a single-maintainer repository, requiring one approval
  means nothing can ever merge, including the change that relaxes the rule.
  What 0 still enforces is that every change arrives as a pull request and a
  person presses merge.
- **One required check, `Shell tests`.** It is the only check every pull request
  gets: `build.yml` runs it on code changes and `coverage-gate.yml` runs it on
  the docs-only changes `build.yml` ignores. `Build and push image` is not
  required, because a docs-only pull request never gets it and would wait
  forever. `Apply area labels` classifies a change rather than checking it.
  `Mutation check (changed lines)` is advisory while its survivor list settles:
  it reports edits to changed lines that no test notices, and is not required.
  Running out of time leaves a warning and passes; an edit no test notices
  still turns it red.
  `signature` checks an agent pull request's description for its signature
  line; it is advisory while it proves itself, and could be required later
  because every other pull request gets it as a skipped job, which passes.
  `integration_id` 15368 is GitHub Actions.
- **A pull request need not be up to date with main.**
  `strict_required_status_checks_policy` is `false`: `Shell tests` must pass on
  the pull request's own head, but GitHub does not block it for being behind
  `main`. It used to be `true`. Every merge then left each open pull request
  needing an update from `main` and a fresh CI run, and Renovate and
  Dependabot bump pull requests waited on a rebase nobody but the owner could
  get them (Dependabot ignores the hive app's `@dependabot rebase`, and
  Renovate stops rebasing once anyone else pushes to its branch). Patch and
  minor updates with green CI are pre-approved under
  [AGENTS.md "Owner's standing decisions"](../AGENTS.md#owners-standing-decisions),
  and the owner turned the setting off so they land without a rebase. A new
  GitHub Actions release waits three days (`minimumReleaseAge` in
  `renovate.json`) before Renovate takes it, so a compromised action release
  has time to be found and pulled before it can merge into the workflow that
  signs the image. The cost
  is that two pull requests that each pass can merge one after the other and
  leave `main` red; [multi-agent.md](multi-agent.md#staying-out-of-each-others-way)
  covers that.

Nothing in this repository pushes to `main` outside a pull request today. Every
first-parent commit on `main` since 2026-08-01 is a pull request merge. Renovate
automerges through pull requests too. So applying this should change nothing
about how work lands.

## Applying it

A pull request cannot change repository settings. A repository admin applied
it once, with:

```bash
gh api --method POST repos/Danathar/aurora-zfs-simple/rulesets \
  --input .github/rulesets/main.json
```

To change it later, edit the file through a pull request, then update the live
ruleset from the file:

```bash
gh api --method PUT repos/Danathar/aurora-zfs-simple/rulesets/23944694 \
  --input .github/rulesets/main.json
```

## When there is a second reviewer

Set `required_approving_review_count` to 1. Consider
`require_last_push_approval`, so a push after approval needs a fresh one.
