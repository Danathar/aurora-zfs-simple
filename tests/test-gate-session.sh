#!/usr/bin/env bash
# Regression cases for retained working directories and quoted substitutions.
set -uo pipefail
TEST_NAME=test-gate-session
TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${TEST_DIR}/.." && pwd)"
# shellcheck source=tests/lib/assert.sh
source "${TEST_DIR}/lib/assert.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
ln -s "${REPO_ROOT}" "${WORK}/inside"
ln -s "${WORK}" "${REPO_ROOT}/.gate-session-outside-$$"
trap 'rm -f "${REPO_ROOT}/.gate-session-outside-$$"; rm -rf "${WORK}"' EXIT

check_gate() {
    local label=$1 expected=$2 cwd=$3 command=$4 status=0 payload
    payload="$(jq -nc --arg cwd "${cwd}" --arg command "${command}" '{cwd:$cwd,tool_input:{command:$command}}')"
    printf '%s' "${payload}" | (cd "${REPO_ROOT}" && CLAUDE_PROJECT_DIR="${REPO_ROOT}" bash .claude/hooks/gate-git-diff.sh) >/dev/null 2>&1 || status=$?
    assert_eq "${label}" "${expected}" "${status}"
}

check_gate 'physical checkout through symlink stays inside' 0 "${WORK}/inside" 'git log -1'
check_gate 'symlink out of checkout is outside' 2 "${REPO_ROOT}/.gate-session-outside-$$" 'git log -1'
check_gate 'missing session directory fails closed' 2 "${WORK}/missing" 'git log -1'
check_gate 'outside session refuses bash file operand' 2 "${WORK}" 'bash -n tests/run-tests.sh'
check_gate 'outside session refuses git log' 2 "${WORK}" 'git log -1'
check_gate 'later cd does not affect earlier git log' 0 "${REPO_ROOT}" 'git log -1; cd /tmp'
check_gate 'systemd-run refuses gated command' 2 "${REPO_ROOT}" 'systemd-run git log -1'
check_gate 'systemd-run permits unrelated command' 0 "${REPO_ROOT}" 'systemd-run echo hello'
# shellcheck disable=SC2016 # These strings are inputs, not commands run by this test.
check_gate 'single quoted literal then live substitution' 2 "${REPO_ROOT}" 'printf %s '\''literal'\''"$(git log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'apostrophe in double quotes does not hide a substitution' 2 "${REPO_ROOT}" 'printf %s "it'\''s $(git log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'single quoted literal substitution stays literal' 0 "${REPO_ROOT}" 'printf %s '\''"$(git log --output=x -1)"'\'''
# shellcheck disable=SC2016
check_gate 'escaped backslash followed by live substitution' 2 "${REPO_ROOT}" 'printf %s "\\$(git log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'escaped dollar stays literal' 0 "${REPO_ROOT}" 'printf %s "\$(git log --output=x -1)"'
finish
