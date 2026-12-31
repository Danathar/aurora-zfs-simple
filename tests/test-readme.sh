#!/usr/bin/env bash
#
# Joins README.md to the machine it describes.
#
# README.md is the page a user reads before rebasing a machine onto this image.
# Several tests read it as a *source* — test-docs-paths.sh checks that the paths
# it names exist, test-signing-key.sh its install, policy and switch commands,
# test-renovate.sh its Chunkah pin paragraph, test-quality-docs.sh the build
# badge, test-agent-prompts.sh the meaning of `blocked` — and not one of them
# reads the rest of it as a *subject*. Every claim they do not happen to quote
# was unchecked.
#
# It had already drifted, by omission. "## Build-Time Validation" lists what
# `build_files/post-check.sh` verifies, and the list stopped at the six checks
# the script had before fc50467 added `check_module_signatures` — the check that
# `spl.ko` and `zfs.ko` are signed by the certificate the image installs, whose
# failure is otherwise only visible after the rebase, as a Secure Boot host that
# will not load zfs.ko. A reader deciding whether this image is safe to enroll a
# MOK key for was told the list was complete.
#
# What is checked here, recomputed from the tree rather than restated:
#
#   * the post-check list against `main()` in `build_files/post-check.sh`: a
#     manifest ties every bullet to the check function that implements it and to
#     a line in that function's body, every check `main()` calls must be claimed
#     by a bullet, and every bullet must be claimed by a check — so a new check
#     that the page does not mention fails, which is the failure above;
#   * the script's own "Execution order" header against `main()`;
#   * "What It Uses" against the `Containerfile`'s `FROM` repositories and the
#     workflow's `CHUNKAH_IMAGE`, in both directions;
#   * the `ARG` snippets under "Important Design Detail" against the
#     `Containerfile`'s lines, and the Fedora guard it says exists;
#   * the kernel-pin example against the stages it would replace: the same
#     repositories and stage names, one tag shared by both lines, of the shape
#     the unpinned tag takes once a kernel is spliced in;
#   * the weekly schedule sentence against `build.yml`'s cron;
#   * the badge counts and the build workflow's name against the badges and
#     `build.yml`, and the step name and Chunkah example tag the build section
#     quotes against `build.yml`;
#   * the "Repository Layout" block against the tree, in the direction
#     test-docs-paths.sh does not check: for the directories the block
#     enumerates file by file — `.github/workflows/`, `build_files/`, `ci/`
#     and `docs/` — every tracked entry there has a line;
#   * the label table under "Which Upstream Builds An Image Came From" against
#     the labels build.yml's Chunkah call sets, in both directions, its `jq`
#     filter run against those labels, and the labels it says the build drops
#     against the ones the call drops;
#   * "Rebase An Existing Aurora Install" against "Switching To This Image":
#     the same fork commands both ways, the checked one filled in with this
#     checkout's slug equal to the concrete one test-signing-key.sh holds to
#     build.yml, and the unchecked one differing by the flag alone; its lsmod
#     check against the modules build_files/zfs.sh requires and loads, and run
#     before any zpool command, for the reason ci/boot-test.sh gives;
#   * the two ways out: that upstream Aurora is said to have no ZFS, a fork is
#     the exit that keeps it, `zpool upgrade` is warned against, and neither
#     README.md nor docs/strategy.md calls the removal still to come. Whether
#     upstream ships ZFS is outside this checkout; this holds the warnings only.
#
# The `nvidia-legacy` branch and tag, the upstream discussion link and the
# disclaimer are claims about things outside this checkout, and are left alone.
#
# The bullet reader runs against a fixture first. Markdown wraps, so a bullet
# is a first line plus indented continuation lines; a reader that kept only the
# first line would pass every "matches one bullet" assertion on a truncated
# phrase and fail nothing.

# Most of what this file matches is shell source and Markdown code spans —
# `${KERNEL}` as post-check.sh writes it, a backtick class for a code span —
# which has to reach the matcher unexpanded, so the single quotes are the point
# and SC2016 is off for the file rather than repeated above each.
# shellcheck disable=SC2016

set -uo pipefail

TEST_NAME="test-readme"
TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${TEST_DIR}/.." && pwd)"

# shellcheck source=tests/lib/assert.sh
source "${TEST_DIR}/lib/assert.sh"

README_MD="${REPO_ROOT}/README.md"
POST_CHECK="${REPO_ROOT}/build_files/post-check.sh"
CONTAINERFILE="${REPO_ROOT}/Containerfile"
BUILD_YML="${REPO_ROOT}/.github/workflows/build.yml"

for required in "${README_MD}" "${POST_CHECK}" "${CONTAINERFILE}" "${BUILD_YML}"; do
    assert_file_exists "$(basename "${required}") is present" "${required}"
done
if [[ ! -f "${README_MD}" || ! -f "${POST_CHECK}" || ! -f "${CONTAINERFILE}" || ! -f "${BUILD_YML}" ]]; then
    finish
    exit 1
fi

# --- helpers ------------------------------------------------------------------

# The body of a `## ` section of a Markdown file, up to the next `## `.
section_body() {
    awk -v want="$1" '
        $0 == want { inside = 1; next }
        inside && /^## / { exit }
        inside
    ' "$2"
}

# One line per `- ` bullet of the list that follows the line equal to $1 in the
# text on stdin, continuation lines folded in and runs of whitespace squashed.
# The list ends at the first line that is neither a bullet nor indented.
bullets_after() {
    awk -v lead="$1" '
        !started && $0 == lead { started = 1; next }
        !started { next }
        /^- / {
            if (item != "") print item
            item = substr($0, 3); inlist = 1; next
        }
        inlist && /^[ \t]+[^ \t]/ { sub(/^[ \t]+/, ""); item = item " " $0; next }
        inlist { exit }
        END { if (item != "") print item }
    ' | sed -E 's/[[:space:]]+/ /g; s/ $//'
}

# The body of a shell function in $2, from `name() {` to the closing `}` at
# column 0, with whole-line comments removed so a comment cannot satisfy a
# search for code.
function_body() {
    awk -v name="$1" '
        $0 == name "() {" { inside = 1; next }
        inside && /^}/ { exit }
        inside && !/^[ \t]*#/
    ' "$2"
}

# The contents of the first fenced block in the text on stdin.
first_fence() {
    awk '
        /^```/ { fence++; next }
        fence == 1 { print }
        fence == 2 { exit }
    '
}

# Number words as the README writes them.
word_to_number() {
    case "${1,,}" in
        one) echo 1 ;; two) echo 2 ;; three) echo 3 ;; four) echo 4 ;;
        five) echo 5 ;; six) echo 6 ;; seven) echo 7 ;; eight) echo 8 ;;
        *) echo "unparsed:$1" ;;
    esac
}

# --- 0. the bullet reader, against a fixture ----------------------------------

fixture_bullets="$(bullets_after 'The list:' <<'EOF'
prose before
The list:

- first item
- second item that wraps
  onto a second line
  and a third
- third item

A paragraph after, which is not a bullet.
- a later list that is not this one
EOF
)"
assert_eq "the bullet reader folds wrapped bullets and stops at the list's end" \
    "first item|second item that wraps onto a second line and a third|third item" \
    "$(paste -sd'|' <<<"${fixture_bullets}")"

# --- 1. the post-check list against main() ------------------------------------

VALIDATION="$(section_body '## Build-Time Validation' "${README_MD}")"
if [[ -z "${VALIDATION}" ]]; then
    _fail "README.md still has a Build-Time Validation section" "the heading is gone"
else
    _pass "README.md still has a Build-Time Validation section"
fi

POST_CHECK_BULLETS="$(bullets_after 'The post-check verifies:' <<<"${VALIDATION}")"
bullet_count=0
[[ -n "${POST_CHECK_BULLETS}" ]] && bullet_count=$(wc -l <<<"${POST_CHECK_BULLETS}")
if [[ "${bullet_count}" -gt 0 ]]; then
    _pass "the section lists what the post-check verifies (${bullet_count} bullets)"
else
    _fail "the section lists what the post-check verifies" \
        "no bullets after 'The post-check verifies:'"
fi

MAIN_CHECKS="$(function_body main "${POST_CHECK}" |
    sed -nE 's/^[[:space:]]+(check_[a-z_]+)[[:space:]]*$/\1/p')"
HEADER_ORDER="$(sed -nE 's/^# [0-9]+\. (check_[a-z_]+)$/\1/p' "${POST_CHECK}")"

if [[ -n "${MAIN_CHECKS}" ]]; then
    _pass "main() in post-check.sh calls check functions: $(paste -sd' ' <<<"${MAIN_CHECKS}")"
else
    _fail "main() in post-check.sh calls check functions" "none were read out of main()"
fi
assert_eq "post-check.sh's Execution order header is the order main() runs the checks in" \
    "${MAIN_CHECKS}" "${HEADER_ORDER}"

# function | ERE matched against the flattened bullets | fixed string that has
#            to be in that function's (comment-free) body
#
# A function written `check>helper` is the check the bullet is tied to and the
# helper whose body carries the needle, for a claim the check delegates.
#
# Each row says: this bullet is a claim this function makes good. A bullet may
# be claimed by more than one function — the "are present" bullet lists
# packages and userspace files, and two checks own those — but every bullet
# needs one, and every check main() runs needs one.
POST_CHECK_CLAIMS=(
    'check_kernel_tree|exactly one kernel module tree exists under /usr/lib/modules|find /usr/lib/modules -maxdepth 1 -mindepth 1 -type d'
    'check_kernel_tree|kernel RPM and module tree agree on the selected kernel version|%{VERSION}-%{RELEASE}.%{ARCH}'
    'check_zfs_packages|^ZFS RPMs, userspace commands,|require_rpm "kmod-zfs"'
    'check_zfs_userspace|^ZFS RPMs, userspace commands, shared libraries, systemd units, udev rules, and module-load config are present$|require_ldd_resolved'
    'check_zfs_userspace|systemd units, udev rules|/usr/lib/udev/rules.d/90-zfs.rules'
    'check_zfs_userspace|module-load config|/usr/lib/modules-load.d/zfs.conf'
    'check_zfs_packages|one OpenZFS version/release|require_single_rpm_version "ZFS"'
    'check_zfs_modules|^spl.ko and zfs.ko exist for the selected kernel$|require_glob "spl kernel module"'
    'check_zfs_modules|modinfo -k <kernel> spl and modinfo -k <kernel> zfs work after depmod|depmod -a "${KERNEL}"'
    'check_zfs_modules|module vermagic matches the selected kernel|-F vermagic'
    'check_module_signatures|signed by the certificate the image installs|require_module_signed "${KERNEL}"'
    'check_initramfs|initramfs contains zfs.ko and spl.ko|lsinitrd'
    'check_rpm_payloads|RPM payload files are not missing or content-modified|verify_rpm_payload "kmod-zfs"'
    'check_rpm_payloads>verify_rpm_payload|ownership/group/timestamp normalization is ignored$|payload_flags="${flags:0:5}${flags:8:1}"'
)

# Backticks are Markdown here, not part of the claim.
FLAT_BULLETS="$(tr -d '`' <<<"${POST_CHECK_BULLETS}")"

declare -A claimed_check=()
declare -A claimed_bullet=()
for row in "${POST_CHECK_CLAIMS[@]}"; do
    IFS='|' read -r fn pattern needle <<<"${row}"
    body_fn="${fn#*>}"
    fn="${fn%%>*}"
    claimed_check["${fn}"]=1

    if ! grep -qxF "${fn}" <<<"${MAIN_CHECKS}"; then
        _fail "the claim manifest names only checks main() runs: ${fn}" \
            "${fn} is not called from main(); drop its rows or restore the call"
        continue
    fi

    matches="$(grep -nE -- "${pattern}" <<<"${FLAT_BULLETS}" || true)"
    match_count=0
    [[ -n "${matches}" ]] && match_count=$(wc -l <<<"${matches}")
    if [[ "${match_count}" -eq 1 ]]; then
        _pass "README.md's post-check list states it: ${pattern}"
        claimed_bullet["${matches%%:*}"]=1
    else
        _fail "README.md's post-check list states it exactly once: ${pattern}" \
            "matched ${match_count} bullet(s)"
    fi

    body="$(function_body "${body_fn}" "${POST_CHECK}")"
    assert_contains "and ${body_fn} does it: ${needle}" "${body}" "${needle}"
done

while IFS= read -r check; do
    [[ -z "${check}" ]] && continue
    if [[ -n "${claimed_check[${check}]:-}" ]]; then
        _pass "README.md's post-check list accounts for ${check}"
    else
        _fail "README.md's post-check list accounts for ${check}" \
            "main() runs ${check} and no bullet in 'The post-check verifies:' is tied to it" \
            "add a bullet saying what it verifies, and a row to POST_CHECK_CLAIMS"
    fi
done <<<"${MAIN_CHECKS}"

line_no=0
while IFS= read -r bullet; do
    line_no=$((line_no + 1))
    if [[ -n "${claimed_bullet[${line_no}]:-}" ]]; then
        _pass "post-check bullet ${line_no} is tied to a check"
    else
        _fail "post-check bullet ${line_no} is tied to a check" \
            "no check in post-check.sh's main() is recorded as verifying: ${bullet}"
    fi
done <<<"${FLAT_BULLETS}"

# The signature bullet names the certificate by path; it has to be the one the
# check reads, or the reader enrolls a different key than the modules carry.
signature_bullet="$(grep -E 'signed by the certificate' <<<"${POST_CHECK_BULLETS}" || true)"
bullet_cert="$(grep -oE '`/etc/pki/[^`]+`' <<<"${signature_bullet}" | tr -d '`')"
script_cert="$(function_body check_module_signatures "${POST_CHECK}" |
    sed -nE 's/^[[:space:]]+local cert="([^"]+)"$/\1/p')"
if [[ -n "${script_cert}" ]]; then
    _pass "check_module_signatures names its certificate: ${script_cert}"
else
    _fail "check_module_signatures names its certificate" "no local cert=\"...\" line"
fi
assert_eq "the signature bullet names the certificate the check reads" \
    "${script_cert}" "${bullet_cert}"

# --- 2. What It Uses against the Containerfile and the Chunkah pin ------------

USES="$(section_body '## What It Uses' "${README_MD}")"
uses_images="$(grep -oE '`[a-z0-9.-]+\.io/[^`]+`' <<<"${USES}" | tr -d '`' |
    grep -v '^quay.io/coreos/chunkah' | sort -u)"

cf_arg() {
    sed -nE "s/^ARG $1=(.*)$/\1/p" "${CONTAINERFILE}" | head -1
}
AURORA_IMAGE="$(cf_arg AURORA_IMAGE)"
AURORA_TAG="$(cf_arg AURORA_TAG)"
FEDORA_VERSION="$(cf_arg FEDORA_VERSION)"

# Every image the Containerfile pulls, as the README would write it: the base
# with its tag resolved, the akmods stages as bare repositories (their tags are
# templated on FEDORA_VERSION, which the section does not restate).
cf_images="$(
    printf '%s:%s\n' "${AURORA_IMAGE}" "${AURORA_TAG}"
    sed -nE 's/^FROM (ghcr\.io\/[^:]+):.* AS akmods(-zfs)?$/\1/p' "${CONTAINERFILE}"
)"
cf_images="$(sort -u <<<"${cf_images}")"
if [[ "$(wc -l <<<"${cf_images}")" -eq 3 ]]; then
    _pass "the Containerfile's pulled images were read: $(paste -sd' ' <<<"${cf_images}")"
else
    _fail "the Containerfile's pulled images were read" "got: ${cf_images}"
fi
assert_eq "What It Uses names exactly the images the Containerfile pulls" \
    "${cf_images}" "${uses_images}"

assert_contains "What It Uses gives the base image as the base image" \
    "$(grep -F 'base image:' <<<"${USES}")" "\`${AURORA_IMAGE}:${AURORA_TAG}\`"
assert_contains "and the kernel RPMs as the akmods stage" \
    "$(grep -F 'kernel RPMs:' <<<"${USES}")" \
    "\`$(sed -nE 's/^FROM (ghcr\.io\/[^:]+):.* AS akmods$/\1/p' "${CONTAINERFILE}")\`"
assert_contains "and the ZFS RPMs as the akmods-zfs stage" \
    "$(grep -F 'ZFS RPMs:' <<<"${USES}")" \
    "\`$(sed -nE 's/^FROM (ghcr\.io\/[^:]+):.* AS akmods-zfs$/\1/p' "${CONTAINERFILE}")\`"

CHUNKAH_IMAGE="$(sed -nE 's/^[[:space:]]+CHUNKAH_IMAGE:[[:space:]]*([^[:space:]#]+).*$/\1/p' "${BUILD_YML}")"
if [[ "$(wc -l <<<"${CHUNKAH_IMAGE}")" -eq 1 && -n "${CHUNKAH_IMAGE}" ]]; then
    _pass "build.yml sets CHUNKAH_IMAGE once: ${CHUNKAH_IMAGE}"
else
    _fail "build.yml sets CHUNKAH_IMAGE once" "got: ${CHUNKAH_IMAGE}"
fi
chunkah_repo="${CHUNKAH_IMAGE%%:*}"
assert_contains "What It Uses links the upstream of the image build.yml runs" \
    "$(grep -F 'content-based image layering' <<<"${USES}")" \
    "https://github.com/${chunkah_repo#quay.io/}"

# The one statement about what is absent: no NVIDIA input anywhere it pulls.
assert_not_contains "and, as it says, no NVIDIA image among them" \
    "${cf_images,,}" "nvidia"

# --- 3. Important Design Detail against the Containerfile ---------------------

DESIGN="$(section_body '## Important Design Detail' "${README_MD}")"
design_args="$(awk '/^```Dockerfile/ { f = 1; next } /^```/ { f = 0 } f' <<<"${DESIGN}")"
if [[ -n "${design_args}" ]]; then
    _pass "Important Design Detail quotes Containerfile lines"
else
    _fail "Important Design Detail quotes Containerfile lines" "no Dockerfile fence found"
fi
while IFS= read -r quoted; do
    [[ -z "${quoted}" ]] && continue
    if grep -qxF -- "${quoted}" "${CONTAINERFILE}"; then
        _pass "the Containerfile has the line README.md quotes: ${quoted}"
    else
        _fail "the Containerfile has the line README.md quotes: ${quoted}" \
            "no line in the Containerfile reads exactly that"
    fi
done <<<"${design_args}"

assert_contains "README.md says the Containerfile guards the base's Fedora release" \
    "$(tr '\n' ' ' <<<"${DESIGN}")" "has a guard that fails the build if the stable base"
assert_eq "and the Containerfile compares the base's %fedora to FEDORA_VERSION" "1" \
    "$(grep -cF 'test "$(rpm -E %fedora)" = "${FEDORA_VERSION}"' "${CONTAINERFILE}")"

# --- 4. the kernel pin example against the stages it replaces -----------------

PIN="$(section_body '## Pinning The Kernel If Needed' "${README_MD}")"
pin_lines="$(awk '/^```Dockerfile/ { f = 1; next } /^```/ { f = 0 } f' <<<"${PIN}")"
cf_akmods_lines="$(grep -E '^FROM ghcr\.io/.* AS akmods(-zfs)?$' "${CONTAINERFILE}")"

stage_of() { sed -nE 's/^FROM [^ ]+ AS ([a-z-]+)$/\1/p'; }
repo_of() { sed -nE 's/^FROM ([^:]+):.*$/\1/p'; }
tag_of() { sed -nE 's/^FROM [^:]+:([^ ]+) AS .*$/\1/p'; }

assert_eq "the pin example rewrites exactly the akmods stages, by name" \
    "$(stage_of <<<"${cf_akmods_lines}" | sort)" "$(stage_of <<<"${pin_lines}" | sort)"
assert_eq "and from the same repositories" \
    "$(repo_of <<<"${cf_akmods_lines}" | sort)" "$(repo_of <<<"${pin_lines}" | sort)"

pin_tags="$(tag_of <<<"${pin_lines}" | sort -u)"
assert_eq "both pinned lines carry one tag, as 'Pin both inputs together' says" \
    "1" "$(grep -c . <<<"${pin_tags}")"

# The unpinned tag is coreos-stable-"${FEDORA_VERSION}"-x86_64; a pinned one is
# that with the full kernel release spliced in before the arch.
cf_tag_template="$(tag_of <<<"${cf_akmods_lines}" | sort -u | tr -d '"')"
assert_eq "the Containerfile's two akmods stages share one tag template" \
    'coreos-stable-${FEDORA_VERSION}-x86_64' "${cf_tag_template}"
tag_shape="^coreos-stable-${FEDORA_VERSION}-[0-9]+\.[0-9]+\.[0-9]+-[0-9]+\.fc${FEDORA_VERSION}\.x86_64$"
if [[ "${pin_tags}" =~ ${tag_shape} ]]; then
    _pass "the pinned tag is the template with a Fedora ${FEDORA_VERSION} kernel spliced in: ${pin_tags}"
else
    _fail "the pinned tag is the template with a Fedora ${FEDORA_VERSION} kernel spliced in" \
        "expected to match: ${tag_shape}" "actual: ${pin_tags}"
fi

# --- 5. the schedule sentence against build.yml's cron ------------------------

crons="$(sed -nE "s/^[[:space:]]+- cron: '([^']+)'.*$/\1/p" "${BUILD_YML}")"
assert_eq "build.yml has one schedule" "1" "$(grep -c . <<<"${crons}")"
read -r cron_min cron_hour cron_dom cron_mon cron_dow <<<"${crons}"
days=(Sunday Monday Tuesday Wednesday Thursday Friday Saturday Sunday)
assert_eq "the cron fires on one weekday every week (day-of-month and month are *)" \
    "* *" "${cron_dom} ${cron_mon}"
if [[ "${cron_dow}" =~ ^[0-7]$ && "${cron_min}" =~ ^[0-9]+$ && "${cron_hour}" =~ ^[0-9]+$ ]]; then
    schedule_phrase="$(printf 'weekly on %s morning at %02d:%02d UTC' \
        "${days[cron_dow]}" "$((10#${cron_hour}))" "$((10#${cron_min}))")"
    assert_contains "README.md states the schedule build.yml runs on" \
        "$(tr '\n' ' ' <"${README_MD}" | sed -E 's/[[:space:]]+/ /g')" "${schedule_phrase}"
else
    _fail "the cron's fields are plain numbers" "got: ${crons}"
fi

# --- 6. badges and the build section against build.yml ------------------------

badge_lines="$(grep -E '^\[!\[' "${README_MD}")"
workflow_badges="$(grep -cE 'actions/workflows/[a-z-]+\.yml/badge\.svg' <<<"${badge_lines}")"
endpoint_badges="$(grep -cF 'img.shields.io/endpoint' <<<"${badge_lines}")"
intro="$(tr '\n' ' ' <"${README_MD}" | sed -E 's/[[:space:]]+/ /g')"

said_workflow="$(grep -oE 'The [a-z]+ workflow badges' <<<"${intro}" | awk '{ print $2 }')"
assert_eq "'The N workflow badges' counts the workflow badges" \
    "${workflow_badges}" "$(word_to_number "${said_workflow}")"
said_beside="$(grep -oE 'the [a-z]+ badges beside it' <<<"${intro}" | awk '{ print $2 }')"
assert_eq "'the N badges beside it' counts the status-branch badges" \
    "${endpoint_badges}" "$(word_to_number "${said_beside}")"

while IFS= read -r wf; do
    [[ -z "${wf}" ]] && continue
    assert_file_exists "the badged workflow exists: ${wf}" "${REPO_ROOT}/.github/workflows/${wf}"
done < <(grep -oE 'actions/workflows/[a-z-]+\.yml/badge' <<<"${badge_lines}" |
    sed -E 's#actions/workflows/(.*)/badge#\1#')

build_name="$(sed -nE 's/^name: (.*)$/\1/p' "${BUILD_YML}" | head -1)"
assert_contains "the build badge's description names build.yml's workflow" \
    "${intro}" "**${build_name}** is the one that decides"
assert_contains "and its alt text does too" \
    "$(sed -n 3p "${README_MD}")" "[![${build_name}](https://github.com/"

BUILD="$(section_body '## Build And Publish' "${README_MD}")"
assert_contains "Build And Publish quotes the Chunkah pin build.yml carries" \
    "${BUILD}" "\`${CHUNKAH_IMAGE}\`"
step_names="$(sed -nE 's/^[[:space:]]+- name: (.*)$/\1/p' "${BUILD_YML}")"
quoted_steps="$(grep -oE '`[A-Z][a-z]+( [a-z]+)+`' <<<"${BUILD}" | tr -d '`')"
if [[ -n "${quoted_steps}" ]]; then
    _pass "Build And Publish quotes build.yml step names"
else
    _fail "Build And Publish quotes build.yml step names" "no backticked step name was read"
fi
while IFS= read -r step; do
    [[ -z "${step}" ]] && continue
    if grep -qxF -- "${step}" <<<"${step_names}"; then
        _pass "Build And Publish names a real build.yml step: ${step}"
    else
        _fail "Build And Publish names a real build.yml step: ${step}" \
            "build.yml has no step with that name"
    fi
done <<<"${quoted_steps}"
assert_contains "the manual run it shows is one build.yml accepts" \
    "$(sed -n '/^on:/,/^[a-z]/p' "${BUILD_YML}")" "workflow_dispatch:"

# --- 7. Repository Layout, the direction test-docs-paths.sh does not check ---

LAYOUT="$(section_body '## Repository Layout' "${README_MD}" | first_fence)"
layout_paths="$(awk 'NF { print $1 }' <<<"${LAYOUT}")"
if [[ -n "${layout_paths}" ]]; then
    _pass "the Repository Layout block was read ($(wc -l <<<"${layout_paths}") entries)"
else
    _fail "the Repository Layout block was read" "no entries"
fi

# The directories the block enumerates one entry at a time. `tests/` and
# `.github/` itself are summarised by a line each, so they are not held to it.
for dir in .github/workflows build_files ci docs; do
    tracked="$(cd "${REPO_ROOT}" && git ls-files -- "${dir}/" |
        sed -E "s#^(${dir}/[^/]+/).*#\1#" | sort -u)"
    listed="$(grep -E "^${dir//./\\.}/[^/]+/?$" <<<"${layout_paths}" | sort -u)"
    missing="$(comm -23 <(echo "${tracked}") <(echo "${listed}") | paste -sd' ')"
    if [[ -n "${tracked}" && -z "${missing}" ]]; then
        _pass "Repository Layout lists every tracked entry of ${dir}/"
    else
        _fail "Repository Layout lists every tracked entry of ${dir}/" \
            "tracked but not listed: ${missing:-<${dir}/ has no tracked entries>}"
    fi
done

# --- 8. the image labels against the Chunkah call that sets them --------------

# "Which Upstream Builds An Image Came From" is the only place a user learns
# which label names the akmods build to pin back to, and its `jq` filter is the
# command they copy to read them. The labels are set and dropped by `--label`
# arguments to the Chunkah run in build.yml, which test-build-rechunk.sh pins;
# nothing tied the page to them, so a renamed label would leave a table row
# naming a label no image carries and a filter that silently skips it.
LABELS_SECTION="$(section_body '## Which Upstream Builds An Image Came From' "${README_MD}")"
label_args="$(sed -nE 's/^[[:space:]]+--label "?([^" ]+)"?[[:space:]]*\\?$/\1/p' "${BUILD_YML}")"
set_labels="$(sed -nE 's/^([^=]+)=.*$/\1/p' <<<"${label_args}" | sort -u)"
dropped_labels="$(sed -nE 's/^([^=]+)-$/\1/p' <<<"${label_args}" | sort -u)"
table_labels="$(sed -nE 's/^\| `([^`]+)`[[:space:]]+\|.*$/\1/p' <<<"${LABELS_SECTION}" | sort -u)"

if [[ -n "${set_labels}" && -n "${dropped_labels}" ]]; then
    _pass "build.yml's Chunkah call was read ($(wc -l <<<"${set_labels}") set, $(wc -l <<<"${dropped_labels}") dropped)"
else
    _fail "build.yml's Chunkah call was read" "set: '${set_labels}' dropped: '${dropped_labels}'"
fi
assert_eq "the label table names exactly the labels the Chunkah call sets" \
    "$(paste -sd' ' <<<"${set_labels}")" "$(paste -sd' ' <<<"${table_labels}")"

# The filter is run, not matched: against every label the call sets plus every
# one it drops, it has to keep exactly the table's labels.
jq_filter="$(first_fence <<<"${LABELS_SECTION}" | sed -nE "s/^.*jq '(.*)'[[:space:]]*$/\1/p")"
sample_labels="$(printf '%s\n' "${set_labels}" "${dropped_labels}" |
    jq -Rn '{ Labels: ([inputs | select(length > 0) | { (.): "x" }] | add) }')"
if [[ -n "${jq_filter}" ]] &&
    kept="$(jq -r "${jq_filter} | keys[]" <<<"${sample_labels}" 2>&1)"; then
    assert_eq "the section's jq filter keeps exactly the table's labels" \
        "$(paste -sd' ' <<<"${table_labels}")" "$(sort -u <<<"${kept}" | paste -sd' ')"
else
    _fail "the section's jq filter keeps exactly the table's labels" \
        "filter '${jq_filter}' did not run: ${kept:-no jq command in the fenced block}"
fi

# Each label the call drops for describing Aurora, and the words the closing
# paragraph uses for it. ostree.commit and ostree.final-diffid are dropped too,
# but as ostree bookkeeping the re-layered image no longer matches rather than
# as Aurora's own description, so the page does not list them;
# test-build-rechunk.sh pins those two.
declare -A DROPPED_AS=(
    [io.artifacthub.package.maintainers]="maintainer"
    [io.artifacthub.package.readme-url]="README link"
    [io.artifacthub.package.logo-url]="logo"
    [io.artifacthub.package.keywords]="keywords"
    [io.artifacthub.package.deprecated]="deprecated flag"
    [quay.expires-after]="quay.io expiry"
)
drops_text="$(sed -E 's/[[:space:]]+/ /g' <<<"${LABELS_SECTION}" | tr '\n' ' ')"
while IFS= read -r label; do
    [[ -z "${label}" || "${label}" == ostree.commit || "${label}" == ostree.final-diffid ]] && continue
    if [[ -n "${DROPPED_AS[${label}]:-}" ]]; then
        assert_contains "the section says the build drops ${label}" \
            "${drops_text}" "${DROPPED_AS[${label}]}"
    else
        _fail "the section says the build drops ${label}" \
            "build.yml drops it and this test has no phrase for it; name it on the page and here"
    fi
done <<<"${dropped_labels}"
for label in "${!DROPPED_AS[@]}"; do
    if grep -qxF -- "${label}" <<<"${dropped_labels}"; then
        _pass "the section's dropped ${DROPPED_AS[${label}]} is one build.yml drops"
    else
        _fail "the section's dropped ${DROPPED_AS[${label}]} is one build.yml drops" \
            "build.yml has no --label ${label}-"
    fi
done

# --- 9. Rebase An Existing Aurora Install against the switch section and zfs.sh

# This section is the second place the page gives the rebase command, and the
# one a reader who skipped the top of the page copies. test-signing-key.sh holds
# "Switching To This Image" to build.yml; nothing held this copy to that one, so
# the flag that makes the host check the signature could drop out of it, or its
# reference drift to one the build does not publish, with every test green. Its
# post-rebase checks name the modules build_files/zfs.sh installs, and their
# order is the one ci/boot-test.sh explains: a zpool command loads zfs.ko
# itself, so run before lsmod it would hide a boot that failed to.
REBASE="$(section_body '## Rebase An Existing Aurora Install' "${README_MD}")"
SWITCH="$(section_body '## Switching To This Image' "${README_MD}")"
ZFS_SH="${REPO_ROOT}/build_files/zfs.sh"
BOOT_TEST_SH="${REPO_ROOT}/ci/boot-test.sh"
SIGPOLICY_FLAG='--enforce-container-sigpolicy'

# Every fenced line of a section, fences dropped, in order.
fenced_lines() {
    awk '/^```/ { inside = !inside; next } inside'
}

rebase_switches="$(fenced_lines <<<"${REBASE}" | grep -E '^sudo bootc switch ')"
switch_templates="$(fenced_lines <<<"${SWITCH}" | grep -E '^sudo bootc switch ' | grep -F '<owner>/<repo>')"
if [[ -n "${rebase_switches}" ]]; then
    _pass "Rebase An Existing Aurora Install shows its switch commands ($(wc -l <<<"${rebase_switches}"))"
else
    _fail "Rebase An Existing Aurora Install shows its switch commands" "no sudo bootc switch line in a fence"
fi
assert_eq "its switch commands are the fork templates Switching To This Image gives, both directions" \
    "$(sort -u <<<"${switch_templates}")" "$(sort -u <<<"${rebase_switches}")"

checked_switch="$(grep -F -- "${SIGPOLICY_FLAG}" <<<"${rebase_switches}" | head -1)"
unchecked_switch="$(grep -vF -- "${SIGPOLICY_FLAG}" <<<"${rebase_switches}" | head -1)"
assert_eq "the first command it shows is the one that checks the signature" \
    "${checked_switch}" "$(head -1 <<<"${rebase_switches}")"
assert_eq "and the unchecked one differs from it by the flag alone" \
    "${checked_switch/ ${SIGPOLICY_FLAG}/}" "${unchecked_switch}"

# The template, filled in with this checkout's slug, is the concrete command
# test-signing-key.sh holds to build.yml's registry, name and default tag.
own_slug="$(grep -oE 'https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/actions/workflows/build\.yml' \
    "${README_MD}" | head -1 | sed -E 's#https://github\.com/([^/]+/[^/]+)/actions.*#\1#')"
concrete_switch="$(fenced_lines <<<"${SWITCH}" | grep -E '^sudo bootc switch ' |
    grep -F -- "${SIGPOLICY_FLAG}" | grep -vF '<owner>/<repo>' | head -1)"
if [[ -n "${own_slug}" && -n "${concrete_switch}" ]]; then
    assert_eq "filled in with this repository's slug, it is the concrete switch Switching To This Image gives" \
        "${concrete_switch}" "${checked_switch/<owner>\/<repo>/${own_slug,,}}"
else
    _fail "filled in with this repository's slug, it is the concrete switch Switching To This Image gives" \
        "slug '${own_slug}' or concrete command '${concrete_switch}' not read"
fi

rebase_prose="$(tr '\n' ' ' <<<"${REBASE}" | tr -d '`' | sed -E 's/[[:space:]]+/ /g')"
assert_contains "it sends the reader to configure the policy before the switch" \
    "${rebase_prose}" 'Configure the signature policy first — see [Trusting The Signing Key](#trusting-the-signing-key) — then switch'
assert_contains "and says what dropping the flag costs, as Switching To This Image does" \
    "${rebase_prose}" "Without ${SIGPOLICY_FLAG} the image's signature is not checked, on this rebase or on any later bootc upgrade"
assert_contains "Switching To This Image says the same of every later upgrade" \
    "$(tr '\n' ' ' <<<"${SWITCH}" | tr -d '`' | sed -E 's/[[:space:]]+/ /g')" \
    'on that rebase and on every upgrade after it'

# The post-rebase checks.
post_checks="$(fenced_lines <<<"${REBASE}" | grep -vE '^sudo bootc switch ')"
lsmod_line="$(grep -nE '^lsmod \| grep -E ' <<<"${post_checks}" | head -1)"
listed_modules="$(sed -nE "s/^[0-9]+:lsmod \| grep -E '([^']+)'.*$/\1/p" <<<"${lsmod_line}" | tr '|' '\n' | sort -u)"
installed_modules="$(sed -nE 's/^for module in (.+); do$/\1/p' "${ZFS_SH}" | tr ' ' '\n' | sort -u)"
if [[ -n "${installed_modules}" ]]; then
    _pass "build_files/zfs.sh still names the modules it requires ($(paste -sd' ' <<<"${installed_modules}"))"
else
    _fail "build_files/zfs.sh still names the modules it requires" "no 'for module in ...; do' loop"
fi
assert_eq "the lsmod check looks for exactly the modules zfs.sh requires the image to carry" \
    "$(paste -sd' ' <<<"${installed_modules}")" "$(paste -sd' ' <<<"${listed_modules}")"
assert_contains "and zfs.sh loads zfs at boot, which is why lsmod should list it untouched" \
    "$(grep -vE '^[[:space:]]*#' "${ZFS_SH}")" 'echo "zfs" >/usr/lib/modules-load.d/zfs.conf'

first_userspace="$(grep -nE '^(sudo )?(zpool|zfs) ' <<<"${post_checks}" | head -1 | cut -d: -f1)"
if [[ -n "${lsmod_line}" && -n "${first_userspace}" && "${lsmod_line%%:*}" -lt "${first_userspace}" ]]; then
    _pass "lsmod runs before any zpool or zfs command"
else
    _fail "lsmod runs before any zpool or zfs command" \
        "lsmod at line '${lsmod_line%%:*}', first zpool/zfs at '${first_userspace}' of the checks block"
fi
assert_contains "for the reason ci/boot-test.sh gives for its own order" \
    "$(cat "${BOOT_TEST_SH}")" 'any zfs or zpool command before module:zfs would load the module'
assert_contains "the zpool the checks run comes from the zfs userspace package zfs.sh installs" \
    "$(grep -vE '^[[:space:]]*#' "${ZFS_SH}")" '/tmp/rpms/kmods/zfs/zfs-*.rpm'
assert_contains "and it reboots before checking, since the module loads at boot" \
    "${rebase_prose}" 'Reboot after the switch, then validate ZFS'

# --- 10. the ways out, and what each costs a ZFS pool -------------------------

# A section's prose with code-span backticks dropped and wrapping undone.
flat_section() {
    section_body "$1" "$2" | tr '\n' ' ' | tr -d '`' | sed -E 's/[[:space:]]+/ /g'
}

assert_contains "Switching Back To Upstream says pools will not import there" \
    "$(flat_section '## Switching Back To Upstream' "${README_MD}")" \
    'Upstream Aurora has no ZFS, so your ZFS pools will not import there.'
continuity="$(flat_section '## Project Continuity & Trust' "${README_MD}")"
assert_contains "Project Continuity & Trust names a fork as the exit that keeps ZFS" \
    "${continuity}" 'switch to a fork you control, which keeps ZFS.'
assert_contains "and upstream as the exit only for those done with their pools" \
    "${continuity}" 'Switch back to upstream Aurora only if you no longer need your ZFS pools'
assert_contains "the post-rebase checks warn against zpool upgrade while rollback matters" \
    "${rebase_prose}" 'Do not run zpool upgrade while you may still want to roll back'

for page in "${README_MD}" "${REPO_ROOT}/docs/strategy.md"; do
    if tr '\n' ' ' <"${page}" | grep -E 'Aurora[[:space:]]+is[[:space:]]+(removing|dropping)' >/dev/null; then
        _fail "$(basename "${page}") describes the upstream ZFS removal as done" \
            "it still says Aurora is removing or dropping ZFS"
    else
        _pass "$(basename "${page}") describes the upstream ZFS removal as done"
    fi
done

finish
