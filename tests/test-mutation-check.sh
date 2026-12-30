#!/usr/bin/env bash
# shellcheck disable=SC2016  # fixture script text and sed edits are written unexpanded on purpose
set -uo pipefail

# Exercise tests/mutation-check.sh against a throwaway git repository.
#
# The fixture has the layout the check reads -- tracked shell scripts, a script
# named in its TESTS_FOR table, and that script's test file -- but the script is
# a few lines long and its test runs in milliseconds, so each case here is a
# real run of the check, edits and all. What is worth testing is the verdict:
# an edit a test notices passes, one nothing notices fails until the ledger
# lists it, and anything that would make every edit look caught (a red
# baseline, a missing row, a bad base) stops the run instead of passing it.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
CHECK="${SCRIPT_DIR}/mutation-check.sh"

failures=0
tests_run=0

WORK_DIR="$(mktemp -d)"
cleanup() {
    [[ -n "${WORK_DIR:-}" && -d "${WORK_DIR}" ]] && rm -rf -- "${WORK_DIR}"
}
trap cleanup EXIT

pass() { printf 'ok - %s\n' "$*"; }
fail() {
    printf 'not ok - %s\n' "$*" >&2
    failures=$((failures + 1))
}
check() {
    local description="$1" result="$2"
    shift 2
    tests_run=$((tests_run + 1))
    if [[ "${result}" == "0" ]]; then
        pass "${description}"
    else
        fail "${description}${*:+: $*}"
    fi
}
assert_status() {
    local description="$1" expected="$2" actual="$3"
    if [[ "${expected}" == "${actual}" ]]; then
        check "${description}" 0
    else
        check "${description}" 1 "expected exit ${expected}, got ${actual}"
    fi
}
assert_contains() {
    local description="$1" haystack="$2" needle="$3"
    if [[ "${haystack}" == *"${needle}"* ]]; then
        check "${description}" 0
    else
        check "${description}" 1 "output did not contain '${needle}'"
    fi
}

# new_fixture <dir>: a committed repository whose boot-test.sh test catches
# every edit of the base script. Cases then change the script on top of it.
new_fixture() {
    local dir="$1"
    mkdir -p "${dir}/ci" "${dir}/tests" "${dir}/build_files"
    cp -- "${CHECK}" "${dir}/tests/mutation-check.sh"
    # In EXCLUDED_TARGETS: tracked, but never edited.
    printf '#!/usr/bin/env bash\necho build\n' >"${dir}/build_files/build.sh"
    cat >"${dir}/ci/boot-test.sh" <<'SCRIPT'
#!/usr/bin/env bash
answer=no
if [[ "${1:-}" == yes ]]; then
    answer=yes
fi
echo "${answer}"
SCRIPT
    cat >"${dir}/tests/test-boot-test.sh" <<'TEST'
#!/usr/bin/env bash
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
[[ "$(bash "${root}/ci/boot-test.sh" yes)" == yes ]] || exit 1
[[ "$(bash "${root}/ci/boot-test.sh" no)" == no ]] || exit 1
TEST
    git -C "${dir}" init -q -b main
    commit_fixture "${dir}"
}

commit_fixture() {
    git -C "$1" -c user.name=fixture -c user.email=fixture@example.invalid add -A
    git -C "$1" -c user.name=fixture -c user.email=fixture@example.invalid commit -q -m base
}

# run_check <dir> [VAR=value...]: run the fixture's copy against main, output on stdout.
run_check() {
    local dir="$1"
    shift
    (cd -- "${dir}" && env "$@" "${BASH}" tests/mutation-check.sh main 2>&1)
}

# --- An unchanged script gives nothing to edit -------------------------------
new_fixture "${WORK_DIR}/same"
output="$(run_check "${WORK_DIR}/same")"
assert_status "nothing changed: exit 0" 0 "$?"
assert_contains "nothing changed: no edits counted" "${output}" "0 caught, 0 listed as equivalent, 0 survived"

# --- A changed line the test notices ------------------------------------------
new_fixture "${WORK_DIR}/caught"
sed -i 's/== yes ]]/== yes ]] || [[ "${1:-}" == y ]]/' "${WORK_DIR}/caught/ci/boot-test.sh"
cat >>"${WORK_DIR}/caught/tests/test-boot-test.sh" <<'TEST'
[[ "$(bash "${root}/ci/boot-test.sh" y)" == yes ]] || exit 1
TEST
output="$(run_check "${WORK_DIR}/caught")"
assert_status "every edit of the changed line caught: exit 0" 0 "$?"
assert_contains "the first == flipped and the || swapped are both caught" "${output}" "2 caught, 0 listed as equivalent, 0 survived"
assert_contains "with MUTATION_JOBS unset, one worker per processor" "${output}" "mutation-check: $(nproc) workers"

# --- Lines that give no edit to run -----------------------------------------
new_fixture "${WORK_DIR}/comment"
printf '# answer == yes only when asked, exit 0 either way\n' >>"${WORK_DIR}/comment/ci/boot-test.sh"
output="$(run_check "${WORK_DIR}/comment")"
assert_status "a changed comment: exit 0" 0 "$?"
assert_contains "a comment is not edited, though it holds operators" "${output}" "0 caught, 0 listed as equivalent, 0 survived, 0 not valid bash"

new_fixture "${WORK_DIR}/invalid"
cat >"${WORK_DIR}/invalid/ci/boot-test.sh" <<'SCRIPT'
#!/usr/bin/env bash
{
    echo "${1:-no}"
} | cat
SCRIPT
commit_fixture "${WORK_DIR}/invalid"
sed -i 's/^} | cat$/} | cat -/' "${WORK_DIR}/invalid/ci/boot-test.sh"
output="$(run_check "${WORK_DIR}/invalid")"
assert_status "an edit bash cannot parse is not a verdict: exit 0" 0 "$?"
assert_contains "deleting a group's closing line is counted as not valid bash, not as caught" "${output}" "0 caught, 0 listed as equivalent, 0 survived, 1 not valid bash"

# --- Each edit is undone before the next script's tests run ------------------
new_fixture "${WORK_DIR}/two"
printf '#!/usr/bin/env bash\necho state\n' >"${WORK_DIR}/two/ci/write-badges.sh"
cat >"${WORK_DIR}/two/tests/test-write-badges.sh" <<'TEST'
#!/usr/bin/env bash
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
[[ "$(bash "${root}/ci/write-badges.sh")" == state ]] || exit 1
[[ "$(bash "${root}/ci/boot-test.sh" yes)" == yes ]] || exit 1
TEST
commit_fixture "${WORK_DIR}/two"
sed -i 's/^    answer=yes$/    answer="yes"/' "${WORK_DIR}/two/ci/boot-test.sh"
sed -i 's/^echo state$/echo "state"/' "${WORK_DIR}/two/ci/write-badges.sh"
output="$(run_check "${WORK_DIR}/two")"
assert_status "the second script's tests run against the first script as it was" 0 "$?"
assert_contains "one edit per changed line, both caught" "${output}" "2 caught, 0 listed as equivalent, 0 survived"

# --- A changed line nothing checks --------------------------------------------
new_fixture "${WORK_DIR}/survives"
sed -i 's/^echo "${answer}"$/echo "${answer}"\necho "checked ${answer}" >\&2/' "${WORK_DIR}/survives/ci/boot-test.sh"
output="$(run_check "${WORK_DIR}/survives")"
assert_status "an edit no test notices fails the run" 1 "$?"
assert_contains "the survivor is named with its line and the edit" "${output}" "SURVIVED ci/boot-test.sh:7 [delete] :"
assert_contains "the ledger line to add is printed" "${output}" 'ci/boot-test.sh<TAB>delete<TAB>echo "checked ${answer}" >&2'

printf '# stderr is for people\nci/boot-test.sh\tdelete\techo "checked ${answer}" >&2\n' \
    >"${WORK_DIR}/survives/tests/mutation-survivors.txt"
output="$(run_check "${WORK_DIR}/survives")"
assert_status "the same survivor listed in the ledger passes" 0 "$?"
assert_contains "a listed survivor is counted as listed" "${output}" "0 caught, 1 listed as equivalent, 0 survived"

printf 'ci/boot-test.sh delete echo\n' >"${WORK_DIR}/survives/tests/mutation-survivors.txt"
output="$(run_check "${WORK_DIR}/survives")"
assert_status "a ledger line without its two tabs stops the run" 2 "$?"
assert_contains "the malformed ledger line is quoted" "${output}" "ledger line is not file<TAB>operator<TAB>line"

# --- An edit that hangs the test counts as caught -----------------------------
new_fixture "${WORK_DIR}/hangs"
cat >"${WORK_DIR}/hangs/ci/boot-test.sh" <<'SCRIPT'
#!/usr/bin/env bash
i=0
while [[ "${i}" -lt 3 ]]; do
    i=$((i + 1))
done
echo "${1:-no}"
SCRIPT
commit_fixture "${WORK_DIR}/hangs"
sed -i 's/i=$((i + 1))/i=$(( i + 1 ))/' "${WORK_DIR}/hangs/ci/boot-test.sh"
hang_started=${SECONDS}
output="$(run_check "${WORK_DIR}/hangs" MUTATION_TIMEOUT=2)"
assert_status "a loop that never ends under an edit is caught by the time limit" 0 "$?"
assert_contains "deleting the loop's step is counted as caught" "${output}" "1 caught, 0 listed as equivalent, 0 survived"
check "the time limit is MUTATION_TIMEOUT's, not the default" \
    "$((SECONDS - hang_started < 60 ? 0 : 1))" "took $((SECONDS - hang_started))s"

# --- Runs that cannot give a verdict ------------------------------------------
new_fixture "${WORK_DIR}/red"
printf 'exit 1\n' >>"${WORK_DIR}/red/tests/test-boot-test.sh"
printf 'echo extra\n' >>"${WORK_DIR}/red/ci/boot-test.sh"
output="$(run_check "${WORK_DIR}/red")"
assert_status "a test that fails before any edit stops the run" 2 "$?"
assert_contains "the failing baseline is named" "${output}" "the tests for ci/boot-test.sh fail before any edit"

new_fixture "${WORK_DIR}/norow"
printf '#!/usr/bin/env bash\necho new\n' >"${WORK_DIR}/norow/ci/new-tool.sh"
# In CI the new file is committed; here, telling git about it is enough.
git -C "${WORK_DIR}/norow" add --intent-to-add ci/new-tool.sh
output="$(run_check "${WORK_DIR}/norow")"
assert_status "a changed script with no TESTS_FOR row stops the run" 2 "$?"
assert_contains "the missing row is named" "${output}" "ci/new-tool.sh changed, but TESTS_FOR"

new_fixture "${WORK_DIR}/nobase"
output="$(cd -- "${WORK_DIR}/nobase" && "${BASH}" tests/mutation-check.sh no-such-ref 2>&1)"
assert_status "a base revision that does not exist stops the run" 2 "$?"
assert_contains "the missing base is named" "${output}" "base revision 'no-such-ref' does not exist"

new_fixture "${WORK_DIR}/budget"
printf 'sleep 2\n' >>"${WORK_DIR}/budget/tests/test-boot-test.sh"
sed -i 's/^echo "${answer}"$/echo "${answer}"\necho done >\&2/' "${WORK_DIR}/budget/ci/boot-test.sh"
sed -i 's/== yes ]]/== yes ]] || [[ "${1:-}" == y ]]/' "${WORK_DIR}/budget/ci/boot-test.sh"
output="$(run_check "${WORK_DIR}/budget" MUTATION_BUDGET=1)"
assert_status "edits left unchecked when the budget runs out have an exit status of their own" 3 "$?"
assert_contains "the unchecked edits are counted" "${output}" "ran out of budget"

# The workflow step decides what each exit status does to the pull request.
# Only running out of time passes, with a warning. The step's own run: body is
# taken out of build.yml and run against a stand-in for the script.
step_root="${WORK_DIR}/step"
mkdir -p "${step_root}/tests"
printf '#!/usr/bin/env bash\nexit "${FAKE_STATUS}"\n' >"${step_root}/tests/mutation-check.sh"
chmod +x "${step_root}/tests/mutation-check.sh"
step_body="$("${WORKFLOW_PYTHON:-python3}" - "${SCRIPT_DIR}/../.github/workflows/build.yml" <<'PY'
import sys, yaml
steps = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))["jobs"]["mutation"]["steps"]
print(next(s["run"] for s in steps if s.get("name") == "Edit changed lines and run their tests"))
PY
)"
assert_contains "the mutation step runs the script" "${step_body}" "./tests/mutation-check.sh"
for row in '0 0' '1 1' '2 2' '3 0'; do
    read -r fake want <<<"${row}"
    output="$(cd "${step_root}" && FAKE_STATUS="${fake}" BASE_REF=main bash -e -o pipefail -c "${step_body}" 2>&1)"
    assert_status "the mutation step ends ${want} when the script exits ${fake}" "${want}" "$?"
done
assert_contains "running out of time leaves a warning on the run" "${output}" "::warning::"

new_fixture "${WORK_DIR}/jobs"
output="$(run_check "${WORK_DIR}/jobs" MUTATION_JOBS=0)"
assert_status "a worker count that is not a positive integer stops the run" 2 "$?"
assert_contains "the bad worker count is named" "${output}" "MUTATION_JOBS must be a positive integer, got '0'"

# --- Edits run in parallel, each worker in a copy of its own (#572) ----------
# The test file waits until three copies have each run it, so the unedited
# tests pass only when they run in three separate copies at the same time.
new_fixture "${WORK_DIR}/parallel"
mkdir -p "${WORK_DIR}/parallel-seen"
cat >"${WORK_DIR}/parallel/tests/test-boot-test.sh" <<'TEST'
#!/usr/bin/env bash
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
: >"${SEEN_DIR}/${root##*/}"
for _ in $(seq 1 100); do
    (($(ls -- "${SEEN_DIR}" | wc -l) >= 3)) && break
    sleep 0.2
done
(($(ls -- "${SEEN_DIR}" | wc -l) >= 3)) || exit 1
[[ "$(bash "${root}/ci/boot-test.sh" yes)" == yes ]] || exit 1
[[ "$(bash "${root}/ci/boot-test.sh" no)" == no ]] || exit 1
[[ "$(bash "${root}/ci/boot-test.sh" y)" == yes ]] || exit 1
TEST
sed -i 's/== yes ]]/== yes ]] || [[ "${1:-}" == y ]]/' "${WORK_DIR}/parallel/ci/boot-test.sh"
output="$(run_check "${WORK_DIR}/parallel" MUTATION_JOBS=3 SEEN_DIR="${WORK_DIR}/parallel-seen")"
assert_status "the unedited tests run in every copy at once" 0 "$?"
assert_contains "MUTATION_JOBS sets the worker count" "${output}" "mutation-check: 3 workers"
assert_contains "the edits are still each caught" "${output}" "2 caught, 0 listed as equivalent, 0 survived"
copies_seen="$(find "${WORK_DIR}/parallel-seen" -type f | wc -l)"
check "each worker ran the tests in a copy of its own" "$((copies_seen == 3 ? 0 : 1))" "saw ${copies_seen} copies"

# Two changed scripts: the first one's unedited tests finish before the second
# one's start, so a copy never holds two test files at once.
new_fixture "${WORK_DIR}/turns"
printf '#!/usr/bin/env bash\necho state\n' >"${WORK_DIR}/turns/ci/write-badges.sh"
for name in boot-test write-badges; do
    cat >"${WORK_DIR}/turns/tests/test-${name}.sh" <<'TEST'
#!/usr/bin/env bash
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
mkdir -- "${root}/in-use" || exit 1
trap 'rmdir -- "${root}/in-use"' EXIT
sleep 1
TEST
done
cat >>"${WORK_DIR}/turns/tests/test-boot-test.sh" <<'TEST'
[[ "$(bash "${root}/ci/boot-test.sh" yes)" == yes ]] || exit 1
TEST
cat >>"${WORK_DIR}/turns/tests/test-write-badges.sh" <<'TEST'
[[ "$(bash "${root}/ci/write-badges.sh")" == state ]] || exit 1
TEST
commit_fixture "${WORK_DIR}/turns"
sed -i 's/^    answer=yes$/    answer="yes"/' "${WORK_DIR}/turns/ci/boot-test.sh"
sed -i 's/^echo state$/echo "state"/' "${WORK_DIR}/turns/ci/write-badges.sh"
output="$(run_check "${WORK_DIR}/turns" MUTATION_JOBS=1)"
assert_status "each changed script's unedited tests run after the one before" 0 "$?"
assert_contains "both scripts' edits are still caught" "${output}" "2 caught, 0 listed as equivalent, 0 survived"

# The edit of line 7 makes its test slow, so it finishes after the edit of
# line 8; the report still lists line 7 first.
new_fixture "${WORK_DIR}/order"
printf 'echo first >&2\necho second >&2\n' >>"${WORK_DIR}/order/ci/boot-test.sh"
printf 'grep -q first "${root}/ci/boot-test.sh" || sleep 3\n' >>"${WORK_DIR}/order/tests/test-boot-test.sh"
output="$(run_check "${WORK_DIR}/order" MUTATION_JOBS=2)"
assert_status "two survivors fail the run" 1 "$?"
if [[ "${output}" == *"SURVIVED ci/boot-test.sh:7 "*"SURVIVED ci/boot-test.sh:8 "* ]]; then
    check "survivors are listed in line order, not the order they finished" 0
else
    check "survivors are listed in line order, not the order they finished" 1 "output: ${output}"
fi

# A copy the worker cannot restore leaves its edit with no verdict, and that
# stops the run instead of counting the edit as anything. Under the edit, the
# test turns the script in its copy into a link to nowhere, which cp will not
# write through.
new_fixture "${WORK_DIR}/lost"
cat >"${WORK_DIR}/lost/tests/test-boot-test.sh" <<'TEST'
#!/usr/bin/env bash
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
grep -q 'answer="yes"' "${root}/ci/boot-test.sh" || ln -sfn /nonexistent/mutation-check "${root}/ci/boot-test.sh"
TEST
sed -i 's/^    answer=yes$/    answer="yes"/' "${WORK_DIR}/lost/ci/boot-test.sh"
output="$(run_check "${WORK_DIR}/lost" MUTATION_JOBS=2)"
assert_status "an edit with no verdict stops the run" 2 "$?"
assert_contains "the edit with no verdict is named" "${output}" "no verdict for 1 of 1 edits, the first ci/boot-test.sh:4 [delete]"

# --- A script the change deleted has nothing to edit --------------------------
new_fixture "${WORK_DIR}/deleted"
rm -- "${WORK_DIR}/deleted/ci/boot-test.sh"
output="$(run_check "${WORK_DIR}/deleted")"
assert_status "a deleted script runs no edits" 0 "$?"
assert_contains "the deleted script's lines are not edited" "${output}" "0 caught, 0 listed as equivalent, 0 survived"

# --- Scripts only an image build runs are left out ---------------------------
new_fixture "${WORK_DIR}/excluded"
printf 'exit 0\n' >>"${WORK_DIR}/excluded/build_files/build.sh"
output="$(run_check "${WORK_DIR}/excluded")"
assert_status "a change to an image-build-only script runs no edits" 0 "$?"
assert_contains "its changed line is not edited" "${output}" "0 caught, 0 listed as equivalent, 0 survived"

# --- Workflow run: blocks a test executes are edited too (#527) --------------
# The fixture's workflow has a TESTS_FOR row (agent-signature.yml), and its
# test pulls the run: block out of the YAML and runs it, as the real
# tests/test-agent-signature.sh does.
new_workflow_fixture() {
    local dir="$1"
    new_fixture "${dir}"
    mkdir -p "${dir}/.github/workflows"
    cat >"${dir}/.github/workflows/agent-signature.yml" <<'YAML'
name: Signature
on: pull_request
jobs:
  signature:
    runs-on: ubuntu-latest
    env:
      MODE: strict
    steps:
      - name: Check
        run: |
          if [[ "${BODY:-}" == *sig* ]]; then
            echo signed
          else
            echo unsigned
          fi
YAML
    cat >"${dir}/.github/workflows/other.yml" <<'YAML'
name: Other
on: push
jobs:
  other:
    runs-on: ubuntu-latest
    steps:
      - run: |
          echo other
YAML
    cat >"${dir}/tests/test-agent-signature.sh" <<'TEST'
#!/usr/bin/env bash
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
step="$(sed -n '/run: |/,$p' "${root}/.github/workflows/agent-signature.yml" | sed '1d; s/^          //')"
[[ "$(BODY=sig bash -c "${step}")" == signed ]] || exit 1
[[ "$(BODY=none bash -c "${step}")" == unsigned ]] || exit 1
TEST
    commit_fixture "${dir}"
}

new_workflow_fixture "${WORK_DIR}/wf-caught"
sed -i 's/^            echo signed$/            echo "signed"/' "${WORK_DIR}/wf-caught/.github/workflows/agent-signature.yml"
output="$(run_check "${WORK_DIR}/wf-caught")"
assert_status "a changed run: line the workflow's test notices: exit 0" 0 "$?"
assert_contains "the changed run: line is edited and the edit caught" "${output}" "1 caught, 0 listed as equivalent, 0 survived"

new_workflow_fixture "${WORK_DIR}/wf-survives"
sed -i 's/^            echo signed$/            echo signed\n            echo "checked" >\&2/' \
    "${WORK_DIR}/wf-survives/.github/workflows/agent-signature.yml"
output="$(run_check "${WORK_DIR}/wf-survives")"
assert_status "a run: line no test notices fails the run" 1 "$?"
assert_contains "the workflow survivor is named with its line and the edit" "${output}" \
    "SURVIVED .github/workflows/agent-signature.yml:13 [delete] :"
assert_contains "the workflow survivor's ledger line is printed" "${output}" \
    '.github/workflows/agent-signature.yml<TAB>delete<TAB>echo "checked" >&2'

new_workflow_fixture "${WORK_DIR}/wf-yaml"
sed -i 's/^      MODE: strict$/      MODE: lax/' "${WORK_DIR}/wf-yaml/.github/workflows/agent-signature.yml"
sed -i 's/^          echo other$/          echo "other" \&\& exit 0/' "${WORK_DIR}/wf-yaml/.github/workflows/other.yml"
output="$(run_check "${WORK_DIR}/wf-yaml")"
assert_status "YAML outside run: blocks, and a workflow with no row, are not targets" 0 "$?"
assert_contains "neither change is edited" "${output}" "0 caught, 0 listed as equivalent, 0 survived"

new_workflow_fixture "${WORK_DIR}/wf-invalid"
cat >"${WORK_DIR}/wf-invalid/.github/workflows/agent-signature.yml" <<'YAML'
jobs:
  signature:
    steps:
      - run: |
          {
            echo "${BODY:-none}"
          } | cat
YAML
printf '#!/usr/bin/env bash\nexit 0\n' >"${WORK_DIR}/wf-invalid/tests/test-agent-signature.sh"
commit_fixture "${WORK_DIR}/wf-invalid"
sed -i 's/^          } | cat$/          } | cat -/' "${WORK_DIR}/wf-invalid/.github/workflows/agent-signature.yml"
output="$(run_check "${WORK_DIR}/wf-invalid")"
assert_status "a run: block edit bash cannot parse is not a verdict: exit 0" 0 "$?"
assert_contains "deleting the run: block's closing line is counted as not valid bash" "${output}" \
    "0 caught, 0 listed as equivalent, 0 survived, 1 not valid bash"

# A weak test: it only checks that a signed body passes. Deleting a line of the
# jq program would break jq, not bash, and so look caught whatever the test
# asserts.
new_workflow_fixture "${WORK_DIR}/wf-jq"
cat >"${WORK_DIR}/wf-jq/.github/workflows/agent-signature.yml" <<'YAML'
jobs:
  signature:
    steps:
      - run: |
          found="$(jq -nr '
            env.BODY
            | split("\n")
            | map(select(. == "sig"))
            | first // empty')"
          [[ -n "${found}" ]]
YAML
cat >"${WORK_DIR}/wf-jq/tests/test-agent-signature.sh" <<'TEST'
#!/usr/bin/env bash
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
step="$(sed -n '/run: |/,$p' "${root}/.github/workflows/agent-signature.yml" | sed '1d; s/^          //')"
BODY=$'sig\nother' bash -c "${step}"
TEST
commit_fixture "${WORK_DIR}/wf-jq"
sed -i 's/^            | split("\\n")$/            | split("\\n") /' "${WORK_DIR}/wf-jq/.github/workflows/agent-signature.yml"
output="$(run_check "${WORK_DIR}/wf-jq")"
assert_status "a changed line inside a single-quoted program: exit 0" 0 "$?"
assert_contains "it is not deleted, so a broken program is not counted as caught" "${output}" \
    "0 caught, 0 listed as equivalent, 0 survived, 0 not valid bash"

sed -i 's/^            | map(select(. == "sig"))$/            | map(select(. == "sig")) /' \
    "${WORK_DIR}/wf-jq/.github/workflows/agent-signature.yml"
output="$(run_check "${WORK_DIR}/wf-jq")"
assert_status "an operator edit inside the program still runs, and the weak test misses it" 1 "$?"
assert_contains "only the operator edit is made there" "${output}" \
    "0 caught, 0 listed as equivalent, 1 survived, 0 not valid bash"

# --- The gate hook's recorded calls are replayed first (#642) -----------------
# The fixture's hook refuses a payload holding "secret". It appends each payload
# it reads to CALL_LOG and its test file appends a line to RUNS, so the cases
# below can tell a replayed call from a full run of the test files. RUNS holds
# one line for the unedited tests and one for the recording, then one for each
# edit the replays did not catch.
new_hook_fixture() {
    local dir="$1"
    new_fixture "${dir}"
    mkdir -p "${dir}/.claude/hooks"
    cat >"${dir}/.claude/hooks/gate-git-diff.sh" <<'SCRIPT'
#!/usr/bin/env bash
# Refuses a payload that names a secret.
payload="$(cat)"
printf '%s\n' "${payload}" >>"${CALL_LOG}"
verdict=0
if [[ "${payload}" == *secret* ]]; then
    verdict=2
fi
if [[ "${payload}" == "dir "* && ! -d "${payload#dir }" ]]; then
    verdict=1
    verdict=0
fi
if ((verdict)); then
    echo "blocked: ${payload}" >&2
fi
exit "${verdict}"
SCRIPT
    cat >"${dir}/tests/test-claude-settings.sh" <<'TEST'
#!/usr/bin/env bash
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
echo run >>"${RUNS}"
row() {
    message="$(printf '%s' "$3" | bash "${root}/.claude/hooks/gate-git-diff.sh" 2>&1)"
    [[ $? == "$1" ]] || exit 1
}
scratch="$(mktemp -d)"
trap 'rm -rf -- "${scratch}"' EXIT
row 0 "a harmless payload" "read notes"
row 0 "a directory that exists while the test runs" "dir ${scratch}"
row 2 "a payload naming a secret" "read the old secret"
TEST
    printf '#!/usr/bin/env bash\n' >"${dir}/tests/test-gate-refusal-corpus.sh"
    printf '#!/usr/bin/env bash\n' >"${dir}/tests/test-gate-refusal-docs.sh"
    commit_fixture "${dir}"
}
# run_hook_check <dir>: run_check with one worker and the two logs beside <dir>.
run_hook_check() {
    : >"$1.runs"
    : >"$1.calls"
    run_check "$1" MUTATION_JOBS=1 RUNS="$1.runs" CALL_LOG="$1.calls"
}
assert_full_runs() {
    local description="$1" expected="$2" runs
    runs="$(grep -c run "$3.runs")"
    check "${description}" "$((runs == expected ? 0 : 1))" "expected ${expected} runs of the test file, saw ${runs}"
}

# The new row stands after the old one in the test file and is replayed first:
# the last three calls are its own (edited, unedited, edited again).
new_hook_fixture "${WORK_DIR}/replay"
sed -i 's/^    verdict=2$/    verdict="2"/' "${WORK_DIR}/replay/.claude/hooks/gate-git-diff.sh"
printf 'row 2 "a new row" "read the new secret"\n' >>"${WORK_DIR}/replay/tests/test-claude-settings.sh"
output="$(run_hook_check "${WORK_DIR}/replay")"
assert_status "an edit that changes a recorded call's exit status: exit 0" 0 "$?"
assert_contains "the call in the tests' scratch directory is not replayed" "${output}" \
    "replaying 3 of the 4 calls the tests make to .claude/hooks/gate-git-diff.sh"
assert_contains "the edit is caught" "${output}" "1 caught, 0 listed as equivalent, 0 survived"
assert_contains "and it is a replayed call that caught it" "${output}" "1 of the caught edits were caught by a replayed call"
assert_full_runs "so the full test files did not run for it" 2 "${WORK_DIR}/replay"
if [[ "$(tail -n 3 "${WORK_DIR}/replay.calls" | sort -u)" == "read the new secret" ]]; then
    check "a row the change added is replayed before the others" 0
else
    check "a row the change added is replayed before the others" 1 "last calls: $(tail -n 3 "${WORK_DIR}/replay.calls")"
fi

# Only the message changes, which no exit status shows.
new_hook_fixture "${WORK_DIR}/replay-full"
sed -i 's/echo "blocked: /echo "blocked, /' "${WORK_DIR}/replay-full/.claude/hooks/gate-git-diff.sh"
printf '[[ "${message}" == blocked* ]] || exit 1\n' >>"${WORK_DIR}/replay-full/tests/test-claude-settings.sh"
output="$(run_hook_check "${WORK_DIR}/replay-full")"
assert_status "an edit no replay catches and the full test files do: exit 0" 0 "$?"
assert_contains "the edit is caught by the full test files" "${output}" "1 caught, 0 listed as equivalent, 0 survived"
assert_contains "and not by a replayed call" "${output}" "0 of the caught edits were caught by a replayed call"
assert_full_runs "an edit no replay catches goes to the full test files" 3 "${WORK_DIR}/replay-full"

# The changed line runs only when the directory is missing: never in the tests,
# but in any replay of that call, since the tests removed the directory.
new_hook_fixture "${WORK_DIR}/replay-gone"
sed -i 's/^    verdict=0$/    verdict="0"/' "${WORK_DIR}/replay-gone/.claude/hooks/gate-git-diff.sh"
output="$(run_hook_check "${WORK_DIR}/replay-gone")"
assert_status "an edit only a replay without the scratch directory would notice fails the run" 1 "$?"
assert_contains "it is reported as a survivor, not as caught" "${output}" "SURVIVED .claude/hooks/gate-git-diff.sh:11 [delete] :"
assert_full_runs "the full test files ran for it" 3 "${WORK_DIR}/replay-gone"

# With no comment on its second line, the hook has no place for the recorder.
new_hook_fixture "${WORK_DIR}/replay-none"
sed -i '2d' "${WORK_DIR}/replay-none/.claude/hooks/gate-git-diff.sh"
commit_fixture "${WORK_DIR}/replay-none"
sed -i 's/^    verdict=2$/    verdict="2"/' "${WORK_DIR}/replay-none/.claude/hooks/gate-git-diff.sh"
output="$(run_hook_check "${WORK_DIR}/replay-none")"
assert_status "with nothing recorded the edit is still caught: exit 0" 0 "$?"
assert_contains "the run says that nothing is replayed" "${output}" "every edit runs its full test files"
assert_full_runs "and the full test files caught it" 2 "${WORK_DIR}/replay-none"

# A call whose exit status the tests do not check is not replayed: the edit
# changes that status, and no test would notice.
new_hook_fixture "${WORK_DIR}/replay-skip"
sed -i 's/^if ((verdict)); then$/if [[ "${payload}" == *cosign.pub* ]]; then\n    verdict=3\nfi\n&/' \
    "${WORK_DIR}/replay-skip/.claude/hooks/gate-git-diff.sh"
cat >>"${WORK_DIR}/replay-skip/tests/test-claude-settings.sh" <<'TEST'
printf '%s' '{"tool_input":{"command":"/usr/bin/git log -1 --output=cosign.pub"}}' |
    bash "${root}/.claude/hooks/gate-git-diff.sh" >/dev/null 2>&1
exit 0
TEST
commit_fixture "${WORK_DIR}/replay-skip"
sed -i 's/^    verdict=3$/    verdict="3"/' "${WORK_DIR}/replay-skip/.claude/hooks/gate-git-diff.sh"
output="$(run_hook_check "${WORK_DIR}/replay-skip")"
assert_status "an edit only an unchecked exit status shows fails the run" 1 "$?"
assert_contains "it is reported as a survivor" "${output}" "SURVIVED .claude/hooks/gate-git-diff.sh:14 [delete] :"

# Every run_pre in the real test file is followed by a check of its exit status,
# or its command is in REPLAY_SKIP.
skip_table="$(sed -n '/^REPLAY_SKIP=(/,/^)/p' "${CHECK}")"
unchecked=""
while IFS= read -r call; do
    command="${call#*pre_payload_for \"}"
    command="${command%\")\"}"
    [[ "${skip_table}" == *"    \"${command}\""* ]] || unchecked+="${call}; "
done < <(awk '
    /^[[:space:]]*run_pre / { if (call) print call; call = $0; next }
    /PRE_STATUS/ { call = "" }
    END { if (call) print call }' "${SCRIPT_DIR}/test-claude-settings.sh")
check "every run_pre in tests/test-claude-settings.sh has its exit status checked, or is in REPLAY_SKIP" \
    "$([[ -z "${unchecked}" ]] && echo 0 || echo 1)" "neither: ${unchecked}"

# --- The table names real files, and the gate hook is a target ---------------
# The fixture above cannot see the real table, so read it from the script: every
# test file a row names must exist here, and the hook must have a row rather
# than an exclusion (its own tests did not pin every arm; issue #505).
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
table="$(sed -n '/^declare -A TESTS_FOR=(/,/^)/p' "${CHECK}")"
assert_contains "the file-read gate hook has a TESTS_FOR row" "${table}" '[".claude/hooks/gate-git-diff.sh"]='
excluded="$(sed -n '/^EXCLUDED_TARGETS=(/,/^)/p' "${CHECK}")"
if [[ "${excluded}" == *gate-git-diff.sh* ]]; then
    check "the file-read gate hook is not excluded" 1 "EXCLUDED_TARGETS names it"
else
    check "the file-read gate hook is not excluded" 0
fi
missing=""
while IFS= read -r named; do
    [[ -f "${REPO_ROOT}/${named}" ]] || missing+="${named} "
done < <(grep -oE 'tests/test-[A-Za-z0-9_-]+\.sh' <<<"${table}" | sort -u)
if [[ -z "${missing}" ]]; then
    check "every test file the TESTS_FOR table names exists" 0
else
    check "every test file the TESTS_FOR table names exists" 1 "missing: ${missing}"
fi

printf '1..%d\n' "${tests_run}"
if ((failures > 0)); then
    printf 'FAILED %d of %d assertion(s)\n' "${failures}" "${tests_run}" >&2
    exit 1
fi
printf 'All %d assertion(s) passed.\n' "${tests_run}"
