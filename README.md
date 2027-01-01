# Aurora developer image with ZFS

[![Build container image](https://github.com/Danathar/aurora-zfs-simple/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/Danathar/aurora-zfs-simple/actions/workflows/build.yml)
[![Coverage gate](https://github.com/Danathar/aurora-zfs-simple/actions/workflows/coverage-gate.yml/badge.svg?branch=main)](https://github.com/Danathar/aurora-zfs-simple/actions/workflows/coverage-gate.yml)
[![Nightly compliance](https://github.com/Danathar/aurora-zfs-simple/actions/workflows/nightly-compliance.yml/badge.svg?branch=main)](https://github.com/Danathar/aurora-zfs-simple/actions/workflows/nightly-compliance.yml)
[![last good build](https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2FDanathar%2Faurora-zfs-simple%2Fstatus%2Flast-good-build-badge.json)](https://github.com/Danathar/aurora-zfs-simple/pkgs/container/aurora-zfs-simple)
[![OpenZFS/kernel status](https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2FDanathar%2Faurora-zfs-simple%2Fstatus%2Fakmods-badge.json)](AGENTS.md#dominant-failure-mode-kernel--zfs-akmod-skew)
[![Ask DeepWiki](https://img.shields.io/badge/Ask-DeepWiki-1f6feb)](https://deepwiki.com/Danathar/aurora-zfs-simple)
[![Maintenance assisted by Hivecommons Hive](https://img.shields.io/badge/maintenance%20assisted%20by-Hivecommons%20Hive-1f6feb)](https://github.com/hivecommons/hive)
[![ACMM L6 Autonomous](https://img.shields.io/badge/ACMM-L6%20Autonomous-2da44e)](#maintained-with-hive-acmm-l6)
[![AI assisted](https://img.shields.io/badge/AI-assisted-d29922)](#about-this-project)
[![License: Apache 2.0](https://img.shields.io/badge/license-Apache%202.0-blue)](LICENSE)

The three workflow badges are red whenever that workflow's last run on `main`
failed. **Build container image** is the one that decides whether there is a new
image at all; the two badges beside it say what a red build means for you:

- **last good build** — when the published `:latest` image was actually built.
  This image is still installable and still boots; a red build just means it has
  not been refreshed since that date.
- **OpenZFS/kernel** — whether the two akmods images *this `Containerfile`
  pulls* agree on a kernel version. `blocked` means there is no `kmod-zfs`
  published for the kernel the build wants, which is the near-universal cause of
  a red build here. Because it reads the `FROM` lines rather than a fixed tag,
  it also tracks pinned inputs correctly. Click through for what that means and
  what to do about it.

> [!NOTE]
> `main` is now the maintained AMD/non-NVIDIA branch. The previous NVIDIA Open
> version was moved to the
> [`nvidia-legacy`](https://github.com/Danathar/aurora-zfs-simple/tree/nvidia-legacy)
> branch and tagged
> `nvidia-last-known-good-2026-05-31`. That NVIDIA branch is unmaintained; it
> worked the last time it was used, but it may stop building or working as
> upstream Aurora, kernel, ZFS, or NVIDIA inputs change.

This is a small, GitHub-built Aurora DX developer image that adds ZFS back using
upstream Universal Blue akmods artifacts.

It is intended for users who already understand ZFS and kernel-module matching.
The expected install path is to rebase an existing Aurora install to the
published container image.

[Discussion](https://github.com/ublue-os/aurora/issues/1765)

## Trusting The Signing Key

Every image this repository publishes is signed with the key whose public half
is committed here as `cosign.pub`, and the nightly compliance workflow
re-verifies the published `:latest` against it. None of that is checked on your
machine unless the host's container signature policy knows about the key, so
configure it before switching. This is a one-time setup per host.

Install the public key:

```bash
sudo install -Dm0644 cosign.pub /etc/pki/containers/aurora-zfs-simple.pub
```

Then add an entry for the image to the `docker` transport map in
`/etc/containers/policy.json`. The Aurora base image already ships that file
with entries for the Universal Blue keys, so add to the existing map rather
than replacing the file:

```json
"ghcr.io/danathar/aurora-zfs-simple": [
  {
    "type": "sigstoreSigned",
    "keyPath": "/etc/pki/containers/aurora-zfs-simple.pub",
    "signedIdentity": { "type": "matchRepository" }
  }
]
```

Last, tell the host where to find the signature. `cosign` stores it in the
registry next to the image, and the host's container tools only look there for
images a file under `/etc/containers/registries.d/` turns that on for. The
Aurora base image ships such a file for `ghcr.io/ublue-os` only, so without
this step the switch below fails with "A signature was required, but no
signature exists". Save this as
`/etc/containers/registries.d/aurora-zfs-simple.yaml`:

```yaml
docker:
  ghcr.io/danathar/aurora-zfs-simple:
    use-sigstore-attachments: true
```

For a fork, use your own repository's path and your own `cosign.pub`, in all
three places.

## Switching To This Image

After the GitHub Actions workflow publishes your fork's image, switch an
existing Aurora install to it:

```bash
sudo bootc switch --enforce-container-sigpolicy ghcr.io/<owner>/<repo>:latest
```

For this repository, that would be:

```bash
sudo bootc switch --enforce-container-sigpolicy ghcr.io/danathar/aurora-zfs-simple:latest
```

`--enforce-container-sigpolicy` is what makes the signature checked, and bootc
records it: every later `bootc upgrade` on that host enforces it too. Dropping
the flag switches to whatever `:latest` currently resolves to without checking
the signature at all, on that rebase and on every upgrade after it. Only do
that deliberately, and only if you have not configured the policy above:

```bash
sudo bootc switch ghcr.io/<owner>/<repo>:latest
```

Reboot after switching.

## Switching Back To Upstream

Upstream Aurora has no ZFS, so your ZFS pools will not import there. Anything
kept on a pool, home directories included, stays out of reach until you switch
to an image that has ZFS. To keep your pools, use this image or a fork of it.

To go back to upstream Aurora DX stable:

```bash
sudo bootc switch --enforce-container-sigpolicy ghcr.io/ublue-os/aurora-dx:stable
```

Reboot after switching back.

## What It Uses

- base image: `ghcr.io/ublue-os/aurora-dx:stable`
- kernel RPMs: `ghcr.io/ublue-os/akmods`
- ZFS RPMs: `ghcr.io/ublue-os/akmods-zfs`
- content-based image layering: [`coreos/chunkah`](https://github.com/coreos/chunkah)

This branch intentionally does not include the NVIDIA Open Aurora base image or
NVIDIA akmods.

## Which Upstream Builds An Image Came From

The three `ghcr.io/ublue-os` images above are named by tags that move each time
Universal Blue publishes a new build. So the `Containerfile` alone does not say
which builds went into a given published image. The build records them on the
image as labels, each with the exact digest it pulled:

| Label                                    | What it names                                    |
| ---------------------------------------- | ------------------------------------------------ |
| `org.opencontainers.image.base.name`     | the Aurora tag the build used                    |
| `org.opencontainers.image.base.digest`   | the Aurora build behind that tag at the time     |
| `org.aurora-zfs-simple.akmods-image`     | the akmods build the kernel came from, by digest |
| `org.aurora-zfs-simple.akmods-zfs-image` | the akmods-zfs build ZFS came from, by digest    |
| `ostree.linux`                           | the kernel version installed in the image        |

To compare two published images, read the labels off each:

```bash
skopeo inspect docker://ghcr.io/danathar/aurora-zfs-simple:latest \
  | jq '.Labels | with_entries(select(.key | test("base\\.|akmods|ostree\\.linux")))'
```

The two akmods labels name the builds to go back to when a newer upstream build
breaks something. Each value works as written in a `FROM` line; see
[Pinning The Kernel If Needed](#pinning-the-kernel-if-needed).

The build drops the Artifact Hub labels Aurora sets for itself (maintainer,
README link, logo, keywords, deprecated flag) and Aurora's quay.io expiry
setting, because they describe Aurora rather than this image.

## Important Design Detail

This image does not keep Aurora's original kernel packages.

`build_files/kernel-akmods.sh` removes the base kernel and installs the kernel
from the selected Universal Blue `akmods` stream. `build_files/zfs.sh` then
installs matching ZFS kmods and userspace packages from the corresponding
upstream akmods image. This ensures the kernel and ZFS module RPMs come from
matching Universal Blue akmods inputs.

The Fedora release is controlled here:

```Dockerfile
ARG FEDORA_VERSION=45
```

The base image intentionally tracks Aurora DX stable:

```Dockerfile
ARG AURORA_IMAGE=ghcr.io/ublue-os/aurora-dx
ARG AURORA_TAG=stable
```

The `Containerfile` has a guard that fails the build if the stable base image's
Fedora version does not match `FEDORA_VERSION`.

For the manual release-readiness checklist, see
[`docs/manual-input-check.md`](docs/manual-input-check.md).

## If The Kernel Moves Ahead Of Aurora

The kernel comes from the selected Universal Blue `akmods` stream, not directly
from the Aurora base image. That means this image can temporarily carry a newer
kernel than upstream Aurora stable when the akmods stream has moved ahead.

That is expected for this design, but ZFS must have a matching prebuilt kmod for
the same kernel. The build fails if the kernel and ZFS module stack do not line
up.

## Pinning The Kernel If Needed

If a new kernel lands before ZFS is ready or before you want to move, pin all
akmods inputs to the same full kernel tag. For example:

```Dockerfile
FROM ghcr.io/ublue-os/akmods:coreos-stable-45-7.2.11-300.fc45.x86_64 AS akmods
FROM ghcr.io/ublue-os/akmods-zfs:coreos-stable-45-7.2.11-300.fc45.x86_64 AS akmods-zfs
```

Pin both inputs together. Do not pin only one of them.

When a build has already failed this way, [`AGENTS.md`](AGENTS.md) has the
step-by-step diagnosis: how to confirm the skew, how to trace it back to the
upstream `ublue-os/akmods` job and the OpenZFS kernel-version gate, and how to
pick between waiting, pinning, and switching streams.

## Repository Layout

```text
AGENTS.md                                 agent notes: build-failure diagnosis and upstream tracing
CLAUDE.md                                 pointer to AGENTS.md
CONTRIBUTING.md                           how to work in this repo, and what CI does not prove
Containerfile                             image build definition
build_files/build.sh                      package and service customization inside the image
build_files/kernel-akmods.sh              kernel replacement and common akmods installation
build_files/post-check.sh                 final image validation for kernel and ZFS
build_files/zfs.sh                        ZFS RPM installation and final initramfs generation
ci/boot-test.sh                           boots the published image in a VM and checks ZFS loaded
ci/ublue-os-cosign.pub                    the public key Universal Blue signs the three upstream images with
ci/write-badges.sh                        derives the README status badge JSON
tests/                                    shell tests and Python/PyYAML workflow checks
tests/e2e/                                manual end-to-end image build and rechunk check
.github/workflows/build.yml               build and publish the container image
.github/workflows/status-badges.yml       refresh the status badges on the `status` branch
.github/workflows/coverage-gate.yml       run the suite on the changes build.yml ignores
.github/workflows/nightly-compliance.yml  re-check the published image's signature and tags
.github/workflows/boot-test.yml           boot `:latest` in a VM after every build of main and check ZFS
.github/workflows/auto-qa.yml             compare CI timeouts against observed durations
.github/workflows/labeler.yml             apply the descriptive `area/*` labels
.github/workflows/ai-fix.yml              hand a labelled issue or a review to an agent
.github/workflows/agent-audit.yml         monthly read-back of merged agent pull requests' signature and sign-off record
.github/workflows/agent-signature.yml     check an open agent pull request's description for its signature line (advisory)
.github/workflows/auto-issues.yml         open one issue when the build, nightly check or boot test fails unattended
.github/rulesets/main.json                the ruleset that protects `main`, as applied to it
.github/labeler.yml                       path-to-label map for the above
.github/auto-qa-tuning.json               declared CI timeouts and the drift policy
.github/policies/                         what each workflow's token may do, held to the workflows by a test
renovate.json                             dependency updates, including the Chunkah release tag
docs/manual-input-check.md                Fedora release input-check notes
docs/section-map.txt                      every section of the pages above, and the test that reads it or why none does
docs/quality.md                           where the signal comes from, and what it cannot tell you
docs/metrics.md                           what is measured here and what is not
docs/metrics/                             dated readings of those numbers, each with its commands
docs/strategy.md                          the project's goal, and the commands that read whether it is on track
docs/agent-tasks/                         which agent made a change and for which issue, and dated ledgers of the marks
docs/review-rubric.md                     what a review of a change here should ask
docs/branch-protection.md                 what protects `main`, and how to check it is applied
docs/risk-tiers.md                        how to classify a change, and the evidence each tier needs
docs/multi-agent.md                       who works here, how work reaches an agent, and who merges
docs/SECURITY-AI.md                       what an agent may do here, and what it must not touch
docs/agent-boundaries.md                  which limits on an agent a tool enforces, and which are only asked
docs/ai-ops-runbook.md                    what to do when a workflow, badge, agent run or agent pull request goes red
docs/reflections/                         durable lessons from things that went wrong
.claude/risk-config.json                  the risk tiers as JSON, held equal to that page by a test
```

## Build And Publish

This repo is built by GitHub Actions.

Manual workflow run:

```bash
gh workflow run build.yml
```

The workflow also runs on the default branch according to `.github/workflows/build.yml`.
It builds the complete image, post-processes it with Chunkah, publishes a
single dated tag, signs that digest, copies the exact manifest to the remaining
tags with `latest` last, and verifies every published tag resolves to the signed
digest, on default-branch non-PR runs.

Before building, the workflow makes every pull of a `ghcr.io/ublue-os` image
depend on Universal Blue's signature, checked against `ci/ublue-os-cosign.pub`.
An image that key did not sign stops the build, so nothing is published. If
Universal Blue rotates its key, builds fail until that file is updated from
[theirs](https://github.com/ublue-os/aurora/blob/main/cosign.pub). A local
`podman build` uses your own machine's policy instead.

Chunkah runs after the kernel and ZFS changes have been applied. It rebuilds the
final root filesystem into content-based layers, including both the inherited
Aurora content and this image's replacement kernel and ZFS files. This improves
layer reuse and update resumability; it does not change the files installed in
the image.

The workflow pins Chunkah to an explicit stable release tag and its digest,
`quay.io/coreos/chunkah:v0.7.1@sha256:71e593421c5de7dcc7c8c5c50e98d3bac572055a76f399f61a491d123c20a523`, instead of the floating `latest` tag. A custom
manager in [`renovate.json`](renovate.json) matches that `CHUNKAH_IMAGE:` line
and opens a PR when a newer stable `vX.Y.Z` is published.

Chunkah is pinned by tag and digest. The custom manager captures an optional
`@sha256:...` digest after the tag, and no `packageRule` turns digest or pin
updates off for `quay.io/coreos/chunkah`, so tag and digest move together on
every release. The digest matters more here than for most pins: Chunkah
rewrites the image immediately before it is pushed and signed, so a `v0.7.0`
that was re-pushed upstream would put unreviewed bytes into an image this
repository's key then signs.

Nothing downstream re-checks the result. `build_files/post-check.sh` and
`bootc container lint` run *inside* the `Containerfile`, so they validate the
image before the workflow hands it to Chunkah. The re-layered archive that comes
back out is loaded, tagged, pushed and signed without either check running
again, and `Verify pushed tags share one digest` confirms that every tag
resolves to one manifest — not that the manifest holds what was built.

So the digest is what fixes Chunkah's bytes, not the checks above: they never
see the archive Chunkah writes.

Scheduled builds run weekly on Sunday morning at 05:00 UTC, which is about
1:00 AM Eastern during daylight time. This keeps the image refreshed before a
typical early-morning systemd pull timer without staging a new deployment every
day.

If Aurora or the upstream Universal Blue akmods images publish an important
update during the week, deciding whether to run an out-of-schedule manual build
is up to you.

## Build-Time Validation

Before `bootc container lint`, the `Containerfile` runs
`build_files/post-check.sh`. This is a fail-fast consistency check for the final
image. It is intended to catch cases where RPM metadata says something is
installed but the files needed at boot are missing.

The post-check verifies:

- exactly one kernel module tree exists under `/usr/lib/modules`
- the kernel RPM and module tree agree on the selected kernel version
- ZFS RPMs, userspace commands, shared libraries, systemd units, udev rules, and
  module-load config are present
- ZFS kmod, userspace, and libraries report one OpenZFS version/release
- `spl.ko` and `zfs.ko` exist for the selected kernel
- `modinfo -k <kernel> spl` and `modinfo -k <kernel> zfs` work after `depmod`
- `spl` and `zfs` module vermagic matches the selected kernel
- `spl.ko` and `zfs.ko` are signed by the certificate the image installs at
  `/etc/pki/akmods/certs/akmods-ublue.der`, so a Secure Boot host that enrolled
  it can load them
- the generated initramfs contains `zfs.ko` and `spl.ko`
- critical ZFS kmod RPM payload files are not missing or content-modified, while
  harmless rpm-ostree/bootc ownership/group/timestamp normalization is ignored

These checks do not prove that a real pool imports because the GitHub runner
does not provide those host devices to the image build. They do verify that the
image contains the expected kernel modules, userspace tools, libraries, and boot
integration before it is published.

After every build of `main`, the `Boot test` workflow
([`boot-test.yml`](.github/workflows/boot-test.yml)) boots the published
`:latest` in a throwaway VM and checks that it finishes booting, that the zfs
module loaded, and that `zpool list` reaches it. It does not hold the image
back, because `:latest` has already moved by then; a failed run opens an issue
instead. It cannot import a pool either: the VM has none.

## Rebase An Existing Aurora Install

After your image is published to GHCR, rebase an existing Aurora install to the
custom image. Configure the signature policy first — see
[Trusting The Signing Key](#trusting-the-signing-key) — then switch, replacing
the owner and repository with your fork.

```bash
sudo bootc switch --enforce-container-sigpolicy ghcr.io/<owner>/<repo>:latest
```

Without `--enforce-container-sigpolicy` the image's signature is not checked,
on this rebase or on any later `bootc upgrade`:

```bash
sudo bootc switch ghcr.io/<owner>/<repo>:latest
```

Reboot after the switch, then validate ZFS as you normally would.

Useful post-rebase checks:

```bash
cat /proc/cmdline
lsmod | grep -E 'zfs|spl'
zpool status
```

Your ZFS pools should import normally.

Do not run `zpool upgrade` while you may still want to roll back, even if
`zpool status` suggests it. The upgrade can turn on pool features that the
OpenZFS in an earlier image cannot read. `bootc rollback` would then boot that
image, but it could not import the pool, and the upgrade cannot be undone. A
weekly build can move to a new OpenZFS line, so this applies after later updates
too.

## Signature Verification

```bash
cosign verify --key cosign.pub --new-bundle-format=false ghcr.io/danathar/aurora-zfs-simple:latest
```

`--new-bundle-format=false` makes cosign 3 look for the signature where a host
reads it (the `sha256-<digest>.sig` tag), so a pass here means a host can find
it too.

This is a one-shot manual check, and it proves only what `:latest` pointed at
while the command was running. It does not make anything on the host verify a
later pull. What does that is
[Trusting The Signing Key](#trusting-the-signing-key) plus switching with
`--enforce-container-sigpolicy`, which applies the check to the rebase and to
every `bootc upgrade` after it.

## Project Continuity & Trust

Upstream Aurora has removed ZFS support: its Fedora 45 images do not include it
([ublue-os/aurora#1765](https://github.com/ublue-os/aurora/issues/1765)), and
this repository, along with its sibling
[`zfs-kinoite-complex`](https://github.com/Danathar/zfs-kinoite-complex), is
being pointed to from that upstream thread as a continuation path for ZFS
users being displaced by that change. That means people arriving here may not
already know or trust the maintainer, and are moving involuntarily because
their previous setup is breaking. That's a reasonable thing to be cautious
about, and a reasonable question was already raised publicly about it:
[a prospective user asked](https://github.com/ublue-os/aurora/issues/1765#issuecomment-5515718757)
why they should give a single individual control over what gets installed on
their operating system, independent of whether the image is signed. This
section is the answer to that question.

**What signing does and does not prove.** [Signature
verification](#signature-verification) proves the image you pulled was signed
with this repository's private key. On its own it does not prove which
commit, `Containerfile`, or build run produced that image. Each published image
also carries a build provenance attestation that names the workflow and run
that built it and the commit they ran from. It is issued by GitHub Actions, not
by any key the maintainer holds. It does not list the build's inputs file by
file; the `Containerfile` is the one in that commit, and the upstream builds it
pulled by moving tags are recorded on the image as labels (see
[Which Upstream Builds An Image Came From](#which-upstream-builds-an-image-came-from)).
Those labels come from this repository's build, so they are only as trustworthy
as the signature on the image. To check the attestation:

```bash
gh attestation verify oci://ghcr.io/danathar/aurora-zfs-simple:latest \
  --repo Danathar/aurora-zfs-simple
```

If you want a guarantee that does not depend on this repository's build at
all, build it yourself: this repository's
[`Containerfile`](Containerfile) and
[build workflow](.github/workflows/build.yml) are both plain, readable inputs
with no hidden build step, and you can fork the repository and publish your
own signed image from your own key, from the same source, at any time.

**Maintenance model.** This is a single-maintainer project, assisted by AI
agents as described below in [Maintained with Hive
(ACMM L6)](#maintained-with-hive-acmm-l6); agent pull requests merge once
checks pass, except outreach pull requests and paths that always need a human,
which are held for human review. There is currently no co-maintainer
and no succession plan if the maintainer becomes unavailable. If that matters
to your use case, the lowest-risk path is to fork this repository now, while
it is small and easy to read, rather than depend on it staying maintained
indefinitely.

**If this repository stops being updated**, the published `:latest` image
does not stop working; it stops receiving new kernel/ZFS compatibility fixes
(see [If The Kernel Moves Ahead Of
Aurora](#if-the-kernel-moves-ahead-of-aurora)). Watch the **last good build**
badge at the top of this file — if it stops advancing, treat that as the
signal to switch to a fork you control, which keeps ZFS. Switch back to
upstream Aurora only if you no longer need your ZFS pools (see
[Switching Back To Upstream](#switching-back-to-upstream)).

## About this project

> [!NOTE]
> This image was built with AI assistance and should be treated cautiously.
>
> It is a third-party image. It is not an official Aurora or Universal Blue
> image, is not sanctioned by the Universal Blue project, is not an official
> Fedora image, and is not sanctioned by the Fedora Project.
>
> It replaces the base image's kernel and installs out-of-tree ZFS modules, so
> it is provided as-is, without any promise that it will be safe for your
> systems, pools, or data. Review what it does before rebasing a machine to it,
> and keep backups. The maintainer is not responsible for data loss, an
> unbootable system, a failed build, or other consequences that may result from
> using this image.

## Maintained with Hive (ACMM L6)

Maintenance on this repository is assisted by
[Hivecommons Hive](https://github.com/hivecommons/hive), a system that runs a
fleet of AI agents to continuously review this codebase. This repository's Hive
runs at **ACMM level 6, Autonomous (L6)**. Here that means:

- The agents may file issues and open pull requests. Every pull request an agent
  opens auto-merges once its checks pass; non-outreach pull requests carry no
  level-based `hold`. Outreach pull requests stay held with a `hold` label for
  human review, and so does anything touching the paths that always need a
  human (see the last bullet below).
- L5 added a reviewer agent, which comments on open pull requests with file:line
  evidence but never merges, approves or closes one; an architect agent for RFCs
  and structural changes; and a strategist agent that coordinates the others.
  The telemetry and operations agents ship paused.
- What an agent may do here unattended, and which paths always need a human, is
  set out in [docs/SECURITY-AI.md](docs/SECURITY-AI.md) and
  [docs/risk-tiers.md](docs/risk-tiers.md).

Learn more: [Hive](https://github.com/hivecommons/hive) · [Hive Hub](https://hive.kubestellar.io) · [ACMM levels](https://github.com/hivecommons/hive#acmm-levels) · [full ACMM policy matrix](https://github.com/hivecommons/hive/blob/v4/src/docs/acmm-policy-matrix.md)

## References

- Aurora repo: https://github.com/ublue-os/aurora
- Aurora discussion: https://github.com/ublue-os/aurora/issues/1765
- Universal Blue akmods repo: https://github.com/ublue-os/akmods
- Universal Blue akmods issues: https://github.com/ublue-os/akmods/issues
- Chunkah repo: https://github.com/coreos/chunkah
