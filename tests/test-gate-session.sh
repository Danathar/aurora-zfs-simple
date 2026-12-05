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
# shellcheck disable=SC2016 # These strings are inputs, not commands run by this test.
check_gate 'outside session refuses assigned substitution' 2 "${WORK}" 'x="$(git diff -- notes.txt .env)"'
# shellcheck disable=SC2016
check_gate 'outside session refuses quoted substitution' 2 "${WORK}" 'echo "$(git log -p -1)"'
check_gate 'outside session refuses sh -c string' 2 "${WORK}" "sh -c 'git diff -- notes.txt .env'"
check_gate 'outside session refuses eval string' 2 "${WORK}" "eval 'git diff -- notes.txt .env'"
# shellcheck disable=SC2016
check_gate 'cd before quoted substitution moves it' 2 "${REPO_ROOT}" 'cd /tmp && echo "$(git log -p -1)"'
# shellcheck disable=SC2016
check_gate 'cd before assigned substitution moves it' 2 "${REPO_ROOT}" 'cd /tmp; x="$(git diff -- notes.txt .env)"'
check_gate 'systemd-run behind a wrapper refuses gated command' 2 "${REPO_ROOT}" 'timeout 5 systemd-run --user -P git diff -- x .env'
check_gate 'systemd-run refuses a gated command inside sh -c' 2 "${REPO_ROOT}" "systemd-run --user -P sh -c 'git diff -- .bashrc notes.txt'"
check_gate 'systemd-run refuses a gated command inside dash -c' 2 "${REPO_ROOT}" "systemd-run --user -P dash -c 'git diff -- .bashrc notes.txt'"
check_gate 'systemd-run permits true' 0 "${REPO_ROOT}" 'systemd-run true'
# shellcheck disable=SC2016
check_gate 'quoted hash does not comment out a live substitution' 2 "${REPO_ROOT}" 'echo "$(echo '\''#'\''; git log --output=x -1)"'
# shellcheck disable=SC2016,SC1003 # the backslash is input to the hook, not an escape
check_gate 'ANSI-C quoted apostrophe does not hide a live substitution' 2 "${REPO_ROOT}" 'echo $'\''\'\'''\''"$(git log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'ANSI-C quoted text hides a double quote and substitution' 0 "${REPO_ROOT}" 'printf %s $'\''a"$(git log --output=x -1)'\'''
# shellcheck disable=SC2016
check_gate 'plain quoted git log substitution stays allowed' 0 "${REPO_ROOT}" 'echo "$(git log -1)"'
check_gate 'systemd-run named later reads an earlier shell string as moved' 2 "${REPO_ROOT}" "sh -c 'git diff -- notes.txt .env' systemd-run"
# Quotes nested inside a quoted substitution do not end it early.
# shellcheck disable=SC2016
check_gate 'nested double quotes do not hide a later command' 2 "${REPO_ROOT}" 'echo "$(echo "a b"; git log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'quoted format string does not hide a later option' 2 "${REPO_ROOT}" 'x="$(git log --format="%h %s" --output=x -1)"'
# shellcheck disable=SC2016,SC1003
check_gate 'escaped double quote does not hide a later command' 2 "${REPO_ROOT}" 'echo "$(echo \"; git log --output=x -1)"'
# shellcheck disable=SC2016,SC1003
check_gate 'escaped single quote does not hide a later command' 2 "${REPO_ROOT}" 'x="$(echo \'\''; git diff /dev/null .env)"'
# shellcheck disable=SC2016
check_gate 'quoted format string in a substitution stays allowed' 0 "${REPO_ROOT}" 'x="$(git log --format="%h %s" -1)"'
# shellcheck disable=SC2016
check_gate 'quoted paren does not end a substitution' 2 "${REPO_ROOT}" 'echo "$(echo ")" '\'')'\''; git log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'subshell paren does not end a substitution' 2 "${REPO_ROOT}" 'echo "$( (true); git log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'paren in a parameter expansion does not end a substitution' 2 "${REPO_ROOT}" 'echo "$(echo ${v#)}; git log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'paren in a comment does not end a substitution' 2 "${REPO_ROOT}" $'echo "$(true # )\ngit log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'paren in a here-document does not end a substitution' 2 "${REPO_ROOT}" $'echo "$(cat <<EOF\n)\nEOF\ngit log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'paren in a tab-stripped here-document does not end a substitution' 2 "${REPO_ROOT}" $'echo "$(cat <<-\'E F\' <<B\n)\n\tE\nB\n\tgit log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'here-string is not a here-document' 0 "${REPO_ROOT}" $'echo "$(cat <<<word\ngit log -1)"'
# shellcheck disable=SC2016
check_gate 'message from a here-document stays allowed' 0 "${REPO_ROOT}" $'printf %s "$(cat <<\'EOF\'\nexplain (git log) isn\'t "special"\nEOF\n)"'
# shellcheck disable=SC2016
check_gate 'script in a here-document is read' 2 "${REPO_ROOT}" $'bash <<\'EOF\'\necho "$(git log --output=x -1)"\nEOF'
# shellcheck disable=SC2016
check_gate 'comment quote does not hide a later substitution' 2 "${REPO_ROOT}" $'true # "\necho "$(git log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'nested quotes in a parameter default are tracked' 2 "${REPO_ROOT}" 'echo "${v:-"$(echo "a b"; git log --output=x -1)"}"'
# shellcheck disable=SC2016
check_gate 'quoted backtick substitution is read' 2 "${REPO_ROOT}" 'echo "`echo \"a b\"; git log --output=x -1`"'
# shellcheck disable=SC2016
# Refused since the word-based reading was kept beside the reader: it sees the
# escaped quotes as live and stops at them. Stricter, per AGENTS.md.
check_gate 'plain quoted backtick git log with escaped quotes is refused' 2 "${REPO_ROOT}" 'echo "`git log --format=\"%h %s\" -1`"'
# shellcheck disable=SC2016
check_gate 'unfinished substitution naming git is refused' 2 "${REPO_ROOT}" 'echo "$(git log -1"'
# shellcheck disable=SC2016
check_gate 'unfinished substitution naming nothing gated is allowed' 0 "${REPO_ROOT}" 'echo "$(true"'
# shellcheck disable=SC2016
check_gate 'case inside a quoted substitution naming git is refused' 2 "${REPO_ROOT}" 'echo "$(case a in a) git log --output=x -1;; esac)"'
# shellcheck disable=SC2016
check_gate 'the word case as an argument stays allowed' 0 "${REPO_ROOT}" 'echo "$(git log --grep case -1)"'
# shellcheck disable=SC2016
check_gate 'cd after a quoted substitution does not move it' 0 "${REPO_ROOT}" 'echo "$(git log -p -1)"; cd /tmp'
# shellcheck disable=SC2016
check_gate 'unfinished substitution does not skip the later checks' 2 "${REPO_ROOT}" $'strace git diff /dev/null .env; echo "$(case a in a) true;; esac)"'
# shellcheck disable=SC2016
check_gate 'apostrophe in a quoted default does not open a quote' 2 "${REPO_ROOT}" 'echo "${v:-it'\''s}"; echo "$(echo "a b"; git log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'quoted brace in a quoted pattern does not end it' 2 "${REPO_ROOT}" 'echo "${v#'\''}"'\''}$(echo "a b"; git log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'unfinished quoted expansion naming git is refused' 2 "${REPO_ROOT}" 'echo "${v:-"$(true); git log -1'
# shellcheck disable=SC2016,SC1003 # input to the hook, not run here
check_gate 'backslash in single quotes escapes nothing' 0 "${REPO_ROOT}" 'echo "$(echo '\''\'\''; git log -1)"'
# shellcheck disable=SC2016,SC1003 # input to the hook, not run here
check_gate 'escaped quote in a substitution opens nothing' 0 "${REPO_ROOT}" 'echo "$(echo \"; git log -1)"'
# shellcheck disable=SC2016,SC1003 # input to the hook, not run here
check_gate 'unfinished quoted backtick naming git is refused' 2 "${REPO_ROOT}" 'echo "`git log -1"'
# shellcheck disable=SC2016,SC1003 # input to the hook, not run here
check_gate 'one backtick body does not run into the next' 2 "${REPO_ROOT}" 'echo "`echo a` `git log --output=x -1`"'
# shellcheck disable=SC2016,SC1003 # input to the hook, not run here
check_gate 'escaped backtick nests inside a quoted backtick' 2 "${REPO_ROOT}" 'echo "`echo \`git log --output=x -1\``"'
# shellcheck disable=SC2016,SC1003 # input to the hook, not run here
check_gate 'escaped quote in a backtick body is a live quote' 0 "${REPO_ROOT}" 'echo "`echo \"; git log --output=x -1 \"`"'
# shellcheck disable=SC2016,SC1003 # input to the hook, not run here
check_gate 'later cd is matched to its own position' 2 "${REPO_ROOT}" 'true; true; true; true; cd /tmp; echo "$(git log -p -1)"; echo a b c d e f'
# shellcheck disable=SC2016,SC1003 # input to the hook, not run here
check_gate 'nested expansion in a substitution stays allowed' 0 "${REPO_ROOT}" 'echo "$(echo ${a:-${b:-x}}; git log -1)"'
# shellcheck disable=SC2016,SC1003 # input to the hook, not run here
check_gate 'quoted brace in an expansion does not end it' 0 "${REPO_ROOT}" 'echo "$(echo ${v:-"}"}; git log -1)"'
# shellcheck disable=SC2016,SC1003 # input to the hook, not run here
check_gate 'single quoted brace in a pattern does not end it' 0 "${REPO_ROOT}" 'echo "$(echo ${v#'\''}'\''}; git log -1)"'
# shellcheck disable=SC2016,SC1003 # input to the hook, not run here
check_gate 'unfinished quote in a pattern is refused' 2 "${REPO_ROOT}" 'echo "${v#'\''x}$(git log -1)"'
# shellcheck disable=SC2016,SC1003 # input to the hook, not run here
check_gate 'expansion does not stop the search' 2 "${REPO_ROOT}" 'echo ${a}; echo "$(git log --output=x -1)"'
# shellcheck disable=SC2016,SC1003 # input to the hook, not run here
check_gate 'backtick inside a substitution stays allowed' 0 "${REPO_ROOT}" 'echo "$(echo `date`; git log -1)"'
# shellcheck disable=SC2016,SC1003 # input to the hook, not run here
check_gate 'paren inside a backtick does not end a substitution' 2 "${REPO_ROOT}" 'echo "$(echo `echo )`; git log --output=x -1)"'
# shellcheck disable=SC2016,SC1003 # input to the hook, not run here
check_gate 'closed subshell does not hold a substitution open' 0 "${REPO_ROOT}" 'echo "$( (true); git log -1)"'
# shellcheck disable=SC2016,SC1003 # input to the hook, not run here
check_gate 'case after a separator and a space is refused' 2 "${REPO_ROOT}" 'echo "$(true; case a in a) git log --output=x -1;; esac)"'
# shellcheck disable=SC2016,SC1003 # input to the hook, not run here
check_gate 'case in a nested substitution is refused' 2 "${REPO_ROOT}" 'echo "$(echo "$(case a in a) true;; esac)" ; git log --output=x -1)"'
# shellcheck disable=SC2016,SC1003 # input to the hook, not run here
check_gate 'case in a nested expansion is refused' 2 "${REPO_ROOT}" 'echo "$(echo "${v:-$(case a in a) true;; esac)}"; git log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'rest of a here-document opening line is searched' 2 "${REPO_ROOT}" $'cat <<EOF; echo "$(git log --output=x -1)"\nbody\nEOF'
# shellcheck disable=SC2016
check_gate 'here-document runs to its delimiter' 0 "${REPO_ROOT}" $'echo "$(cat <<EOF\ntext\n(\nEOF\ngit log -1)"'
# shellcheck disable=SC2016
check_gate 'finished here-document is not looked for again' 0 "${REPO_ROOT}" $'echo "$(cat <<EOF\nx\nEOF\ntrue\ngit log -1)"'
# shellcheck disable=SC2016
check_gate 'unfinished here-document in a substitution is refused' 2 "${REPO_ROOT}" $'echo "$(cat <<EOF\ngit log -1)"'
# shellcheck disable=SC2016
check_gate 'substitution naming nothing gated is not read alone' 0 "${REPO_ROOT}" 'echo "$($EDITOR --version)"'
# shellcheck disable=SC2016
check_gate 'apostrophe in a quoted default stays allowed' 0 "${REPO_ROOT}" 'echo "${v:-it'\''s}" "$(git log -1)"'
# shellcheck disable=SC2016
check_gate 'backtick text is not read as the substitution around it' 0 "${REPO_ROOT}" 'echo "$(echo `true;case x`; git log -1)"'
# The reader of quoted substitutions can lose its place; the word-based
# reading kept beside it still refuses each of these.
# shellcheck disable=SC2016,SC1003 # input to the hook, not run here
check_gate 'escaped space before a hash is not a comment' 2 "${REPO_ROOT}" 'echo \ #; echo "$(git log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'hash after a substitution is not a comment' 2 "${REPO_ROOT}" 'echo $(true)#; echo "$(git log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'hash in a regex group is not a comment' 2 "${REPO_ROOT}" '[[ x =~ (#) ]]; echo "$(git log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'hash after a line continuation is not a comment' 2 "${REPO_ROOT}" $'echo a\\\n#; echo "$(git log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'tab before a plain here-document delimiter does not end it' 2 "${REPO_ROOT}" $'cat <<EOF\n\tEOF\n"\nEOF\necho "$(git log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'arithmetic shift is not a here-document' 2 "${REPO_ROOT}" $'((x=1<<2))\n: "\n2\n"; echo "$(git log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'case after if does not end a substitution' 2 "${REPO_ROOT}" 'echo "$(if case a in a) true;; esac; then :; fi; git log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'case after time does not end a substitution' 2 "${REPO_ROOT}" 'echo "$(time case a in a) true;; esac; git log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'line continuation inside a substitution opener is joined' 2 "${REPO_ROOT}" $'echo "$\\\n(git log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'ANSI-C quote inside an expansion does not hide a substitution' 2 "${REPO_ROOT}" $'echo ${v:-$\'\\\'\'}; echo "$(git log --output=x -1)" #\'}'
# The same refusals with the reader blinded by an escaped space before a hash,
# so the word-based reading is the only one that sees them.
# shellcheck disable=SC2016,SC1003 # input to the hook, not run here
blind='echo \ #; '
# shellcheck disable=SC2016
check_gate 'word reading: single quoted literal then live substitution' 2 "${REPO_ROOT}" "${blind}"'printf %s '\''literal'\''"$(git log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'word reading: apostrophe in double quotes' 2 "${REPO_ROOT}" "${blind}"'printf %s "it'\''s $(git log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'word reading: escaped backslash then live substitution' 2 "${REPO_ROOT}" "${blind}"'printf %s "\\$(git log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'word reading: outside session quoted substitution' 2 "${WORK}" "${blind}"'echo "$(git log -p -1)"'
# shellcheck disable=SC2016
check_gate 'word reading: cd before quoted substitution moves it' 2 "${REPO_ROOT}" "${blind}"'cd /tmp && echo "$(git log -p -1)"'
# shellcheck disable=SC2016
check_gate 'word reading: quoted hash does not comment out a substitution' 2 "${REPO_ROOT}" "${blind}"'echo "$(echo '\''#'\''; git log --output=x -1)"'
# shellcheck disable=SC2016,SC1003 # the backslash is input to the hook, not an escape
check_gate 'word reading: ANSI-C quoted apostrophe' 2 "${REPO_ROOT}" "${blind}"'echo $'\''\'\'''\''"$(git log --output=x -1)"'
# shellcheck disable=SC2016
check_gate 'word reading: backtick substitution' 2 "${REPO_ROOT}" "${blind}"'echo "`git log --output=x -1`"'
finish
