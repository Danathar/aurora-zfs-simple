# Risk tiers

How to classify a change here, what evidence each tier needs before it merges,
and — the part that is easy to get wrong — what CI actually proves at each tier.

The tiers are not about diff size. A one-line change to the `Containerfile` can
produce an unbootable host; a 400-line test file cannot. They are about **blast
radius**: who or what is damaged if the change is wrong, and how it is noticed.

## The tiers

| Tier                       | Blast radius                                                                                                | Paths                                                                                                                                                                                                                               | Merge on green CI alone?                                                                                              |
| -------------------------- | ----------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------- |
| **3 — Published artifact** | A wrong change ships signed bytes, a host that will not boot, or an agent that can reach past the deny list | `Containerfile`, `build_files/**`, the push/verify/sign steps of `.github/workflows/build.yml`, `cosign.pub`, `.claude/settings.json`, `.claude/hooks/**`, `.claude/risk-config.json`, `.github/rulesets/**`, `.github/policies/**` | **No.** Needs the hive's reviewer and stated evidence, and the owner for the paths under [Who reviews](#who-reviews). |
| **2 — Pipeline**           | A wrong change breaks or silently degrades the build, badges, or dependency pins                            | other parts of `.github/workflows/**`, `ci/**`, `renovate.json`                                                                                                                                                                     | No. Needs the hive's reviewer, but CI is meaningful evidence.                                                         |
| **1 — Load-bearing prose** | A wrong change misleads a human or an agent mid-incident                                                    | `README.md`, `AGENTS.md`, `CONTRIBUTING.md`, `docs/**`, `.github/prompts/**`, `.claude/**`                                                                                                                                          | Yes, if the doc-path suite is green and the hive's reviewer has read it.                                              |
| **0 — Self-checking**      | A wrong change fails in front of the person who made it                                                     | `tests/**`, `.editorconfig`, `.shellcheckrc`, `.gitignore`                                                                                                                                                                          | Yes.                                                                                                                  |

When a change spans tiers, **it takes the highest tier it touches.** A pull
request that edits `tests/` and one line of `build_files/` is Tier 3.

[`.claude/risk-config.json`](../.claude/risk-config.json) is this table in a form
a program can read: each tier's number, name, path globs in the order above, and
its merge-on-green-CI-alone answer, plus the highest-tier rule. **This page is
authoritative.** Nothing in the repository enforces the JSON — the tiers are
advisory, see the last section — and
[`tests/test-risk-config.sh`](../tests/test-risk-config.sh) is what keeps the two
equal: it fails when a tier, a glob or a merge answer differs, or when a glob
matches no tracked file. Edit both in the same change.

## Who reviews

At every tier the reviewer is CI plus the hive's reviewer, not the owner. That
includes `.github/workflows/**`, `.github/policies/**` and the tests that read
them, `.claude/settings.json`, `.claude/hooks/**`, `.claude/commands/**`,
`.claude/risk-config.json`, `AGENTS.md`, `CLAUDE.md`, lint and coverage
configuration, and docs. Their tier is unchanged: it still sets the evidence a
pull request has to state, and the hive's reviewer is who asks for it. The owner
still reviews exactly these: a new permission, token scope or secret;
`.github/rulesets/**`; `.github/CODEOWNERS`, if one is ever added; anything that
reads, moves or uses a signing key, such as the push/verify/sign steps of
`build.yml`; `LICENSE*`; and widening the agents' own boundary (a new allow
rule in `.claude/settings.json`, a weaker `PreToolUse` gate, or a loosened
check), as `AGENTS.md` and `docs/SECURITY-AI.md` say. Narrowing it is routine.

Owner decision 2026-11-23, applied here 2026-12-11: routine changes merge on CI and the hive's review.

## Why Tier 1 is not the bottom

In most repos, docs are the safe tier. Here they are not: the public
[`README.md`](../README.md) sends a reader handling a broken build to the
diagnosis in [`AGENTS.md`](../AGENTS.md). A path or a behaviour claim that has
drifted is therefore an input to an incident response, and a wrong one sends
the responder somewhere that does not exist.

That is not hypothetical.
[#70](https://github.com/Danathar/aurora-zfs-simple/issues/70) was exactly this:
`README.md` advertised `.github/renovate.json5` while the file was
`renovate.json` at the repo root. `tests/test-docs-paths.sh` exists because of
it — see [`docs/reflections/`](reflections/).

Tier 1 sits above Tier 0 for that reason, and only below Tier 2 because a
misleading doc still needs a human to act on it before it does damage.

## Why two files under `.claude/` are Tier 3

Most of `.claude/` is Tier 1 prose — `.claude/commands/**` point at the
procedures in `.github/prompts/`, `.claude/memory/**` and
`.claude/session-summary.md` record what past sessions learned. Two files are
not prose at all, and the table names them in the top row so that the
highest-tier rule above puts a change to either of them there:

- `.claude/settings.json` is the permission table. Its `deny` list is what
  stands between an agent and `cosign.key`, `cosign sign`, `git push --force`
  and `podman system prune`, and its `hooks` block is what registers the
  `PreToolUse` gate at all.
- `.claude/hooks/gate-git-diff.sh` is that gate. It re-gates the allow-listed
  commands that otherwise reach past every `Read(...)` deny rule — the whole
  corpus is in the `_note_*` keys of `.claude/settings.json` and in
  [`tests/test-claude-settings.sh`](../tests/test-claude-settings.sh), which
  opens by saying the settings file is not documentation.

The difference from Tier 1 is what a wrong change does. A drifted document is
read by a human who then acts on it; a widened allow rule or a weakened refusal
is executed, unprompted, by the next agent that runs here — including the agent
that proposed the change. That is the one edit a pull request cannot be reviewed
by its own result, so it takes stated evidence and a reviewer who reads the
change itself, not only the green run: the owner when it widens the boundary,
the hive's reviewer when it narrows it (see [Who reviews](#who-reviews)). [`docs/SECURITY-AI.md`](SECURITY-AI.md) says what
an agent may change there and who reviews it.

## Why `.github/policies/**` is Tier 3

[`.github/policies/workflow-permissions.json`](../.github/policies/workflow-permissions.json)
lists what each workflow's `GITHUB_TOKEN` may do, and
[`tests/test-workflow-permissions.sh`](../tests/test-workflow-permissions.sh)
fails when a workflow's `permissions:` block asks for anything the file does not
list. The file exists so that widening a token takes a second, visible edit.
A change that adds a scope to it is the decision
[`docs/SECURITY-AI.md`](SECURITY-AI.md) says needs a human — a new
`contents: write` or `packages: write` — written down, so it sits in the tier
that needs one. Removing a scope from both files is ordinary work.

The same applies to `issues: write`, which only
[`.github/workflows/auto-issues.yml`](../.github/workflows/auto-issues.yml) and
`ai-fix.yml` hold. A change that adds the scope to another workflow, or widens
`auto-issues.yml`'s token beyond `issues: write` and `actions: read`, touches
the policy file and is Tier 3; the workflow file alone is Tier 2.

## Why `.claude/risk-config.json` is Tier 3

The file matches the Tier 1 `.claude/**` glob as well, and the table names it in
the top row so that the highest-tier rule puts it there, as it does for the
permission table. It is a copy of this Tier 1 page, but a copy a program can
read: a tool that used it to decide which changes merge on green CI alone would
be widened by one edit to it — moving `.github/workflows/**` into a prose tier,
or flipping a merge answer to `true`. Nothing reads it today, so that is a
reason to classify it before something does, not a description of a hole.

The test also makes the classification hold from the other side. This page is
Tier 1, so a pull request that changes a tier's paths or merge answer here
cannot pass without the matching edit to the JSON, which makes it a Tier 3 pull
request that needs the hive's reviewer and stated evidence.

## Evidence, by tier

What to write in the pull request. The template asks; this says what a good
answer looks like.

**Tier 3.** A green `Build container image` run on the pull request is the
strongest evidence available, and it is *not* proof:

- it builds the whole image and runs `build_files/post-check.sh` and
  `bootc container lint` inside it, publishing and signing nothing — so it
  proves the image assembles and passes its own consistency checks;
- it does **not** validate the artifact on the far side of the Chunkah rechunk,
  which is what actually gets pushed and signed
  ([`docs/quality.md`](quality.md#what-each-one-does-not-cover) is blunt about
  this);
- it does **not** prove a pool imports or that the image boots. No pull
  request check does. `boot-test.yml` boots `:latest` and checks the zfs module
  loaded, but only after a build of `main` has published it, so it finds a
  break after the merge, not before.

So a Tier 3 pull request says which of those gaps it is exposed to, and how it
was covered — a local `tests/e2e/run-e2e.sh --rechunk` run, a rebase onto a real
machine, or an explicit "not verified beyond the build."

**Tier 2.** Say what would break if the change is wrong and how you would
notice. Workflow changes are hard to test before merge; that is a reason to be
explicit, not a reason to skip it. Anything touching publishing, signing or tag
propagation is Tier 3, not Tier 2, regardless of which file it lives in.

**Tier 1.** Run `./tests/run-tests.sh` locally and say so. A docs-only pull
request starts no `Build container image` run at all — `build.yml` sets
`paths-ignore` for `README.md` and `docs/**` — which is why
`.github/workflows/coverage-gate.yml` exists to run the suite on exactly that
complement.

**Tier 0.** Green suite is the evidence.

## The classification is advisory

There is no bot that stamps a tier on a pull request, and this file does not
create one. It is a shared vocabulary so that "this is Tier 3, I only have a
green build" is a complete and honest statement, and so that a reviewer knows
what to ask for.

Two related documents: [`docs/SECURITY-AI.md`](SECURITY-AI.md) lists the changes
an agent may not make unattended — the overlap with Tier 3 is not a coincidence
— and [`CONTRIBUTING.md`](../CONTRIBUTING.md#changes-that-need-a-conversation-first)
lists the changes that need an issue opened before the work starts.
