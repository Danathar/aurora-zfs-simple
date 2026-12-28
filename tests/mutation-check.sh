#!/usr/bin/env bash
set -euo pipefail

# Mutation check for the lines a change touches in the shipped scripts.
#
# The shell suite proves a script's tests pass. It cannot tell whether any test
# would notice a given line being wrong: a branch can run in every test and
# still have no assertion that depends on it (the four relocation arms of the
# file-read gate in .claude/hooks/gate-git-diff.sh were broken that way with
# the suite green; issue #505). This script asks that question, for changed
# lines only.
#
# For each line that differs from the base revision in a shipped script (every
# tracked *.sh outside tests/, the same set tests/test-coverage.sh declares),
# it writes one small edit into a copy of the checkout -- a comparison flipped,
# `&&` swapped for `||`, an exit status changed, the line replaced by `:` --
# and runs the test files that name that script. A test file
# failing (or timing out) means the edit was caught. An edit no test catches is
# a survivor, and the run fails unless that exact edit is listed in
# tests/mutation-survivors.txt with the reason it changes nothing a test could
# observe.
#
# Edits that `bash -n` rejects are dropped before anything runs: they say
# nothing about the tests.
#
# Which test files run for which script is the TESTS_FOR table below, not a
# search: several tests quote script paths in their fixtures, and running every
# one of them for every edit would spend the budget on files that test
# something else. A changed script with no row stops the run, so a new script
# cannot be skipped silently.
#
# Edits run in parallel, because one at a time a large change to the gate hook
# ran out of budget with half its edits unchecked (issue #572). Each worker has
# a copy of the checkout of its own and holds one edit in it at a time: an edit
# in a shared copy would be seen by the other workers' tests. A worker takes
# the next edit nobody has taken, and writes its verdict only after its copy is
# restored; an edit with no verdict at the end (a worker that stopped, a copy
# it could not restore) stops the run rather than counting as anything.
# Survivors are printed in line order, whatever order the workers finished in.
#
# Before any edit, the test files of every changed script run on the unedited
# copies, in all of them at once. If they fail there, every edit would look
# caught, so the run stops instead; running them side by side is what shows a
# test that cannot share the machine with itself (a fixed scratch path, or a
# time limit it only meets alone) before it turns every edit into a catch.
#
# A workflow file is a target too when TESTS_FOR has a row for it: its tests
# pull a step's `run:` body out of the workflow and execute it, so logic there
# is code like any script's. Only changed lines inside a `run:` block are
# edited; the YAML around them is not. An edit counts as not valid bash when
# its `run:` block, taken out of the YAML, fails `bash -n`. A workflow with no
# row is not a target: most workflows have no test that runs their steps.
#
# A line inside a multi-line single-quoted program in a `run:` block (jq, for
# the two workflows with rows) is not deleted: `:` there is a syntax error in
# that program, which `bash -n` cannot see, so any test running the step would
# "catch" it. The operators above still apply to such a line, but most jq logic
# has none of them, so it is mostly unchecked here.
#
# EXCLUDED_TARGETS are the scripts the shell suite cannot reach at all: they do
# their work at the top level inside an image build (tests/test-coverage.sh
# records each as UNCOVERED, with the reason). No test could catch an edit to
# them, so editing them would only list every line as a survivor.
#
# Usage: tests/mutation-check.sh [BASE_REF]   (default: origin/main)
#   MUTATION_TIMEOUT  seconds one test file may run before the edit counts as
#                     caught (default 300)
#   MUTATION_BUDGET   seconds for the whole run; edits left when it runs out
#                     are reported and the run exits 3 (default 2400)
#   MUTATION_JOBS     edits run at once, each worker in a copy of its own
#                     (default: the processor count, from nproc)
#
# Exit status: 0 every edit was caught or is listed, 1 an unlisted survivor,
# 2 the check could not run, 3 no unlisted survivor so far but the budget ran
# out with edits unchecked. The build.yml step passes on 3, with a warning.

EXCLUDED_TARGETS=(
    "build_files/build.sh"
    "build_files/kernel-akmods.sh"
    "build_files/zfs.sh"
)

# Script -> the test files (space separated, relative to the root) that run it.
declare -A TESTS_FOR=(
    [".claude/hooks/gate-git-diff.sh"]="tests/test-claude-settings.sh tests/test-gate-refusal-corpus.sh tests/test-gate-refusal-docs.sh"
    ["build_files/post-check.sh"]="tests/test-post-check.sh tests/test-post-check-checks.sh"
    ["ci/boot-test.sh"]="tests/test-boot-test.sh"
    ["ci/write-badges.sh"]="tests/test-write-badges.sh"
    [".github/workflows/agent-audit.yml"]="tests/test-agent-audit.sh"
    [".github/workflows/agent-signature.yml"]="tests/test-agent-signature.sh"
)

# from<TAB>to: the first occurrence of `from` on the line becomes `to`. Each
# pair is one edit; a line with several operators gets one edit per pair.
OPERATORS=(
    $' == \t != '
    $' != \t == '
    $' -eq \t -ne '
    $' -ne \t -eq '
    $' -lt \t -ge '
    $' -ge \t -lt '
    $' -gt \t -le '
    $' -le \t -gt '
    $' && \t || '
    $' || \t && '
    $'[[ -z \t[[ -n '
    $'[[ -n \t[[ -z '
    $'[[ ! \t[[ '
    $'if ! \tif '
    $'exit 0\texit 1'
    $'exit 1\texit 0'
    $'return 0\treturn 1'
    $'return 1\treturn 0'
)

die() {
    printf 'mutation-check: %s\n' "$*" >&2
    exit 2
}

BASE_REF="${1:-origin/main}"
TIMEOUT="${MUTATION_TIMEOUT:-300}"
BUDGET="${MUTATION_BUDGET:-2400}"
JOBS="${MUTATION_JOBS:-$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)}"
[[ "${TIMEOUT}" =~ ^[1-9][0-9]*$ ]] || die "MUTATION_TIMEOUT must be a positive integer, got '${TIMEOUT}'"
[[ "${BUDGET}" =~ ^[1-9][0-9]*$ ]] || die "MUTATION_BUDGET must be a positive integer, got '${BUDGET}'"
[[ "${JOBS}" =~ ^[1-9][0-9]*$ ]] || die "MUTATION_JOBS must be a positive integer, got '${JOBS}'"

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not inside a git checkout"
cd -- "${REPO_ROOT}" || die "cannot enter ${REPO_ROOT}"
LEDGER="${REPO_ROOT}/tests/mutation-survivors.txt"
git rev-parse --verify --quiet "${BASE_REF}^{commit}" >/dev/null || die "base revision '${BASE_REF}' does not exist"
mapfile -t targets < <(git ls-files '*.sh' | grep -v '^tests/' | sort) || die "cannot list the tracked scripts"
((${#targets[@]} > 0)) || die "git ls-files found no shipped shell scripts"
mapfile -t workflows < <(git ls-files '.github/workflows/*.yml' '.github/workflows/*.yaml' | sort) ||
    die "cannot list the tracked workflows"
for workflow in "${workflows[@]}"; do
    [[ -n "${TESTS_FOR[${workflow}]+set}" ]] && targets+=("${workflow}")
done

# Ledger entries: file<TAB>from<TAB>original line, trimmed. Keyed by text rather
# than line number so an unrelated edit above a listed line does not unlist it.
declare -A accepted=()
if [[ -f "${LEDGER}" ]]; then
    while IFS= read -r entry; do
        [[ -z "${entry}" || "${entry}" == \#* ]] && continue
        [[ "${entry}" == *$'\t'*$'\t'* ]] || die "ledger line is not file<TAB>operator<TAB>line: ${entry}"
        accepted["${entry}"]=1
    done <"${LEDGER}"
fi

WORK_DIR="$(mktemp -d)" || die "mktemp failed"
trap 'rm -rf -- "${WORK_DIR}"' EXIT
CLAIMS="${WORK_DIR}/claims"
VERDICTS="${WORK_DIR}/verdicts"
mkdir -- "${CLAIMS}" "${VERDICTS}" || die "cannot make the work directories"

trim() {
    local text="$1"
    text="${text#"${text%%[![:space:]]*}"}"
    printf '%s' "${text%"${text##*[![:space:]]}"}"
}

# changed_lines <file>: line numbers in the working tree that differ from the base.
changed_lines() {
    git diff --no-color --unified=0 "${BASE_REF}" -- "$1" |
        sed -nE 's/^@@ -[0-9,]+ \+([0-9]+)(,([0-9]+))? @@.*/\1 \3/p' |
        while read -r start count; do
            count="${count:-1}"
            for ((n = start; n < start + count; n++)); do
                printf '%s\n' "${n}"
            done
        done
}

is_workflow() { [[ "$1" == .github/workflows/* ]]; }

# RUN_BLOCKS_AWK reads a workflow and, for each line inside a `run: |` or
# `run: >` block scalar, prints "<line number> <number of the block's first
# line>". A block holds every line after its `run:` key that is blank or
# indented deeper than the key, which is YAML's own rule for where it ends.
# shellcheck disable=SC2016  # awk program, not shell
RUN_BLOCKS_AWK='
{
    match($0, /^ */)
    indent = RLENGTH
    if (inside) {
        if ($0 ~ /^[ \t]*$/ || indent > key_column) { print NR, first; next }
        inside = 0
    }
    if ($0 ~ /^ *(- +)?run: *[|>][-+0-9]* *(#.*)?$/) {
        inside = 1
        key_column = index($0, "run:") - 1
        first = NR + 1
    }
}'

# run_lines <workflow>: the line numbers inside its run: blocks.
run_lines() { awk "${RUN_BLOCKS_AWK}" "$1" | cut -d' ' -f1; }

# run_block_valid <workflow> <line>: 0 when the run: block holding that line,
# taken out of the YAML the way the runner does (the first non-blank line's
# indentation removed from every line), is valid bash.
run_block_valid() {
    local file="$1" line="$2" first
    first="$(awk "${RUN_BLOCKS_AWK}" "${file}" | awk -v n="${line}" '$1 == n { print $2 }')"
    [[ -n "${first}" ]] || return 1
    awk "${RUN_BLOCKS_AWK}" "${file}" | awk -v f="${first}" '$2 == f { print $1 }' |
        awk 'NR == FNR { keep[$1] = 1; next }
             FNR in keep {
                 if (cut == "" && $0 !~ /^[ \t]*$/) { match($0, /^ */); cut = RLENGTH }
                 print (cut == "" ? "" : substr($0, cut + 1))
             }' - "${file}" | "${BASH}" -n 2>/dev/null
}

# run_line_literal <workflow> <line>: 0 when bash takes that line of a run:
# block as literal text, as it does inside a single-quoted string (or a
# here-document). Found by asking bash: a command substitution that cannot
# parse is put in the line's place, and the block still parses only there.
run_line_literal() {
    local file="$1" line="$2" probe="${WORK_DIR}/probe"
    local -a content
    mapfile -t content <"${file}"
    content[line - 1]="${content[line - 1]%%[![:space:]]*}\$(| |)"
    printf '%s\n' "${content[@]}" >"${probe}"
    run_block_valid "${probe}" "${line}"
}

# Lines whose removal only breaks the syntax, or that do nothing to remove.
STRUCTURE_ONLY_RE='^(fi|then|else|do|done|esac|;;|[{}()]|EOF)$'
OPENS_BLOCK_RE='^(if|elif|while|until|for|case|select)[[:space:]]'
CONTINUES_RE='([[:space:]]in|[\\{(|]|&&)$'
not_deletable() {
    local text="$1"
    [[ -z "${text}" || "${text}" == \#* ]] && return 0
    [[ "${text}" =~ ${STRUCTURE_ONLY_RE} ]] && return 0
    [[ "${text}" =~ ${OPENS_BLOCK_RE} ]] && return 0
    [[ "${text}" =~ ${CONTINUES_RE} ]] && return 0
    return 1
}

# run_tests <copy> <test file>...: 0 when every test file passes in that copy.
run_tests() {
    local copy="$1" test_file
    shift
    for test_file in "$@"; do
        (cd -- "${copy}" && timeout "${TIMEOUT}" "${BASH}" "${test_file}") >/dev/null 2>&1 || return 1
    done
    return 0
}

now() { printf '%(%s)T' -1; }
deadline=$(($(now) + BUDGET))

# Every edit, in the order the report lists them: by script, then by line.
# Index i of each array is one edit.
checked_targets=()
edit_target=()
edit_line=()
edit_operator=()
edit_mutated=()
edit_key=()

for target in "${targets[@]}"; do
    for excluded in "${EXCLUDED_TARGETS[@]}"; do
        [[ "${target}" == "${excluded}" ]] && continue 2
    done
    # A script the change deleted is still listed by git until the deletion is
    # staged; it has no lines to edit.
    [[ -f "${target}" ]] || continue
    mapfile -t lines < <(changed_lines "${target}")
    if is_workflow "${target}"; then
        mapfile -t lines < <(grep -Fxf <(run_lines "${target}") <(printf '%s\n' "${lines[@]}") || true)
        [[ -n "${lines[0]-}" ]] || lines=()
    fi
    ((${#lines[@]} > 0)) || continue

    [[ -n "${TESTS_FOR[${target}]+set}" ]] || die "${target} changed, but TESTS_FOR in $0 has no row for it"
    read -r -a target_tests <<<"${TESTS_FOR[${target}]}"
    for test_file in "${target_tests[@]}"; do
        [[ -f "${test_file}" ]] || die "TESTS_FOR names ${test_file} for ${target}, and it does not exist"
    done
    checked_targets+=("${target}")

    mapfile -t original <"${target}"
    for line_number in "${lines[@]}"; do
        text="${original[line_number - 1]-}"
        trimmed="$(trim "${text}")"
        [[ -z "${trimmed}" || "${trimmed}" == \#* ]] && continue

        edits=()
        for operator in "${OPERATORS[@]}"; do
            from="${operator%%$'\t'*}"
            to="${operator#*$'\t'}"
            [[ "${text}" == *"${from}"* ]] && edits+=("$(trim "${from}")"$'\t'"${text/"${from}"/"${to}"}")
        done
        if ! not_deletable "${trimmed}" &&
            ! { is_workflow "${target}" && run_line_literal "${target}" "${line_number}"; }; then
            edits+=($'delete\t'"${text%%[![:space:]]*}:")
        fi

        for edit in "${edits[@]}"; do
            edit_target+=("${target}")
            edit_line+=("${line_number}")
            edit_operator+=("${edit%%$'\t'*}")
            edit_mutated+=("${edit#*$'\t'}")
            edit_key+=("${target}"$'\t'"${edit%%$'\t'*}"$'\t'"${trimmed}")
        done
    done
done
edit_count=${#edit_target[@]}

# worker <copy>: take each edit no other worker has taken (mkdir is the lock),
# run it in this copy, restore the copy, then record the verdict. A worker that
# cannot restore its copy stops without a verdict for that edit.
worker() {
    local copy="$1" i verdict target
    local -a mutant tests
    for ((i = 0; i < edit_count; i++)); do
        mkdir -- "${CLAIMS}/${i}" 2>/dev/null || continue
        target="${edit_target[i]}"
        if (($(now) >= deadline)); then
            verdict=unrun
        else
            mapfile -t mutant <"${target}"
            mutant[edit_line[i] - 1]="${edit_mutated[i]}"
            printf '%s\n' "${mutant[@]}" >"${copy}/${target}"
            read -r -a tests <<<"${TESTS_FOR[${target}]}"
            if is_workflow "${target}" && ! run_block_valid "${copy}/${target}" "${edit_line[i]}"; then
                verdict=invalid
            elif ! is_workflow "${target}" && ! "${BASH}" -n "${copy}/${target}" 2>/dev/null; then
                verdict=invalid
            elif run_tests "${copy}" "${tests[@]}"; then
                verdict=passed
            else
                verdict=caught
            fi
            if ! cp -p -- "${target}" "${copy}/${target}"; then
                printf 'mutation-check: cannot restore %s in %s\n' "${target}" "${copy}" >&2
                exit 1
            fi
        fi
        printf '%s\n' "${verdict}" >"${VERDICTS}/${i}.part"
        mv -- "${VERDICTS}/${i}.part" "${VERDICTS}/${i}"
    done
}

caught=0
listed=0
survived=0
skipped_budget=0
invalid=0
survivor_report=""

if ((${#checked_targets[@]} > 0)); then
    printf 'mutation-check: %d workers, each in a copy of the checkout of its own\n' "${JOBS}"
    copies=()
    for ((w = 1; w <= JOBS; w++)); do
        cp -a -- "${REPO_ROOT}" "${WORK_DIR}/copy-${w}" || die "cannot copy the checkout"
        copies+=("${WORK_DIR}/copy-${w}")
    done

    # The unedited tests, one changed script at a time, in every copy at once:
    # the same load per processor and per copy as the edits below.
    for target in "${checked_targets[@]}"; do
        read -r -a target_tests <<<"${TESTS_FOR[${target}]}"
        pids=()
        for copy in "${copies[@]}"; do
            run_tests "${copy}" "${target_tests[@]}" &
            pids+=("$!")
        done
        baseline_failed=0
        for pid in "${pids[@]}"; do
            wait "${pid}" || baseline_failed=1
        done
        ((baseline_failed == 0)) || die "the tests for ${target} fail before any edit (${target_tests[*]}), run in ${JOBS} copies at once; fix them or the host first"
    done

    pids=()
    for copy in "${copies[@]}"; do
        worker "${copy}" &
        pids+=("$!")
    done
    for pid in "${pids[@]}"; do
        wait "${pid}" || true
    done
fi

missing=0
first_missing=""
for ((i = 0; i < edit_count; i++)); do
    where="${edit_target[i]}:${edit_line[i]} [${edit_operator[i]}]"
    verdict=""
    [[ -f "${VERDICTS}/${i}" ]] && read -r verdict <"${VERDICTS}/${i}"
    case "${verdict}" in
    caught) caught=$((caught + 1)) ;;
    invalid) invalid=$((invalid + 1)) ;;
    unrun) skipped_budget=$((skipped_budget + 1)) ;;
    passed)
        if [[ -n "${accepted[${edit_key[i]}]+set}" ]]; then
            listed=$((listed + 1))
        else
            survived=$((survived + 1))
            survivor_report+="SURVIVED ${where} $(trim "${edit_mutated[i]}")"$'\n'
            survivor_report+="    ledger line if it is equivalent: ${edit_key[i]//$'\t'/<TAB>}"$'\n'
        fi
        ;;
    *)
        missing=$((missing + 1))
        [[ -n "${first_missing}" ]] || first_missing="${where}"
        ;;
    esac
done
((missing == 0)) || die "no verdict for ${missing} of ${edit_count} edits, the first ${first_missing}; a worker stopped before it restored its copy"

printf 'mutation-check: %d caught, %d listed as equivalent, %d survived, %d not valid bash, %d not run (budget %ss)\n' \
    "${caught}" "${listed}" "${survived}" "${invalid}" "${skipped_budget}" "${BUDGET}"
if ((survived > 0)); then
    printf '%s' "${survivor_report}"
    echo "Add a test that fails on each survivor, or list it in tests/mutation-survivors.txt with the reason no test can tell." >&2
    exit 1
fi
if ((skipped_budget > 0)); then
    echo "mutation-check: ran out of budget with ${skipped_budget} edits unchecked; raise MUTATION_BUDGET or split the change." >&2
    exit 3
fi
exit 0
