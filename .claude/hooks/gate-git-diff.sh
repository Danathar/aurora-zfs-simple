#!/usr/bin/env bash
# PreToolUse gate on the Bash tool.
#
# .claude/settings.json denies the Read tool this repository's secret-shaped
# paths -- cosign.key, a .env -- and allows `git diff`, `git log`, `git show`
# and `git ls-files` with no prompt. Those are rules on different tools: a deny
# rule on Read says nothing about what an allowed Bash command opens or writes,
# and this family of commands carries one primitive of each kind.
#
# The read primitive: `git diff` in its two-path mode compares operands as
# plain files rather than as repository content, so it prints any file this uid
# can read -- untracked, gitignored, or outside the checkout entirely -- and
# never consults the deny list. `cat ./cosign.key` prompts; the diff form did
# not.
#
# Seven things this gate has to get right, each of them a spelling an earlier
# version of it missed:
#
#   1. The mode has no required flag. `git diff /dev/null ./cosign.key` prints
#      the file with no `--no-index` anywhere in the command, because git
#      enters that mode on its own when two operands are given and either one
#      is not repository content. Matching the flag string alone missed this
#      entirely.
#   2. The shell rewrites the command before git sees it. `--no-'index'` and
#      `--no-\index` both reach git as `--no-index` while a substring test on
#      the typed spelling finds neither.
#   3. `--` does not end the mode. `git diff -- /dev/null ./cosign.key` prints
#      the file: git's own scan (builtin/diff.c, cmd_diff) consumes a leading
#      `--` and then applies the same two-operand test to whatever follows.
#      Only an operand *before* the `--` stops that scan, which is why
#      `git diff HEAD -- path` can never be a plain-file read but
#      `git diff -- a b` can.
#   4. A lone `-` is an operand, not a flag. Git diff reads it as stdin and
#      counts it toward the same two-operand test, so `git diff ./cosign.key -`
#      prints the file. Skipping every dash-prefixed word -- which is right for
#      `--stat`, `-U0` and the rest, since git rejects an unknown one -- leaves
#      the operand count one short of the refusal.
#   5. Git decides inside-or-outside on the spelling, not on where the path
#      lands. `git diff -- ../<checkout>/cosign.key -` names a file inside this
#      repository by a route that leaves it and comes back; git calls that
#      outside and prints the file, while a test that folds `..` first sees a
#      tidy in-tree path and allows it. See `path_inside_worktree` below.
#   6. Bash rewrites the words before git sees them, and this scan reads them
#      as typed. A brace turns one word into two -- `git diff
#      {/dev/null,./cosign.key}` passes the operand scan as a single operand
#      and reaches git as two -- and it splits a flag name so that no word
#      here matches it: `--outpu{t,t}=FILE` arrives at git as `--output=FILE`.
#      ANSI-C quoting does the same to the flag, since the quote and backslash
#      stripping below leaves `--outpu$'\x74'=FILE` as `--outpu$x74=FILE`
#      while git receives `--output=FILE`. Command substitution and process
#      substitution supply operands this scan never counted at all. Those
#      characters are refused inside a git invocation rather than expanded --
#      every `$`, backtick and `<(`, and a brace bash would expand; one it
#      would not, git's own `HEAD@{1}` or `main@{upstream}`, is left alone.
#      The brace test reads the words *as typed*, quotes and all: `{a';',b}`
#      is one word to bash and two paths after expansion, and a test run on
#      the quote-stripped words saw `{a` and `,b}` and passed both. See
#      `raw_words`, `brace_would_expand` and `EXPAND_MSG`.
#   7. A git invocation ends where bash ends it, and only there. Every
#      unquoted `&` once counted as a command separator, so `git log 2>&1
#      --outpu{t,t}=FILE` closed the brace scope at the `&` of its
#      redirection and `git diff 2>&1 /dev/null ./cosign.key` reset the
#      operand count there; `>|` did the same as a pipe and `<(` as a
#      subshell. The split now reads redirections and process substitution
#      as bash does. See the split below `brace_would_expand`.
#
# The write primitive: `--output=FILE` sends the diff git would have printed to
# a path instead of stdout, so an allow-listed, unprompted call overwrites any
# file this uid can reach -- `cosign.pub`, which is the signature trust anchor
# committed here and the one README tells consumers to verify against;
# `.claude/settings.json`; this hook; `~/.ssh/authorized_keys`. The deny rules
# are no help, because they gate the Read tool and say nothing about what an
# allowed Bash command writes. The operand scan below cannot see it either: it
# skips every dash-prefixed word, and it stops tracking git at the subcommand,
# while `git log -p --output=FILE` and `git show --output=FILE` are allow-listed
# and reach the same primitive. `git show` refuses the flag only for a
# *combined* diff -- a merge commit -- and writes an ordinary commit's diff in
# full, so "git show rejects --output" is not a reason to leave it out.
#
# The written content is diff-framed rather than byte-clean, which matters less
# than it sounds: the `+` lines carry whatever the caller committed, and for a
# trust anchor or a config file corruption alone is the event. Nothing
# legitimate needs the flag -- diff, log and show print to stdout, which the
# agent already reads -- so the refusal is the whole git invocation rather than
# one subcommand. `--output-indicator-new` and its siblings change the marker
# character rather than the destination and stay permitted.
#
# The shell has its own spelling of the same write, and it is the older one:
# `git diff HEAD >cosign.pub` truncates the file before git starts, and
# `>>`, `>|`, `&>`, `&>>`, `2>err`, `>&file` and `<>file` each open a path
# for writing the same way, wherever in the command they are written --
# `>cosign.pub git diff HEAD` is the same command as `git diff HEAD
# >cosign.pub`. Nothing in the allow rule sees it -- the rule
# matches a `git diff` prefix -- and the operand scan must not, because a
# redirection's target is the shell's word, not git's (counting it refused
# `git diff HEAD 2>&1`). So an output redirection inside a git invocation is
# refused outright, whatever it targets, on the same ground as `--output`:
# these commands print to stdout, and that is what to read. `>&N`, `N>&M`
# and `>&-` name a descriptor rather than a path and are not refused; nor is
# `<<`, `<<<` or `<&`; nor is a redirection on some other command of the same
# string (`echo x >out; git diff HEAD`). A bare `<` is held to a read test of
# its own: `git log --stdin <.env` prints the file's first line back (see
# `GIT_STDIN_MSG`).
#
# So this looks at the operands git would actually receive, and refuses the
# two-operand form unless every operand resolves as a revision -- which is what
# separates `git diff main feature` from `git diff /dev/null ./cosign.key`.
# After a bare `--` no word can be a revision, so there the test is git's own:
# two or more words where any one lies outside the working tree. The write
# primitive needs none of that machinery: `--output` anywhere in a git
# invocation is refused outright.
#
# One more rewrite sits between the typed word and the path git opens: an
# unquoted leading `~` is `$HOME` to bash and a literal `~` to a scan of the
# typed words, and `realpath -m -s` resolved that literal to `<checkout>/~/...`,
# an inside path. So `git diff -- ~/.aws/credentials ~/.bashrc` counted two
# operands, found both inside the working tree, and exited 0, and bash then
# handed git two files from the home directory, which it printed. The
# ShellCheck operand scan below already refuses that word (see
# `word_bash_would_rewrite`); the git scope now does the same. A word of a
# git invocation that begins with an unquoted `~` (`~/...`, `~user/...`, `~`
# alone) is refused rather than expanded (see `TILDE_MSG`), and
# `path_inside_worktree` counts a leading `~` as outside as well, so neither
# operand scan can be talked into the same answer by another route. A
# quoted or escaped tilde (`'~/x'`, `\~/x`) is a literal to bash and is not
# refused; nor is a tilde inside a word (`HEAD~1`). The containment test is
# stricter than that on purpose: it never resolves a leading `~` inside the
# tree, quoted or not, so two quoted tildes after a `--` (`git diff -- '~/x'
# '~/y'`) are refused as the plain-file form although bash would hand git two
# literal paths. Nothing here is named `~`, and the alternative is a
# containment test that has to know how each word was quoted.
#
# Git is not the only allow-listed command that opens a file it is pointed at.
# `Bash(shellcheck:*)` is allowed with no prompt as well, and ShellCheck prints
# the *source line* above every diagnostic it reports -- so it prints back
# whatever it is aimed at. `shellcheck ./.env` echoes every unexported
# `NAME=value` line of a file `Read(./.env)` refuses, values included, and a
# PEM-shaped file gives up its `-----BEGIN/END-----` lines and its trailing
# base64 line. It is a lossy read rather than `cat` -- an exported assignment
# draws no SC2034 and a key's interior lines draw nothing at all -- and for the
# `.env` shape the deny rules name, the loss is nothing that matters.
#
# No permission pattern closes it, for the same reason as above: patterns match
# by prefix, so `Bash(shellcheck tests/:*)` still matches
# `shellcheck tests/run-tests.sh /home/me/.aws/credentials`, and an exact rule
# per tracked script stops `shellcheck a.sh b.sh` working at all. So a
# `shellcheck` invocation gets the same operand treatment as a `git` one: every
# operand must resolve inside the working tree -- reusing `path_inside_worktree`
# below, `..` climb-outs and all -- and must not be one of the secret-shaped
# names the deny rules list. Linting this repository's own scripts is
# unaffected. `bash -n`, the other allowed linter, reads the same way and is
# held to the same test (issue #233): it prints the line a syntax error
# stands on, so `bash -n .env` prints a `NAME=value` line whose value holds a
# `(`, and its options print, or copy, far more -- see the paragraph on it
# below.
#
# An operand is not the only way to aim it at a file. ShellCheck reads standard
# input when its operand is `-`, so `shellcheck - < .env` printed the file back
# exactly as `shellcheck ./.env` did, and the operand scan never saw the path
# because it sat behind the `<` (#212). The target of every bare `<` in such an
# invocation -- with or without a descriptor (`<f`, `0<f`), and in the form
# written before the command name (`< .env shellcheck -`) -- is therefore held
# to what an operand is held to: inside the working tree, none of the deny
# shapes, and spelled out with no brace, leading `~` or glob.
# `/dev/null` stays allowed, since there is nothing to print back and
# `</dev/null` is how a session says "no stdin". `<<` and `<<<` carry a
# delimiter or content rather than a path and need no check, and `<&` and `<>`
# are already decided by the redirection rules.
#
# Not every operand arrives in the argv, either. `SHELLCHECK_OPTS` is not a
# list of options despite the name: shellcheck splits it and prepends it to its
# own arguments, operands included, so `SHELLCHECK_OPTS=./.env shellcheck
# tests/run-tests.sh` lints the `.env` too and prints its lines back while the
# argv this gate scans names no such path. The assignment is written before the
# command name, so no scope is open when it is read; it is refused wherever it
# stands, and nothing in this repository sets the variable.
#
# The write primitive is not git's alone, either. Eleven other allow rows in
# `.claude/settings.json` carry a trailing `:*` -- "this command with any
# arguments" -- and a shell output redirection is part of the string that
# rule matches, so the shell opened the target before the command ran and
# nothing prompted: `shellcheck tests/run-tests.sh >cosign.pub` truncated
# the trust anchor before a line was linted (the file is emptied even when
# the command then fails), and `gh run view 1 --log >.claude/settings.json`
# overwrote the file holding these rules. Those commands are named in
# `GATED_PREFIXES` below, and an output redirection inside any of them is
# refused the way one inside a git invocation is; descriptor forms, input
# redirections, pipes and a command no allow rule covers are left alone.
# One of them also carries a flag that undoes the read: `bash -n` parses a
# script without running it, and a later `+n` or `+o noexec` on the same
# command line turns that back off, so `bash -n +n -c 'cat ./cosign.key'`
# ran the command under the linter's allow rule. A word beginning with `+`
# in a `bash -n` invocation is refused, and so is a brace, a glob, a `$` or
# a backtick in one of its words, since `{+,+}n` reaches bash as `+n` and so
# does `?n` beside a file of that name. And `-n` stops bash running the
# script, not printing it (issue #233): `-v` prints every line bash reads,
# so `bash -n -v ./cosign.key` printed the key. The options that print or
# copy what bash reads are refused in a `bash -n` invocation, read the way
# bash reads its own options (`-nv` is `-n -v`, `-no verbose` is `-n -o
# verbose`), and its operands and a file on its stdin are held to the test
# the shellcheck operands are held to above.
#
# Everything above was written one spelling at a time, and each fix found the
# next. Issue #222 decided the corpus in one pass instead, across the six
# repositories that carry a hook of this kind, and added the rules those five
# shapes still had open here. Two more spellings of an environment assignment:
# `env 'GIT_EXTERNAL_DIFF'=prog git diff HEAD~1`, where env parses its own argv
# after bash has removed the quotes so the as-typed word begins with a quote
# mark rather than a name, and `export GIT_EXTERNAL_DIFF;
# GIT_EXTERNAL_DIFF=prog; git diff HEAD~1`, where the export carries no value
# and the assignment carries no export -- `set -a` being the same arming with
# no name written anywhere. The glob, which is the rewrite that grows the
# operand count: `git diff /etc/passwd*` is one operand here and two plain
# files at git, which prints the diff between them. Git's config options, which
# are `GIT_EXTERNAL_DIFF` spelled as an option: `git -c diff.external=prog diff
# HEAD~1` runs a program once per changed path and `-c` was on the list of
# options whose value this scan stepped over. And the move, which makes a
# containment test answer about the wrong file rather than run a program: `git
# -C /home/dev diff -- .bashrc .profile` printed two home-directory files with
# both operands resolving inside this checkout, so git's relocating options, a
# `cd` or `pushd` before the command, and `env -C` are decided rather than
# folded away. `tests/test-claude-settings.sh` holds the whole corpus as a
# table of (command, expected) rows and mutates each of these rules to prove
# the row it exists for flips; `_note_command_corpus` in
# `.claude/settings.json` records the decision for every shape, the ones this
# repository cannot reach included.
#
# Two wrappers were still read wrong after that pass. Claude Code 2.1.267's
# permission matcher steps over `noglob` before it matches an allow row, the
# way it steps over `timeout` and `nohup`, and this gate did not: `noglob
# podman ps >out` matched `Bash(podman ps:*)` and emptied `out` -- bash opens
# the target before it finds no command called `noglob`, and zsh runs the
# command -- while the gated-prefix scan read `noglob` as the name and never
# saw `podman ps`. It is in the wrapper list now. `xargs` was in that list,
# and a wrapper is the wrong model of it: xargs appends words it reads from
# standard input, or from the file its `-a` option names, to the command it
# runs, so the operands git or shellcheck receive are not in the string at
# all. `printf '%s\n' /dev/null ./cosign.key | xargs git diff` is the
# two-operand plain-file read with a one-word git invocation, and the same
# matcher accepts `xargs git diff` for `Bash(git diff:*)` as readily as `git
# diff`, so nothing prompted. An `xargs` in front of git or an allow-listed
# command is refused outright, wherever it stands among the other wrappers
# (see `XARGS_MSG`); in front of any other command it is left alone, since
# that command matches no allow row and prompts on its own. The command xargs
# runs is the first word after xargs's own options, so `git ls-files | xargs
# rg shellcheck` runs rg and is left alone. A path to a wrapper is cut at its
# last `/` or `\`, as the matcher cuts it: `/usr/bin/NAME` and `/bin/NAME`
# are that wrapper, and any other path to one (`./shim/nohup`) is refused,
# since the file at that path is what runs (see `WRAPPER_PATH_MSG`).
#
# A program this gate neither checks nor steps over can still run a gated
# command: `setarch x86_64 gh pr view 1 --json number --jq env` printed
# GH_TOKEN and `script -qc 'git diff /dev/null ./.env' /dev/null` printed
# `.env` (#421). No allow row covers such a program, so the default mode
# prompts for it, but bypass and auto modes prompt for nothing. So behind such
# a program each later word where a gated command starts, and each command
# string a later word carries, is read as a command of its own and refused
# when it would be refused standing alone (see `unlisted_program_refusal` at
# the end of this file).
#
# What it still cannot see, stated rather than implied: a command that hides a
# git invocation where no word of this string spells it (a file a
# program reads its command from, a name built at runtime behind a program,
# `setarch x86_64 $G diff ...`), one that changes
# directory out of the repository first, and anything a command reads or writes
# once it has started. A `shellcheck -x` run whose target file names an outside
# file in a `source` directive is in that last category -- the operands are
# checked, what the tool then opens on their behalf is not, and `.shellcheckrc`
# sets `external-sources=true` repository-wide. Following a directive reports
# nothing from the file followed into unless --check-sourced (-a) asks for it,
# and that flag is refused (SHELLCHECK_SOURCED_MSG). A git argument built at runtime
# is no longer waved through -- the expansion characters that build it are
# refused -- but that is a refusal, not an inspection. This re-gates the
# pre-approved commands that reach past the deny list; it is not a sandbox.

set -uo pipefail

refuse() {
  printf '%s\n' "$1" >&2
  exit 2
}

# Whether a word of an arithmetic expression names a variable the settings
# pass guards: a GIT_CONFIG* name, HOME, XDG_CONFIG_HOME or PATH, as a whole
# name. A name that is only read is refused too, which only over-refuses.
# Defined here because the lexer below already needs it (a `{HOME}>` word).
names_arithmetic_env() {
  [[ "$1" =~ (^|[^A-Za-z0-9_])(GIT_CONFIG|(HOME|PATH|XDG_CONFIG_HOME)([^A-Za-z0-9_]|$)) ]]
}

# This file, by a path that still names it after the `cd` below: the budget
# re-runs it, and so does the reading of a command a program runs behind it
# (see `unlisted_program_refusal`).
GATE_SELF="${BASH_SOURCE[0]}"
[[ "${GATE_SELF}" == /* ]] || GATE_SELF="${PWD}/${GATE_SELF}"

# A PreToolUse hook that runs past its timeout refuses nothing: Claude Code
# gives up on it and runs the command. The settings entry sets no timeout, so
# that is the 60-second default. Reading a command here costs more than its
# length -- every character is taken with `${command_string:i:1}`, the word
# arrays are walked again by each scan below, and a command behind a program
# this gate does not step over is read again as a command of its own -- so a
# long enough string outlasts the default: `git status -- a a ...` with 30000
# pathspecs and then `; git diff /dev/null ./cosign.key`, 60 KB in all, took
# 58 s to refuse under LC_ALL=C and 98 s under C.UTF-8, and the plain-file
# read ran instead.
# So the reading runs again under `timeout` with a budget well inside that
# default, and running out of it is a refusal like the rest. The re-run is
# marked by an argument rather than the environment, because Claude Code
# passes the hook no arguments and nothing in a command string can add one;
# GNU timeout signals its whole process group, so a nested reading is stopped
# with it. Without `timeout` on PATH the hook refuses, as it does without jq.
GATE_BUDGET_SECONDS=10
# shellcheck disable=SC2016 # the backticks quote command spellings for the reader
BUDGET_MSG="blocked: this command took longer than ${GATE_BUDGET_SECONDS} seconds to check, so this PreToolUse hook refuses it rather than let Claude Code's own hook timeout run it unchecked -- a hook that overruns its timeout refuses nothing. Reading a command here grows faster than the command does, and about 60 KB of allow-listed words in front of \`git diff /dev/null ./cosign.key\` was enough to outlast the 60-second default. Split the command into shorter ones."
if [[ "${1-}" != --within-budget ]]; then
  command -v timeout >/dev/null 2>&1 ||
    refuse 'blocked: this PreToolUse hook needs timeout (coreutils) to bound how long it reads a command and timeout is not on PATH. A hook that overruns Claude Code'"'"'s hook timeout lets the command through unchecked, so it refuses rather than read without a bound. Install coreutils.'
  timeout --kill-after=2 "${GATE_BUDGET_SECONDS}" "${BASH:-bash}" "${GATE_SELF}" --within-budget
  status=$?
  ((status == 124 || status == 137)) && refuse "${BUDGET_MSG}"
  exit "${status}"
fi
# A reading this hook starts of another text is marked the same way. With
# `--first-paren` the reading takes the first `)` inside a `$(...)` for its end
# (see the end of this file), and so does every reading it starts.
GATE_MODE=(--within-budget)
first_paren=0
if [[ "${2-}" == --first-paren ]]; then
  GATE_MODE+=(--first-paren)
  first_paren=1
fi
# With `--plain-case` the reading takes `case` and `esac` for ordinary words, so
# every `)` pairs with the last open paren (see the end of this file).
plain_case=0
if [[ "${2-}" == --plain-case ]]; then
  GATE_MODE+=(--plain-case)
  plain_case=1
fi

DIFF_MSG='blocked: this git diff would compare paths as plain files (git'"'"'s --no-index mode, which needs no flag once two operands are given), so it prints any file on disk -- cosign.key, a .env, a private key outside this repository -- past the Read(...) deny rules in .claude/settings.json. Describe such a file with ls -l or wc -c instead.'

# shellcheck disable=SC2016 # the message quotes shell spellings as literal
# text -- $'\x74' and $(...) are what the reader has to see, not what this
# script should expand.
EXPAND_MSG='blocked: bash expands braces, ANSI-C quotes and substitutions before git sees the words, and this gate reads the words as typed, so four characters rebuild both spellings it refuses: `git diff {/dev/null,./cosign.key}` passes the operand scan as one word and reaches git as two operands (the plain-file read), `--outpu{t,t}=FILE` and `--outpu$'"'"'\x74'"'"'=FILE` match no word here and reach git as --output=FILE, and `git diff $(...)` or `git diff <(...)` supplies operands this scan never saw. Expanding them correctly means reimplementing bash inside a hook, so a brace bash could expand -- a { followed, anywhere later in the word, by a comma or a .. and then a } -- and every $, backtick and process substitution are refused instead. Write the command out in full. A brace with neither, such as HEAD@{1} or main@{upstream}, is a literal to bash and is not refused; a .. between two reflog entries (HEAD@{2}..HEAD@{1}) has the refused shape, so write HEAD~2..HEAD~1. Only words of a git invocation are affected: awk and jq programs elsewhere in the string are not.'

# shellcheck disable=SC2016 # the backticks quote command spellings for the reader
REDIRECT_MSG='blocked: an output redirection (>, >>, >|, &>, &>>, N>, >&FILE, <>) inside a git invocation makes the shell open its target for writing before git runs -- `git diff HEAD >cosign.pub` truncates the trust anchor, and `>> .claude/settings.json` or `2> .claude/hooks/gate-git-diff.sh` reach any file this uid can write -- and the allow rule for git diff, git log and git show sees none of it. These commands print to stdout; read that instead. Descriptor forms (2>&1, >&2, >&-), here-documents, here-strings and <&N are not affected (a bare < has a read test of its own), and a redirection on another command of the same string is that command'"'"'s own.'

# shellcheck disable=SC2016 # the literal $HOME is what the reader has to see
TILDE_MSG='blocked: an unquoted leading ~ is $HOME to bash and a literal directory inside this checkout to this gate, so the path checked here is not the path git would open: `git diff -- ~/.aws/credentials ~/.bashrc` resolved both operands inside the working tree and printed both files out of the home directory as a plain-file diff, past the Read(...) deny rules in .claude/settings.json. A word of a git invocation that begins with an unquoted ~ (~/..., ~user/..., or ~ alone) is refused rather than expanded. Spell the path out in full, relative to the checkout. A tilde inside a word (HEAD~1) and a quoted or escaped one are literals to bash and are not refused by this rule.'

# shellcheck disable=SC2016 # the literal $(...) and backticks are what the reader has to see
EXTGLOB_SUBST_MSG='blocked: a command substitution (`$(...)`, a backtick) or a process substitution (`<(...)`, `>(...)`) is written inside an extended glob (`@(...)`, `?(...)`, `*(...)`, `+(...)`, `!(...)`). Bash runs that command before it matches the pattern -- with `shopt -s extglob`, `echo x@(a|$(cat .env))` prints the file -- and this gate reads the whole pattern as one word, so it never checks the command inside. Run the command on its own line, outside the pattern, or quote the pattern in single quotes if it is meant literally.'

# shellcheck disable=SC2016 # the literal $G and $(...) are what the reader has to see
CMD_MSG='blocked: the name of a command in this string is not spelled literally -- it is built by an expansion (`$G diff ...`, `$(printf git) diff ...`, a backtick in command position), by a brace (`{,git} diff ...`), or by a glob (`g?t`, `/usr/bin/g[i]t`) -- so neither this gate nor the allow rule that matched the string'"'"'s literal prefix can tell which command bash will run, and `G=git; $G diff /dev/null ./cosign.key` runs the plain-file read this gate exists to refuse. Spell every command name literally, and drop a variable assignment that only exists to build one. After a wrapper such as command, env, exec, timeout or xargs the same holds for every word of that command, since the wrapper'"'"'s own options are not modelled here. A literal name after an assignment is not what this rule refuses -- the assignment has a refusal of its own -- and a literal path to git (`/usr/bin/git diff`) is read as git. env -S (--split-string) splits a quoted string into a command this gate never sees and is refused outright.'

SHELLCHECK_MSG='blocked: shellcheck prints the source line above every diagnostic it reports, so pointing it at this path prints that file back -- every unexported NAME=value line of a .env, the BEGIN/END lines of a key -- past the Read(...) deny rules in .claude/settings.json, which gate the Read tool and say nothing about what an allow-listed Bash command opens. Operands must be inside the working tree and must not be one of the secret-shaped names those rules list (cosign.key, cosign.key.*, .env, .env.*, *.pem, *.p12, id_rsa, id_ed25519). Linting this repository'"'"'s own scripts is unaffected. Describe such a file with ls -l or wc -c instead.'

SHELLCHECK_OPTS_MSG='blocked: SHELLCHECK_OPTS is not a list of options -- shellcheck splits it and prepends it to its own argv, operands included, so SHELLCHECK_OPTS=./.env shellcheck tests/run-tests.sh lints the .env as well and prints its lines back, with no path in the argv this gate scans. The += append spelling sets it just the same, since appending to an unset variable creates it. Nothing in this repository sets the variable, so it is refused outright. Pass options after the command name instead.'

# shellcheck disable=SC2016 # the literal $HOME is what the reader has to see
SHELLCHECK_EXPAND_MSG='blocked: bash rewrites this word before shellcheck sees it, and this gate reads the words as typed, so the path checked here is not the path shellcheck would open: shellcheck {tests/run-tests.sh,/etc/shadow} is one word to the operand scan here and two files to shellcheck -- the second of which it would print back; an unquoted leading ~ is $HOME to bash and a literal directory inside this checkout to the gate (shellcheck ~/.aws/credentials); an unquoted glob character (*, ? or a bracket), or an extglob pattern such as @(...) or !(...), is what bash expands into files this gate never saw (shellcheck .env*, shellcheck @(.env)); and a $, a backtick or a process substitution supplies operands at runtime. Expanding them correctly means reimplementing bash inside a hook, so they are refused instead. Spell every path out in full, relative to the checkout.'

# shellcheck disable=SC2016 # the backticks quote command spellings for the reader
SHELLCHECK_READ_MSG='blocked: shellcheck reads standard input when its operand is `-`, and it prints the source line above every diagnostic it reports, so `shellcheck - < .env` prints the file back exactly as `shellcheck ./.env` does -- and the operand scan says nothing, because the path sits behind the `<` rather than in the argv. The target of a bare `<` on a shellcheck invocation is checked the way an operand is: it must be inside the working tree, must not be one of the secret-shaped names the Read(...) deny rules in .claude/settings.json list (cosign.key, .env, .env.*, *.pem, *.p12, id_rsa, id_ed25519), and must be spelled out -- no brace, no leading ~, no glob, since those are words bash rewrites before shellcheck opens anything. Redirecting from a script inside the checkout is unaffected, and so is </dev/null. Describe such a file with ls -l or wc -c instead.'

# shellcheck disable=SC2016 # the backticks quote command spellings for the reader
SHELLCHECK_SOURCED_MSG='blocked: shellcheck --check-sourced (-a) reports the diagnostics it finds in a file pulled in by a `source` or `.` directive of the script it lints, and it prints the source line above every diagnostic, so `shellcheck -a - <<< '"'"'source ./.env'"'"'` -- or a script inside the checkout whose body is `. ./.env` -- prints every NAME=value line of the .env back past the Read(...) deny rules in .claude/settings.json, though .env is never named on the command line and the operand scan sees only the script or `-`. Following the directive needs no -x here, because .shellcheckrc sets external-sources=true; -x on its own follows it to resolve names and reports nothing from the file it follows into, so the lint runs this repository performs are unaffected -- none of them passes -a. A short cluster carries a as its own option letter (`-xa` is `-x -a`) until one of the value-taking shorts (-i -e -f -o -P -s -S -W) consumes the rest, and shellcheck accepts any unambiguous prefix of a long option, so --check-sourced is refused in every spelling from --ch up. Lint the sourced script directly if its own diagnostics are wanted, and drop --check-sourced.'

# shellcheck disable=SC2016 # the backticks quote command spellings for the reader
GIT_STDIN_MSG='blocked: git log, git show and git diff take revisions from standard input under --stdin, one per line, and the first line that is not a revision ends the run with fatal: bad revision followed by that line, so `git log --stdin <.env` prints the first line of the file back past the Read(...) deny rules in .claude/settings.json. The target of a bare < on a git invocation is therefore checked the way a shellcheck one is: it must be inside the working tree, must not be one of the secret-shaped names those rules list (cosign.key, .env, .env.*, *.pem, *.p12, id_rsa, id_ed25519), and must be spelled out -- no brace, no leading ~, no glob. Put the revisions in a file inside the checkout (`git log --stdin <revs.txt`), or name them on the command line. </dev/null, here-strings and <&N are unaffected.'

OUT_MSG='blocked: git --output=FILE (and the space form) writes this diff or log to the path it names instead of stdout, overwriting any file this uid can reach -- cosign.pub, .claude/settings.json, this hook, ~/.ssh/authorized_keys -- with no Read(...) deny rule in its way. git diff, git log and git show print to stdout; read that instead. --output-indicator-* is a different flag and is unaffected.'

# shellcheck disable=SC2016 # the message quotes shell spellings as literal text
GATED_REDIRECT_MSG='blocked: an output redirection (>, >>, >|, &>, &>>, N>, >&FILE, <>) inside an allow-listed command makes the shell open its target for writing before the command runs, and the allow rule matches a command prefix while the redirection is the rest of the string, so nothing prompts: `shellcheck tests/run-tests.sh >cosign.pub` truncates the trust anchor before a line is linted, and `gh run view 1 --log >.claude/settings.json` overwrites the file holding these rules. It is the same write .claude/hooks/gate-git-diff.sh already refuses for `git diff HEAD >cosign.pub`. These commands print to stdout; read that, or pipe it. Descriptor forms (2>&1, >&2, >&-) and input redirections (<, <<, <<<, <&) open nothing for writing and are not refused by this rule -- the target of a bare < on a shellcheck run is checked by a rule of its own, because that command prints back what it reads -- and a command no allow rule covers is left alone: that one prompts on its own.'

# shellcheck disable=SC2016 # the backticks quote command spellings for the reader
QUOTED_SUBST_MSG='blocked: a `$(...)` or backtick command substitution inside double quotes runs its command as surely as one outside them -- `echo "$(git log --output=x -1)"` and `x="$(git log --output=x -1)"` write x, and `x="$(cd /tmp && git log -p -1)"` runs git outside the checkout -- while the quotes kept it out of every scan here. Read with those double quotes taken out, this string is refused. Run the command inside the substitution on its own.'

# shellcheck disable=SC2016 # the literal $(...) and <( are what the reader has to see
GATED_SUBST_MSG='blocked: a substitution or an expansion -- `$(...)`, a backtick, `$VAR`, `<(...)` or `>(...)`, quoted or not, in a word or a redirection target -- in an allow-listed command runs a command or supplies a word as part of a string the allow rule approved on its prefix alone, and neither is held to any rule: `df -T >(cat >cosign.pub)` and `podman images $(printf x >cosign.pub)` truncate the trust anchor from inside the substitution while the command prints as usual. It is refused in these commands the way it is in a git or shellcheck invocation. Write the inner command as a command of its own.'

# shellcheck disable=SC2016 # the literal $(...) and <<EOF are what the reader has to see
GATED_HEREDOC_MSG='blocked: a here-document with an unquoted delimiter (`<<EOF`) on an allow-listed command is expanded by bash before the command runs, so a `$(...)` or a backtick on any line of its body runs as part of the string the allow rule approved on its prefix, and this gate reads those lines as commands of their own: `df -T <<EOF` followed by a `$(printf x >cosign.pub)` line writes the file while df prints as usual. Quote the delimiter (`<<'"'"'EOF'"'"'`) so the body is literal, or pass the input another way.'

# shellcheck disable=SC2016 # the literal NAME=value spellings are what the reader has to see
GATED_ENV_MSG='blocked: an assignment before an allow-listed command (`NAME=value cmd ...`) is an environment the command runs under, and for these commands that changes what runs or where it goes: `LD_PRELOAD=x.so shellcheck f` loads code before a line is linted, `BASH_ENV=f bash -n x` names a file for bash to read, `GH_HOST=other gh pr list` sends the token elsewhere, `CONTAINERS_CONF=f podman ps` re-points podman. A git invocation is held to the same rule (issue #218): `GIT_EXTERNAL_DIFF=prog git diff HEAD~1` runs prog once per changed path, `GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=diff.external GIT_CONFIG_VALUE_0=prog` reaches that same driver under another name, and `PATH=dir git diff HEAD~1` runs a different git -- each of them arbitrary code from a string the allow rows match on their git prefix. A deny list of variable names is the wrong shape for this, since GIT_DIR, GIT_INDEX_FILE, LD_PRELOAD and PATH all matter and the list would have to track git'"'"'s own. Run the command without the assignment.'

# shellcheck disable=SC2016 # the literal builtin spellings are what the reader has to see
EXPORT_ENV_MSG='blocked: an assignment made by the export family (`export NAME=value`, `declare -x`, `typeset -x`, `readonly`) reaches a later command of the same string exactly as a leading `NAME=value` does, and this string arms one and then runs an allow-listed command or git: `export GIT_EXTERNAL_DIFF=prog; git diff HEAD~1` runs prog once per changed path while no word of the git invocation carries an assignment at all, and `export LD_PRELOAD=x.so; shellcheck f` loads code before a line is linted. The builtin is refused rather than its options read, because the flag that exports has several spellings (-x, -gx, an earlier `declare -x NAME` with a plain `NAME=value` after it) and a half-modelled option list is a gate that disagrees with bash in some other direction. A bare name is refused for that reason too: `export GIT_EXTERNAL_DIFF; GIT_EXTERNAL_DIFF=prog; git diff HEAD~1` exports the variable first and assigns to it afterwards, in a command bash reads as an assignment of its own, and the value lands in git'"'"'s environment just the same. `set -a` (and `set -o allexport`) is the same arming with no name in it at all -- from there bash exports every assignment it performs -- so a word of `set` that carries an `a` arms it as well, and so does `shopt -so allexport`. Only a string that also runs one of those commands is refused; an export on its own is not this gate'"'"'s business. Residual, stated rather than implied: bash keeps an exported variable across Bash calls, so an export approved in an earlier call is outside what a PreToolUse hook reading one command string can see, and so is a variable exported by a file the string sources.'

# shellcheck disable=SC2016 # the config keys are spellings the reader has to see
GIT_CONFIG_MSG='blocked: `git -c NAME=VALUE`, `--config-env=NAME=VAR`, `--exec-path`, `--upload-pack` and `--receive-pack` each hand git a setting or a program to load, and several of those settings name a program git then runs: `git -c diff.external=prog diff HEAD~1` runs prog once per changed path, and `git --config-env=diff.external=VAR diff HEAD~1` reaches the same driver with the value held in a variable -- the same code execution this gate refuses for `GIT_EXTERNAL_DIFF=prog git diff HEAD~1`, spelled as an option instead of as an environment. A list of which config keys run a program is the wrong shape for the refusal: diff.external, diff.*.command, difftool.*.cmd, core.pager, pager.*, core.editor, core.sshCommand, core.hooksPath, core.fsmonitor, alias.*, filter.*.clean, uploadpack.packObjectsHook and credential.helper all do, and git keeps adding them -- so the option is refused whatever it carries. `--git-dir DIR`, and `--bare`, which is `--git-dir=.`, hand git a whole repository config to load: a bare repository committed into a branch names a diff.x.textconv program that `git --git-dir=evil log -p` runs, and the safe.bareRepository=explicit setting in .claude/settings.json lets exactly that spelling through, because naming the directory is what makes it explicit. Set the value in the repository config, which is a command of its own and prompts on its own, or run git without it.'

# shellcheck disable=SC2016 # the message quotes shell spellings as literal text
SETTINGS_ENV_MSG='blocked: this command takes git'"'"'s settings environment (GIT_CONFIG_COUNT, GIT_CONFIG_KEY_*, GIT_CONFIG_VALUE_*) away from git or overwrites it. .claude/settings.json sets safe.bareRepository=explicit through those variables so git refuses a bare repository a branch commits; without them git falls back to safe.bareRepository=all, and `git log -p` loads the planted folder'"'"'s config and runs the diff textconv program it names. `unset GIT_CONFIG_COUNT`, `export -n`, `declare +x` / `typeset +x` / `local +x`, `env -u GIT_CONFIG_COUNT` (or --unset), a bare `GIT_CONFIG_COUNT=0` statement, a statement of its own that assigns HOME or PATH (both already exported, so it reaches the git after it), `env -a NAME` / `--argv0 NAME` followed by any of these (the NAME is not the command), a builtin that stores a value in one of those variables or in HOME or PATH (`read`, `mapfile` / `readarray`, `getopts`, `printf -v`, `wait -p`, the name of a `for` / `select` loop, a `let` expression, a `declare` / `typeset` / `readonly` assignment of HOME or PATH, an arithmetic command or expansion that names one of them such as `(( PATH = 1 ))` or `$(( HOME = 1 ))`; so does `$[ ]`, a substring offset or length, or an operand of a `[[ ]]` number test that names one, even to read it, and an array subscript that names one and holds =, ++ or --), a `{HOME}>` descriptor variable, a `declare` / `typeset` / `local` -i value or -n target that names one, a later assignment or `for` loop that stores such a name in an -i or -n variable, `read`, `mapfile` / `readarray`, `getopts` or `printf -v` into an -i or -n variable whatever the value (use a plain variable, declared without -i or -n), and the two that empty the whole environment -- `env -i` (or a lone -, or --ignore-environment) and bash'"'"'s `exec -c` -- each made the planted program run, so they are refused wherever they stand in the string, behind any wrapper, whatever command follows. Run the command without touching those variables; removing or un-exporting any other variable is not affected.'

# shellcheck disable=SC2016 # the option spellings are what the reader has to see
SHALLOW_FILE_MSG='blocked: `git --shallow-file FILE` (and `--shallow-file=FILE`) makes git read FILE as the list of shallow commits before any subcommand runs, and the error it prints for a line it cannot parse quotes that line: `git --shallow-file .env log -1` prints the first NAME=value line of .env past the Read(./.env) deny rule, under the Bash(git log:*) allow row. It is a read of a file this gate cannot hold to the operand scan, so the option is refused whatever it names. Run git without it.'

# shellcheck disable=SC2016 # the glob spellings are what the reader has to see
GIT_GLOB_MSG='blocked: an unquoted glob character (*, ? or a bracket) in a word of a git invocation is expanded by bash before git sees it, so the operands this gate counted are not the operands git receives: `git diff /etc/passwd*` is one word here and two plain files at git, which prints the diff between them, and `git diff .env*` is that same read of two untracked files inside the checkout -- the plain-file mode reached with one operand written and no flag anywhere. Expanding it correctly means reimplementing bash inside a hook, so it is refused instead, as it already is in a shellcheck and a bash -n invocation. Quote the pathspec (`git diff -- '"'"'tests/*.sh'"'"'`), which is the spelling git expands itself, or write the paths out.'

# shellcheck disable=SC2016 # the option spellings are what the reader has to see
MOVED_MSG='blocked: this string changes the directory the paths in it are resolved against -- a `cd` or `pushd` before the command, `env -C DIR`, or git'"'"'s own -C, --work-tree, --namespace, --super-prefix or --attr-source; or an earlier call left the Bash session outside this checkout or in another repository inside it (the payload'"'"'s `cwd`), and then `cd` back to the checkout as a command of its own -- and the containment test here runs against this checkout while the command opens paths under the new directory. So every operand looked local and none was: `git -C /home/dev diff -- .bashrc .profile` printed two files out of the home directory as a plain-file diff, and `cd /home/dev; shellcheck .bashrc` printed one back through the source line it echoes. Git can also load and run programs from the configuration of the other repository, so diff, log, show, status and ls-files are refused there, as are shellcheck or bash -n operands and files on their stdin. Run the command from the checkout with its paths spelled relative to it.'

# shellcheck disable=SC2016 # the option spellings are what the reader has to see
WRAPPER_SHELL_MSG='blocked: `flock -c COMMAND` (and `--command=COMMAND`) hands the string to a shell rather than passing it as an ordinary command word -- `flock --help` documents `-c, --command <command>` as running a single command string through the shell -- so `git status; flock /tmp/l -c '"'"'cat ./cosign.key'"'"'` runs the read past the Read(./cosign.key) deny rule with `git status` alone matching the allow row this string is judged against. This scan reads words, not a nested shell program inside one, so that string is never re-parsed for a gated name hiding in it; the option is refused outright, the way env -S is. Run the command flock would run as a command of its own.'

# shellcheck disable=SC2016 # the backticks quote command spellings for the reader
WRAPPER_PATH_MSG='blocked: a wrapper (nohup, timeout, nice, env, xargs, ...) is written here as something other than its bare name, /usr/bin/NAME or /bin/NAME -- a path, a quote or a backslash in it -- and the file that spelling names is what runs, or nothing runs and only the redirection happens (/usr/bin\timeout is /usr/bintimeout to bash): `./shim/nohup git diff HEAD` runs whatever ./shim/nohup is -- a file an agent can write -- while Claude Code'"'"'s permission matcher cuts the word at its last / or \, takes it for the nohup it steps over, and matches the allow rule against the words after it alone, so nothing prompts. Write the bare name (nohup git diff HEAD) or its /usr/bin path.'

# shellcheck disable=SC2016 # the backticks quote a command spelling for the reader
BASH_NOEXEC_MSG='blocked: `bash -n` is allow-listed because -n reads a script without running it, and a later +n or +o noexec on the same command line turns that off again, so `bash -n +n -c COMMAND` and `bash -n +o noexec script.sh` run whatever they name under the linter'"'"'s allow rule with no prompt. A word beginning with + in a bash -n invocation is refused. Check syntax with bash -n FILE and nothing else; to run a script, run it as itself so the permission rules see it.'

# shellcheck disable=SC2016 # the literal ${VAR} and $(...) are what the reader has to see
BASH_EXPAND_MSG='blocked: a brace bash could expand, an unquoted glob character (*, ? or a bracket), an extglob pattern such as @(...) or !(...), an unquoted leading ~, a $ or a backtick in a word of a bash -n invocation is refused rather than expanded (a process substitution is refused by GATED_SUBST_MSG), for the reason EXPAND_MSG gives for git: bash rewrites the words before the inner bash sees them, so `{+,+}n` matches no spelling here and reaches bash as +n, which turns noexec off, `?n` and `@(+n)` do the same when a file named +n exists in the working directory, and $(...), ${VAR} and a backtick supply a word this gate never saw. Write the command out in full.'

# shellcheck disable=SC2016 # the backticks quote command spellings for the reader
BASH_ECHO_MSG='blocked: this bash -n invocation carries an option that makes bash print or copy what it reads, and -n stops bash running a script, not printing it: -v (and -o verbose) prints every line as bash reads it, so `bash -n -v ./cosign.key` prints the whole key past the Read(...) deny rules in .claude/settings.json; -D prints every $"..." string in the script; -o history and -i copy every line into ~/.bash_history when bash exits; -i and -l read ~/.bashrc and the login profiles and print the line a syntax error in them stands on, and so does a login shell started without -l: exec -l, or exec -a / env -a (--argv0) naming a zeroth argument that begins with -. -x (and -o xtrace) prints what bash runs, which under -n is nothing; it is refused with the rest because a syntax check has no use for it. bash reads a cluster of letters as separate options (-nv is -n -v) and takes the value of -o from the next word (-no verbose is -n -o verbose), and so does this gate. Check syntax with bash -n FILE and nothing else.'

# shellcheck disable=SC2016 # the backticks quote command spellings for the reader
BASH_READ_MSG='blocked: bash -n prints the line a syntax error stands on, so pointing it at a file prints that line back -- `bash -n .env` prints a NAME=value line whose value holds a ( -- past the Read(...) deny rules in .claude/settings.json, which gate the Read tool and say nothing about what an allow-listed Bash command opens. bash reads the script from standard input when no file is named, so `bash -n - < .env` is the same read. Every operand of a bash -n invocation, and the target of a bare < on it, must be inside the working tree and must not be one of the secret-shaped names those rules list (cosign.key, .env, .env.*, *.pem, *.p12, id_rsa, id_ed25519); </dev/null stays allowed. Check the syntax of this repository'"'"'s own scripts.'

# shellcheck disable=SC2016 # the backticks quote command spellings for the reader
XARGS_MSG='blocked: xargs adds words it reads from standard input (or from the file its -a option names) to the command it runs, so the operands git or the linter receive are not in this string and cannot be checked here: `printf '"'"'%s\n'"'"' /dev/null ./cosign.key | xargs git diff` hands git the two-operand plain-file read of the key while the git invocation this gate reads has no operand at all, and `xargs -a list.txt shellcheck` prints back whatever list.txt names. And Claude Code matches `xargs git diff` against the `Bash(git diff:*)` allow rule as readily as `git diff`, so nothing prompts either. xargs in front of git or an allow-listed command is refused, wherever it stands among other wrappers (`timeout 5 xargs git diff`); in front of any other command it is left to the permission rules. Name the operands in the command itself instead.'

# shellcheck disable=SC2016 # the option spellings are what the reader has to see
PODMAN_PROFILE_MSG='blocked: podman --cpu-profile FILE and --memory-profile FILE (and their =FILE forms) are persistent global options podman accepts after the subcommand too, so `podman images --cpu-profile cosign.pub` matches the Bash(podman ps:*), Bash(podman images:*) and Bash(podman inspect:*) allow rows on their subcommand prefix while podman opens the path for writing and dumps a pprof profile into it -- it truncates the trust anchor, .claude/settings.json, this hook or any file this uid can reach, and truncates the target even when the command then fails, with no Read(...) deny rule in its way. It is the write .claude/hooks/gate-git-diff.sh already refuses for `git --output` and for a `>` redirection on these commands, spelled as a podman option instead. These allow-listed podman verbs only read state; drop the flag. Profile podman under a verb that prompts on its own.'

# shellcheck disable=SC2016 # the spellings are what the reader has to see
PODMAN_EXPAND_MSG='blocked: bash rewrites this word of a podman invocation before podman sees it, and the profile-option check above reads words as typed, so it cannot tell whether the result is --cpu-profile or --memory-profile: `podman images --cpu-pro{f..f}ile cosign.pub` is a brace bash expands to --cpu-profile with no file needed, and `podman images --cpu-profil*` becomes --cpu-profile=cosign.pub as soon as a file of that name exists in the working directory -- either way podman dumps a pprof profile over cosign.pub with no prompt. An expanding brace, an unquoted glob character (*, ? or a bracket) or an unquoted leading ~ in a word of a gated podman command is refused rather than expanded. Quote a pattern podman should see literally (`podman images '"'"'fedora*'"'"'`), or write the words out.'

# shellcheck disable=SC2016 # the option spellings are what the reader has to see
SKOPEO_CONFIG_MSG='blocked: skopeo --registries-conf FILE (and its =FILE form) hands skopeo a registries file of the caller'"'"'s choosing, and `skopeo inspect` takes it after the subcommand, so `skopeo inspect --registries-conf ./.env docker://x` matches the Bash(skopeo inspect:*) allow row on its prefix with no prompt. skopeo parses the file as TOML before it contacts a registry, and its error names the last key it read and quotes the value it could not -- `(last key "API_TOKEN"): expected value but found "sekretvalue" instead` -- so a .env line comes back key and value, past the Read(...) deny rules. It also re-points where image names resolve, the reach CONTAINERS_REGISTRIES_CONF= is refused for as an assignment. A word of a gated skopeo command that bash rewrites before skopeo sees it (an expanding brace, an unquoted glob character, an extglob pattern or a leading ~) is refused too, since `--registries-con{f..f}` reaches skopeo as the option. Run the command without the option, and quote a pattern skopeo should see literally.'

# shellcheck disable=SC2016 # the backticks quote command spellings for the reader
GH_JQ_ENV_MSG='blocked: gh evaluates its --jq (-q) filter with gojq, which gives the filter the whole process environment through the `env` builtin and `$ENV`, so `gh pr view 1 --json number --jq env` prints every variable this shell holds -- GH_TOKEN, GITHUB_TOKEN, ANTHROPIC_API_KEY and whatever else is exported -- under the Bash(gh pr view:*), Bash(gh pr list:*), Bash(gh run view:*) and Bash(gh run list:*) allow rows with no prompt. Those rows are there to read pull requests and runs, not the environment, and no Read(...) deny rule stands in front of a variable. A filter word `env` is refused wherever it stands in the filter, a quoted string included, and so is a filter bash rewrites before gh sees it (a brace, a glob, an extglob pattern, a leading ~), since `{e,}nv` reaches gh as env. Name the fields you want instead: --jq .title, --jq .jobs[].conclusion.'

# Fail closed. This gate stands in front of the pre-approved commands that can
# read a denied path, so a missing dependency must not quietly disable it:
# AGENTS.md requires that setup of this kind fail closed, and a hook that lets
# calls through uninspected when jq is absent is exactly that requirement
# broken by accident.
command -v jq >/dev/null 2>&1 ||
  refuse 'blocked: this PreToolUse hook needs jq to inspect the command and jq is not on PATH. It gates the pre-approved commands that can read a denied path, so it refuses rather than letting calls through uninspected. Install jq.'

payload="$(cat)"
command_string="$(printf '%s' "${payload}" | jq -r '.tool_input.command // empty')" ||
  refuse 'blocked: this PreToolUse hook could not parse the tool payload as JSON, so it cannot tell whether the call reads a denied path. It refuses rather than letting the call through uninspected.'

[[ -n "${command_string}" ]] || exit 0

cd "${CLAUDE_PROJECT_DIR:-.}" 2>/dev/null || true

# Whether git run in `$1` loads the checkout's own configuration: the directory
# resolves, it is the checkout or under it, and no directory from it up to the
# checkout holds a `.git` of its own, as a nested clone or an unpacked archive
# would. (A bare repository found that way is already refused by the
# safe.bareRepository setting in .claude/settings.json.)
# The body is a subshell, so its `cd` and its variables end with it.
session_dir_in_checkout() (
  root="$(pwd -P)"
  cd -- "$1" 2>/dev/null || exit 1
  dir="$(pwd -P)"
  while [[ "${dir}" == "${root}"/* ]]; do
    [[ ! -e "${dir}/.git" ]] || exit 1
    dir="${dir%/*}"
  done
  [[ "${dir}" == "${root}" ]]
)

# The Bash tool keeps a `cd` from an earlier call, and the payload's `cwd` is
# the directory the command runs in. So a command that names no `cd` of its own
# can still run in another repository, and load the programs its configuration
# names (#565). Such a `cwd` starts the scans below as though the string had
# begun with a `cd` out of the checkout. A payload with no `cwd` runs from here.
# The readings of a nested command below are handed the same `cwd`.
session_cwd="$(printf '%s' "${payload}" | jq -r '.cwd // empty')"
session_moved=2
if [[ -z "${session_cwd}" ]] || session_dir_in_checkout "${session_cwd}"; then
  session_moved=0
fi
# Whether the session already stands in the checkout's top directory, which is
# where a literal `cd` operand is resolved from (see `cd_operand_stays_inside`).
session_at_root=0
if [[ -z "${session_cwd}" ]] || [[ "$(cd -- "${session_cwd}" 2>/dev/null && pwd -P)" == "$(pwd -P)" ]]; then # a payload with no `cwd` runs from here
  session_at_root=1
fi

# The shape of every brace expansion bash performs: a `{`, then a `,` or a
# `..` somewhere after it, then a `}` somewhere after that. Bash pairs a `{`
# with the last `}` it can, so `{a},b}` expands (to `a}` and `b}`) and a test
# that closed the brace at the first `}` missed the comma; no nesting or
# matching is tracked here, on purpose, and every refinement toward bash's
# real rule is a chance to disagree with it in some other direction. What
# this never does is call a word literal that bash would rewrite. Git's own
# `HEAD@{1}`, `main@{upstream}`, `@{-1}` and `@{2.days.ago}` have neither
# inside the braces and pass; so does a `{` that never closes, which bash
# leaves alone. `HEAD@{2}..HEAD@{1}` is refused although bash would not
# expand it -- the over-refusal is the safe direction, and EXPAND_MSG names
# the `HEAD~2..HEAD~1` spelling. `${VAR}` is refused as well, as a
# runtime-built argument this hook cannot inspect.
#
# It is applied to the word as typed, quotes and backslashes included. A
# quoted comma or operator is still part of the word bash expands --
# `{a",",b}` and `{a';',b}` both become two words -- and a test on the
# quote-stripped spelling, cut at its `;`, saw `{a` and `,b}` and waved both
# through. A fully quoted `"{a,b}"`, which bash leaves alone, is refused as
# the price of that.
brace_would_expand() {
  # shellcheck disable=SC2016 # the literal `${` is what is being looked for
  [[ "$1" == *'${'* || "$1" == *'{'*','*'}'* || "$1" == *'{'*..*'}'* ]]
}

# The command's words as bash would delimit them, split once and read by both
# scans below. Each word is kept in two spellings: as typed, with every quote
# mark and backslash in place, because bash brace-expands exactly that form
# and `brace_would_expand` has to see it; and with the quotes and backslashes
# removed, which is the word git receives and what the operand scan compares.
# Alongside them is what kind of thing each entry is: a `word` of a command, a
# `sep` (an unquoted command separator: `;`, `&`, `&&`, `|`, `||`, `|&`, `(`,
# `)`, a newline, a backtick), or the `target` of a redirection.
#
# The separators are the only things that end a command, and the list has to
# be exactly bash's, in both directions. An earlier version of this split
# treated every unquoted `&` as a separator and reset the git scope at it, so
# `git log 2>&1 --outpu{t,t}=cosign.pub -1` passed: the `&` in `2>&1` closed
# the scope before the brace was seen, then bash expanded the flag and git
# overwrote the file. The same `&` reset the operand scan, and `git diff 2>&1
# /dev/null ./cosign.key` printed the key with neither operand counted. `>&`,
# `<&`, `&>` and `&>>` are redirections, and so is `>|` (the noclobber form),
# where the `|` is not a pipe. `|&` is a pipe and stays a separator. A `(`
# behind an unquoted `<` or `>` is a process substitution rather than a
# subshell: `git diff <(true) ./cosign.key` hands git a `/dev/fd/N` operand
# the way `$(...)` would, so it is refused in a git invocation as `$(...)` is
# (see `raw_in_git` below) instead of resetting the scope at its `(`.
#
# A redirection is `[n]op word` -- an optional descriptor number written hard
# against the operator, one of `<`, `>`, `>>`, `<<`, `<<<`, `<>`, `>&`, `<&`,
# `>|`, `&>`, `&>>`, and the target word. None of it is a word git receives:
# the number is dropped, the target is kept as `target` so that the operand
# scan can skip it, and the operator is kept beside the target in
# `redirects`, because which operator it was decides whether the shell opens
# the target for writing (see `redirection_writes_a_path`). `git diff HEAD
# 2>&1` is a one-operand diff; counting `2` and `1` refused it. A heredoc's
# body lines are read as commands, which can only over-refuse, but a quote
# mark in a body never reaches past the body's end (see `open_heredocs`).
#
# No real word is ever empty in the as-typed spelling: a typed `""` keeps its
# quotes. An unquoted `\` followed by a newline is a line continuation, which
# bash removes before anything else, and it is removed here.
raw_words=()
words=()
kinds=()
redirects=() # the operator, for a `target`; empty for anything else
array_opens=() # 1 at the `(` of an array assignment (`x=(...)`)
body_flags=()  # per entry: 1 for a word of a here-document body, which is text
sep_offsets=() # per entry: where a separator stands in the string; -1 for a word
in_body=0      # the character being read is inside a body, its closing newline too
raw_word=''
raw_quote=''
raw_escaped=0
redirect_pending=0 # the next word is the target of a redirection
redirect_op=''     # the operator of that redirection, as typed
after_redirect=0   # the previous unquoted character was `<` or `>`
# What each `)` closes. The innermost open construct is last: the entry of an
# open paren, or for a `case` the part of it being read (`case` before its `in`,
# `pattern`, `body`). The first element is empty and stands for none.
paren_stack=('')
subst_depth=0      # open `$(` substitutions, when the first `)` ends the innermost
mixed_parens=0     # 1 when that reading may differ from the pairing of each `)`
saw_case=0         # 1 once a word was taken for the `case` statement
paren_opens=()     # per `)` or `$)`: the entry it closes; unset for one that closes nothing
heredoc_parens=()  # paren_stack outside the here-document bodies being read
extglob_depth=0    # open parentheses of an extended glob in the word being read
heredoc_delims=()  # delimiter words of the here-documents opened on this line
heredoc_strips=()  # 1 beside a delimiter that `<<-` opened
heredoc_await=0    # `<<- WORD`: the next word is the delimiter
heredoc_strip=0    # the operator being read is `<<-`
heredoc_end=-1     # index just past the bodies being read, or -1
heredoc_literal=0  # in a body whose quote marks and `#` are plain text
heredoc_rereads=() # text read as plain text that is read again with its quotes

# Whether the word ends in an extglob operator (`@`, `+`, `!`, `?`, `*`) that
# bash leaves unquoted, so a `(` right after it opens an extglob pattern. The
# quote state is walked rather than read off the character before the
# operator: an empty quoted prefix (`''@(...)`, `""@(...)`) quotes nothing,
# and the `@` after it is live (Codex on #262/#391). Only content characters
# count; the quote marks themselves are not the operator.
word_ends_in_unquoted_extglob_op() {
  local raw="$1" quote='' escaped=0 i ch last='' last_unquoted=0
  for ((i = 0; i < ${#raw}; i++)); do
    ch="${raw:i:1}"
    if ((escaped)); then
      escaped=0
      last="${ch}"
      last_unquoted=0
      continue
    fi
    if [[ -n "${quote}" ]]; then
      if [[ "${ch}" == "${quote}" ]]; then
        quote=''
      elif [[ "${quote}" == '"' && "${ch}" == $'\\' ]]; then
        escaped=1
      else
        last="${ch}"
        last_unquoted=0
      fi
      continue
    fi
    case "${ch}" in
    $'\\') escaped=1 ;;
    "'" | '"') quote="${ch}" ;;
    *)
      last="${ch}"
      last_unquoted=1
      ;;
    esac
  done
  ((last_unquoted)) && [[ "${last}" == [@+!?*] ]]
}

# Whether a word, as typed, opens an extglob pattern: an unquoted `(` right
# after an unquoted `@`, `+`, `!`, `?` or `*`.
word_has_extglob() {
  local raw="$1" k
  for ((k = 1; k < ${#raw}; k++)); do
    [[ "${raw:k:1}" == '(' ]] || continue
    word_ends_in_unquoted_extglob_op "${raw:0:k}" && return 0
  done
  return 1
}

# Whether the `<<` being read is the shift operator of an arithmetic command
# (`(( y = 1 <<E ))`), not a here-document. Bash reads no body there, so a
# line that happens to be the delimiter ends nothing, and the quote that
# follows it is a real quote. An unclosed `((` after the last `))` before the
# word is the test; reading a real here-document as a shift only means its
# body is read as shell, which can only refuse more.
shift_in_arithmetic() {
  local before="${command_string:0:i}"
  [[ "${before##*'))'}" == *'(('* ]]
}

# Whether the `#` being read sits where bash reads it as text, not as the start
# of a comment: after an odd number of backticks (`` echo `true #` ``) or inside
# an unclosed `${` (`${x# #}`), where it is the end of a pattern operator or
# part of the command a backtick holds, and the text after it is still code.
# Counting backticks without regard to quotes can only keep a comment as
# words, which refuses more, never less.
hash_is_text() {
  local before="${command_string:0:i}" ticks open
  # shellcheck disable=SC2016 # the literal `${` is what is searched for
  open='${'
  ticks="${before//[!\`]/}"
  ((${#ticks} % 2)) && return 0
  [[ "${before}" == *"${open}"* && "${before##*"${open}"}" != *'}'* ]]
}

# Keeps track of the open `case` statements in `paren_stack`, from the word $1
# that is about to be recorded: the `)` after a case pattern closes no paren.
# `case` and `esac` count only where bash could read a reserved word: after a
# separator (whose typed spelling is empty) or another reserved word.
note_case_word() {
  local top="${paren_stack[-1]}"
  ((plain_case)) && return 0
  if [[ "$1" == in ]]; then
    [[ "${top}" == case ]] && paren_stack[-1]=pattern
  elif [[ "${raw_words[*]: -1}" == @(''|'{'|'}'|'!'|']]'|if|then|elif|else|while|until|do|fi|done|'esac'|in|time|-p|coproc) ]]; then
    if [[ "$1" == case && "${top}" != pattern ]]; then
      paren_stack+=(case)
      saw_case=1
    elif [[ "$1" == 'esac' && "${top}" == @(pattern|body) && "${words[-1]}" != '|' ]]; then
      unset 'paren_stack[-1]' # `x|esac)` is a pattern, not the end
    fi
  fi
}
# Records the separator just pushed as the innermost open paren.
open_paren() {
  paren_stack+=($((${#words[@]} - 1)))
}
push_word() {
  [[ "$1" == word ]] && note_case_word "${raw_word}"
  raw_words+=("${raw_word}")
  words+=("${raw_word//[\'\"\\]/}")
  kinds+=("$1")
  redirects+=("${2-}")
  body_flags+=("${in_body}")
  sep_offsets+=(-1)
  raw_word=''
}
end_word() {
  [[ -n "${raw_word}" ]] || return 0
  if ((heredoc_await)); then
    heredoc_await=0
    heredoc_delims+=("${raw_word}")
    heredoc_strips+=(1)
  elif ((redirect_pending)) && [[ "${redirect_op}" == '<<' ]] && ! shift_in_arithmetic; then
    if ((!heredoc_strip)); then
      heredoc_delims+=("${raw_word}")
      heredoc_strips+=(0)
    elif [[ "${raw_word}" == '-' ]]; then
      heredoc_await=1
    else
      heredoc_delims+=("${raw_word#-}")
      heredoc_strips+=(1)
    fi
  fi
  if ((redirect_pending)); then
    push_word target "${redirect_op}"
    redirect_pending=0
    redirect_op=''
  else
    push_word word
  fi
}
push_sep() {
  end_word
  raw_words+=('')
  words+=("$1")
  kinds+=(sep)
  redirects+=('')
  body_flags+=($((heredoc_end >= 0)))
  sep_offsets+=("${i}")
  redirect_pending=0
  redirect_op=''
  heredoc_await=0
}

# Finds where the bodies of the here-documents opened on the line just read
# end, with `i` at the newline that ends the line. Bash reads a body as text:
# an apostrophe there opens no quote, and with an unquoted delimiter a `#`
# hides no `$(...)`. Read as more shell, the apostrophe of `it's` in a body
# opened a quote that ran to the end of the string and hid every command after
# the body. So the quote state is dropped where the bodies end. Inside a body
# with a quoted delimiter quotes are read as before, because `bash <<'EOF'`
# runs it as a script. In a body bash expands, or one whose end is not
# certain, quote marks and `#` are plain text, so nothing in it is hidden.
# The end is not certain when no line is the delimiter (a shift operator read
# as `<<` is one way) or a line before it is the delimiter followed by the
# paren or backtick that closes a substitution.
#
# Plain text splits at an operator that quotes would hold: past the shift of
# `(( x = 1 << 2 ))`, `git diff --src-prefix='x|' /dev/null .env` ended at the
# `|` and lost its operands. So whatever is read as plain text is read again,
# with its quotes, as a command of its own (see `heredoc_rereads` below): the
# body when its end is certain, and otherwise all that follows the line, and
# all that follows each delimiter a substitution may have closed.
add_heredoc_reread() {
  local text="$1" j
  heredoc_rereads+=("${text}")
  for ((j = 0; j < ${#text}; j++)); do
    # shellcheck disable=SC2016 # the literal $( is the substitution opener to find
    case "${text:j:2}" in
    '$(') heredoc_rereads+=("${text:j+2}") ;;
    *) [[ "${text:j:1}" == '`' ]] && heredoc_rereads+=("${text:j+1}") ;;
    esac
  done
  return 0
}

open_heredocs() {
  local n=0 k delim line found joined quoted body_start end_known=1
  local -a lines
  mapfile -t lines <<<"${command_string:i+1}"
  heredoc_end="${i}"
  for ((k = 0; k < ${#heredoc_delims[@]}; k++)); do
    delim="${heredoc_delims[k]}"
    quoted=0
    [[ "${delim}" == *[\'\"\\]* ]] && quoted=1
    ((quoted)) || heredoc_literal=1
    delim="${delim//[\'\"\\]/}"
    found=0
    joined=0
    body_start=$((heredoc_end + 1))
    while ((!found && n < ${#lines[@]})); do
      line="${lines[n]}"
      n=$((n + 1))
      heredoc_end=$((heredoc_end + 1 + ${#line}))
      if ((heredoc_strips[k])); then
        line="${line#"${line%%[!$'\t']*}"}"
      fi
      if ((joined)); then
        :
      elif [[ "${line}" == "${delim}" ]]; then
        found=1
      elif [[ "${line}" == "${delim}"[\)\`]* ]]; then
        heredoc_literal=1
        end_known=0
        add_heredoc_reread "${line#"${delim}"}${command_string:heredoc_end}"
      fi
      # Bash removes a backslash-newline from a body it expands, so the next
      # line is not a line of its own there and cannot be the delimiter.
      joined=0
      if ((!quoted)) && [[ "${line}" =~ (\\+)$ ]] && ((${#BASH_REMATCH[1]} % 2)); then
        joined=1
      fi
    done
    if ((!found)); then
      heredoc_literal=1
      end_known=0
      add_heredoc_reread "${command_string:body_start}"
    elif ((!quoted)); then
      add_heredoc_reread "${command_string:body_start:heredoc_end-body_start}"
    fi
  done
  # A paren in a body closes none outside it (`1) first`), unless the body may
  # have ended before that paren.
  if ((end_known)); then
    heredoc_parens=("${paren_stack[@]}")
    paren_stack=('')
  fi
}

for ((i = 0; i < ${#command_string}; i++)); do
  ch="${command_string:i:1}"
  next="${command_string:i+1:1}"
  in_body=$((heredoc_end >= 0))
  if ((i == heredoc_end)); then
    raw_quote=''
    extglob_depth=0
    heredoc_literal=0
    heredoc_end=-1
    heredoc_delims=() # a `<<` in a body is text of it
    heredoc_strips=()
    if ((${#heredoc_parens[@]})); then
      paren_stack=("${heredoc_parens[@]}")
      heredoc_parens=()
    fi
  fi
  prev_redirect="${after_redirect}"
  after_redirect=0
  if ((raw_escaped)); then
    raw_escaped=0
    if [[ "${ch}" == $'\n' ]]; then
      raw_word="${raw_word%\\}"
    else
      raw_word+="${ch}"
    fi
    continue
  fi
  # A command inside an extended glob. Bash expands the pattern before it
  # matches it, so `x@(a|$(cat .env))` runs `cat .env`. A `$(` or a backtick
  # there runs unquoted or in double quotes, and a `<(` or `>(` runs
  # unquoted. The reader below keeps the pattern as the letters of one word,
  # so none of these reaches the separators that split its body as a command
  # of its own. They are refused rather than split: a command inside a glob
  # has no use worth a second reader.
  if ((extglob_depth)) && [[ "${raw_quote}" != "'" ]]; then
    # shellcheck disable=SC2016 # the literal `$(` is the text matched
    if [[ "${ch}" == '`' || "${ch}${next}" == '$(' ]] ||
      [[ -z "${raw_quote}" && "${ch}" == [\<\>] && "${next}" == '(' ]]; then
      refuse "${EXTGLOB_SUBST_MSG}"
    fi
  fi
  if [[ -n "${raw_quote}" ]]; then
    raw_word+="${ch}"
    if [[ "${ch}" == "${raw_quote}" ]]; then
      raw_quote=''
    elif [[ "${raw_quote}" == '"' && "${ch}" == $'\\' ]]; then
      raw_escaped=1
    fi
    continue
  fi
  # An extended glob. With `shopt -s extglob` -- one line of the command can
  # set it for the next -- bash reads `@(`, `?(`, `*(`, `+(` and `!(` as the
  # start of a pattern inside the word, up to the matching `)`, spaces and
  # all, so `/usr/bin/g@(i)t` is one word that runs git. Split at the `(` it
  # read as a word ending in `@` and a subshell, and neither half was a name
  # this gate checks. It is kept as one word here, which every test of a
  # word bash rewrites reads as the glob it is (see `word_opens_extglob`).
  # Without extglob the same text is a syntax error and nothing runs, except
  # `!(cmd)` in command position, which is then a negated subshell; that one
  # is refused as a name (write `! (cmd)`).
  if ((extglob_depth)); then
    case "${ch}" in
    $'\\' | "'" | '"') ;;
    *)
      raw_word+="${ch}"
      if [[ "${ch}" == '(' ]]; then
        ((extglob_depth++))
      elif [[ "${ch}" == ')' ]]; then
        ((extglob_depth--))
      fi
      continue
      ;;
    esac
  elif [[ "${ch}" == '(' ]] && word_ends_in_unquoted_extglob_op "${raw_word}"; then
    extglob_depth=1
    raw_word+="${ch}"
    continue
  fi
  case "${ch}" in
  $'\\')
    raw_escaped=1
    raw_word+="${ch}"
    ;;
  "'" | '"')
    # Plain text in a here-document body bash expands, and no part of a word.
    if ((!heredoc_literal)); then
      raw_quote="${ch}"
      raw_word+="${ch}"
    fi
    ;;
  ' ' | $'\t')
    end_word
    ;;
  '<' | '>')
    # `2>` and `10<`: the digits are the descriptor, not a word, and so is
    # bash's `{name}>` form, which allocates a descriptor into the variable.
    # That stores a number in the variable it names, so `exec {HOME}>/dev/null`
    # and `: {PATH[0]}<<<x` set HOME or PATH for every later command (#581).
    # A subscript is read as arithmetic by check_arithmetic_text below.
    if ((!redirect_pending)) && [[ "${raw_word}" =~ ^\{([A-Za-z_][A-Za-z0-9_]*)(\[.*\])?\}$ ]] &&
      names_arithmetic_env "${BASH_REMATCH[1]}"; then
      refuse "${SETTINGS_ENV_MSG}"
    fi
    if ((!redirect_pending)) && [[ "${raw_word}" =~ ^([0-9]+|\{[A-Za-z_][A-Za-z0-9_]*\})$ ]]; then
      raw_word=''
    else
      end_word
    fi
    if [[ "${next}" == '(' ]]; then
      # Process substitution. Kept as a word spelled `<(` or `>(` so the
      # brace scan can refuse it inside a git invocation; its body is a
      # command of its own and is split as one. Written where a
      # redirection's target goes (`df -T > >(cat >victim)`), it is that
      # target: bash connects the command's output to the substitution,
      # which writes wherever it likes, so it is kept as a `target` of that
      # operator and `redirection_writes_a_path` reads it as the write it
      # is (review on arch-bootc#322).
      raw_word="${ch}("
      if ((redirect_pending)); then
        push_word target "${redirect_op}"
        redirect_pending=0
        redirect_op=''
      else
        push_word word
      fi
      push_sep '('
      open_paren
      ((i++))
      continue
    fi
    # A second `>` or `<` while the target is still to come extends the
    # operator (`>>`, `<<`, `<<<`, `<>`); after a target it opens a new one
    # (`>x>y`), and `end_word` above has already emptied `redirect_op`.
    redirect_op+="${ch}"
    redirect_pending=1
    after_redirect=1
    heredoc_strip=0
    [[ "${next}" == '-' ]] && heredoc_strip=1
    ;;
  '&')
    if ((prev_redirect)); then
      redirect_op+='&' # `>&` or `<&`: the operator continues and its target follows.
    elif [[ "${next}" == '>' ]]; then
      end_word # `&>` and `&>>`: the `>` that follows opens the redirection.
      redirect_op='&'
    else
      push_sep '&'
    fi
    ;;
  '|')
    if ((prev_redirect)); then
      redirect_op+='|' # `>|`: noclobber redirection, not a pipe.
    else
      push_sep '|'
    fi
    ;;
  $'\n')
    push_sep ';'
    ((${#heredoc_delims[@]} && heredoc_end < 0)) && open_heredocs
    ;;
  '#')
    # A `#` that begins a word after whitespace starts a comment, which bash
    # drops through the end of the line, so `shellcheck tests/run-tests.sh
    # # output > file` opens nothing (review on aurora-zfs-simple#211). Only
    # that spelling is dropped here: a `#` inside a word (`HEAD^#x`) is a
    # character of it, and one straight after an operator (`;#`, `>#`) is
    # kept as a word, which can only over-refuse.
    if ((!heredoc_literal)) && [[ -z "${raw_word}" ]] && { ((i == 0)) || [[ "${command_string:i-1:1}" == [$' \t\n'] ]]; } && ! hash_is_text; then
      while ((i + 1 < ${#command_string})) && [[ "${command_string:i+1:1}" != $'\n' ]]; do
        ((i++))
      done
    else
      raw_word+="${ch}"
    fi
    ;;
  '(')
    # `$(`: a command substitution, not a subshell. It is a nested command,
    # so it is split as one, but the command around it goes on afterwards:
    # `>$(printf cosign.pub) git diff HEAD` is git's redirection, and a
    # scope that reset at the `(` had forgotten the target by the time it
    # reached `git`. The `$(` and `$)` separators let the scans below save
    # and restore the outer command's state instead of resetting it.
    if [[ "${raw_word}" == *'$' && "${raw_word}" != *'\$' ]]; then
      end_word
      # shellcheck disable=SC2016 # the literal `$(` is the separator's name
      push_sep '$('
      open_paren
      ((subst_depth++))
    else
      # `NAME=(` opens an array assignment: the words up to its `)` are the
      # array's values, not a command, so the name scan does not read them
      # as names (`x=("$(git log -1)")`).
      array_open=0
      [[ "${raw_word}" =~ ^[A-Za-z_][A-Za-z0-9_]*(\[[^]]*\])?\+?=$ ]] && array_open=1
      push_sep '('
      ((array_open)) && array_opens[${#words[@]} - 1]=1
      # A pattern's optional `(` is closed by the `)` that ends the pattern.
      [[ "${paren_stack[-1]}" == pattern ]] && paren_stack[-1]=body
      open_paren # a subshell's, a function's or an array's
    fi
    ;;
  ')')
    # Each `)` is paired with what it closes, so that only the one that ends a
    # `$(` is named `$)`. In `$(NAME=value A=<(x) bash -c '...')` the first `)`
    # ends the `<(`, and the command inside the `$(` goes on after it (#634).
    end_word
    while [[ "${paren_stack[-1]}" == @(case|body) ]]; do
      unset 'paren_stack[-1]' # a `case` with no `esac` before this `)`
    done
    paren_top="${paren_stack[-1]}"
    if ((first_paren)); then
      if ((subst_depth > 0)); then push_sep '$)'; else push_sep ')'; fi
      paren_opens[${#words[@]} - 1]=$((${#words[@]} - 1)) # ends whatever is open
    elif [[ -z "${paren_top}" ]]; then
      push_sep ')'
    elif [[ "${paren_top}" == pattern ]]; then
      paren_stack[-1]=body
      push_sep ')'
    else
      unset 'paren_stack[-1]'
      # shellcheck disable=SC2016 # the literal `$(` is the separator's name
      if [[ "${words[paren_top]}" == '$(' ]]; then push_sep '$)'; else push_sep ')'; fi
      paren_opens[${#words[@]} - 1]=${paren_top}
    fi
    # Only a `)` that ends no `$(` and stands inside something else, or that
    # closes nothing, is read differently when the first `)` ends a `$(`.
    if [[ "${words[-1]}" == ')' ]] &&
      { ((subst_depth > 0 || in_body || ${#paren_stack[@]} > 1)) || [[ -z "${paren_opens[${#words[@]} - 1]:-}" ]]; }; then
      mixed_parens=1
    fi
    ((subst_depth > 0)) && ((subst_depth--))
    ;;
  ';')
    push_sep ';'
    # `;;`, `;&` and `;;&` end a case clause; a pattern or `esac` follows.
    [[ "${paren_stack[-1]}" == body && "${next}" == [\;\&] ]] && paren_stack[-1]=pattern
    ;;
  '`') push_sep "${ch}" ;;
  *) raw_word+="${ch}" ;;
  esac
done
end_word

# Every scan below looks for a literal `git` word to open its scope, and the
# allow rules in .claude/settings.json match a literal `git diff`/`git log`
# prefix. Both are blind to a command whose *name* is not that word: in
# `git status; G=git; $G diff /dev/null ./cosign.key` the string is allowed
# on its `git status` prefix, `$G` is not the word `git`, so no scope opens
# and the hook exits 0 -- and bash runs the plain-file read (review on
# #205). `$(printf git) diff ...` and a backtick in command position
# are the same thing spelled differently; so are `{,git} diff ...`, which
# bash brace-expands to `git`, and `g?t` or `/usr/bin/g[i]t`, which pathname
# expansion resolves to it; and so is the plain `/usr/bin/git diff ...`,
# which needs no expansion at all. Whether the permission layer would prompt
# for the second command on its own is not this gate's to assume.
#
# So the word that names each command has to be literal, and a literal path
# to git has to count as git. The name is the first word after a separator
# (or of the string) that is not a variable assignment (`FOO=bar git diff
# HEAD` names git) and not a shell keyword that takes a command (`{`, `!`,
# `if`, `then`, `time`, ...). After a wrapper that runs its arguments
# (`command`, `exec`, `env`, `nohup`, `noglob`, `xargs`, `timeout`, ...) the
# name is somewhere among the words that follow, behind options this gate
# does not model -- `command -- $G` -- so every remaining word of that
# command is held to the test. A word in that position carrying a `$`, a
# backtick, a `*` or `?`, a `[` (other than the `[` and `[[` commands
# themselves), or a brace bash would expand is refused, and so is an
# unquoted backtick opening there, whose output would be the name. A literal
# name whose last path component is `git` is rewritten to `git`, so
# `/usr/bin/git diff` opens every scope that `git diff` does. A
# redirection's target is never the name. One wrapper option is modelled,
# because it is not an option but an
# interpreter: `env -S 'git diff /dev/null ./cosign.key'` (GNU and uutils
# `--split-string`) splits its quoted string into a command this scan never
# sees as words, so any `-S`, clustered (`-iS`) or long, after `env` is
# refused outright. `sh -c '...'`, `script -qc '...'` and the like are read
# at the end of this file, where a string a program hands to a shell is read
# as a command line of its own (see `unlisted_program_refusal`), and so is
# the string `eval` is given, read with the commands after it.
#
# The cost is a backtick assignment (`X=\`date\``): the split ends the word
# `X=` at the backtick, and the backtick then opens in command position. The
# `$(...)` spelling of the same assignment is not affected. A glob or a `$`
# in an argument after a wrapper (`timeout 60 find . -name '*.sh'`) is
# refused too; without the wrapper it is not.
#
# `noglob` is one of those wrappers because Claude Code's permission matcher
# steps over it before matching an allow row, as it steps over `nohup` and
# `timeout`: read as the name, it hid `podman ps` in `noglob podman ps >out`
# from the gated-prefix scan below, which decides the write from the name.
# `xargs` is recorded as well as stepped over, in `xargs_names`: it is the
# one wrapper that adds words to the command it runs, so that scan refuses
# it in front of git or an allow-listed command (see `XARGS_MSG`). Its own
# options are read, too, so that the command it runs is known and the words
# after that command are its arguments rather than names (see below).
#
# Whether a word in a name position is spelled literally: no `$`, backtick,
# `*` or `?`, no extglob pattern (`/usr/bin/g@(i)t` is git once `shopt -s
# extglob` is on), no `[` other than the `[` and `[[` commands themselves,
# and no brace bash would expand.
name_is_literal() {
  local raw="$1" word="$2"
  [[ "${raw}" == *'$'* || "${raw}" == *'`'* || "${raw}" == *'*'* || "${raw}" == *'?'* ]] && return 1
  word_has_extglob "${raw}" && return 1
  brace_would_expand "${raw}" && return 1
  [[ "${raw}" == *'['* && "${word}" != '[' && "${word}" != '[[' ]] && return 1
  return 0
}

# Whether the `cd` at word `$1` provably lands in a plain subfolder of this
# checkout, so that git run after it still loads this checkout's configuration.
# Only the plainest spelling qualifies, and anything else is left to latch as a
# move: one operand, written bare from a short set of path characters (no
# quote, `$`, glob, `~`, brace, option or `-`), then a separator or the end of
# the string; the session standing in the checkout's top directory, which is
# where the operand is resolved from; no `CDPATH` in the environment or the
# string, since that makes bash search other directories for a relative
# operand; this the first command the string runs, so nothing before it can
# have created a nested repository there; and the directory passing
# `session_dir_in_checkout` now. A second `cd` is never read this way, as it
# would resolve from the first one's directory.
cd_operand_stays_inside() {
  local at="$1" operand="${raw_words[$1 + 1]:-}"
  ((session_at_root)) || return 1 # the test below resolves the operand from the top
  [[ -z "${CDPATH:-}" && "${command_string}" != *CDPATH* ]] || return 1
  [[ "${kinds[at + 1]:-}" == word && "${words[at + 1]:-}" == "${operand}" ]] || return 1 # not a redirection target, no quote or backslash
  if ((at + 2 < ${#words[@]})); then
    [[ "${kinds[at + 2]}" == sep ]] || return 1
  fi
  [[ "${operand}" =~ ^[A-Za-z0-9_.][A-Za-z0-9_./+-]*$ ]] || return 1
  [[ "${operand}" != . && "${operand}" != .. ]] || return 1 # the top folder or its parent is no subfolder
  session_dir_in_checkout "${operand}"
}

# The word as bash hands it to the command, into `unquoted`: quotes removed,
# and a backslash dropped where it escapes the next character -- anywhere
# outside quotes, and inside double quotes only before $, a backtick, " or \
# -- but kept where it is literal, as it is inside single quotes. `words`
# drops every backslash, which is not the word a path is cut at:
# `'./shim\nohup'` is `./shim\nohup` to the command and `./shimnohup` in
# `words`. A `$` never reaches this, since the literal test refuses it first.
unquote_word() {
  local raw="$1" quote='' escaped=0 i ch
  unquoted=''
  for ((i = 0; i < ${#raw}; i++)); do
    ch="${raw:i:1}"
    if ((escaped)); then
      escaped=0
      if [[ "${quote}" == '"' ]]; then
        case "${ch}" in
        '$' | '`' | '"' | $'\\') ;;
        *) unquoted+=$'\\' ;;
        esac
      fi
      unquoted+="${ch}"
    elif [[ "${quote}" == "'" ]]; then
      if [[ "${ch}" == "'" ]]; then quote=''; else unquoted+="${ch}"; fi
    elif [[ "${ch}" == $'\\' ]]; then
      escaped=1
    elif [[ "${ch}" == '"' ]]; then
      if [[ "${quote}" == '"' ]]; then quote=''; else quote='"'; fi
    elif [[ "${ch}" == "'" && -z "${quote}" ]]; then
      quote="'"
    else
      unquoted+="${ch}"
    fi
  done
}

# GNU findutils' and uutils' xargs short options, clustered the way getopt
# allows (`-0rn1`). Returns non-zero at a letter it does not know, and at an
# optional-value letter (`-e`, `-i`, `-l`) with no value attached, which the
# two implementations read differently. Sets `xargs_optarg` when a letter
# that takes a value ends the word, so the value is the next word.
xargs_short_options() {
  local cluster="${1#-}" i
  for ((i = 0; i < ${#cluster}; i++)); do
    case "${cluster:i:1}" in
    0 | o | p | r | t | x) ;;
    a | d | E | I | L | n | P | s)
      ((i + 1 < ${#cluster})) || xargs_optarg=1
      return 0
      ;;
    e | i | l)
      ((i + 1 < ${#cluster}))
      return
      ;;
    *) return 1 ;;
    esac
  done
  return 0
}
# Whether the entry after the `coproc` at $1 is the NAME bash gives the
# coprocess rather than its command: an identifier typed without quotes that
# is not a reserved word, followed by what opens a compound command (`{`, a
# subshell's `(`, `[[`, or `if`, `for`, `while`, `until`, `select`, `case`).
# The same reading as atomic-image-builder's coproc_name() (#1023 there).
coproc_name_is_next() {
  local at=$(($1 + 1))
  ((at + 1 < ${#words[@]})) || return 1
  [[ "${kinds[at]}" == word && "${raw_words[at]}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 1
  case "${raw_words[at]}" in
  if | then | else | elif | fi | do | done | while | until | for | select | case | 'esac' | in | function | time | coproc) return 1 ;;
  *) ;;
  esac
  if [[ "${kinds[at + 1]}" == sep ]]; then
    [[ "${words[at + 1]}" == '(' ]]
    return
  fi
  case "${raw_words[at + 1]}" in
  '{' | '[[' | if | for | while | until | select | case) return 0 ;;
  *) return 1 ;;
  esac
}

command_word_pending=1 # the next word of this command may be its name
after_time=0           # the last name-position word was `time`, whose -p may follow
after_wrapper=0        # a wrapper ran: every remaining word may be the name
command_names=()       # 1 at each index that names, or may name, a command
name_assignments=()    # 1 at each assignment this scan skipped before a name
moves_dir=()           # 1 at each name that moves the shell's working directory
cd_stays_inside=()     # 1 at each such `cd` that provably lands in a plain checkout subfolder; set here, never from the environment
cd_names_seen=0        # command names read so far, for the first-command test below
xargs_names=()         # 1 at each `xargs` in a position a command's name may take
argv0_words=()         # 1 at each exec/env option that sets the zeroth argument
xargs_state=0          # 1: xargs's own options are being read; 2: after its `--`
xargs_optarg=0         # the next word is the value of an xargs option
xargs_command_idx=-1   # the word xargs runs, once its options are read
worktree_moved=0       # a name above has moved it, for the scans that follow
wrapper_name=''
in_backtick=0
name_stack=() # the outer command's state, while a `$(...)` is being read
function_name_next=0 # `function` was just read: the next word is the definition's name
coproc_name_at=-1    # the entry coproc_name_is_next found to be a coprocess's NAME
for ((idx = 0; idx < ${#words[@]}; idx++)); do
  case "${kinds[idx]}" in
  sep)
    # A `$(...)` substitution is a nested command: its own words are held
    # to the rule, and the command around it resumes where it left off, so
    # `>$(printf x) git diff HEAD` still finds its name at `git` and
    # `echo $(date) *.sh` does not read `*.sh` as a name.
    # shellcheck disable=SC2016 # the literal `$(` is the separator's name
    if [[ "${words[idx]}" == '$(' ]]; then
      name_stack+=("${command_word_pending} ${after_wrapper} ${xargs_state} ${xargs_optarg} ${wrapper_name}")
      command_word_pending=1
      after_wrapper=0
      wrapper_name=''
      xargs_state=0
      xargs_optarg=0
      continue
    fi
    if [[ "${words[idx]}" == '$)' ]] && ((${#name_stack[@]})); then
      read -r command_word_pending after_wrapper xargs_state xargs_optarg wrapper_name <<<"${name_stack[-1]}"
      unset 'name_stack[-1]'
      continue
    fi
    if [[ "${words[idx]}" == '`' ]]; then
      if ((in_backtick)); then
        # Closing: the command that contained the substitution has its name.
        in_backtick=0
        command_word_pending=0
        after_wrapper=0
        wrapper_name=''
        xargs_state=0
        xargs_optarg=0
        continue
      fi
      ((command_word_pending)) && refuse "${CMD_MSG}"
      in_backtick=1
    fi
    function_name_next=0
    if ((${array_opens[idx]:-0})); then
      command_word_pending=0
      continue
    fi
    command_word_pending=1
    after_wrapper=0
    after_time=0
    wrapper_name=''
    xargs_state=0
    xargs_optarg=0
    continue
    ;;
  target) continue ;;
  *) ;;
  esac
  # `if [[ a ]] then git diff HEAD; fi`: bash reads a reserved word straight
  # after the `]]`, so a command name follows it, or follows the next one
  # (`if { [[ a ]] } then git ...`). Any `]]` before one of these is read this
  # way, which only holds more words to the name rules.
  if [[ "${raw_words[idx]}" == ']]' && "${raw_words[idx + 1]-}" == @(then|do|else|elif|'}'|fi|done|esac) ]]; then
    command_word_pending=1
    continue
  fi
  ((command_word_pending)) || continue
  raw_word="${raw_words[idx]}"
  word="${words[idx]}"
  # `function NAME { body; }`: the keyword and the name are the definition's,
  # and the body's first word is a command position, as after `f() {`. Read
  # as a command called `function`, the header hid every name in the body,
  # so `function f { cd /tmp; }; f; git diff -- x .env` moved the directory
  # unseen while the `f() { cd /tmp; }` spelling was refused (#603).
  if ((function_name_next)); then
    function_name_next=0
    continue
  fi
  if [[ "${raw_word}" == function ]] && ((after_wrapper == 0)); then
    function_name_next=1
    continue
  fi
  # `coproc NAME { git diff HEAD; }`: bash reads a NAME after coproc only in
  # front of a compound command, and that NAME is the coprocess's, not a
  # command, so the group's first word is still where a name stands (#603).
  if ((idx == coproc_name_at)); then
    continue
  fi
  # xargs's own options and their values, read so that the command xargs
  # runs is known: it is the first word after them, and the words after it
  # are that command's arguments rather than names -- `git ls-files | xargs
  # rg shellcheck` runs rg with `shellcheck` as its pattern, and read as a
  # chain of name candidates it was refused as a shellcheck run (review on
  # #224). Read here, before the assignment and keyword tests below, which
  # would take the value in `-I if` or `-I A=1` for a word of their own and
  # hand the value's slot to the command after it. Held to the literal test
  # all the same: bash splits an unquoted `$X` in `-n$X` into more words. An
  # option GNU findutils and uutils do not both read the same way, or that
  # neither has (`-J`), or an abbreviated long option, leaves the older
  # reading in place: every later word may be the name.
  if ((xargs_optarg)); then
    name_is_literal "${raw_word}" "${word}" || refuse "${CMD_MSG}"
    xargs_optarg=0
    continue
  fi
  if ((xargs_state == 1)) && [[ "${word}" == -?* ]]; then
    name_is_literal "${raw_word}" "${word}" || refuse "${CMD_MSG}"
    case "${word}" in
    --)
      xargs_state=2
      continue
      ;;
    --arg-file | --delimiter | --max-args | --max-procs | --max-chars | --process-slot-var)
      xargs_optarg=1
      continue
      ;;
    --arg-file=* | --delimiter=* | --max-args=* | --max-procs=* | --max-chars=* | \
      --process-slot-var=* | --eof=* | --replace=* | --max-lines=* | --null | \
      --open-tty | --interactive | --no-run-if-empty | --verbose | --exit | --show-limits)
      continue
      ;;
    --*) ;;
    *) xargs_short_options "${word}" && continue ;;
    esac
    xargs_state=0 # not an option this reads: every later word may be the name
  fi
  if ((xargs_state)); then
    xargs_state=0
    xargs_command_idx=${idx}
  fi
  if ((after_time)) && [[ "${word}" == '-p' || "${word}" == '--' ]]; then
    continue # time's own option (review on arch-bootc#322); the name is still to come
  fi
  after_time=0
  if [[ "${raw_word}" =~ ^[A-Za-z_][A-Za-z0-9_]*(\[[^]]*\])?\+?= ||
    "${word}" =~ ^[A-Za-z_][A-Za-z0-9_]*(\[[^]]*\])?\+?= ]]; then
    # An assignment; the name is still to come. Recorded, because this scan
    # is the only one that knows the word stands before a name: a wrapper's
    # own option is a name candidate, so `env -u X GIT_EXTERNAL_DIFF=prog git
    # diff` left the word loop below believing the name had already been seen
    # (issue #218).
    #
    # Tested on the quote-stripped spelling as well as on the word as typed,
    # because `env` parses its own arguments and the quotes are gone by then:
    # `env 'GIT_EXTERNAL_DIFF'=prog git diff HEAD~1` runs prog once per
    # changed path, and the as-typed word begins with a quote mark rather than
    # a name, so the pattern above found no assignment. Bash itself does not
    # read a quoted name as an assignment -- `'FOO'=1 cmd` looks for a command
    # called `FOO=1` -- so the bare form is over-refused here, which costs a
    # command nothing runs.
    name_assignments[idx]=1
    continue
  fi
  case "${word}" in
  time)
    after_time=1 # `time -p CMD`: the option is time's, not the name
    continue
    ;;
  '{' | '}' | '!' | if | then | else | elif | fi | do | done | 'esac' | while | until)
    continue # a keyword; the name is still to come
    ;;
  coproc)
    coproc_name_at=-1
    coproc_name_is_next "${idx}" && coproc_name_at=$((idx + 1))
    continue
    ;;
  *) ;;
  esac
  if [[ "${wrapper_name}" == env ]] &&
    [[ "${raw_word}" =~ ^-[^-]*S || "${raw_word}" == --split-string* ]]; then
    refuse "${CMD_MSG}"
  fi
  # env's other option that is not an option: -C DIR (--chdir) runs the
  # command from another directory, so the paths in it resolve somewhere this
  # gate never looked -- `env -C /home/dev git diff -- .bashrc .profile`
  # printed two home-directory files as a plain-file diff with both operands
  # looking local. The git and shellcheck operand scans below refuse a moved
  # directory rather than guess at it; this spelling is refused here, where
  # the wrapper is already known.
  # env takes any unambiguous abbreviation of a long option, and --c is
  # already one of --chdir: `env --ch /etc git diff -- passwd shadow` moves
  # the directory as -C does.
  env_long="${raw_word//[\'\"]/}"
  env_long="${env_long%%=*}"
  if [[ "${wrapper_name}" == env ]] &&
    [[ "${raw_word}" =~ ^-[^-]*C || (${#env_long} -ge 3 && --chdir == "${env_long}"*) ]]; then
    refuse "${MOVED_MSG}"
  fi
  # unshare's -w DIR (--wd) and -R DIR (--root) start the command in another
  # directory, as env -C does, so `unshare -w /tmp git diff -- x .env` runs
  # git outside any repository, where two operands are a plain-file diff.
  # Any short cluster with a w or R, and any long option that could be --wd
  # or --root (unshare takes any unique prefix, and --root is its only long
  # option starting with r, so even `--r=/tmp` is --root), is refused, which
  # only over-refuses.
  if [[ "${wrapper_name}" == unshare ]] &&
    [[ "${raw_word}" =~ ^-[^-]*[wR] || "${raw_word}" == --w* || "${raw_word}" == --r* ]]; then
    refuse "${MOVED_MSG}"
  fi
  # flock's -c/--command hands its argument to a shell rather than passing
  # it as a word of the command flock runs, so the operand and gated-prefix
  # scans below -- which read words, not a nested shell program hiding
  # inside one -- never see a gated name written there: `flock /tmp/l -c
  # 'cat ./cosign.key'` reads the key past the deny rule with `flock`'s own
  # words looking like an ordinary, harmless invocation. Refused outright,
  # the way env -S is.
  if [[ "${wrapper_name}" == flock ]] &&
    [[ "${raw_word}" =~ ^-[^-]*c || "${raw_word}" == --command* ]]; then
    refuse "${WRAPPER_SHELL_MSG}"
  fi
  # bash starts as a login shell when its zeroth argument begins with `-`,
  # which is what exec's -l puts there, and what exec -a and env -a
  # (--argv0) can set: `exec -l bash -n tests/run-tests.sh` and `exec -a
  # -bash bash -n ...` read ~/.bash_profile and print the line a syntax
  # error in it stands on, the read `bash -n -l` is refused for, with no
  # `-l` among bash's own words (review on #237). Marked here, where the
  # wrapper is known, and refused in front of a gated bash below. Any exec
  # option carrying an `l` or an `a` counts, whatever the value: `exec -a
  # bash` sets no dash, and refusing it costs a spelling nobody needs.
  # Claude Code does not step over exec or env before it matches an allow
  # row, so these spellings prompt today; they are refused so that this
  # gate does not rest on that.
  if [[ "${wrapper_name}" == exec && "${raw_word}" =~ ^-[^-]*[al] ]] ||
    [[ "${wrapper_name}" == env && ("${raw_word}" =~ ^-[^-]*a || "${raw_word}" == --argv0*) ]]; then
    argv0_words[idx]=1
  fi
  name_is_literal "${raw_word}" "${word}" || refuse "${CMD_MSG}"
  # A wrapper, matched on its last path component once the word is known to
  # be literal. Claude Code's permission matcher cuts a word at its last `/`
  # or `\` (`replace(/^.*[\\/]/, "")`) and steps over what is left when it
  # names a wrapper it strips (`nohup`, `timeout`, `nice`, ...), so any path
  # to one -- including one to a file an agent wrote, `./shim/nohup git diff
  # HEAD` or `'./shim\nohup' git diff HEAD` -- has the allow rule matched
  # against the words after it, while bash runs the file at that path
  # (review on atomic-image-builder#438).
  # Read as the name here instead, `git status; /usr/bin/xargs git diff` hid
  # the git behind it from every scan (review on zfs-kinoite-complex#235). So
  # the component is cut on both separators, and it is tried on two
  # spellings: the word as typed, quote marks dropped but every backslash
  # kept, which is the text the matcher cuts (`/usr/bin\timeout` is
  # `/usr/bintimeout` to bash, command-not-found, and still `timeout` to the
  # matcher, which auto-allows `/usr/bin\timeout 5 podman ps >out` while bash
  # truncates `out`; review on sensi#259), and the word as bash hands it on.
  # Only the typed spellings `NAME`, `/usr/bin/NAME` and `/bin/NAME` are
  # stepped over as the wrapper they name; any other spelling of a wrapper is
  # refused outright (see `WRAPPER_PATH_MSG`). Checked after the literal test
  # so that `$D/env git diff HEAD` is still refused as a name built at
  # runtime.
  unquote_word "${raw_word}"
  typed_base="${raw_word//[\'\"]/}"
  typed_base="${typed_base##*[/\\]}"
  for wrapper_base in "${typed_base}" "${unquoted##*[/\\]}"; do
    case "${wrapper_base}" in
    command | builtin | exec | env | nohup | noglob | nice | xargs | timeout | stdbuf | sudo | doas | \
      setsid | ionice | chrt | taskset | unshare | flock)
      case "${raw_word}" in
      "${wrapper_base}" | /usr/bin/"${wrapper_base}" | /bin/"${wrapper_base}") ;;
      *) refuse "${WRAPPER_PATH_MSG}" ;;
      esac
      after_wrapper=1
      wrapper_name="${wrapper_base}"
      if [[ "${wrapper_name}" == xargs ]]; then
        xargs_names[idx]=1
        xargs_state=1
      fi
      continue 2
      ;;
    *) ;;
    esac
  done
  # A literal path to a gated tool reaches the same tool. `/usr/bin/git diff`
  # is rewritten so every scope `git diff` opens is opened for it too, and
  # `/usr/bin/shellcheck ./.env` is rewritten for the same reason: it prints
  # the source line back exactly as the bare spelling does, and reading the
  # gate's coverage off whether an allow rule would have matched the prefix is
  # what CMD_MSG says this gate does not assume. The same holds for the first
  # word of every other gated prefix: `/usr/bin/gh pr view 1 --json number
  # --jq env` printed GH_TOKEN, `/usr/bin/bash -n -v .env` printed the file
  # and `/usr/bin/podman images >cosign.pub` truncated the trust anchor,
  # while each bare spelling was refused (#426).
  if [[ "${word}" == */git ]]; then
    words[idx]=git
    raw_words[idx]=git
  elif [[ "${word}" == */shellcheck ]]; then
    words[idx]=shellcheck
    raw_words[idx]=shellcheck
  elif [[ "${word}" == */* ]]; then
    case "${word##*/}" in
    gh | bash | skopeo | podman)
      raw_words[idx]="${word##*/}"
      words[idx]="${word##*/}"
      ;;
    *) ;;
    esac
  fi
  # A builtin that moves the directory every relative path in the rest of the
  # string is resolved against. `path_inside_worktree` resolves one against
  # this checkout, so `cd /home/dev && git diff -- .bashrc .profile` counted
  # two inside operands and git printed two home-directory files, and
  # `cd /home/dev && shellcheck .bashrc` printed one back through the source
  # line it echoes. Marked here, where a name position is known -- `echo cd`
  # moves nothing -- and read by the two scans below.
  case "${word}" in
  cd | pushd | popd) moves_dir[idx]=1 ;;
  *) ;;
  esac
  # A `cd` that provably stays in a plain subfolder of the checkout still
  # latches `worktree_moved`, because the operands the scans resolve are then
  # read from the wrong directory; but it does not latch the value that
  # refuses git's history commands, which only care that the repository git
  # finds is this one (#565).
  if [[ "${word}" == cd ]] && ((cd_names_seen == 0)) && cd_operand_stays_inside "${idx}"; then
    cd_stays_inside[idx]=1
  fi
  cd_names_seen=$((cd_names_seen + 1))
  command_names[idx]=1
  # The command xargs runs, when it is not a wrapper, keyword or assignment
  # (each of which went on above): the words after it are its arguments.
  ((idx == xargs_command_idx)) && after_wrapper=0
  ((after_wrapper)) || command_word_pending=0
done

# Whether the shell opens a redirection's target for writing. Every operator
# with a `>` in it does -- `>`, `>>`, `>|`, `&>`, `&>>`, and `<>`, which
# opens read-write and creates the file -- and so does `>&` when its target
# is a path: `>&file` is bash's older spelling of `&>file`. The exception is
# a target that names a descriptor: `>&1`, `2>&1` and `>&-` duplicate or
# close a descriptor and touch no path. `2>&file` is an "ambiguous redirect"
# error in bash and writes nothing, and is refused anyway -- the rule is the
# operator and the target's shape, not a model of bash's error paths. `<`,
# `<<`, `<<<` and `<&` open nothing for writing.
redirection_writes_a_path() {
  local op="$1" target="$2"
  [[ "${op}" == *'>'* ]] || return 1
  if [[ "${op}" == *'&' ]]; then
    [[ "${target}" =~ ^[0-9]+$ || "${target}" == '-' ]] && return 1
  fi
  return 0
}

# From a `git` word to the end of *that command*: the scope opens at `git`
# and closes at the next separator, so `git diff HEAD | jq '{a,b}'` leaves
# the jq program alone while `git log -1; git diff {a,b}` and `echo x | git
# diff {a,b}` are each refused at their own `git`. A redirection does not
# close it: `git log 2>&1 --outpu{t,t}=FILE` is one command, and the brace
# in it is git's. This is narrower than the `in_git` latch below, which holds
# to the end of the string, and can be: that latch guards the `$` and
# `--output` tests, which are kept wide on purpose. The word is compared with
# its quotes removed so `'git'` opens the scope as `git` does; a `git`
# assembled from an expansion (`g{i,i}t`) matches no allow rule and prompts on
# its own.
#
# The same scope decides the output redirections: bash attaches a redirection
# to the simple command it is written in, so `git diff HEAD >cosign.pub` is
# git's and `echo x >out; git diff HEAD` and `git diff HEAD | jq . >out` are
# not -- those are decided by whatever rule covers `echo` and `jq`, the way
# `git diff HEAD | tee cosign.pub` already is. Bash also lets a redirection
# *precede* the command name -- `>cosign.pub git diff HEAD` is the same
# command as `git diff HEAD >cosign.pub`, and `git status; >cosign.pub git
# diff HEAD` truncated the trust anchor while a scope that opened at the
# `git` word had not yet seen the target (review on arch-bootc#317). So a
# writing target seen before any `git` word of its command is carried until
# the command's name is known, and refused if that name turns out to be git;
# it is dropped at the next separator, so `>out echo x; git diff HEAD` is
# still echo's own, and it is taken only by a `git` the command-name scan
# above marked as naming its command, so `>out printf %s git` is printf's. A brace or expansion found anywhere in the string wins
# the refusal: it means the words here are not the words git would receive,
# and that message is the one to act on first.
#
# The git scope also refuses a word that begins with an unquoted `~`: bash
# expands it to `$HOME` before git runs, and the operand scan below, which
# reads the quote-stripped spelling, resolved the literal `~` inside the
# checkout and let `git diff -- ~/.aws/credentials ~/.bashrc` through. The
# test is on the word as typed, so `'~/x'` and `\~/x`, which bash leaves
# alone, are not refused. A redirection's target is not a word of git's and
# is decided above.
#
# A `shellcheck` invocation is scoped the same way and for the same reason:
# its operands are checked below as the words they are typed as, and
# `shellcheck {tests/run-tests.sh,/etc/shadow}` is one word here and two files
# at shellcheck -- the second one printed back. The `$`, backtick and process
# substitution cases build an operand this scan never saw, so they are refused
# here too rather than in a latch that holds to the end of the string: unlike
# `--output`, there is no wide test to guard, and a `$` in some later command
# of the string is that command's own. Two more rewrites turned a checked
# operand into a different file (review on #207): an unquoted leading `~` is
# $HOME to bash and a literal `~` to the gate, which `realpath -m -s` resolved
# to `<checkout>/~/...` -- an inside path -- so `shellcheck ~/.aws/credentials`
# passed; and an unquoted `*`, `?` or `[` is a glob bash expands into files
# the gate never saw, so `shellcheck .env*` was one word here and the .env to
# bash. See `word_bash_would_rewrite`.

# Whether bash would rewrite this word, as typed, into something other than
# the quote-stripped spelling the operand scan checks: an unquoted `~` at the
# start (tilde expansion) or an unquoted `*`, `?` or `[` anywhere (pathname
# expansion). Quote state is tracked so that `'tests/*.sh'` and `tests/\*.sh`
# are the literal words bash would pass; a `~` that does not lead the word is
# a character in a filename.
word_bash_would_rewrite() {
  local raw="$1" quote='' escaped=0 i ch
  for ((i = 0; i < ${#raw}; i++)); do
    ch="${raw:i:1}"
    if ((escaped)); then
      escaped=0
      continue
    fi
    if [[ -n "${quote}" ]]; then
      if [[ "${ch}" == "${quote}" ]]; then
        quote=''
      elif [[ "${quote}" == '"' && "${ch}" == $'\\' ]]; then
        escaped=1
      fi
      continue
    fi
    case "${ch}" in
    $'\\') escaped=1 ;;
    "'" | '"') quote="${ch}" ;;
    '~') ((i == 0)) && return 0 ;;
    '*' | '?' | '[') return 0 ;;
    *) ;;
    esac
  done
  return 1
}

# Whether the word at index $1 carries an extglob pattern: `@(...)`,
# `+(...)`, `!(...)`, `?(...)` or `*(...)` is one word to a bash with `shopt
# -s extglob` on (Fedora's bash-completion turns it on, and one line of a
# command can turn it on for the next), and it matches files the way `*`
# does. The reader above keeps the pattern inside its word, so the path inside
# it reaches the operand checks as part of a word bash rewrites rather than
# as a command of its own (quality review on #262; the same rewrite reached
# `bash -n` and shellcheck, issue #281). The test is whether the word, as
# typed, holds a `(` that an unquoted operator opens.
word_opens_extglob() {
  word_has_extglob "${raw_words[$1]}"
}

# Whether bash would brace-expand this word as typed. `brace_would_expand`
# reads the word with its quotes and refuses a fully quoted brace as its
# price; podman cannot pay that price, because `--format` takes a Go template
# that is nothing but braces and a comma-separated one (`'{{.Id}},{{.Name}}'`)
# is an ordinary listing (review on #262). Bash expands a brace only when the
# `{`, the `}` and a `,` or `..` between them are all unquoted, so this walks
# the word with the quote state `word_bash_would_rewrite` tracks and looks
# only at the unquoted characters. `${` is refused elsewhere as a `$`.
word_brace_would_expand() {
  local raw="$1" quote='' escaped=0 i ch unquoted_run=''
  for ((i = 0; i < ${#raw}; i++)); do
    ch="${raw:i:1}"
    if ((escaped)); then
      escaped=0
      continue
    fi
    if [[ -n "${quote}" ]]; then
      if [[ "${ch}" == "${quote}" ]]; then
        quote=''
      elif [[ "${quote}" == '"' && "${ch}" == $'\\' ]]; then
        escaped=1
      fi
      continue
    fi
    case "${ch}" in
    $'\\') escaped=1 ;;
    "'" | '"') quote="${ch}" ;;
    *) unquoted_run+="${ch}" ;;
    esac
  done
  [[ "${unquoted_run}" == *'{'*','*'}'* || "${unquoted_run}" == *'{'*..*'}'* ]]
}

# Git's path_inside_repo, which decides on the *spelling* rather than on where
# the path ends up. That distinction is the whole of this function, and folding
# `..` before the comparison gets it backwards: `git diff --
# ../<checkout>/cosign.key -` names a file inside this repository by a route
# that leaves it and comes back, git's test calls that outside and enters the
# plain-file mode, and a gate that resolved the path first saw a tidy in-tree
# path and allowed it -- reading a denied path with two operands that both look
# local. So an absolute path, any `..` component, and the stdin operand `-` each
# count as outside here, and only a plain relative path is resolved at all. So
# does a leading `~`: to bash that is a home directory, never a path under
# this checkout, and resolving the literal put `~/.aws/credentials` inside
# the tree. Anything this cannot decide -- no working tree, no realpath on
# the host -- counts as outside too, so the gate refuses rather than guesses.
#
# Defined here rather than beside the operand scan that was its first caller:
# the redirection scan below reaches it too, and a bash function has to exist
# before the line that calls it runs.
# Also outside, and for the same reason: a string that has moved the working
# directory before the command runs. This resolves a relative path against the
# directory the hook runs in, which is the checkout, so `cd /home/dev && git
# diff -- .bashrc .profile` and `cd /home/dev && shellcheck .bashrc` presented
# operands that looked local and were not, and git printed two home-directory
# files while shellcheck echoed one back. Where the path lands is undecidable
# once the directory moves, and this function's contract is that undecidable
# counts as outside. `worktree_moved` is the latch the scans below set when
# they reach the `cd`; `env -C` is refused outright above, since there the
# wrapper is already known.
path_inside_worktree() {
  local candidate toplevel
  ((worktree_moved)) && return 1
  case "$1" in
  - | /* | '~'*) return 1 ;;
  ../* | */../* | */..) return 1 ;;
  ..) return 1 ;;
  *) ;;
  esac
  toplevel="$(git rev-parse --show-toplevel 2>/dev/null)" || return 1
  candidate="$(realpath -m -s -- "$1" 2>/dev/null)" || return 1
  [[ "${candidate}" == "${toplevel}" || "${candidate}" == "${toplevel}"/* ]]
}

# The shapes `.claude/settings.json` denies the Read tool. Inside the working
# tree is not enough on its own: `cosign.key` and a `.env` live there, and they
# are the two files those rules exist for, and a renamed copy of the key
# (`cosign.key.old-backup`) is the same file under another name. The key and certificate suffixes are
# not in the deny list today; they are here because a rule that only listed
# what is checked in would go quiet the moment someone dropped a `.pem` beside
# it.
denied_read_shape() {
  case "${1##*/}" in
  cosign.key | cosign.key.* | .env | .env.* | *.pem | *.p12 | id_rsa | id_ed25519) return 0 ;;
  *) return 1 ;;
  esac
}

# Whether this redirection hands shellcheck a file it would print back. Only a
# bare `<` opens a path for reading -- the descriptor in `0<f` is dropped by
# the split above, so the operator arrives as `<` either way. `<<` reads a
# here-document and `<<<` a here-string, whose word is content rather than a
# path and cannot name a file without a substitution, which is refused before
# this runs; `<&` duplicates a descriptor and `<>` is decided by
# `redirection_writes_a_path`. `/dev/null` is exempt: there is nothing to
# print back, and `</dev/null` is how a session says "no stdin".
#
# The target is judged on both spellings, as an operand is: the word as typed
# for the rewrites bash performs before shellcheck opens anything, and the
# quote-stripped word for where the path lands. An extglob pattern is one of
# those rewrites: `shellcheck - < @(.env)` feeds shellcheck the .env the
# pattern matches, and the split ends the command at the `(`, so the target is
# the `@` before it and `$4` is its index (Codex on #282).
redirection_reads_a_denied_path() {
  local op="$1" word="$2" raw="$3" i="$4"
  [[ "${op}" == '<' ]] || return 1
  [[ "${word}" == '/dev/null' ]] && return 1
  brace_would_expand "${raw}" && return 0
  word_bash_would_rewrite "${raw}" && return 0
  word_opens_extglob "${i}" && return 0
  path_inside_worktree "${word}" || return 0
  denied_read_shape "${word}"
}

raw_in_git=0
raw_in_shellcheck=0
writing_redirect=0
prefix_writing_redirect=0 # a writing target seen before this command's git word
scope_stack=()            # the outer command's state, while a `$(...)` is being read
for ((idx = 0; idx < ${#raw_words[@]}; idx++)); do
  if [[ "${kinds[idx]}" == sep ]]; then
    # A backtick is split as a separator rather than kept in its word, so the
    # word test below never sees it: `shellcheck \`ls\`` ends the scope here
    # and hands shellcheck an operand built from the substitution's output.
    # The git side is covered by the `in_git` latch, which reads the separator
    # words too; this scope closes at the separator, so it is checked here.
    if ((raw_in_shellcheck)) && [[ "${words[idx]}" == '`' ]]; then
      refuse "${SHELLCHECK_EXPAND_MSG}"
    fi
    # A `$(...)` substitution is a nested command; the scope of the command
    # around it, and a writing target waiting for that command's name, are
    # saved at the `$(` and restored at its `)` rather than reset.
    # shellcheck disable=SC2016 # the literal `$(` is the separator's name
    if [[ "${words[idx]}" == '$(' ]]; then
      scope_stack+=("${raw_in_git} ${raw_in_shellcheck} ${prefix_writing_redirect}")
    elif [[ "${words[idx]}" == '$)' ]] && ((${#scope_stack[@]})); then
      read -r raw_in_git raw_in_shellcheck prefix_writing_redirect <<<"${scope_stack[-1]}"
      unset 'scope_stack[-1]'
      continue
    fi
    raw_in_git=0
    raw_in_shellcheck=0
    prefix_writing_redirect=0
    continue
  fi
  # Refused wherever it stands, and not only inside a shellcheck scope: the
  # assignment is written *before* the command name, so no scope is open yet
  # when it is read, and shellcheck reads the variable however it was set.
  # Both spellings of the assignment. `+=` is not a narrower case of `=`:
  # appending to an unset variable creates it, so `SHELLCHECK_OPTS+=./.env`
  # sets it exactly as `SHELLCHECK_OPTS=./.env` does. It reached the linter
  # past both rules that look at it -- this one matched the `=` spelling only,
  # and the leading-assignment rule below stands aside for this variable so
  # that the refusal naming what shellcheck reads out of it is the one shown
  # (issue #222; the same spelling was atomic-image-builder#425).
  [[ "${words[idx]}" == SHELLCHECK_OPTS=* || "${words[idx]}" == SHELLCHECK_OPTS+=* ]] &&
    refuse "${SHELLCHECK_OPTS_MSG}"
  raw_word="${raw_words[idx]}"
  if ((raw_in_git)); then
    if brace_would_expand "${raw_word}" ||
      [[ "${raw_word}" == '<(' || "${raw_word}" == '>(' ]]; then
      refuse "${EXPAND_MSG}"
    fi
    if [[ "${kinds[idx]}" == word && "${raw_word}" == '~'* ]]; then
      refuse "${TILDE_MSG}"
    fi
    # The third rewrite, after the brace and the tilde: an unquoted glob is
    # expanded into however many files match, so one word here is any number
    # of operands at git. `git diff /etc/passwd*` matched two files and git
    # printed the diff between them, with a single operand written and no
    # flag anywhere -- the plain-file read this gate exists for, reached past
    # an operand count of one. `git diff .env*` is the same read of two
    # untracked files inside the checkout. The tilde is checked first because
    # `word_bash_would_rewrite` covers it too and TILDE_MSG names the home
    # directory; what is left here is the glob.
    if [[ "${kinds[idx]}" == word ]] && word_bash_would_rewrite "${raw_word}"; then
      refuse "${GIT_GLOB_MSG}"
    fi
    if [[ "${kinds[idx]}" == target ]] &&
      redirection_writes_a_path "${redirects[idx]}" "${words[idx]}"; then
      writing_redirect=1
    fi
  elif [[ "${kinds[idx]}" == target ]] &&
    redirection_writes_a_path "${redirects[idx]}" "${words[idx]}"; then
    prefix_writing_redirect=1
  fi
  if ((raw_in_shellcheck)) && [[ "${kinds[idx]}" == word ]]; then
    if brace_would_expand "${raw_word}" ||
      [[ "${raw_word}" == '<(' || "${raw_word}" == '>(' ||
      "${raw_word}" == *'$'* || "${raw_word}" == *'`'* ]] ||
      word_bash_would_rewrite "${raw_word}" || word_opens_extglob "${idx}"; then
      refuse "${SHELLCHECK_EXPAND_MSG}"
    fi
  fi
  if [[ "${kinds[idx]}" == word && "${words[idx]}" == "git" ]]; then
    raw_in_git=1
    ((prefix_writing_redirect)) && ((${command_names[idx]:-0})) && writing_redirect=1
  fi
  [[ "${kinds[idx]}" == word && "${words[idx]}" == "shellcheck" ]] && raw_in_shellcheck=1
done
((writing_redirect)) && refuse "${REDIRECT_MSG}"

# The same write, reached by the allow-listed commands that are not git.
#
# Everything above is scoped to a `git` word (and the operand tests to a
# `shellcheck` one), and the write primitive is not git's alone.
# `.claude/settings.json` allows eleven other command prefixes with a trailing
# `:*` -- "this command with any arguments" -- and an output redirection is
# part of the string that rule matches, so the shell opens the target before
# the command runs and nothing prompts: `shellcheck tests/run-tests.sh
# >cosign.pub` truncates the trust anchor before a line is linted, and the
# file stays empty when shellcheck then fails; `gh run view 1 --log
# >.claude/settings.json` overwrites the file that holds these rules. The
# `Read(...)` deny rows gate the Read tool and say nothing about it, exactly
# as they say nothing about `git diff HEAD >cosign.pub`.
#
# One of those commands also carries a flag that undoes its read-only mode.
# `bash -n` is allowed because `-n` reads a script without running it, and
# bash lets a later `+n` (or `+o noexec`) on the same command line turn the
# option back off, so `bash -n +n -c 'cat ./cosign.key'` ran the command --
# the allow rule matches the `bash -n` prefix and the `+n` is the rest of the
# string. A word beginning with `+` in a `bash -n` invocation is refused, and
# so is a brace, a glob, a `$` or a backtick in one of its words, because
# `{+,+}n` is the rebuild that reopened the git half of this gate twice and
# `?n` beside a file named `+n` is the same rebuild by pathname expansion.
#
# And `-n` stops bash running the script, not reading it out (issue #233).
# `bash -n -v ./cosign.key` printed the key: `-v` prints every line bash
# reads, and nothing about `-n` stops it. So the options that print or copy
# what bash reads are refused in a `bash -n` invocation, read the way bash
# reads its own, and the script it opens -- an operand, or its stdin when
# none is named -- is held to the shellcheck operand test. The option scan
# at the end of the loop below says which options and why.
#
# The prefixes below are the allow rows with a trailing `:*` other than git's,
# which the scan above already covers (an output redirection is refused in
# every git invocation, `git status` and `git ls-files` included). The exact
# `Bash(./tests/run-tests.sh)` row is absent on purpose: it carries no `:*`,
# so a redirection makes the string match only the `:*` row beside it, which
# is listed. tests/test-claude-settings.sh derives this list from the
# settings file rather than restating it, so a rule added there fails that
# test until it is listed here.
GATED_PREFIXES=(
  './tests/run-tests.sh'
  'shellcheck'
  'bash -n'
  'gh run list'
  'gh run view'
  'gh pr list'
  'gh pr view'
  'skopeo inspect'
  'podman ps'
  'podman images'
  'podman inspect'
)

command_is_gated() {
  local joined="$1" prefix
  for prefix in "${GATED_PREFIXES[@]}"; do
    [[ "${joined}" == "${prefix}" ]] && return 0
  done
  return 1
}

# Whether the words so far can still grow into one of the prefixes above:
# `bash` can (`bash -n`), `-p` cannot. After a wrapper such as `command`
# every following word may be the name, and the wrapper's own options come
# first (`command -p bash -n +n -c ...`, review on arch-bootc#322), so a
# prefix that can no longer match is dropped when the next candidate name
# arrives rather than kept as a name that was never one.
prefix_could_match() {
  local joined="$1" rule
  for rule in "${GATED_PREFIXES[@]}"; do
    [[ "${rule}" == "${joined} "* ]] && return 0
  done
  return 1
}

# The command that just ended. Only two facts about it are kept -- whether its
# leading words matched one of the prefixes above, and whether a redirection
# in it opens a path -- because a redirection can be written before the name
# (`>cosign.pub shellcheck tests/run-tests.sh` is the same command as
# `shellcheck tests/run-tests.sh >cosign.pub`), so neither fact is complete
# until the command ends.
check_gated_command() {
  # xargs in front of the command: the words it reads from stdin or from `-a
  # FILE` are operands no scan here reads, and the allow rule matches `xargs
  # git diff` as it matches `git diff`. Git counts, whichever subcommand.
  ((cmd_xargs && (cmd_gated || cmd_git))) && refuse "${XARGS_MSG}"
  ((cmd_gated && cmd_writes)) && refuse "${GATED_REDIRECT_MSG}"
  # podman's --cpu-profile/--memory-profile are the same write by an option
  # rather than a redirection: persistent globals podman takes after the
  # subcommand too, so `podman images --cpu-profile cosign.pub` matches the
  # `podman ps`/`images`/`inspect` allow row on its prefix and dumps a profile
  # over the path, truncating it even when the run then fails.
  ((cmd_gated && cmd_podman_profile == 1)) && refuse "${PODMAN_PROFILE_MSG}"
  # A word bash rewrites could become either option after this scan has read
  # it: a brace (`--cpu-pro{f..f}ile`) with no precondition, a glob
  # (`--cpu-profil*`) once a file of that name exists.
  ((cmd_gated && cmd_podman_profile == 2)) && refuse "${PODMAN_EXPAND_MSG}"
  # skopeo's --registries-conf is a read by an option: `skopeo inspect` takes
  # it after the subcommand the allow row matches, and skopeo quotes the file
  # back in its TOML parse error.
  ((cmd_gated && cmd_skopeo_conf)) && refuse "${SKOPEO_CONFIG_MSG}"
  # A shellcheck invocation has its own scan for this, with the message that
  # names the operand; that one is left to say it.
  ((cmd_gated && cmd_subst)) && { [[ "${cmd_prefix}" != shellcheck* ]] || ((cmd_subst == 2)); } && refuse "${GATED_SUBST_MSG}"
  ((cmd_gated && cmd_heredoc)) && refuse "${GATED_HEREDOC_MSG}"
  # A `SHELLCHECK_OPTS=` assignment has a refusal of its own, which names what
  # the linter reads out of it; that one is left to say it.
  ((cmd_gated && cmd_assign)) && [[ "${cmd_prefix}" != shellcheck* || "${cmd_assign_name}" != SHELLCHECK_OPTS ]] && refuse "${GATED_ENV_MSG}"
  # Git is held to the same rule. It was exempt until issue #218, on the
  # reading that a git invocation is decided by the operand scan above; that
  # scan reads words, and an assignment is not one. Git's environment carries
  # both primitives this gate refuses elsewhere: `GIT_EXTERNAL_DIFF=prog git
  # diff HEAD~1` runs `prog` once per changed path, `GIT_CONFIG_COUNT=1
  # GIT_CONFIG_KEY_0=diff.external GIT_CONFIG_VALUE_0=prog` reaches the same
  # driver under another name, and `PATH=dir git diff HEAD~1` picks a
  # different git altogether -- each of them an unprompted string the allow
  # rows match on their `git diff` prefix.
  ((cmd_git && cmd_assign)) && refuse "${GATED_ENV_MSG}"
  # Scoped to shellcheck and bash -n rather than to every gated prefix, and
  # decided here rather than at the redirection, because bash lets the
  # redirection precede the command name -- `< .env shellcheck -` is the same
  # command as `shellcheck - < .env`, and the name is not known until the
  # command ends. bash -n reads its script from stdin when no file is named
  # and prints the line a syntax error stands on, so `bash -n - < .env` is
  # `bash -n .env` by another route (issue #233). The other gated commands
  # print their own output rather than what they are fed, so a file on their
  # stdin is not read back out.
  ((cmd_gated && cmd_reads)) && [[ "${cmd_prefix}" == shellcheck* ]] && refuse "${SHELLCHECK_READ_MSG}"
  ((cmd_gated && cmd_reads && cmd_bash)) && refuse "${BASH_READ_MSG}"
  # Git's half of the same read: under --stdin, log, show and diff take
  # revisions from standard input and name the first line that is not one in
  # their error, so `git log --stdin <.env` prints that line back (issue #239).
  # Decided on `cmd_git`, which is set only where the name stands, so
  # `grep git <notes.txt` is not read as a git invocation.
  ((cmd_git && cmd_reads)) && refuse "${GIT_STDIN_MSG}"
  return 0
}

# Whether a jq filter names gojq's `env` builtin: the word `env` with no
# identifier character on either side and no `.` before it, since `.env` is a
# field of the JSON gh fetched rather than the environment. A string literal
# is not told apart from code (`select(.name == "env")` is refused too),
# because telling them apart means parsing jq here.
jq_filter_reads_env() {
  [[ "$1" =~ (^|[^A-Za-z0-9_.$])env([^A-Za-z0-9_]|$) ]]
}

reset_command() {
  cmd_prefix=''
  cmd_writes=0
  cmd_reads=0
  cmd_subst=0
  cmd_heredoc=0
  cmd_assign=0
  cmd_assign_name=''
  cmd_bash=0
  cmd_named=0
  cmd_gated=0
  cmd_git=0
  cmd_podman_profile=0
  cmd_skopeo_conf=0
  cmd_gh_jq=0
  cmd_export=0
  cmd_export_idx=-1
  cmd_xargs=0
  bash_options=0
  bash_optvals=''
  cmd_argv0=0
}

# The words of a command from its *name* onward: a leading assignment
# (`FOO=bar shellcheck ...`) is not part of the prefix an allow rule matches,
# and neither is a redirection's target, which is the shell's word rather
# than the command's. `command_names` above marks the name, and every word
# after it belongs to the same command until a separator.
cmd_prefix='' # the words so far, space-joined, while a prefix is still possible
cmd_writes=0  # a redirection in this command opens a path for writing
cmd_reads=0   # a bare `<` in it feeds shellcheck, bash -n or git a file it would print back
cmd_subst=0   # a substitution stands in this command, or in a target of it
cmd_heredoc=0 # this command reads a here-document bash expands
cmd_assign=0  # an assignment stands before this command's name
cmd_assign_name='' # the variable that assignment sets
cmd_bash=0    # its name is bash, so the +n and expansion rules apply once gated
cmd_named=0   # the name has been seen; every later word belongs to it
cmd_gated=0   # its leading words matched one of GATED_PREFIXES
cmd_git=0     # its name is git, which the allow rows cover with their own `*`
cmd_podman_profile=0 # a --cpu-profile/--memory-profile option stands in this podman command
cmd_skopeo_conf=0 # a --registries-conf option, or a word bash rewrites, stands in this skopeo command
cmd_gh_jq=0   # the next word of this gh command is its --jq/-q filter
cmd_export=0  # 1: its name is export/declare/typeset/readonly, whose own words
              # assign; 2: it is `set`, whose -a arms every later assignment
cmd_export_idx=-1 # the word that named it, so the name is not read as its own
cmd_xargs=0   # an `xargs` stood in a name position before the name was gated
bash_options=0 # a gated bash is still reading option words, as bash itself does
bash_optvals='' # one letter per -o/-O still waiting for its value, in order
cmd_argv0=0   # an exec/env option before the name set bash's zeroth argument
cmd_stack=()  # the outer command's state, while a `$(...)` is being read
cmd_saved=()  # 1 at each paren whose `)` resumes the command saved there
cmd_stack_subst=() # per cmd_stack entry: 1 opened by a substitution, 0 by an extglob pattern
export_idx=-1 # the first word at which an export-family command arms a variable
gate_idx=-1   # the last word at which a gated command or git is running
gated_words=() # 1 at each word of git or a gated prefix, from its name on
git_words=()   # 1 at each word of a git command, from its name on
reset_command
# Each scan sets this latch as it reaches the `cd` rather than reading a value
# left by the scan before it, so a `cd` written *after* the command it cannot
# reach is not held against it: `shellcheck f; cd /home/dev` is f's own lint.
# `cd`'s effect on this scan is scoped to the subshell or substitution it
# runs in, the way bash itself scopes it: `(cd /etc); shellcheck
# tests/run-tests.sh` moves nothing bash would call the working directory
# once the `)` closes, because a `(...)` subshell's cd cannot reach the
# shell around it, and a `$(...)` or backtick command substitution is the
# same kind of subshell. Read before this latch existed, `worktree_moved`
# had no notion of a boundary at all, so a `cd` inside either one stayed
# set for the rest of the string and refused an unrelated later command
# that runs from the checkout, exactly as it was typed. `worktree_stack`
# saves the value at each `(` and `$(` and restores it at the matching
# `)`/`$)`, alongside the command state `cmd_stack` already saves there.
worktree_moved="${session_moved}"
worktree_stack=()
# A backtick substitution is a subshell too, and its own `cd` cannot reach
# the shell around it either, but bash spells its open and close with the
# same character -- there is no `` `) `` token the way there is a `$)` --
# so the push/pop above cannot key on the word alone. This toggles: the
# first backtick of a pair pushes, the second pops, the way `in_backtick`
# already does for the name scan above.
worktree_in_backtick=0
for ((idx = 0; idx < ${#words[@]}; idx++)); do
  if ((${moves_dir[idx]:-0})); then
    if ((${cd_stays_inside[idx]:-0})); then
      ((worktree_moved)) || worktree_moved=1
    else
      worktree_moved=2
    fi
  fi
  case "${kinds[idx]}" in
  sep)
    # shellcheck disable=SC2016 # the literal `$(` is the separator's name
    if [[ "${words[idx]}" == '$(' || "${words[idx]}" == '(' ]]; then
      worktree_stack+=("${worktree_moved}")
    elif [[ -n "${paren_opens[idx]:-}" ]] && ((${#worktree_stack[@]})); then
      worktree_moved="${worktree_stack[-1]}"
      unset 'worktree_stack[-1]'
    elif [[ "${words[idx]}" == '`' ]]; then
      if ((worktree_in_backtick)); then
        worktree_in_backtick=0
        if ((${#worktree_stack[@]})); then
          worktree_moved="${worktree_stack[-1]}"
          unset 'worktree_stack[-1]'
        fi
      else
        worktree_in_backtick=1
        worktree_stack+=("${worktree_moved}")
      fi
    fi
    # A `$(...)` or a backtick inside a gated command runs the command
    # inside it as part of the approved string, with no rule on that inner
    # command (`df -T $(touch cosign.pub)`, review on arch-bootc#322), the
    # way a process substitution does; a gated bash invocation says so in
    # its own words, since there the substitution also rebuilds `+n`.
    # shellcheck disable=SC2016 # the literal `$(` is the separator's name
    if ((cmd_gated)) && [[ "${words[idx]}" == '$(' || "${words[idx]}" == *'`'* ]]; then
      ((cmd_bash)) && refuse "${BASH_EXPAND_MSG}"
      # A shellcheck invocation has its own scan for this, whose message
      # names the operand; that one is left to say it.
      [[ "${cmd_prefix}" == shellcheck* ]] || refuse "${GATED_SUBST_MSG}"
    fi
    # A `$(...)` substitution is a nested command: it is decided on its own,
    # and the command around it -- including a redirection of its own already
    # seen -- resumes at the `)` rather than starting over, so
    # `shellcheck $(git ls-files '*.sh') >cosign.pub` is still that command's
    # write.
    # A process substitution's body is split as a command of its own behind
    # a `(` separator; the command around it is saved there and restored at
    # the `)`, like a `$(...)`, so `>(cat >cosign.pub) df -T` still reaches
    # its name with the substitution remembered.
    # An extglob pattern's `(` is saved the same way, since the pattern is
    # one word of the command around it: `< @(.env) shellcheck -` is
    # `shellcheck - < .env`, and without the save its read target was dropped
    # at the `(` before the name was seen (Codex on #282). The command so far
    # is still decided at the `(`, as before, so what its words already set
    # outside the saved state (the podman profile) is not lost. The body runs
    # nothing, so the resumed command is not marked as holding a substitution.
    extglob_open=0
    [[ "${words[idx]}" == '(' ]] && ((idx > 0)) && [[ "${kinds[idx - 1]}" != sep ]] &&
      word_opens_extglob $((idx - 1)) && extglob_open=1
    ((extglob_open)) && check_gated_command
    # shellcheck disable=SC2016 # the literal `$(` is the separator's name
    if [[ "${words[idx]}" == '$(' ]] || ((extglob_open)) ||
      { [[ "${words[idx]}" == '(' ]] && ((idx > 0)) && [[ "${kinds[idx - 1]}" != sep ]] &&
        [[ "${words[idx - 1]}" == '<(' || "${words[idx - 1]}" == '>(' ]]; }; then
      cmd_stack+=("${cmd_writes} ${cmd_reads} ${cmd_subst} ${cmd_heredoc} ${cmd_assign} ${cmd_bash} ${cmd_named} ${cmd_gated} ${cmd_git} ${cmd_export} ${cmd_export_idx} ${cmd_xargs} ${cmd_prefix}")
      cmd_stack_subst+=($((1 - extglob_open)))
      cmd_saved[idx]=1
      reset_command
      continue
    fi
    if [[ -n "${paren_opens[idx]:-}" ]] &&
      { ((${cmd_saved[paren_opens[idx]]:-0})) || ((first_paren && ${#cmd_stack[@]})); }; then
      check_gated_command
      read -r cmd_writes cmd_reads cmd_subst cmd_heredoc cmd_assign cmd_bash cmd_named cmd_gated cmd_git cmd_export cmd_export_idx cmd_xargs cmd_prefix <<<"${cmd_stack[-1]}"
      unset 'cmd_stack[-1]'
      # The command that resumes here contains a substitution, whether or
      # not its name has been seen yet (`$(touch cosign.pub) df -T`).
      ((cmd_stack_subst[-1])) && ((cmd_subst == 0)) && cmd_subst=1
      unset 'cmd_stack_subst[-1]'
      continue
    fi
    check_gated_command
    reset_command
    continue
    ;;
  target)
    redirection_writes_a_path "${redirects[idx]}" "${words[idx]}" && cmd_writes=1
    # ShellCheck reads standard input when its operand is `-` and prints the
    # source line above every diagnostic, so `shellcheck - < .env` printed the
    # file back exactly as `shellcheck ./.env` did while the operand scan --
    # which skips a redirection's target -- saw nothing (#212). Recorded for
    # the command rather than refused here, because the redirection may be
    # written before the name.
    redirection_reads_a_denied_path "${redirects[idx]}" "${words[idx]}" "${raw_words[idx]}" "${idx}" && cmd_reads=1
    # `df -T < <(printf x >cosign.pub)`: the substitution is a target, and
    # its body still runs (review on arch-bootc#322). So does one quoted
    # into the target of an input redirection or a here-string
    # (`gh pr list <"$(printf x >cosign.pub)"`, review on
    # aurora-zfs-simple#211): bash expands the target before the command.
    # (Recorded as 2: a shellcheck invocation's own scan covers its operand
    # words, never its targets, so the exemption below does not apply.)
    [[ "${words[idx]}" == '<(' || "${words[idx]}" == '>(' ]] && cmd_subst=2
    [[ "${raw_words[idx]}" == *'$'* || "${raw_words[idx]}" == *'`'* ]] && cmd_subst=2
    # A here-document with an unquoted delimiter is expanded before the
    # command runs, and its body lies on the lines after this one, which
    # the scan reads as commands of their own: `df -T <<EOF` followed by a
    # `$(printf x >cosign.pub)` line writes the file (review on
    # arch-bootc#322). One with a quoted delimiter (`<<'EOF'`) is literal.
    if [[ "${redirects[idx]}" == '<<' && "${raw_words[idx]}" != *[\'\"\\]* ]]; then
      cmd_heredoc=1
    fi
    continue
    ;;
  *) ;;
  esac
  # A `<(` or `>(` is the substitution's opening, not a word of the prefix:
  # it is remembered for the command and its body follows behind a `(`.
  if [[ "${words[idx]}" == '<(' || "${words[idx]}" == '>(' ]]; then
    cmd_subst=1
    continue
  fi
  # An assignment before the name is an environment the command runs under,
  # and for these commands that is a way in: `PYTEST_ADDOPTS`, `PYTHONPATH`,
  # `GH_HOST`, `LD_PRELOAD` each change what the command does or where it
  # sends what it has (review on sensi#244). A git invocation is refused it
  # too (issue #218): `GIT_EXTERNAL_DIFF` names a program git runs per changed
  # path, and the operand scan above reads words, which an assignment is not.
  # The quote-stripped spelling as well as the word as typed, because `env`
  # parses its own arguments after bash has removed the quotes: `env
  # 'GIT_EXTERNAL_DIFF'=prog git diff HEAD~1` sets the variable and the
  # as-typed word begins with a quote mark rather than with a name. The name
  # captured for `cmd_assign_name` is the stripped one for the same reason --
  # `'SHELLCHECK_OPTS'=./.env` is that variable.
  if ((${name_assignments[idx]:-0})) &&
    { [[ "${words[idx]}" =~ ^([A-Za-z_][A-Za-z0-9_]*)(\[[^]]*\])?\+?= ]] ||
      [[ "${raw_words[idx]}" =~ ^([A-Za-z_][A-Za-z0-9_]*)(\[[^]]*\])?\+?= ]]; }; then
    cmd_assign=1
    cmd_assign_name="${BASH_REMATCH[1]}"
    # Behind a wrapper (`builtin export NAME=value`) every later word may still
    # be the command's name, so the export's own assignment is read here.
    ((cmd_export && export_idx < 0)) && export_idx=${idx}
    continue
  fi
  # An `xargs` the command-name scan found where a name may stand runs the
  # command after it with words this string does not contain, so it is kept
  # until the command's name is known and `check_gated_command` decides it.
  # One after a gated name is that command's argument (`timeout 5 podman ps
  # xargs`), and is not.
  ((${xargs_names[idx]:-0})) && ((cmd_gated == 0 && cmd_git == 0)) && cmd_xargs=1
  # An exec or env option that sets the zeroth argument, before the name: a
  # dash there makes bash a login shell (see `argv0_words` above).
  ((${argv0_words[idx]:-0})) && ((cmd_gated == 0)) && cmd_argv0=1
  ((cmd_named)) || ((${command_names[idx]:-0})) || continue
  cmd_named=1
  if ((cmd_gated == 0)); then
    # The words so far cannot grow into a gated prefix and this word may
    # still be the name (a wrapper's option came first): start over here.
    if [[ -n "${cmd_prefix}" ]] && ((cmd_git == 0)) && ((${command_names[idx]:-0})) && ! prefix_could_match "${cmd_prefix}"; then
      cmd_prefix=''
      cmd_bash=0
    fi
    # The name, decided here rather than at the first word of the command,
    # because a wrapper's own option comes first and is a name candidate of
    # its own (`env -u X git diff`). The command-name scan above rewrote a
    # path spelling (`/usr/bin/git`) to `git`, so this one test covers both.
    # Once it is git the restart above stops: after a wrapper every later
    # word is a name candidate too, and `git`, `diff` and `HEAD` each took
    # their turn as the name until the invocation no longer looked like git's
    # (issue #218). No gated prefix begins with git, so nothing is missed.
    [[ -z "${cmd_prefix}" && "${words[idx]}" == "git" ]] && cmd_git=1
    [[ -z "${cmd_prefix}" && "${words[idx]}" == "bash" ]] && cmd_bash=1
    # The export family. Its assignments stand *after* the name rather than
    # before it, so the scan that records a leading `NAME=value` never sees
    # them, and bash applies them to every later command of the string.
    # `set` is the same arming with no name in it: `set -a` (allexport) makes
    # bash export every assignment it performs from there on, so a plain
    # `GIT_EXTERNAL_DIFF=prog` -- a command of its own, which the
    # leading-assignment scan reads and lets through -- lands in the
    # environment of the git invocation after it.
    if [[ -z "${cmd_prefix}" ]]; then
      case "${words[idx]}" in
      export | declare | typeset | readonly)
        cmd_export=1
        cmd_export_idx=${idx}
        ;;
      set)
        cmd_export=2
        cmd_export_idx=${idx}
        ;;
      shopt)
        # `shopt -o` sets any `set -o` option, so `shopt -so allexport` is
        # `set -a` with no `set` in it. Only the word `allexport` arms it, so
        # the name needs no index to keep it from being read as its own word.
        cmd_export=3
        ;;
      *) ;;
      esac
    fi
    cmd_prefix="${cmd_prefix:+${cmd_prefix} }${words[idx]}"
    command_is_gated "${cmd_prefix}" && cmd_gated=1
    # `bash -nv ./cosign.key` is `bash -n -v` to bash. Claude Code's
    # documented matcher keeps the space after `-n` in the allow row, so that
    # spelling prompts today; it is gated here anyway, so this gate does not
    # rest on where the matcher draws a word boundary. A first option word
    # that begins `-n` completes the prefix, and the option scan at the end
    # of this loop reads the rest of it; the refusal blocks a spelling a
    # syntax check never needs.
    ((cmd_bash)) && [[ "${cmd_prefix}" == 'bash -n'?* ]] && cmd_gated=1
    ((cmd_bash && cmd_gated)) && bash_options=1
    ((cmd_bash && cmd_gated && cmd_argv0)) && refuse "${BASH_ECHO_MSG}"
  fi
  # The last word position at which this string runs something the gate
  # covers. Compared against the first exported assignment below, so that an
  # export written *after* the command it cannot reach is left alone.
  ((cmd_gated || cmd_git)) && gate_idx=${idx}
  # The same words, kept per entry for the grouped-redirection scan below:
  # a redirection written after a group is held to the rule of the commands
  # inside it. Git is held to both rules, a gated prefix to the write rule.
  ((cmd_gated || cmd_git)) && gated_words[idx]=1
  ((cmd_git)) && git_words[idx]=1
  # podman's profile-writing globals, checked at each word rather than at the
  # prefix because they stand after the subcommand `podman ps`/`images`/
  # `inspect` the allow row matches (`podman images --cpu-profile cosign.pub`).
  # `cmd_prefix` holds only the matched prefix, so the flag word is read here.
  if ((cmd_gated)) && [[ "${cmd_prefix}" == podman\ * ]]; then
    case "${words[idx]}" in
    --cpu-profile | --cpu-profile=* | --memory-profile | --memory-profile=*)
      cmd_podman_profile=1
      ;;
    *) ;;
    esac
    # The literal comparison reads the word as typed; a word bash rebuilds
    # before podman runs can turn into either option afterwards.
    if ((cmd_podman_profile == 0)) && { word_brace_would_expand "${raw_words[idx]}" ||
      word_bash_would_rewrite "${raw_words[idx]}"; }; then
      cmd_podman_profile=2
    fi
    # An extglob pattern reaches podman as whatever file it matches, so
    # `podman images @(--cpu-profile=cosign.pub)` is that option beside a file
    # of that name.
    if ((cmd_podman_profile == 0)) && word_opens_extglob "${idx}"; then
      cmd_podman_profile=2
    fi
  fi
  # skopeo's --registries-conf, checked at each word for the same reason: it
  # stands after the `skopeo inspect` the allow row matches, anywhere among
  # the other arguments. skopeo parses the file as TOML before it contacts a
  # registry and quotes the line it could not read, so `skopeo inspect
  # --registries-conf ./.env docker://x` prints a .env line back. Both the
  # detached and the attached (`--registries-conf=FILE`) spellings are
  # refused; skopeo's flag parser takes no abbreviation of a long option. A
  # word bash rebuilds first (`--registries-con{f..f}`, `--registries-con?`)
  # can become the option after this comparison, so it is refused as well.
  if ((cmd_gated)) && [[ "${cmd_prefix}" == skopeo\ * ]]; then
    case "${words[idx]}" in
    --registries-conf | --registries-conf=*) cmd_skopeo_conf=1 ;;
    *) ;;
    esac
    if word_brace_would_expand "${raw_words[idx]}" ||
      word_bash_would_rewrite "${raw_words[idx]}" || word_opens_extglob "${idx}"; then
      cmd_skopeo_conf=1
    fi
  fi
  # gh's --jq filter runs in gojq, whose `env` builtin is the process
  # environment: `gh pr view 1 --json number --jq env` prints GH_TOKEN and
  # every other exported variable under the gh allow rows. `$ENV` carries a
  # `$` and is already a substitution below, so the bare builtin is what is
  # left. gh parses its flags with pflag: `--jq V`, `--jq=V`, `-q V`, `-qV`,
  # `-q=V`, and `-q` last in a cluster of other one-letter flags (`-wq V`).
  if ((cmd_gated)) && [[ "${cmd_prefix}" == gh\ * ]]; then
    gh_filter=''
    gh_filter_here=0
    if ((cmd_gh_jq)); then
      gh_filter="${words[idx]}"
      gh_filter_here=1
      cmd_gh_jq=0
    fi
    case "${words[idx]}" in
    --jq) cmd_gh_jq=1 ;;
    --jq=*)
      gh_filter="${words[idx]#--jq=}"
      gh_filter_here=1
      ;;
    -q* | -[!-]*q*)
      gh_filter="${words[idx]#*q}"
      gh_filter="${gh_filter#=}"
      if [[ -n "${gh_filter}" ]]; then gh_filter_here=1; else cmd_gh_jq=1; fi
      ;;
    *) ;;
    esac
    if ((gh_filter_here)); then
      jq_filter_reads_env "${gh_filter}" && refuse "${GH_JQ_ENV_MSG}"
      if brace_would_expand "${raw_words[idx]}" || word_bash_would_rewrite "${raw_words[idx]}" ||
        word_opens_extglob "${idx}"; then
        refuse "${GH_JQ_ENV_MSG}"
      fi
    fi
  fi
  # A substitution or an expansion quoted into a word (`df -T "$(printf x
  # >cosign.pub)"`, `podman images $X`) is one the split above never opened,
  # and bash performs it all the same (review on arch-bootc#322).
  if ((cmd_gated)) && [[ "${raw_words[idx]}" == *'$'* || "${raw_words[idx]}" == *'`'* ]]; then
    ((cmd_subst)) || cmd_subst=1
  fi
  # A word of an export-family command that arms a variable for a later one.
  # `export FOO=1` and `declare -x FOO=1` put FOO in the environment of every
  # command bash runs after them in this string, which is the same reach as
  # `FOO=1 cmd` by a spelling the leading-assignment scan is not looking at
  # (issue #218). So does a *bare name*: `export GIT_EXTERNAL_DIFF;
  # GIT_EXTERNAL_DIFF=prog; git diff HEAD~1` exports the variable in one
  # command and assigns to it in the next -- a command with an assignment and
  # no name, which the leading-assignment scan records for a command that
  # never comes and then drops at the separator -- and git ran prog once per
  # changed path. Reading the option list instead is the road EXPORT_ENV_MSG
  # declines to take, so any word that is not an option arms it, which leaves
  # `export`, `export -p` and `declare -p` alone and over-refuses `export -n
  # FOO`. A `set` word carrying an `a` is `set -a` or `set -o allexport`,
  # whose arming has no name at all.
  if ((export_idx < 0)) && ((idx > cmd_export_idx)); then
    if ((cmd_export == 1)) && [[ "${words[idx]}" != -* ]]; then
      export_idx=${idx}
    elif ((cmd_export == 2)) &&
      [[ "${words[idx]}" == -[!-]* && "${words[idx]}" == *a* ||
      "${words[idx]}" == allexport ]]; then
      export_idx=${idx}
    elif ((cmd_export == 3)) && [[ "${words[idx]}" == allexport ]]; then
      export_idx=${idx}
    fi
  fi
  ((cmd_bash && cmd_gated)) || continue
  [[ "${words[idx]}" == '+'* ]] && refuse "${BASH_NOEXEC_MSG}"
  # A glob is the third rebuild: with a file named `+n` in the working
  # directory, `?n` and `[+]n` reach bash as `+n` (review on
  # aurora-zfs-simple#211), so the rewrite test the shellcheck operands are
  # held to applies here as well -- an extglob pattern included: `@(+n)` is
  # `+n` beside that file, and `@(.env)` is the .env the operand check refuses
  # by name (issue #281).
  if brace_would_expand "${raw_words[idx]}" || [[ "${raw_words[idx]}" == *'$'* ]] ||
    word_bash_would_rewrite "${raw_words[idx]}" || word_opens_extglob "${idx}"; then
    refuse "${BASH_EXPAND_MSG}"
  fi
  # What the inner bash reads and prints, decided the way bash reads its own
  # command line (issue #233). `-n` stops bash running the script, not
  # printing it: `-v` (`-o verbose`) prints every line bash reads, `-D`
  # every `$"..."` string in it, `-o history` and `-i` copy every line into
  # ~/.bash_history when bash exits, and `-i` and `-l` read ~/.bashrc and
  # the login profiles, whose syntax errors print a line of them. `-x` (`-o
  # xtrace`) prints what bash runs, which under `-n` is nothing; it goes with
  # the rest because a syntax check has no use for it. Every other option
  # letter, `-o` name and `-O` name was run under `-n` (bash 5.3) against a
  # script holding a marker, and put none of it in the output or in HOME.
  #
  # bash's own parser (shell.c, parse_shell_options) takes a word beginning
  # with `-` as options until the first word that does not, or a lone `-` or
  # `--`, which it consumes. Each letter of such a word is an option of its
  # own, so `-nv` is `-n -v`, and each `o` or `O` among them takes the next
  # unread word as its value, in order, so `-no verbose` and `-oo noexec
  # verbose` both turn verbose on. A `--word` there is not a long option --
  # bash reads those only before the first short one, and the allow row puts
  # `-n` first -- so bash rejects it and exits; one carrying a refused letter
  # (`--verbose`) is refused here all the same. The first word that is not an
  # option, and every word after it, is the script (or the `-c` string) and
  # its arguments, held to the shellcheck operand test: bash prints the line
  # a syntax error stands on, so `bash -n .env` printed a `NAME=value` line
  # whose value held a `(`.
  if [[ -n "${bash_optvals}" ]]; then
    if [[ "${bash_optvals:0:1}" == o ]]; then
      case "${words[idx]}" in
      verbose | xtrace | history) refuse "${BASH_ECHO_MSG}" ;;
      *) ;;
      esac
    fi
    bash_optvals="${bash_optvals:1}"
  elif ((bash_options)) && [[ "${words[idx]}" == - || "${words[idx]}" == -- ]]; then
    bash_options=0
  elif ((bash_options)) && [[ "${words[idx]}" == -* ]]; then
    [[ "${words[idx]}" == -*[vxilD]* ]] && refuse "${BASH_ECHO_MSG}"
    bash_optvals+="${words[idx]//[!oO]/}"
  else
    bash_options=0
    ((worktree_moved)) && refuse "${MOVED_MSG}"
    if ! path_inside_worktree "${words[idx]}" || denied_read_shape "${words[idx]}"; then
      refuse "${BASH_READ_MSG}"
    fi
  fi
done
check_gated_command
# Decided once, over the whole string: the export may be written before the
# command it arms, and only then does it reach it.
((export_idx >= 0 && gate_idx > export_idx)) && refuse "${EXPORT_ENV_MSG}"

# A redirection written after a compound command. Bash applies a redirection
# written after the `}` of a brace group, the `)` of a subshell, or the `fi`,
# `done` or `esac` that ends an if, a loop or a case to every command inside
# it, so `{ git diff HEAD; } >.env` truncates the file before git starts and
# `( git log --stdin ) <.env` prints its first line, exactly as the refused
# `git diff HEAD >.env` and `git log --stdin <.env` do. The scans above end
# at the `;` inside the group and never see the redirection, which stands in
# a command of its own with no git in it (#603; atomic-image-builder's
# grouped_redirection(), #1020 and #1023 there, is the reading ported here).
#
# So the groups open at each entry are kept on a stack, each marked once git
# or an allow-listed prefix runs inside it (`gated_words`, `git_words`, from
# the scan above), and at the word that closes one the redirections up to
# the next separator are read with the rule the commands inside would apply:
# a write for git and every gated prefix (`redirection_writes_a_path`), and
# for git the read `GIT_STDIN_MSG` describes (`redirection_reads_a_denied_path`).
# A `$(...)`, `<(...)` or `>(...)` and an array's `NAME=(...)` are kept on the
# stack so their `)` closes no group, and a substitution inside a group marks
# the group too, since the group's streams are its streams. A reserved word
# counts only where a command name stands and typed without quotes, as bash
# reads it; a case pattern's `)`, and its optional leading `(`, open and close
# nothing. A NAME after `coproc` is stepped over (`coproc NAME { ...; } >.env`).
# `2>&1` and a redirection after a group with no gated command in it are not
# refused. A here-document body is text, so a `}` or `fi` line in one closes
# nothing.
#
# A redirection on a call of a shell function reaches the function's body the
# same way: bash applies it to every command the body runs, so `f() { git diff
# HEAD; }; f >.env` writes the diff into .env and `f() { git log --stdin; }; f
# <.env` feeds git the file (#605). So the group that is a function's body
# (after `NAME()` or `function NAME`) keeps that name, and once it closes
# having run git or a gated prefix, a later call of the name, where a command
# name stands, is read as that group closing again: the redirections after the
# call are held to the rule the body's commands would apply, and a group the
# call stands in is marked as the body's commands mark it (`{ f; } >.env`).
#
# shellcheck disable=SC2016 # the backticks quote command spellings for the reader
GROUPED_REDIRECT_MSG='blocked: an output redirection (>, >>, >|, &>, &>>, N>, >&FILE, <>) is written after the `}`, `)`, `fi`, `done` or `esac` that ends a group holding git or an allow-listed command, and bash applies a redirection written there to every command inside the group, so the shell opens the file for writing before that command runs: `{ git diff HEAD; } >cosign.pub` truncates the trust anchor exactly as the refused `git diff HEAD >cosign.pub` does, with braces around it. A call of a shell function whose body holds such a command is the same group: `f() { git diff HEAD; }; f >cosign.pub` writes the diff there too. Bypass and auto modes prompt for nothing, so the group is held to the rule its command is. These commands print to stdout; read that, or pipe it. Descriptor forms (2>&1, >&2, >&-) and a redirection after a group with no checked command in it are not affected.'

# shellcheck disable=SC2016 # the backticks quote command spellings for the reader
GROUPED_STDIN_MSG='blocked: an input redirection (<FILE) is written after the `}`, `)`, `fi`, `done` or `esac` that ends a group holding a git command, and bash hands that file to every command inside the group on standard input, so git reads it exactly as it would with the redirection written on the command itself: `( git log --stdin ) <.env` prints the first line of the file as a bad revision, past the Read(...) deny rules in .claude/settings.json. A call of a shell function whose body holds a git command is the same group: `f() { git log --stdin; }; f <.env` feeds git the file too. The target is held to the test a < on git itself is: inside the working tree, not a secret-shaped name, and spelled out. </dev/null, a here-document or here-string (<<, <<<) and a descriptor form (<&0) are not affected.'

group_kinds=()  # per open group: `{`, `for{` (a for ((...)) body's brace), `(`, if, for, while, until, select, case, or `$` for a substitution
group_starts=() # the entry that opened it
group_writes=() # 1 once git or a gated prefix runs inside it
group_reads=()  # 1 once git runs inside it
group_resumes=() # group_command to restore after it: non-zero only for a redirection's `<(`
closed_resume=0  # that, for the group pop_group ended
argument_sub_end=-1 # the entry that closed the last substitution among arguments
case_states=()  # for a case: head before its `in`, pattern where a pattern stands, body in a clause
closed_kind=''  # the group pop_group ended, and what ran inside it
closed_writes=0
closed_reads=0
fn_def_name=''    # a function's name, until the group that is its body opens
fn_body_names=()  # per entry that opened a group: the function it is the body of, or ''
fn_writes=' '     # the functions whose body ran git or a gated prefix, space-separated
fn_reads=' '      # those of them whose body ran git
fn_body_calls=()  # per entry that opened a group: the command names called inside it
fn_body_end=()    # per entry that opened a group: the entry that closed it
# The functions called after an export, or with an assignment before the call,
# and every function they call: what their bodies run gets that environment.
fn_late=' '
assigned_calls=() # the names called with an assignment before them

push_group() {
  group_kinds+=("$1")
  group_starts+=("$2")
  group_writes+=(0)
  group_reads+=(0)
  group_resumes+=("${3:-0}")
  case_states+=(head)
  fn_body_names[$2]="${fn_def_name}"
  fn_def_name=''
}

# Ends the innermost open group whose kind is one of the space-separated
# kinds in $1, and every group opened inside it, and keeps what it was in
# `closed_kind`, `closed_writes` and `closed_reads`. A closer with no such
# group open ends nothing: bash runs nothing for that syntax error, and
# the groups around it are kept as bash would read the rest.
pop_group() {
  local p
  closed_kind=''
  for ((p = ${#group_kinds[@]} - 1; p >= 0; p--)); do
    [[ " $1 " == *" ${group_kinds[p]} "* ]] || continue
    closed_kind="${group_kinds[p]}"
    closed_writes="${group_writes[p]}"
    closed_reads="${group_reads[p]}"
    closed_resume="${group_resumes[p]}"
    closed_start="${group_starts[p]}"
    fn_body_end[group_starts[p]]=${idx}
    # A function's body: a later call of the name runs what ran here.
    if [[ -n "${fn_body_names[group_starts[p]]}" ]] && ((closed_writes)); then
      fn_writes+="${fn_body_names[group_starts[p]]} "
      ((closed_reads)) && fn_reads+="${fn_body_names[group_starts[p]]} "
    fi
    while ((${#group_kinds[@]} > p)); do
      unset 'group_kinds[-1]' 'group_starts[-1]' 'group_writes[-1]' 'group_reads[-1]' 'group_resumes[-1]' 'case_states[-1]'
    done
    return 0
  done
  return 1
}

# Sets sub_close to the entry that closes the substitution or array opened at
# entry $1, or to the last entry when nothing closes it.
# shellcheck disable=SC2016 # the literal `$(` and `$)` are separator names
substitution_end() {
  local depth=0
  for ((sub_close = $1; sub_close < ${#words[@]} - 1; sub_close++)); do
    [[ "${kinds[sub_close]}" == sep ]] || continue
    # The `)` of a case pattern closes nothing.
    [[ "${words[sub_close]}" == ')' && -z "${paren_opens[sub_close]:-}" ]] && continue
    case "${words[sub_close]}" in
    '(' | '$(') ((depth++)) ;;
    ')' | '$)') ((--depth)) || return 0 ;;
    *) ;;
    esac
  done
}

# Whether the `(` or `$(` at entry $1 opens a substitution or an array value,
# whose separators end no command of the one it stands in.
# shellcheck disable=SC2016 # the literal `$(` is a separator name
opens_a_value() {
  [[ "${words[$1]}" == '$(' ]] && return 0
  [[ "${words[$1]}" == '(' ]] || return 1
  ((${array_opens[$1]:-0})) && return 0
  (($1 > 0)) && [[ "${raw_words[$1 - 1]}" == '<(' || "${raw_words[$1 - 1]}" == '>(' ]]
}

# Sets `run_name` to the command named at entry $1, past `command`, `builtin`
# and their options, and `run_callbacks` to the words of a `mapfile -C` or
# `readarray -C` callback, which bash runs as a command of this shell.
read_run_name() {
  local k word takes=0 more
  run_name="${words[$1]}"
  run_callbacks=()
  for ((k = $1 + 1; k < ${#words[@]}; k++)); do
    [[ "${kinds[k]}" == sep ]] && break
    [[ "${kinds[k]}" == word ]] || continue
    word="${words[k]}"
    case "${run_name}" in
    command | builtin) [[ "${word}" == -* ]] || run_name="${word}" ;;
    mapfile | readarray)
      if ((! takes)); then
        # -t is the one option with no value, so only it can stand before C.
        [[ "${word}" =~ ^-t*C(.*)$ ]] || continue
        word="${BASH_REMATCH[1]}"
        takes=1
        [[ -n "${word}" ]] || continue
      fi
      takes=0
      read -ra more <<<"${word//[$' \t\n;&|<>()\'\"`']/ }"
      run_callbacks+=("${more[@]}")
      ;;
    *) break ;;
    esac
  done
}

# Sets call_writes and call_reads for a call of the name $1: 1 when the body
# of a function by that name, or of any function it calls, ran git or a gated
# prefix, and ran git. Bash looks a function's name up when the call runs, so
# a body may call one defined after it: `f() { g; }; g() { git diff HEAD; };
# f >.env` writes the diff into .env. Each name is followed once, and
# `call_seen` keeps them.
call_runs() {
  local pending=("$1") seen=' ' name start more
  call_writes=0
  call_reads=0
  while ((${#pending[@]})); do
    name="${pending[-1]}"
    unset 'pending[-1]'
    [[ "${seen}" == *" ${name} "* ]] && continue
    seen+="${name} "
    [[ "${fn_writes}" == *" ${name} "* ]] && call_writes=1
    [[ "${fn_reads}" == *" ${name} "* ]] && call_reads=1
    for start in "${!fn_body_names[@]}"; do
      [[ "${fn_body_names[start]}" == "${name}" ]] || continue
      read -ra more <<<"${fn_body_calls[start]:-}"
      pending+=("${more[@]}")
    done
  done
  call_seen="${seen}"
}

# Whether the text $1 names a function that ran git or a gated prefix. Any word
# of the text counts as a call, which only over-refuses. The names go to
# `fn_late` too, for a body that hands git to another program.
names_checked_function() {
  local text="$1" name named whole
  # Split twice: on everything but the plain name characters, which finds the
  # name in `` echo `f` ``, and only on blanks and metacharacters, which keeps
  # a name such as `f+g` or `f@g` whole.
  read -ra named <<<"${text//[^A-Za-z0-9_.:-]/ }"
  read -ra whole <<<"${text//[$' \t\n;&|<>()']/ }"
  for name in "${named[@]}" "${whole[@]}"; do
    call_runs "${name}"
    fn_late+="${call_seen}"
    ((call_writes)) && return 0
  done
  return 1
}

# Whether the command named at $1 is an eval (`eval f`, `builtin eval 'true;
# f'`) whose words name such a function. Eval runs its words in this shell, so
# an assignment in front of it is in the environment of what the function
# runs, as in `NAME=value f`.
eval_calls_checked_function() {
  local at="$1" in_eval=0
  case "${words[at]}" in
  eval | builtin | command) ;;
  *) return 1 ;;
  esac
  for ((; at < ${#words[@]}; at++)); do
    [[ "${kinds[at]}" == sep ]] && break
    [[ "${kinds[at]}" == word ]] || continue
    ((in_eval)) && names_checked_function "${words[at]}" && return 0
    [[ "${words[at]}" == eval ]] && in_eval=1
  done
  return 1
}

# The string is read twice, and refused when either reading refuses it.
#
# Bash takes a reserved word that ends or continues a group straight after an
# inner group or a `[[ ... ]]` ends, with no `;` between them: `f() { (git diff
# HEAD) }`, `{ { git diff HEAD; } }`, `f() { git diff HEAD; [[ a ]] }` (#626).
# The first reading takes every such word that way. But a `)` or a `]]` can be
# plain text too (`echo ]] }`, `[[ a =~ (x)} ]]`, `${x:- ]] }`), and the `}`
# after it then ends nothing. Telling the two apart needs bash's own parser,
# and a wrong guess ends a group early and loses the redirection on its real
# end. So the plain reading takes such a word as an argument every time, and
# a group stays open until a closing word stands where a command name does.
# What the first reading gets wrong can only add a refusal, never remove one.
#
# group_command is 1 where the next word stands where a command name does, and
# 2 straight after a `)`, a `]]` or a word that ended a group.
plain_reading=0
group_command=1
# 3: the name is still to come, after an assignment or a redirection, where
# bash takes a reserved word as a plain command name (`X=a }`, `>x fi`). The
# plain reading takes every one that way. A `{` there it still counts, as a
# group of kind `?{`, because the reading of eval's words puts a `{` after
# eval's own redirection (`< <(x) eval f >out`); a `)` closes through such a
# group, and a `}` that ends one is held to what every open group ran.
value_opens=()   # per entry that closed a substitution: the entry that opened it
group_function=0 # `function` was just read: the next word is the definition's name
group_time=0     # the word just read is `time`, or its `-p`
for_brace_pending=0 # a `for ((...))` header just ended: a `{` here is its body
for ((idx = 0; ; idx++)); do
  if ((idx >= ${#words[@]})); then
    ((plain_reading || ! ${#words[@]})) && break
    # Start again with nothing open and no function known. `fn_late` and the
    # names in `fn_body_names` are kept: each only adds a refusal further on.
    plain_reading=1
    group_kinds=() group_starts=() group_writes=() group_reads=() group_resumes=() case_states=()
    value_opens=()
    argument_sub_end=-1
    fn_def_name='' fn_writes=' ' fn_reads=' ' fn_body_calls=() fn_body_end=()
    group_command=1 group_function=0 group_time=0 for_brace_pending=0
    idx=0
  fi
  after_group_time=${group_time}
  group_time=0
  was_for_brace_pending=${for_brace_pending}
  [[ "${kinds[idx]}" == word ]] && for_brace_pending=0
  if ((${gated_words[idx]:-0})); then
    for ((g = 0; g < ${#group_kinds[@]}; g++)); do
      group_writes[g]=1
      ((${git_words[idx]:-0})) && group_reads[g]=1
    done
  fi
  # A body line is text to bash: a `}` or `fi` in one closes nothing, and a
  # redirection in one is no redirection of the group.
  ((${body_flags[idx]:-0})) && continue
  closed_kind=''
  if [[ "${kinds[idx]}" == sep && ("${words[idx]}" == ')' || "${words[idx]}" == '$)') ]]; then
    # `( >x {; git diff HEAD ) >out`: the `{` was a command's name.
    while ((${#group_kinds[@]})) && [[ "${group_kinds[-1]}" == '?{' ]]; do
      unset 'group_kinds[-1]' 'group_starts[-1]' 'group_writes[-1]' 'group_reads[-1]' 'group_resumes[-1]' 'case_states[-1]'
    done
  fi
  top=$((${#group_kinds[@]} - 1))
  top_kind=''
  top_state=''
  if ((top >= 0)); then
    top_kind="${group_kinds[top]}"
    top_state="${case_states[top]}"
  fi
  raw="${raw_words[idx]}"
  if ((group_command == 2)) && [[ "${kinds[idx]}" == word ]]; then
    case "${raw}" in
    '}' | 'fi' | 'done' | 'esac' | then | else | elif | do) group_command=$((! plain_reading)) ;;
    *) group_command=0 ;;
    esac
  fi
  # A `}` the plain reading takes as an argument may be a function's real end
  # (`(git diff HEAD) }`, `(git diff HEAD) fi }`, `[[ a ]] }`), when the first
  # reading closed the body early at a plain-text `}`. Close nothing, but
  # record what each open body has already run. A group that is no function's
  # body has an empty name, which records nothing. Such a `}` may also be the
  # real end of an open group, so the redirections after it are held to what
  # the open groups ran: `{ git diff HEAD; [[ a ]] } >.env` (#632). At a `}`
  # that does close a group, pop_group below replaces what is set here. A `}`
  # straight after a substitution among a command's arguments is one more
  # argument (`{ git log -1; echo <(:) } >out; }`) and is passed over.
  # `fi`, `done` and `esac` are read the same way (`echo ]] fi; ...; [[ a ]] fi
  # >out`), but only where bash could take them as reserved words, straight
  # after a `]]`, a `)` or a closing word, so `echo done >log` stays allowed.
  late_closer=0
  if ((plain_reading && argument_sub_end != idx - 1)) && [[ "${kinds[idx]}" == word ]]; then
    case "${raw}" in
    '}') late_closer=1 ;;
    'fi' | 'done' | 'esac')
      for ((k = idx - 1; k >= 0; k--)); do
        [[ "${kinds[k]}" == target ]] || break
      done
      if ((k >= 0)); then
        case "${raw_words[k]}" in
        ']]' | '}' | 'fi' | 'done' | 'esac') late_closer=1 ;;
        *) [[ "${kinds[k]}" == sep && ("${words[k]}" == ')' || "${words[k]}" == '$)') ]] && late_closer=1 ;;
        esac
      fi
      ;;
    *) ;;
    esac
  fi
  if ((late_closer)); then
    closed_kind='late' closed_writes=0 closed_reads=0
    for ((g = 0; g < ${#group_kinds[@]}; g++)); do
      ((group_writes[g])) && fn_writes+="${fn_body_names[group_starts[g]]} " closed_writes=1
      ((group_reads[g])) && fn_reads+="${fn_body_names[group_starts[g]]} " closed_reads=1
    done
  fi
  if ((! plain_reading)) && [[ "${kinds[idx]}" == word && "${raw}" == ']]' ]]; then
    group_command=2
    continue
  fi
  if [[ "${kinds[idx]}" == target ]]; then
    # A redirection before a command's name leaves it where a command
    # name is still to come, but ends the reserved words: `>x }` runs `}`.
    ((group_command == 1)) && group_command=3
    group_time=${after_group_time}
    continue
  elif [[ "${kinds[idx]}" == sep ]]; then
    # shellcheck disable=SC2016 # the literal `$(` and `$)` are separator names
    case "${words[idx]}" in
    '(')
      if [[ "${top_kind}" == case && "${top_state}" == pattern ]]; then
        : # a case pattern's optional opening paren
      elif ((${array_opens[idx]:-0})); then
        push_group '$' "${idx}" # an array's values
      elif ((idx > 0)) && [[ "${raw_words[idx - 1]}" == '<(' || "${raw_words[idx - 1]}" == '>(' ]]; then
        # A process substitution. A redirection's target is held as a subshell
        # is, and is part of the command it stands in, so the name may still
        # follow it (`< <(x) f`).
        if [[ "${kinds[idx - 1]}" == target ]]; then
          push_group '(' "${idx}" "${group_command}"
        else
          push_group '$' "${idx}"
        fi
      else
        push_group '(' "${idx}"
      fi
      group_command=1
      ;;
    '$(')
      push_group '$' "${idx}"
      group_command=1
      ;;
    '$)')
      if [[ "${top_kind}" == '(' ]]; then
        # The split counts only `$(`, so the `)` of a subshell written
        # directly inside one (`$( ( git diff HEAD ) >.env )`) arrives as
        # `$)`. It ends that subshell, and a redirection after it is the
        # subshell's: keep what it was in `closed_*` as a `)` would.
        pop_group '('
        group_command=2
      else
        group_command=0
        if pop_group '$'; then
          value_opens[idx]=${closed_start}
          argument_sub_end=${idx}
        fi
        closed_kind=''
      fi
      ;;
    ')')
      if [[ "${top_kind}" == '(' || "${top_kind}" == '$' ]]; then
        top_start="${group_starts[top]}"
        pop_group "${top_kind}"
        group_command=2
        if [[ "${closed_kind}" == '(' ]] && ((closed_resume)); then
          value_opens[idx]=${top_start}
          group_command=${closed_resume}
        elif [[ "${closed_kind}" == '$' ]]; then
          closed_kind=''
          value_opens[idx]=${closed_start}
          group_command=${closed_resume}
          ((closed_resume)) || argument_sub_end=${idx}
        elif ((top_start > 0)) && [[ "${raw_words[top_start - 1]}" == [\<\>]'(' ]]; then
          # A process substitution a redirection reads from or writes to,
          # among a command's arguments. It is no `for ((...))` header and no
          # `name()`: `for i in 1; do echo 2> >(x) done; ...; done >out`.
          :
        elif [[ "${closed_kind}" == '(' && "${#group_kinds[@]}" -gt 0 && "${group_kinds[-1]}" == for ]]; then
          # The `))` that ends a `for ((...))` header: the body, a `do` or a
          # `{` (optionally after a `;`), follows where a command name stands.
          closed_kind=''
          group_command=1
          for_brace_pending=1
        elif ((top_start == idx - 1)); then
          # `name()`: the function's compound body follows.
          closed_kind=''
          group_command=1
          fn_def_name="${words[idx - 2]}"
        fi
      elif [[ "${top_kind}" == case ]]; then
        case_states[top]=body # the `)` that ends a clause's pattern
        group_command=1
      else
        group_command=0
      fi
      ;;
    *)
      # `;;`, `;&` and `;;&` end a case clause, and the next word is a
      # pattern. The split keeps each character as a separator of its own,
      # so they are read from the string itself.
      if [[ "${top_kind}" == case && "${top_state}" == body ]] &&
        [[ "${command_string:sep_offsets[idx]:2}" == ';;' || "${command_string:sep_offsets[idx]:2}" == ';&' ]]; then
        case_states[top]=pattern
      fi
      group_command=1
      ;;
    esac
  elif [[ "${top_kind}" == case && "${top_state}" != body ]]; then
    if [[ "${raw}" == in && "${top_state}" == head ]]; then
      case_states[top]=pattern
    elif [[ "${raw}" == "esac" && "${top_state}" == pattern ]]; then
      # `esac` ends the case only as the first word of a pattern position.
      # After a `|` or a pattern's opening `(` it is a literal pattern
      # (`case x in x|esac) ...;; esac >o` still has its case open).
      if ! ((idx > 0)) || [[ "${kinds[idx - 1]}" != sep ]] ||
        { [[ "${words[idx - 1]}" != '|' ]] && [[ "${words[idx - 1]}" != '(' ]]; }; then
        pop_group case
        group_command=2
      fi
    fi
  elif ((group_function)); then
    group_function=0
    group_command=1
    fn_def_name="${words[idx]}"
  elif ((group_command)); then
    reserved="${raw}"
    # Both readings withhold the closing words at 3, where reading one ends a
    # group early. An opener read there can hide one too, by holding the later
    # call or the real closing word in a group bash never opened (`f() { git
    # diff HEAD; }; < <(x) case; f >out`), so the plain reading withholds every
    # reserved word but `{`.
    if ((group_command == 3)) &&
      { [[ "${raw}" == @('}'|fi|done|esac) ]] || { ((plain_reading)) && [[ "${raw}" != '{' ]]; }; }; then
      reserved=''
    fi
    case "${reserved}" in
    '{')
      if ((plain_reading && group_command == 3)); then
        push_group '?{' "${idx}"
      elif ((was_for_brace_pending)); then
        push_group 'for{' "${idx}" # `for ((...)) { ...; }`: this brace ends the for too
      else
        push_group '{' "${idx}"
      fi
      ;;
    '}')
      late_writes=0 late_reads=0
      ((late_closer)) && late_writes=${closed_writes} late_reads=${closed_reads}
      pop_group '{ for{ ?{'
      if [[ "${closed_kind}" == '?{' ]]; then
        # `{ git diff HEAD; >x {; } >out`: bash ends the outer group here.
        ((late_writes)) && closed_writes=1
        ((late_reads)) && closed_reads=1
      elif [[ "${closed_kind}" == 'for{' ]]; then
        # The body's brace closes the `for` opened before it; the for group
        # has seen the same commands, and its redirections are the body's.
        pop_group for
      fi
      group_command=2
      ;;
    if | while | until) push_group "${raw}" "${idx}" ;;
    for | select | case)
      push_group "${raw}" "${idx}"
      group_command=0
      ;;
    'fi')
      pop_group if
      group_command=2
      ;;
    'done')
      pop_group 'for select while until'
      group_command=2
      ;;
    'esac')
      pop_group case
      group_command=2
      ;;
    function) group_function=1 ;;
    '!' | then | else | elif | do) ;;
    time) group_time=1 ;;
    coproc)
      # `coproc NAME { ...; }`: the NAME is the coprocess's; the group is next.
      coproc_name_is_next "${idx}" && idx=$((idx + 1))
      ;;
    -p | --)
      # `time -p { ...; }`: time's option is not the command, so the group
      # after it still stands where a command name does.
      if ((after_group_time)); then
        [[ "${raw}" == -p ]] && group_time=1
      else
        group_command=0
      fi
      ;;
    *)
      if [[ "${words[idx]}" =~ ^[A-Za-z_][A-Za-z0-9_]*(\[[^]]*\])?\+?= ]]; then
        group_command=3
      else
        group_command=0
      fi
      # Every open group keeps the names called in it, for call_runs.
      for ((g = 0; g < ${#group_kinds[@]}; g++)); do
        fn_body_calls[group_starts[g]]+=" ${words[idx]} "
      done
      # `NAME=value f` puts the assignment in the environment of every command
      # the body runs, as an earlier export does.
      call_assigned=0
      for ((k = idx - 1; k >= 0; k--)); do
        [[ "${kinds[k]}" == sep ]] && break
        [[ "${kinds[k]}" == word && "${raw_words[k]}" =~ ^[A-Za-z_][A-Za-z0-9_]*(\[[^]]*\])?\+?= ]] &&
          call_assigned=1
      done
      read_run_name "${idx}"
      ((call_assigned)) && assigned_calls+=("${run_name}")
      # A callback is a call too: its names are followed as the command's is.
      callback_writes=0 callback_reads=0
      for name in "${run_callbacks[@]}"; do
        for ((g = 0; g < ${#group_kinds[@]}; g++)); do
          fn_body_calls[group_starts[g]]+=" ${name} "
        done
        call_runs "${name}"
        ((call_assigned || (export_idx >= 0 && idx > export_idx))) && fn_late+="${call_seen}"
        ((call_writes)) && callback_writes=1
        ((call_reads)) && callback_reads=1
      done
      # A call of a function whose body ran git or a gated prefix (#605).
      call_runs "${words[idx]}"
      ((callback_writes)) && call_writes=1
      ((callback_reads)) && call_reads=1
      # A body that hands git to another program (`bash -c 'git diff'`) does
      # not set call_writes, so it is noted here for unlisted_program_refusal.
      ((call_assigned || (export_idx >= 0 && idx > export_idx))) && fn_late+="${call_seen}"
      if ((call_writes)); then
        ((call_assigned)) && refuse "${GATED_ENV_MSG}"
        # The body stands before an export it is called after: `f() { git diff
        # HEAD; }; export GIT_EXTERNAL_DIFF=prog; f` runs prog.
        ((export_idx >= 0 && idx > export_idx)) && refuse "${EXPORT_ENV_MSG}"
        closed_kind=call
        closed_writes=1
        closed_reads=${call_reads}
        for ((g = 0; g < ${#group_kinds[@]}; g++)); do
          group_writes[g]=1
          ((closed_reads)) && group_reads[g]=1
        done
        # A redirection written before the name is the call's too:
        # `f() { git diff HEAD; }; >.env f` writes the diff into .env. Only a
        # `target` has an operator, so the checks pass over every other word.
        for ((k = idx - 1; k >= 0; k--)); do
          if [[ "${kinds[k]}" == sep ]]; then
            # A substitution before the name ends no command of this one.
            [[ -n "${value_opens[k]:-}" ]] || break
            k=${value_opens[k]}
            continue
          fi
          if redirection_writes_a_path "${redirects[k]}" "${words[k]}"; then
            refuse "${GROUPED_REDIRECT_MSG}"
          fi
          if ((call_reads)) && redirection_reads_a_denied_path "${redirects[k]}" "${words[k]}" "${raw_words[k]}" "${k}"; then
            refuse "${GROUPED_STDIN_MSG}"
          fi
        done
      fi
      # `NAME=value eval f` is that call too.
      ((call_assigned)) && eval_calls_checked_function "${idx}" && refuse "${GATED_ENV_MSG}"
      ;;
    esac
  fi
  if [[ -z "${closed_kind}" ]] || ! ((closed_writes || closed_reads)); then
    continue
  fi
  for ((k = idx + 1; k < ${#words[@]}; k++)); do
    if [[ "${kinds[k]}" == sep ]]; then
      # So does one among the arguments that follow: `f <(x) >out`.
      opens_a_value "${k}" || break
      substitution_end "${k}"
      k=${sub_close}
      continue
    fi
    [[ "${kinds[k]}" == target ]] || continue
    if ((closed_writes)) && redirection_writes_a_path "${redirects[k]}" "${words[k]}"; then
      refuse "${GROUPED_REDIRECT_MSG}"
    fi
    if ((closed_reads)) && redirection_reads_a_denied_path "${redirects[k]}" "${words[k]}" "${raw_words[k]}" "${k}"; then
      refuse "${GROUPED_STDIN_MSG}"
    fi
  done
done

# An `exec` that opens a file for the shell itself. `exec <.env` makes the
# file the shell's standard input and `exec 3<.env` its descriptor 3, so
# every later command of the string inherits it: `exec <.env; git log
# --stdin` and `exec 3<.env; git log --stdin <&3` print the first line of the
# file exactly as `git log --stdin <.env` does, with the redirection in a
# command of its own with no git in it (#603; atomic-image-builder's
# exec_reading_redirection(), #1025 there). So when the string names git
# anywhere, quotes removed -- inside a brace group, or in a command string a
# child shell inherits the descriptor in (`bash -c 'git log --stdin'`) -- a
# `<` or `<>` from any path but /dev/null on a command with an `exec` word in
# it is refused. Where the exec stands relative to git is not weighed, and
# neither is whether it names a command: one that fails to run keeps the
# shell, and its redirections, under `shopt -s execfail`. Both can only
# over-refuse. An exec in the text an `eval` runs or the action a `trap`
# runs, both in this shell (`trap 'exec <.env' DEBUG`), is read the same way.
#
# shellcheck disable=SC2016 # the backticks quote command spellings for the reader
EXEC_STDIN_MSG='blocked: an exec in this string opens a file for reading (<FILE, N<FILE, <>FILE), and an exec that keeps the shell (it runs no command, or its command fails under shopt -s execfail) opens it for the shell itself, so every later command of the string inherits it: `exec <.env; git log --stdin` and `exec 3<.env; git log --stdin <&3` print the first line of the file as a bad revision exactly as `git log --stdin <.env` does, past the Read(...) deny rules in .claude/settings.json. An exec in the text of an eval or the action of a trap runs in this shell too, and a child shell (`bash -c`) inherits the descriptor. This string also runs git, so the exec is refused. Name revisions and paths as arguments instead. exec </dev/null opens nothing to print and is not affected.'

# An `exec` with an output redirection is the write twin: `exec >.env; git
# diff HEAD` makes the file the shell's standard output, so git's diff is
# written into it exactly as `git diff HEAD >.env` writes it. Refused the same
# way, wherever the exec stands in a string that names git. A descriptor form
# (`exec 2>&1`, `exec >&-`) and /dev/null open no file to write.
#
# shellcheck disable=SC2016 # the backticks quote command spellings for the reader
EXEC_STDOUT_MSG='blocked: an exec in this string opens a file for writing (>FILE, >>FILE, >|FILE, &>FILE, N>FILE), and an exec that keeps the shell opens it for the shell itself, so every later command of the string writes to it: `exec >.env; git diff HEAD` writes the diff into .env exactly as the refused `git diff HEAD >.env` does. This string also runs git, so the exec is refused. Descriptor forms (2>&1, >&2, >&-) and /dev/null are not affected.'

# Whether a command text, quotes already removed, holds an `exec` with an
# input redirection from a path other than /dev/null. `<<`, `<<<` and `<&N`
# open no path; a `(` or `)` ends the command as a `;` does.
exec_word_re='(^|[[:space:]{!&|])exec([[:space:]<>&]|$)'
exec_input_re='(^|[^<])[<][>]?[[:space:]]*([^[:space:]<>&]+)(.*)$'
text_execs_an_input() {
  local text="$1" piece
  text="${text//[$';&|()']/$'\n'}"
  while IFS= read -r piece; do
    [[ "${piece}" =~ ${exec_word_re} ]] || continue
    while [[ "${piece}" =~ ${exec_input_re} ]]; do
      [[ "${BASH_REMATCH[2]}" != /dev/null ]] && return 0
      piece="${BASH_REMATCH[3]}"
    done
  done <<<"${text}"
  return 1
}

# Whether a command text, quotes already removed, holds an `exec` with an
# output redirection to a path other than /dev/null: the write twin of
# text_execs_an_input, for the text of an eval or the action of a trap
# (`trap 'exec >.env' DEBUG`). `>&N` and `>&-` open no path.
exec_output_re='(&>>?|[0-9]*>[>|&]?)[[:space:]]*([^[:space:]<>&|;()]+)(.*)$'
exec_fd_word_re='^([0-9]+-?|-)$'
text_execs_an_output() {
  local text="$1" piece op word
  text="${text//[$';()']/$'\n'}"
  while IFS= read -r piece; do
    [[ "${piece}" =~ ${exec_word_re} ]] || continue
    while [[ "${piece}" =~ ${exec_output_re} ]]; do
      op="${BASH_REMATCH[1]}" word="${BASH_REMATCH[2]}" piece="${BASH_REMATCH[3]}"
      # `>&WORD` is a descriptor (`>&2`, `>&2-`, `>&-`) only for a number or -;
      # any other word is a file, written as `>WORD` is.
      if [[ "${op}" == *'>&' && "${word}" =~ ${exec_fd_word_re} ]]; then
        continue
      fi
      [[ "${word}" != /dev/null ]] && return 0
    done
  done <<<"${text}"
  return 1
}

# shellcheck disable=SC2016 # the backticks quote command spellings for the reader
EXEC_TRAP_EXPANSION_MSG='blocked: the action of a trap in this string holds a `$` or a backtick, so the text it runs is only known when the trap fires, and this string also runs git: `a='\''exec <.env'\''; trap "$a" DEBUG; git log --stdin` runs an exec that opens .env for the shell, past the check of the text above. Write the action out as a literal, or run git in a string of its own.'

# `git` as a word of the string, quotes removed, wherever it stands.
exec_git_re='(^|[^A-Za-z0-9_.-])git([^A-Za-z0-9_.-]|$)'
exec_unquoted="${command_string//[\'\"\\]/}"
if [[ "${exec_unquoted}" =~ ${exec_git_re} ]]; then
  seg_exec=0   # a word of this command is exec
  seg_opens=0  # a redirection of this command reads a path other than /dev/null
  seg_writes=0 # a redirection of this command writes a path other than /dev/null
  seg_runs=0   # this command is an eval or a trap, whose words are shell text
  seg_trap=0   # this command is a trap
  for ((idx = 0; idx <= ${#words[@]}; idx++)); do
    if ((idx == ${#words[@]})) || [[ "${kinds[idx]}" == sep ]]; then
      ((seg_trap)) && [[ "${words[idx]:-}" == '`' ]] && refuse "${EXEC_TRAP_EXPANSION_MSG}"
      ((seg_exec && seg_opens)) && refuse "${EXEC_STDIN_MSG}"
      ((seg_exec && seg_writes)) && refuse "${EXEC_STDOUT_MSG}"
      seg_exec=0
      seg_opens=0
      seg_writes=0
      seg_runs=0
      seg_trap=0
      continue
    fi
    if [[ "${kinds[idx]}" == target ]]; then
      if [[ "${redirects[idx]}" == '<' || "${redirects[idx]}" == '<>' ]] && [[ "${words[idx]}" != /dev/null ]]; then
        seg_opens=1
      fi
      if [[ "${redirects[idx]}" != '<>' && "${words[idx]}" != /dev/null ]] && redirection_writes_a_path "${redirects[idx]}" "${words[idx]}"; then
        seg_writes=1
      fi
      continue
    fi
    [[ "${words[idx]##*/}" == exec ]] && seg_exec=1
    if ((seg_runs)) && text_execs_an_input "${words[idx]}"; then
      refuse "${EXEC_STDIN_MSG}"
    fi
    if ((seg_runs)) && text_execs_an_output "${words[idx]}"; then
      refuse "${EXEC_STDOUT_MSG}"
    fi
    if ((seg_trap)) && [[ "${words[idx]}" == *['$`']* ]]; then
      refuse "${EXEC_TRAP_EXPANSION_MSG}"
    fi
    if ((${command_names[idx]:-0})); then
      [[ "${words[idx]}" == eval || "${words[idx]}" == trap ]] && seg_runs=1
      [[ "${words[idx]}" == trap ]] && seg_trap=1
    fi
  done
fi

# The wrappers the name scan above steps over, so the settings pass below
# steps over the same ones.
is_settings_env_wrapper() {
  case "$1" in
  command | builtin | exec | env | nohup | noglob | nice | xargs | timeout | stdbuf | sudo | doas | \
    setsid | ionice | chrt | taskset | unshare | flock) return 0 ;;
  *) return 1 ;;
  esac
}

# Whether a word (`NAME` or `NAME=value`, quotes already removed) names one of
# the variables .claude/settings.json uses to set safe.bareRepository=explicit.
# Bash and env read names case-sensitively, so the match is too.
names_settings_env() {
  [[ "${1%%=*}" == GIT_CONFIG* ]]
}

# Whether a name a builtin assigns (`read NAME`, `printf -v NAME`, `for NAME
# in ...`) is one the settings pass guards: a settings variable, or HOME or
# PATH, which are already exported (see the statement rule below). A
# subscript (`PATH[0]`, `PATH[00]`) assigns the variable itself.
assigns_settings_env() {
  names_settings_env "$1" || [[ "$1" =~ ^(HOME|PATH)(\[[^]]*\])?$ ]]
}

# Names an earlier `declare`, `typeset` or `local` gave the integer (-i) or
# nameref (-n) attribute, space-separated. A value stored in one is read as
# arithmetic, or as the name of the variable the nameref then sets, so
# `local -i n; n=HOME=7` and `local -n r; r=HOME; r=7` set HOME (#581).
typed_names=' '
is_typed_name() {
  [[ "${typed_names}" == *" ${1%%\[*} "* ]]
}

# One simple command, as the quote-removed words between two separators:
# refuse it when it takes the settings environment away from what runs after
# it. Read on its own pass, after every other refusal, so the messages the
# earlier rules already give (an inline `GIT_CONFIG_COUNT=0 git log`, an
# `export GIT_CONFIG_COUNT=0; git log`) are unchanged. The leading words are
# walked as bash and the wrappers read them: assignments, then wrapper names
# with their own options, then the command's name and its operands.
check_settings_env_segment() {
  local -a seg=("$@") parts=()
  local n=${#seg[@]} i=0 cur='' word base opt value j ch
  # Read only in the branch for another wrapper, after its name has set it.
  local prev_opt=0
  ((n)) || return 0
  # The words that can open a command and come before its name. A `(` is a
  # separator, never a word here, and `}`, `fi` and `done` only close a
  # command: bash allows no word after them in the same one. A `function
  # NAME` header is stepped over with its name, so the body of `function f {
  # GIT_CONFIG_COUNT=0; }` is read at command position as after `f() {`
  # (#603).
  while ((i < n)); do
    case "${seg[i]}" in
    '{' | '!' | if | then | else | elif | do | while | until | time | coproc) ((i++)) ;;
    function) i=$((i + 2)) ;;
    *) break ;;
    esac
  done
  # Leading assignments. A statement made only of them (`GIT_CONFIG_COUNT=0;
  # git log -p`) changes the value the shell already exports to every later
  # command; one in front of a command changes it for that command.
  while ((i < n)) && [[ "${seg[i]}" =~ ^[A-Za-z_][A-Za-z0-9_]*(\[[^]]*\])?\+?= ]]; do
    names_settings_env "${seg[i]}" && refuse "${SETTINGS_ENV_MSG}"
    is_typed_name "${seg[i]%%[+=]*}" && names_arithmetic_env "${seg[i]#*=}" && refuse "${SETTINGS_ENV_MSG}"
    ((i++))
  done
  # HOME and PATH are already exported, so a statement made only of
  # assignments (`HOME=planted; git log -p`, `PATH=planted:$PATH; git log -1`)
  # changes what every later command of the string runs under: git reads
  # planted/.gitconfig, or a different git is found. In front of a command the
  # assignment has a refusal of its own.
  if ((i == n)); then
    for word in "${seg[@]}"; do
      [[ "${word}" =~ ^(HOME|PATH)(\[[^]]*\])?\+?= ]] && refuse "${SETTINGS_ENV_MSG}"
    done
  fi
  # The wrapper chain (`timeout 5 env -i git`, `nice -n 5 exec -c git`).
  while ((i < n)); do
    word="${seg[i]}"
    base="${word##*/}"
    if is_settings_env_wrapper "${base}" &&
      [[ "${word}" == "${base}" || "${word}" == "/usr/bin/${base}" || "${word}" == "/bin/${base}" ]]; then
      cur="${base}"
      prev_opt=0
      ((i++))
      continue
    fi
    case "${cur}" in
    env)
      if [[ "${word}" == - ]]; then
        refuse "${SETTINGS_ENV_MSG}" # env's older spelling of -i
      elif [[ "${word}" == -- ]]; then
        cur=''
      elif [[ "${word}" == --* ]]; then
        # A long option, or an unambiguous abbreviation of one.
        opt="${word%%=*}"
        if ((${#opt} >= 3)) && [[ --ignore-environment == "${opt}"* ]]; then
          refuse "${SETTINGS_ENV_MSG}"
        fi
        if ((${#opt} >= 3)) && [[ --unset == "${opt}"* ]]; then
          if [[ "${word}" == *=* ]]; then
            value="${word#*=}"
          else
            ((i++))
            value="${seg[i]-}"
          fi
          names_settings_env "${value}" && refuse "${SETTINGS_ENV_MSG}"
        elif ((${#opt} >= 3)) && [[ --split-string == "${opt}"* ]]; then
          # env splits the string into words and reads them as its own
          # arguments, options included: `env --split '-i git log -p'`
          # empties the environment. Read them in its place.
          if [[ "${word}" == *=* ]]; then
            value="${word#*=}"
          else
            ((i++))
            value="${seg[i]-}"
          fi
          read -ra parts <<<"${value}"
          seg=("${seg[@]:0:i+1}" "${parts[@]}" "${seg[@]:i+1}")
          n=${#seg[@]}
        elif [[ "${word}" != *=* ]] && ((${#opt} >= 3)) &&
          { [[ --chdir == "${opt}"* ]] || [[ --argv0 == "${opt}"* ]]; }; then
          ((i++)) # the option's value
        fi
      elif [[ "${word}" == -* ]]; then
        # A cluster of short options: -i empties the environment; -u, -C, -a and
        # -S take the rest of the word, or the next word, as their value.
        for ((j = 1; j < ${#word}; j++)); do
          ch="${word:j:1}"
          [[ "${ch}" == i ]] && refuse "${SETTINGS_ENV_MSG}"
          if [[ "${ch}" == [uCSa] ]]; then
            value="${word:j+1}"
            if [[ -z "${value}" ]]; then
              ((i++))
              value="${seg[i]-}"
            fi
            [[ "${ch}" == u ]] && names_settings_env "${value}" && refuse "${SETTINGS_ENV_MSG}"
            break
          fi
        done
      elif [[ "${word}" == *=* ]]; then
        # env reads any word with an = before its command as an assignment.
        names_settings_env "${word}" && refuse "${SETTINGS_ENV_MSG}"
      else
        cur='' # the command env runs; read it as a name (or another wrapper)
        continue
      fi
      ((i++))
      ;;
    exec)
      if [[ "${word}" == -- ]]; then
        cur=''
      elif [[ "${word}" == -* ]]; then
        # -c empties the environment wherever it stands among exec's options,
        # including after `-a NAME` (bash keeps reading options there).
        [[ "${word:1}" == *c* ]] && refuse "${SETTINGS_ENV_MSG}"
        [[ "${word}" == *a ]] && ((i++)) # -a NAME takes the next word
      else
        cur=''
        continue
      fi
      ((i++))
      ;;
    '') break ;; # the command's name
    *)
      # Any other wrapper: step over its options, an option's value and a bare
      # number or duration (`timeout -s KILL 5`, `nice -n 5`).
      if [[ "${word}" == -*=* ]]; then
        prev_opt=0
      elif [[ "${word}" == -* ]]; then
        # No option of `command` takes a value, and `--` is never one: in
        # `command -p read HOME` and `builtin -- read HOME` the `read` is the
        # command (#581).
        prev_opt=1
        [[ "${word}" == -- || "${cur}" == command ]] && prev_opt=0
      elif [[ "${word}" =~ ^[0-9.]+[smhd]?$ ]] || ((prev_opt)); then
        prev_opt=0
      else
        break
      fi
      ((i++))
      ;;
    esac
  done
  ((i < n)) || return 0
  local name="${seg[i]}"
  local -a rest=("${seg[@]:i+1}")
  case "${name}" in
  unset)
    for word in "${rest[@]}"; do
      [[ "${word}" == -* ]] && continue
      names_settings_env "${word}" && refuse "${SETTINGS_ENV_MSG}"
    done
    ;;
  export | declare | typeset | local | readonly)
    # `export -n NAME` and `declare/typeset/local +x NAME` stop exporting it;
    # an assignment through any of them sets a new value.
    local unexports=0 typed=0
    for word in "${rest[@]}"; do
      [[ "${name}" == export && "${word}" =~ ^-[^-]*n ]] && unexports=1
      [[ "${name}" != export && "${word}" =~ ^\+.*x ]] && unexports=1
      # `declare -i`, `local -n`: the value is arithmetic, or the name the
      # nameref sets (`local -i n=GIT_CONFIG_COUNT=0`, `local -n r=HOME`).
      [[ "${name}" != export && "${name}" != readonly && "${word}" =~ ^-[^-]*[in] ]] && typed=1
    done
    for word in "${rest[@]}"; do
      [[ "${word}" == [-+]* ]] && continue
      if ((typed)); then
        typed_names+="${word%%[[+=]*} "
      fi
      if ((typed)) || is_typed_name "${word%%[+=]*}"; then
        [[ "${word}" == *=* ]] && names_arithmetic_env "${word#*=}" && refuse "${SETTINGS_ENV_MSG}"
      fi
      # `declare PATH=planted:$PATH` and `readonly PATH=x` assign HOME or PATH,
      # which are already exported, with no bare NAME=value word to find.
      [[ "${name}" != export && "${word}" =~ ^(HOME|PATH)(\[[^]]*\])?\+?= ]] && refuse "${SETTINGS_ENV_MSG}"
      names_settings_env "${word}" || continue
      ((unexports)) && refuse "${SETTINGS_ENV_MSG}"
      [[ "${word}" == *=* ]] && refuse "${SETTINGS_ENV_MSG}"
    done
    ;;
  printf)
    # `printf -v NAME` stores the output in NAME instead of printing it. bash
    # reads -v only as printf's first option, joined or as its own word.
    # Into an integer or nameref name the value is only known when it runs.
    if [[ "${rest[0]-}" == -v ]]; then
      assigns_settings_env "${rest[1]-}" && refuse "${SETTINGS_ENV_MSG}"
      is_typed_name "${rest[1]-}" && refuse "${SETTINGS_ENV_MSG}"
    elif [[ "${rest[0]-}" == -v?* ]]; then
      assigns_settings_env "${rest[0]#-v}" && refuse "${SETTINGS_ENV_MSG}"
      is_typed_name "${rest[0]#-v}" && refuse "${SETTINGS_ENV_MSG}"
    fi
    ;;
  read | mapfile | readarray | getopts)
    # Every operand is read as a name, and so is the rest of an option cluster
    # (`read -raNAME`). An option value that happens to be one of the names
    # (`read -p PATH line`) is refused as well, which only over-refuses.
    for word in "${rest[@]}"; do
      [[ "${word}" =~ ^-[a-z]*(.*)$ ]] && word="${BASH_REMATCH[1]}"
      assigns_settings_env "${word}" && refuse "${SETTINGS_ENV_MSG}"
      # What is read into an integer or nameref name is known only when it
      # runs, so storing into one is refused outright.
      is_typed_name "${word}" && refuse "${SETTINGS_ENV_MSG}"
    done
    ;;
  wait)
    # `wait -p NAME` unsets NAME before it waits, and with -n stores a process
    # id there. NAME is joined to the option cluster or is the next word.
    for ((j = 0; j < ${#rest[@]}; j++)); do
      [[ "${rest[j]}" =~ ^-[fn]*p(.*)$ ]] || continue
      value="${BASH_REMATCH[1]:-${rest[j + 1]-}}"
      assigns_settings_env "${value}" && refuse "${SETTINGS_ENV_MSG}"
    done
    ;;
  for | select)
    # `for NAME in ...; do git log -p; done` assigns NAME before every pass.
    assigns_settings_env "${rest[0]-}" && refuse "${SETTINGS_ENV_MSG}"
    # Into an integer or nameref name each listed word is stored as a value.
    if is_typed_name "${rest[0]-}"; then
      for word in "${rest[@]:1}"; do
        names_arithmetic_env "${word}" && refuse "${SETTINGS_ENV_MSG}"
      done
    fi
    ;;
  let)
    # Any operand is an arithmetic expression that can assign a variable it
    # mentions (`let GIT_CONFIG_COUNT=0`, `let HOME=0` makes git read 0/.gitconfig).
    for word in "${rest[@]}"; do
      [[ "${word}" =~ (^|[^A-Za-z0-9_])(GIT_CONFIG|HOME([^A-Za-z0-9_]|$)|PATH([^A-Za-z0-9_]|$)) ]] &&
        refuse "${SETTINGS_ENV_MSG}"
    done
    ;;
  git | echo | grep | egrep | fgrep) ;; # git reads its own operands; the others only print or match
  *)
    # A program the wrapper walk does not step over (`flock /tmp/l env -i
    # git`, `watch env -i git`, `setsid env -u NAME git`) runs the words
    # after it. Read each tail that starts at a word able to drop the
    # setting as a command of its own, so a longer tail is never skipped.
    local k
    for ((k = i + 1; k < n; k++)); do
      case "${seg[k]}" in
      env | exec | unset | export | declare | typeset | local | readonly)
        check_settings_env_segment "${seg[@]:k}"
        ;;
      *) ;;
      esac
    done
    ;;
  esac
  return 0
}

# The operand of a `[[ ]]` number test that ends (step -1) or starts (step 1)
# at word `$1`. The lexer splits a word at a `$( )`, `$(( ))` or backtick pair
# inside it, so `HOME=$((7))` is the word `HOME=$` and then the parens: every
# word joined to the operand by such a group is read, not the words inside the
# group.
# shellcheck disable=SC2016 # the literal `$(` is the lexer's own separator
check_number_operand() {
  local j=$1 step=$2 depth=0 tick=0 joined=1
  # A paren that opens in the direction of the walk, with none to close it,
  # takes depth below zero: the operand began inside a `( )` group of the test.
  while ((depth >= 0)) && [[ -n "${kinds[j]-}" ]]; do
    case "${kinds[j]}${words[j]}" in
    'sep`') tick=$((!tick)) joined=1 ;;
    'sep(' | 'sep$(') depth=$((depth + step)) joined=1 ;;
    'sep)' | 'sep$)') depth=$((depth - step)) joined=1 ;;
    *)
      if ((!depth && !tick)); then
        ((joined)) || break
        names_arithmetic_env "${words[j]}" && refuse "${SETTINGS_ENV_MSG}"
        joined=0
      fi
      ;;
    esac
    j=$((j + step))
  done
}

# `(( PATH = 1 ))` and `$(( HOME = 1 ))` assign the name with no NAME=value
# word once the operator has spaces round it, and HOME, PATH and the settings
# env are already exported, so the next git is looked up in a folder named 1 or
# reads a planted .gitconfig. The lexer splits `((` into two `(` separators (the
# first one `$(` after a dollar sign), so the expression is every word between
# a pair of adjacent opening parens and the parens that close them. A single
# paren is a subshell and is not read here. A double-quoted expansion stays one
# word and is read from the word.
# shellcheck disable=SC2016 # the literal `$(` and `$((` are the text matched
check_arithmetic_names() {
  local ai depth double_bracket=0
  # Held in a variable: a quoted `$((` inside the expansion below is a bad
  # substitution to bash 5.2.
  local expansion_open='$(('
  for ((ai = 0; ai < ${#words[@]}; ai++)); do
    if [[ "${kinds[ai]}" == sep ]]; then
      if [[ "${words[ai]}" == '(' || "${words[ai]}" == '$(' ]] &&
        ((ai + 1 < ${#words[@]})) && [[ "${kinds[ai + 1]}" == sep && "${words[ai + 1]}" == '(' ]]; then
        depth=2
        ai=$((ai + 2))
        while ((ai < ${#words[@]} && depth > 0)); do
          if [[ "${kinds[ai]}" == sep ]]; then
            case "${words[ai]}" in
            '(' | '$(') ((depth++)) ;;
            ')' | '$)') ((depth--)) ;;
            *) ;;
            esac
          else
            names_arithmetic_env "${words[ai]}" && refuse "${SETTINGS_ENV_MSG}"
          fi
          ai=$((ai + 1))
        done
        ai=$((ai - 1))
      fi
    elif [[ "${words[ai]}" == *"${expansion_open}"* ]]; then
      names_arithmetic_env "${words[ai]#*"${expansion_open}"}" && refuse "${SETTINGS_ENV_MSG}"
    fi
    # Inside `[[ ]]` both operands of a number test are arithmetic:
    # `[[ x=HOME=1 -eq 1 ]]` sets HOME (#581). Elsewhere the same letters are
    # options (`ls -lt $HOME`, `perl -ne`), so the operands are read only once
    # a `[[` has been seen. No `]]` clears that, so a nested test cannot end
    # the reading early; a later `[ ]` or option is over-refused.
    case "${words[ai]}" in
    '[[') double_bracket=1 ;;
    -eq | -ne | -lt | -le | -gt | -ge)
      ((double_bracket)) || continue
      check_number_operand $((ai - 1)) -1
      check_number_operand $((ai + 1)) 1
      ;;
    *) ;;
    esac
  done
}
check_arithmetic_names

# The text from `ai` up to the `$2` that closes a `$1` already read, nested
# pairs counted, into `span`; `ai` is left on the closing character, or past
# the end when nothing closes it.
arithmetic_span() {
  local ch depth=1
  span=''
  while ((ai < ${#command_string})); do
    ch="${command_string:ai:1}"
    if [[ "${ch}" == "$1" ]]; then
      ((depth++))
    elif [[ "${ch}" == "$2" ]]; then
      ((--depth)) || break
    fi
    span+="${ch}"
    ((ai++))
  done
}

# Reads the subscript that starts at `ai` and refuses it when it assigns a
# guarded variable. A `[` with no `]` anywhere after it (`grep -F 'argv['`) is
# not a subscript: `ai` goes back to the `[`'s side so the scan resumes there.
# One that only fails to balance (`a[HOME=7${y#[}]=x`) is still read.
check_subscript() {
  local start=${ai}
  arithmetic_span '[' ']'
  if ((ai >= ${#command_string})) && [[ "${span}" != *']'* ]]; then
    ai=$((start - 1))
    return 0
  fi
  subscript_assigns_env "${span}" && refuse "${SETTINGS_ENV_MSG}"
  return 0
}

# Whether the text of a subscript, quote marks dropped, names a guarded
# variable and holds an operator that can store into it (`=` in any of its
# forms, `++`, `--`). A subscript that only reads one, such as
# `ENVIRON["HOME"]` in an awk program or `os.environ["PATH"]` in python,
# changes nothing and passes.
subscript_assigns_env() {
  local text="${1//[\'\"\\]/}"
  names_arithmetic_env "${text}" && [[ "${text}" == *[=]* || "${text}" == *++* || "${text}" == *--* ]]
}

# Bash also reads as arithmetic, beside `$(( ))` and `(( ))`, the legacy
# `$[ ]`, an array subscript (`a[HOME=7]=x`, `${a[HOME=7]}`, `{a[HOME=7]}>f`,
# #583), including one that starts an element of a `NAME=( )` or `NAME+=( )`
# list (`a=([HOME=7]=x)`), and the offset and length of a substring
# (`${x:HOME=1}`, `${x:0:HOME=1}`, `${!y:HOME=1}`, `${-:HOME=1}`), and each can
# assign a variable it names (#581). They are read off the string as typed, up
# to the bracket that closes them with nested brackets counted, so a space
# inside does not end them. A `${x:-w}`, `${x:=w}`, `${x:?w}` or `${x:+w}` is
# a default value, not a substring, and is not read:
# `${XDG_CONFIG_HOME:-$HOME/.config}` passes. Quote marks are not followed, so
# the same text inside single quotes is refused too, which only over-refuses;
# they are dropped before the test.
check_arithmetic_text() {
  local ai ch prev='' span list_depth=0
  for ((ai = 0; ai < ${#command_string}; ai++)); do
    ch="${command_string:ai:1}"
    if ((list_depth)); then
      case "${ch}" in
      '(') ((list_depth++)) ;;
      ')') ((list_depth--)) ;;
      *) ;;
      esac
    elif [[ "${ch}" == '(' && "${prev}" == '=' ]]; then
      list_depth=1
    fi
    if [[ "${ch}" == '[' ]] && { [[ "${prev}" == [A-Za-z0-9_\$] ]] ||
      { ((list_depth)) && [[ "${prev}" == [\(\ $'\t\n'] ]]; }; }; then
      ((ai++))
      check_subscript
    elif [[ "${ch}" == '{' && "${prev}" == '$' ]] &&
      [[ "${command_string:ai+1}" =~ ^!?([A-Za-z_][A-Za-z0-9_]*|[0-9]+|[-@*#?\$!]) ]]; then
      # Onto the last character of the name, then past a subscript, nested
      # brackets counted, to the colon that starts an offset.
      ai=$((ai + ${#BASH_REMATCH[0]}))
      if [[ "${command_string:ai+1:1}" == '[' ]]; then
        ai=$((ai + 2))
        check_subscript
      fi
      # The span starts on the character before the colon, the name's last
      # or the subscript's `]`, which can name no guarded variable.
      if [[ "${command_string:ai+1:2}" =~ ^:[^-=?+] ]]; then
        arithmetic_span '{' '}'
        names_arithmetic_env "${span//[\'\"\\]/}" && refuse "${SETTINGS_ENV_MSG}"
      fi
    fi
    prev="${ch}"
  done
}
check_arithmetic_text

segment_words=()
for ((idx = 0; idx < ${#words[@]}; idx++)); do
  case "${kinds[idx]}" in
  sep)
    check_settings_env_segment "${segment_words[@]}"
    segment_words=()
    ;;
  word) segment_words+=("${words[idx]}") ;;
  *) ;;
  esac
done
check_settings_env_segment "${segment_words[@]}"

# The whole string with quoting removed, for the one test that is a substring
# match rather than a word: the shell removes quotes and backslashes on the
# way to git, so `--no-'index'` and `--no-\index` both reach it as
# `--no-index`.
normalized="${command_string//[\'\"\\]/}"

case "${normalized}" in
*--no-index*) refuse "${DIFF_MSG}" ;;
*) ;;
esac

seen_git=0
in_git=0
in_diff=0
operands=0
unresolved=0
after_dashdash=0
skip_git_option_value=0
in_shellcheck=0
skip_shellcheck_option_value=0
diff_relocated=0 # a git global option has moved this invocation's own paths
repo_relocated=0 # a git global option may select a different repository
# `cd`'s effect here is scoped the way bash itself scopes it: a `(...)`
# subshell's or a `$(...)`/backtick substitution's own `cd` cannot reach
# the shell around it, so `worktree_stack` saves `worktree_moved` at each
# `(`/`$(` and restores it at the matching `)`/`$)`, the way MOVED_MSG's
# doc comment on path_inside_worktree() already promises for "the scans
# below" (review on aurora-zfs-simple#223).
worktree_moved="${session_moved}"
worktree_stack=()
worktree_in_backtick=0

for ((idx = 0; idx < ${#words[@]}; idx++)); do
  word="${words[idx]}"
  kind="${kinds[idx]}"
  if ((${moves_dir[idx]:-0})); then
    if ((${cd_stays_inside[idx]:-0})); then
      ((worktree_moved)) || worktree_moved=1
    else
      worktree_moved=2
    fi
  fi
  # Checked before the command-boundary case below, because a backtick is one
  # of the separators and that case consumes it.
  #
  # Every test in this scan reads the word as typed, and bash rewrites the
  # words before git receives them. A brace makes one word into two, so
  # `git diff {/dev/null,./cosign.key}` is a single operand here and two
  # operands at git -- one short of the refusal. A brace inside a flag name
  # makes the flag unrecognizable here and whole at git: `--outpu{t,t}=FILE`
  # arrives as `--output=FILE`. `$'\x74'` does the same by another route, and
  # `$(...)`, `${x}`, `$x` and a backtick each supply words this scan never
  # saw. Four characters rebuild both refusals.
  #
  # They are refused rather than expanded. Correct expansion means
  # reimplementing bash in a hook -- nesting, `{1..9}` sequences, quoting,
  # word splitting on $IFS -- and a half-right expansion is a gate that
  # disagrees with the shell in some other direction. A refusal cannot be
  # half-right, and a git argument built at runtime was already outside what
  # this hook can vouch for, so refusing it turns a silent pass into a
  # visible refusal. It is not every brace, though: bash leaves a brace alone
  # unless a comma or a `..` range sits inside it, and git's own `@{...}`
  # revision syntax -- `HEAD@{1}`, `main@{upstream}`, `@{-1}`,
  # `@{2.days.ago}` -- is spelled with exactly that literal form. Refusing it
  # blocks the ordinary diff against the previous commit for no gain, so the
  # brace test is `brace_would_expand`: a comma or `..` somewhere after a
  # `{` and before a `}`, which every expansion bash performs must have, and
  # nothing bash would leave alone needs. That test ran above, on the words
  # as typed, because the words here have had their quotes removed and a
  # quote is what keeps `{a';',b}` one word. `$` and a backtick stay refused
  # here: neither has a literal form git relies on.
  #
  # The brace test is scoped to the git invocation's own words (see
  # `raw_in_git` above), so `jq '{a:1}'` is untouched before, after, or
  # without a git command in the same string. The `$` and backtick test here
  # is scoped to `in_git`, the same latch `--output` uses, which holds to the
  # end of the string: `awk '{print $1}'` is untouched in a command string
  # that never invokes git, and refused after one that does.
  # A brace or a `$` *before* the first `git` word is not checked and does not
  # need to be: the allow rules in .claude/settings.json match a literal
  # `git diff`/`git log` prefix, so an invocation assembled out of expansions
  # (`{git,:} diff ...`, `g{i,i}t diff ...`, `$GIT diff ...`) matches no allow
  # rule and prompts on its own. The `$(` and `$)` separators are the
  # split's own names for a substitution's edges, not words; the `$` word
  # that opened the substitution was refused on its own.
  if ((in_git)) && [[ "${kind}" != sep || "${word}" == '`' ]]; then
    case "${word}" in
    *['$`']*) refuse "${EXPAND_MSG}" ;;
    *) ;;
    esac
  fi

  if [[ "${kind}" == sep ]]; then
    # The operand scan starts over at each command boundary. `in_git` does not:
    # it latches for the rest of the command string, so an `--output` in any
    # later command of the same string -- `git log --grep=a|b
    # --output=cosign.pub -1` is `git log --grep=a` piped into `b --output=...`
    # -- is refused rather than handed back unwatched. The cost is refusing an
    # `--output` that belongs to some later non-git command; the alternative
    # is a bypass spelled with one pipe.
    # shellcheck disable=SC2016 # the literal `$(` is the separator's name
    if [[ "${words[idx]}" == '$(' || "${words[idx]}" == '(' ]]; then
      worktree_stack+=("${worktree_moved}")
    elif [[ -n "${paren_opens[idx]:-}" ]] && ((${#worktree_stack[@]})); then
      worktree_moved="${worktree_stack[-1]}"
      unset 'worktree_stack[-1]'
    elif [[ "${words[idx]}" == '`' ]]; then
      if ((worktree_in_backtick)); then
        worktree_in_backtick=0
        if ((${#worktree_stack[@]})); then
          worktree_moved="${worktree_stack[-1]}"
          unset 'worktree_stack[-1]'
        fi
      else
        worktree_in_backtick=1
        worktree_stack+=("${worktree_moved}")
      fi
    fi
    seen_git=0
    in_diff=0
    skip_git_option_value=0
    # A git global option belongs to the invocation it was written in, not to
    # a later one: `git -C sub status; git diff a b` is two commands.
    diff_relocated=0
    repo_relocated=0
    # Unlike `in_git`, this does not latch past a command boundary. The
    # refusal below is about one command's own operands, so a path belonging
    # to some later command of the string is not its business.
    in_shellcheck=0
    skip_shellcheck_option_value=0
    continue
  fi

  # The target of a redirection is the shell's, not git's: `git diff HEAD
  # 2>&1` has one operand, and the `1` is neither a revision nor a path. The
  # targets the shell would open for writing were refused above, `git diff
  # HEAD > $f` among them, before the `$` test could see it.
  [[ "${kind}" == target ]] && continue

  # Scoped to the git invocation as a whole, and checked before anything below
  # skips a dash-prefixed word: the write primitive belongs to the
  # diff-generation machinery rather than to one subcommand, so `git log -p
  # --output=FILE` and `git show --output=FILE` reach it without the word
  # `diff` appearing anywhere. `--output=x` and a bare `--output` (the space
  # form, whose path is the next word) are the two spellings; the pattern is
  # anchored so `--output-indicator-new=%` does not match it.
  #
  # This is deliberately wider than the allow list: a `git commit -m` whose
  # message happens to contain the word --output is refused too. That costs a
  # rephrased commit message; the alternative is a list of which git
  # subcommands accept the flag, and the subcommand this hook forgot is the
  # hole.
  if ((in_git)); then
    case "${word}" in
    --output | --output=*) refuse "${OUT_MSG}" ;;
    *) ;;
    esac
  fi

  # The operand scan for the other allow-listed command that opens a file it
  # is pointed at. Everything here is refused by default: a word this does not
  # recognise as an option is treated as a path and checked, so an option
  # forgotten here costs a refused lint run rather than an unwatched read.
  if ((in_shellcheck)); then
    if ((skip_shellcheck_option_value)); then
      skip_shellcheck_option_value=0
      continue
    fi
    case "${word}" in
    # The eight short options that take a value, and the long options in the
    # space spelling Haskell's getOpt accepts (`--shell bash`). The attached
    # spellings (`-sbash`, `--shell=bash`) need no entry: they are one
    # dash-prefixed word and fall through to the catch-all below.
    #
    # `--rcfile` is deliberately absent, so the path in its space spelling is
    # checked like any other operand. It is not a read primitive of its own --
    # a malformed rc file draws SC1134, which names the file and the line
    # number but prints no line from it -- and an rc file outside the tree is
    # not something a lint run here needs, so the refusal costs nothing. The
    # attached spelling `--rcfile=PATH` is one dash-prefixed word and is not
    # checked, which is the same conclusion reached the other way round.
    #
    # `-C` is absent too, because its argument is optional and must be
    # attached -- shellcheck reads `-C always` as the flag plus a file named
    # `always`, and so does this.
    -i | -e | -f | -o | -P | -s | -S | -W | \
      --include | --exclude | --format | --enable | --source-path | \
      --shell | --severity | --wiki-link-count)
      skip_shellcheck_option_value=1
      continue
      ;;
    # Stdin, not a file on disk.
    -) continue ;;
    # --check-sourced makes shellcheck print lines from the files a `source`
    # directive pulls in, which no operand names (see SHELLCHECK_SOURCED_MSG).
    # Haskell's getOpt accepts any unambiguous prefix of a long option, and
    # `--c` is ambiguous with --color, so `--ch` is the shortest spelling that
    # reaches it; `--ch*` also covers the attached `--check-sourced=...` form.
    --ch*) refuse "${SHELLCHECK_SOURCED_MSG}" ;;
    --*) continue ;;
    # A short cluster is read letter by letter the way getOpt reads it: `a`
    # is the flag wherever it stands until a value-taking letter consumes the
    # rest of the word, so `-xa` refuses and `-sa` (shell `a`) does not.
    -?*)
      sc_cluster="${word#-}"
      for ((sc_i = 0; sc_i < ${#sc_cluster}; sc_i++)); do
        case "${sc_cluster:sc_i:1}" in
        a) refuse "${SHELLCHECK_SOURCED_MSG}" ;;
        i | e | f | o | P | s | S | W) break ;;
        *) ;;
        esac
      done
      continue
      ;;
    *) ;;
    esac
    # A moved working directory makes every operand undecidable rather than
    # outside, and the message that names the `cd` is the one to act on.
    ((worktree_moved)) && refuse "${MOVED_MSG}"
    if ! path_inside_worktree "${word}" || denied_read_shape "${word}"; then
      refuse "${SHELLCHECK_MSG}"
    fi
    continue
  fi

  if ((in_diff)); then
    if [[ "${word}" == "--" ]]; then
      if ((operands > 0)); then
        # A revision or path already stopped git's scan, so what follows is a
        # pathspec resolved against the repository, never a plain file.
        seen_git=0
        in_diff=0
      else
        # Nothing preceded the `--`: git consumes it and applies the
        # two-operand test to the words after it. Count those instead.
        after_dashdash=1
      fi
      continue
    fi
    if ((after_dashdash)); then
      # Git does not parse options here: `-x` after `--` is a path named -x.
      ((operands++))
      { ((diff_relocated)) || ! path_inside_worktree "${word}"; } && unresolved=1
      if ((operands >= 2 && unresolved)); then
        ((diff_relocated || worktree_moved)) && refuse "${MOVED_MSG}"
        refuse "${DIFF_MSG}"
      fi
      continue
    fi
    # `-` is not an option here. Git diff reads it as the stdin operand and
    # counts it toward the same two-operand test, so `git diff ./cosign.key -`
    # prints the file with one flagless operand and one dash -- while a scan
    # that skips every dash-prefixed word sees a single operand and never
    # reaches the refusal. It is the one word git treats as an operand and a
    # loop like this one would treat as an option: every other `-x` is a flag
    # git would reject if it were not one.
    [[ "${word}" == -* && "${word}" != "-" ]] && continue
    ((operands++))
    # `rev-parse` runs in this checkout, which is the repository git was
    # pointed away from, so its answer is about the wrong revisions once a
    # relocating option has been seen.
    { ((diff_relocated)) ||
      ! git rev-parse --verify --quiet "${word}^{commit}" >/dev/null 2>&1; } && unresolved=1
    if ((operands >= 2 && unresolved)); then
      ((diff_relocated || worktree_moved)) && refuse "${MOVED_MSG}"
      refuse "${DIFF_MSG}"
    fi
    continue
  fi

  if ((seen_git)); then
    if ((skip_git_option_value)); then
      # The value half of a two-token git global option. Without this the
      # directory or setting is read as the subcommand, git is forgotten, and
      # the operand scan never starts at all: `git -C / diff /dev/null
      # ./cosign.key` would go through uninspected -- and `/` is not a
      # repository, so git implies --no-index there and prints the file by a
      # second route. No allow rule matches that spelling today, so it prompts
      # -- but a gate whose coverage depends on an allow rule's exact prefix is
      # one allow-list edit from silence.
      skip_git_option_value=0
      continue
    fi
    case "${word}" in
    # The third primitive, beside the read and the write: a git-level option
    # that hands git a setting or a program to load. `git -c
    # diff.external=prog diff HEAD~1` runs prog once per changed path, and
    # `git --config-env=diff.external=VAR diff HEAD~1` reaches the same driver
    # with the value held in a variable -- both verified against a real
    # program in a throwaway repository. That is the code execution the
    # leading `GIT_EXTERNAL_DIFF=prog` spelling is refused for, written as an
    # option instead of as an environment, and `-c` was on the skip list below
    # so its value went by as a word the scan stepped over.
    #
    # Refused here, in the words between `git` and its subcommand, rather than
    # in the `in_git` latch that `--output` uses: `-c` is only the config
    # option in this position -- after a subcommand it is git's combined-diff
    # flag (`git show -c`) -- and a latch that held to the end of the string
    # would refuse the `-c` of `bash -c` in a later command of it.
    # `--exec-path`, `--upload-pack` and `--receive-pack` name a program
    # outright; no allow-listed subcommand reaches the last two today, and
    # they are refused with the family rather than left for the rule that adds
    # one.
    # `--git-dir` and `--bare` (`--git-dir=.`) name the repository whose
    # config git loads, for every subcommand and not only `diff`: the
    # settings env's safe.bareRepository=explicit refuses a bare repository
    # git discovers, and naming one is what makes it explicit, so
    # `git --git-dir=evil log -p` still ran a textconv program committed into
    # a branch. `--bare` after a subcommand (`git init --bare`) is that
    # subcommand's own flag and never reaches this scan.
    -c | --config-env | --config-env=* | --exec-path | --exec-path=* | \
      --upload-pack | --upload-pack=* | --receive-pack | --receive-pack=* | \
      --git-dir | --git-dir=* | --bare)
      refuse "${GIT_CONFIG_MSG}"
      ;;
    # `--shallow-file FILE` is read as the shallow list before the subcommand
    # runs, and git's parse error quotes the line it cannot read.
    --shallow-file | --shallow-file=*)
      refuse "${SHALLOW_FILE_MSG}"
      ;;
    # The options that move the paths this invocation opens. They do not move
    # the shell's directory, so they are kept apart from `worktree_moved`.
    # git loads config from the repository it is pointed at before it reads
    # a single operand: `diff.external` there runs once per changed path
    # whether the invocation names zero, one or two of them, the same
    # program the leading `GIT_EXTERNAL_DIFF=` and `-c diff.external=`
    # spellings are refused for. Waiting for the two-operand plain-file
    # mode to also decide this left `git -C /tmp/evil diff HEAD~1` --  one
    # operand, which cannot reach that mode -- to load and run that
    # program from a repository this gate never looked at. So the whole
    # invocation is refused as soon as `diff` is reached, not only once its
    # operands turn out unresolved; `path_inside_worktree` and the
    # two-operand test below still run for a plain relocation-free
    # `git diff` that later turns out unresolved some other way.
    -C | --work-tree | --namespace | --super-prefix | --attr-source)
      [[ "${word}" == --attr-source ]] || repo_relocated=1
      diff_relocated=1
      skip_git_option_value=1
      continue
      ;;
    --work-tree=* | --namespace=* | --super-prefix=* | --attr-source=*)
      [[ "${word}" == --attr-source=* ]] || repo_relocated=1
      diff_relocated=1
      continue
      ;;
    *) ;;
    esac
    # git-level options such as --no-pager sit between `git` and the subcommand.
    [[ "${word}" == -* ]] && continue
    # Git may load executable settings from a different repository even when
    # no file operands are present. So these subcommands are refused after a
    # `cd` in the string, in a session already in another directory
    # (`session_moved`), and after a git option that relocates them.
    case "${word}" in
    diff)
      ((diff_relocated || worktree_moved)) && refuse "${MOVED_MSG}"
      ;;
    log | show | status | ls-files)
      ((repo_relocated || worktree_moved > 1)) && refuse "${MOVED_MSG}"
      ;;
    *) ;;
    esac
    if [[ "${word}" == "diff" ]]; then
      in_diff=1
      operands=0
      unresolved=0
      after_dashdash=0
      continue
    fi
    seen_git=0
  fi

  if [[ "${word}" == "git" ]]; then
    seen_git=1
    in_git=1
  fi

  # The bare word, for the same reason the `git` latch above matches the bare
  # word: .claude/settings.json allows the literal `shellcheck` prefix, so
  # `/usr/bin/shellcheck ...` matches no allow rule and prompts on its own
  # account. Position is not required either -- `SHELLCHECK_OPTS=... shellcheck
  # ./.env` puts the word second -- and the cost of that is an outside path
  # named after the word in some command that is not shellcheck at all
  # (`echo shellcheck /etc/passwd`), refused where it would otherwise have
  # prompted.
  if [[ "${word}" == "shellcheck" ]]; then
    in_shellcheck=1
    skip_shellcheck_option_value=0
  fi
done

# A gated command behind a program this gate neither checks nor steps over
# (#421). Every scan above reads a gated command where it stands as a name:
# first in its command, or behind a wrapper the name scan steps over. No list
# of programs that run their arguments is complete, though. `setarch x86_64
# gh pr view 1 --json number --jq env` runs gh with the words after it and
# printed GH_TOKEN, `strace -o /dev/null gh pr view 1 --json number -q '$ENV'`
# did the same, and `script -qc 'git diff /dev/null ./.env' /dev/null` hands
# the quoted string to a shell and printed `.env` -- `prlimit`, `setpriv`,
# `nsenter` and `sh -c '...'` are the same shape. No allow row covers such a
# program, so Claude Code prompts for it in the default mode, but bypass and
# auto modes prompt for nothing, and this gate is then the only thing in the
# way.
#
# So behind such a program each later word where a gated command starts is
# read as a command of its own, from there to the end of the command, and so
# is each command string a later word carries: the word itself when it holds
# more than one word of its own (`sh -c '...'`), the value after a long
# option's `=` (`--command='...'`), and every tail of a short-option cluster
# (`script -qc'...'`). Each is read by running this hook on it, so it is held
# to every rule above, and the program is refused when that command would be
# refused standing alone. A command that passes alone still passes
# (`setarch x86_64 git diff HEAD`, `bash -c 'echo hi'`).
#
# A command whose name is git or another gated command (bash aside, whose
# `-c` takes a command string) is read by the scans above and not here. A
# program that prints or matches its arguments and never runs them is not
# read -- echo, printf, grep and rg, typed as the bare name or under
# /usr/bin or /bin -- so `grep -rn 'git diff --no-index' docs` is left alone;
# rg's `--pre` runs a program on each file it searches, never a command line.
# The exception is echo and printf when a shell in the same string takes its
# program from text (`echo '...' | sh`): what they print is then read.
# Both skips hold only when no wrapper stands in front: behind one, every
# word is a possible name and the first of them may be the wrapper's own
# argument (`flock echo watch -n1 '...'` takes `echo` for its lock file and
# runs watch, which hands the string to a shell), so a wrapped command is
# read whatever its first word is.
# Reading again is bounded by the budget at the top of this file.
# shellcheck disable=SC2016 # the backticks quote command spellings for the reader
UNLISTED_PROGRAM_MSG='blocked: a program this gate neither checks nor steps over runs a command that is refused when it stands alone. `setarch x86_64 gh pr view 1 --json number --jq env` runs gh with the words after it and printed GH_TOKEN, and `script -qc '"'"'git diff /dev/null ./.env'"'"' /dev/null` hands the quoted string to a shell and printed .env; strace, prlimit, setpriv and sh -c are the same shape. No allow rule covers such a program, so Claude Code prompts for it in the default mode, but bypass and auto modes prompt for nothing, so the command it runs is read here as though it stood alone. Run that command on its own instead.'

# shellcheck disable=SC2016 # the backticks quote command spellings for the reader
TEXT_ESCAPE_MSG='blocked: a shell in this string reads its commands as text, and echo or printf here prints something this gate cannot work out: an escape that makes a character from a code (`\160`, `\x70`), ends the output (`\c`) or makes a control character other than a new line or a tab, or a printf conversion other than %s, %b and %%. `printf '"'"'git log --out\160ut=FILE\n'"'"' | sh` writes FILE while no word typed here says --output. Which pipe leads to the shell is not traced, so this holds for every echo and printf in such a string. Spell the text out, or run the command on its own.'

ARGUMENT_ONLY_PROGRAMS=(echo printf grep egrep fgrep rg)

# The first word of every gated command: git, and the first word of each
# GATED_PREFIXES row.
GATED_FIRST_WORDS=(git)
for prefix in "${GATED_PREFIXES[@]}"; do
  GATED_FIRST_WORDS+=("${prefix%% *}")
done

# Whether a word names one of them, as itself or as a path whose last
# component is one (`/usr/bin/gh`).
names_gated_command() {
  local first
  for first in "${GATED_FIRST_WORDS[@]}"; do
    [[ "$1" == "${first}" || "$1" == */"${first##*/}" ]] && return 0
  done
  return 1
}

# Whether a command string names one of them, so that reading it could
# refuse anything: a string that names none is not read. Every character that
# cannot be part of a name counts as a boundary, a quote mark included, so
# `sh -c "git diff ..."` inside another string is still found. The shell the
# string is handed to removes quotes and backslashes and expands braces
# before it looks a name up, so `sh -c 'g""it diff /dev/null ./.env'`, `g\it`,
# `g$""it` and `g{,}it` all run git: the string is read a second time with
# those characters taken out, and a word holding a glob character is matched
# as the pattern it is (`/usr/bin/g?t`). Read alone, each of these is refused
# like any other git invocation. So is an extglob pattern that matches one
# (`/usr/bin/g@(i)t`, `/usr/bin/@(x |gi)t`), read as one word up to the
# whitespace around it outside its parentheses. A name built from a variable (`G=gi; ${G}t`) is not found here.
#
# A string holding a backslash-newline is also read with each such pair
# removed. The shell the string is handed to drops a `\<newline>` outside
# single quotes before it reads a word, so `bash -c 'gi\<newline>t diff ...'`
# runs git while neither `gi` nor `t` is a gated name; the single quotes
# around the string kept the pair from the join this hook makes of the
# command it was given. The joined reading only decides whether the string is
# read alone, and that reading joins the pair the way the shell does, so it
# can only add a refusal.
mentions_gated_command() {
  if [[ "$1" == *$'\\\n'* ]]; then
    mentions_gated_command "${1//$'\\\n'/}" && return 0
  fi
  local spelled="${1//[\"\'\\\$\{\},]/}" text first word
  local -a globbed
  if [[ "${spelled}" == *[@+!?*]'('* ]]; then
    extglob_words "${spelled}"
    for word in "${extglob_found[@]}"; do
      glob_is_nameless "${word##*/}" && continue
      for first in "${GATED_FIRST_WORDS[@]}"; do
        # shellcheck disable=SC2053 # the word is matched as a pattern on purpose
        [[ "${first##*/}" == ${word##*/} ]] && return 0
      done
    done
  fi
  text=" ${1//[^A-Za-z0-9_.\/-]/ } ${spelled//[^A-Za-z0-9_.\/-]/ } "
  read -r -a globbed <<<"${spelled//[^A-Za-z0-9_.\/*?\[\]-]/ }"
  for first in "${GATED_FIRST_WORDS[@]}"; do
    [[ "${text}" == *[' /']"${first##*/}"' '* ]] && return 0
    for word in "${globbed[@]}"; do
      # shellcheck disable=SC2053 # the word is matched as a pattern on purpose
      [[ "${word}" == *[*?[]* && "${first##*/}" == ${word##*/} ]] && return 0
    done
  done
  return 1
}

# The words of a string that hold an extglob pattern, into `extglob_found`,
# each cut where bash would end it: at whitespace or an operator outside the
# pattern's parentheses, not inside them.
extglob_words() {
  local text="$1" k ch depth=0 word=''
  extglob_found=()
  for ((k = 0; k < ${#text}; k++)); do
    ch="${text:k:1}"
    if ((depth)); then
      word+="${ch}"
      if [[ "${ch}" == '(' ]]; then
        depth=$((depth + 1))
      elif [[ "${ch}" == ')' ]]; then
        depth=$((depth - 1))
      fi
      continue
    fi
    case "${ch}" in
    [$' \t\n;&<>`=|'])
      [[ "${word}" == *[@+!?*]'('* ]] && extglob_found+=("${word}")
      word=''
      ;;
    '(')
      [[ "${word}" == *[@+!?*] ]] && depth=1
      word+="${ch}"
      ;;
    *) word+="${ch}" ;;
    esac
  done
  [[ "${word}" == *[@+!?*]'('* ]] && extglob_found+=("${word}")
  return 0
}

# Whether a glob spells no letter of a name: `*`, `!(foo)`. That is a list
# of files, not a name someone typed. The letters inside a `!(...)` are the
# names it excludes, so they do not count.
glob_is_nameless() {
  local text="$1"
  while [[ "${text}" =~ ^(.*)'!('[^\(\)]*')'(.*)$ ]]; do
    text="${BASH_REMATCH[1]}${BASH_REMATCH[2]}"
  done
  [[ -z "${text//[*?[\]@+()|]/}" ]]
}

# Whether a word, as typed, is one the shell turns into a gated name only by
# expanding it: a brace group (`{git,diff}` is `git diff`) or a glob
# (`/usr/bin/g?t` is `/usr/bin/git`). Sets `expansions` to each reading the
# shell can make of it, so the command is read from there as the shell will
# run it: `ls /usr/bin/g*` reads `git` alone, which passes, rather than a
# glob in command position, which is refused. A glob with no `/` matches
# files in the working directory, and the agent makes those: after
# `touch git`, `setarch x86_64 g?t diff /dev/null ./.env` ran git and printed
# the file (#429). So it is read too, but only when bash would expand it, so
# a quoted `find . -name '*.sh'` or `grep '*'` is not read as a command.
expands_to_gated_command() {
  local spelled="${1//[\"\'\\\$]/}" first text
  local -a parts
  expansions=()
  if [[ "$1" == *"{"* ]]; then
    for text in "${spelled//[\{\},]/}" "${spelled//[\{\},]/ }"; do
      read -r -a parts <<<"${text}"
      ((${#parts[@]})) && names_gated_command "${parts[0]}" && expansions+=("${parts[*]}")
    done
  fi
  if [[ "$1" == */* && "$1" == *[*?[]* ]] || word_bash_would_rewrite "$1"; then
    for first in "${GATED_FIRST_WORDS[@]}"; do
      # shellcheck disable=SC2053 # the word is matched as a pattern on purpose
      [[ "${first##*/}" == ${spelled##*/} && " ${expansions[*]} " != *" ${first} "* ]] &&
        expansions+=("${first}")
    done
  fi
  ((${#expansions[@]}))
}

# Runs this hook on `$1` as a command of its own, and refuses with its reason
# when it refuses; any exit but 0 is a refusal, so a reading that fails
# refuses too.
refuse_if_refused_alone() {
  local program="$1" inner="$2" reason status
  reason="$(jq -nc --arg c "${inner}" --arg d "${session_cwd}" '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d}' |
    CLAUDE_PROJECT_DIR="${PWD}" "${BASH:-bash}" "${GATE_SELF}" "${GATE_MODE[@]}" 2>&1 >/dev/null)"
  status=$?
  ((status == 0)) && return 0
  refuse "${UNLISTED_PROGRAM_MSG} Here ${program} runs \`${inner}\`, and on its own that command is refused: ${reason:-the reading exited ${status}}"
}

# The text `open_heredocs` had read as plain text, read with its quotes. Text
# with no quote mark reads the same both ways.
for text in "${heredoc_rereads[@]}"; do
  [[ "${text}" == *[\'\"]* ]] || continue
  reason="$(jq -nc --arg c "${text}" --arg d "${session_cwd}" '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d}' |
    CLAUDE_PROJECT_DIR="${PWD}" "${BASH:-bash}" "${GATE_SELF}" "${GATE_MODE[@]}" 2>&1 >/dev/null)" ||
    refuse "${reason:-blocked: reading the text after a here-document failed}"
done

# A command substitution inside double quotes runs as surely as one outside
# them: `echo "$(git log --output=x -1)"` and `x="$(git log --output=x -1)"`
# write x, and `x="$(cd /tmp && git log -p -1)"` runs git in /tmp. The split
# above keeps a double-quoted string one word, so no scan reads the command
# inside it. When a `$(` or a backtick stands inside double quotes, the
# string is read again with the text of each double-quoted string put in
# single quotes and each substitution in it left outside them, where it is a
# nested command the scans above read like any other, a `cd` before it
# included: `echo "it's $(cmd)"` is read as `echo 'it'\''s '$(cmd)''`. Inside
# a substitution the shell's own quoting applies again, a here-document body
# is copied as it stands, and a comment is copied to the end of its line.
# The reading runs only when the text of those substitutions names a gated
# command, and the body of a here-document fed to `cat` is text, not part of
# that test, so `--body "$(cat <<'EOF' ... EOF)"` is not read again for the
# words of the message in it. That holds only for that exact shape: the sub
# is `cat` alone up to the `<<` (not `cat x` then `sh <<'EOF'` on the next
# line), and the rest of that line is the quoted delimiter alone (bash
# expands `$(...)` in the body of an unquoted one, and `| sh`, `> >(sh)` or
# `>x.sh` hand the body on).
#
# The characters a backslash escapes inside double quotes, the delimiter
# word after `<<`, quotes stripped, and the two halves of that exact shape.
RQ_ESCAPED=$'$`"\\\n'
RQ_DELIM_RE=$'^-?[ \t]*[\'"]?([^ \t\n;&|<>()\'"]+)'
RQ_CAT_HEAD_RE=$'^[ \t]*cat[ \t]*$'
RQ_QUOTED_LINE_RE=$'^-?[ \t]*(\'[^\']+\'|"[^"]+")[ \t]*$'
rq_out=''
rq_states=(top) # top, single, dq, sub (a `$(` in double quotes) or tick
rq_depths=(0)   # the open `(` inside each sub
rq_cats=()      # 1 for each sub whose command is `cat`
rq_starts=()    # where each sub's text starts
rq_delims=()    # here-documents whose body starts at the next newline
rq_hd_safe=()   # 1 for each of those whose body is only text
rq_live=''      # what the subs and ticks run, `cat` bodies left out
quoted_substitution=0
# shellcheck disable=SC2016 # the literal `$(` is the opener searched for
for ((rq_pos = 0; rq_pos < ${#command_string}; rq_pos++)); do
  rq_ch="${command_string:rq_pos:1}"
  rq_two="${command_string:rq_pos:2}"
  rq_state="${rq_states[-1]}"
  rq_len=${#rq_out}
  case "${rq_state}" in
  single)
    rq_out+="${rq_ch}"
    [[ "${rq_ch}" == "'" ]] && unset 'rq_states[-1]'
    ;;
  dq)
    if [[ "${rq_ch}" == $'\\' && -n "${command_string:rq_pos+1:1}" && "${RQ_ESCAPED}" == *"${command_string:rq_pos+1:1}"* ]]; then
      ((rq_pos++))
      [[ "${command_string:rq_pos:1}" == $'\n' ]] || rq_out+="${command_string:rq_pos:1}"
    elif [[ "${rq_ch}" == '"' ]]; then
      rq_out+="'"
      unset 'rq_states[-1]'
    elif [[ "${rq_ch}" == "'" ]]; then
      rq_out+="'\\''"
    elif [[ "${rq_two}" == '$(' ]]; then
      quoted_substitution=1
      rq_out+="'\$("
      ((rq_pos++))
      rq_states+=(sub)
      rq_depths+=(0)
      rq_cat=0
      [[ "${command_string:rq_pos+1}" =~ ^[[:space:]]*cat[[:space:]] ]] && rq_cat=1
      rq_cats+=("${rq_cat}")
      rq_starts+=("$((rq_pos + 1))")
    elif [[ "${rq_ch}" == '`' ]]; then
      quoted_substitution=1
      rq_out+="'\`"
      rq_states+=(tick)
    else
      rq_out+="${rq_ch}"
    fi
    ;;
  tick)
    if [[ "${rq_ch}" == $'\\' ]]; then
      rq_out+="${rq_two}"
      ((rq_pos++))
    elif [[ "${rq_ch}" == '`' ]]; then
      rq_out+="\`'"
      unset 'rq_states[-1]'
    else
      rq_out+="${rq_ch}"
    fi
    ;;
  *)
    if [[ "${rq_ch}" == $'\\' ]]; then
      rq_out+="${rq_two}"
      ((rq_pos++))
    elif [[ "${rq_ch}" == "'" ]]; then
      rq_out+="'"
      rq_states+=(single)
    elif [[ "${rq_ch}" == '"' ]]; then
      rq_out+="'"
      rq_states+=(dq)
    elif [[ "${rq_ch}" == '#' && ("${rq_pos}" == 0 || "${command_string:rq_pos-1:1}" == [$' \t\n;&|()']) ]]; then
      rq_line="${command_string:rq_pos}"
      rq_line="${rq_line%%$'\n'*}"
      rq_out+="${rq_line}"
      ((rq_pos += ${#rq_line} - 1))
    elif [[ "${rq_two}" == '<<' && "${command_string:rq_pos:3}" != '<<<' ]]; then
      if [[ "${command_string:rq_pos+2}" =~ ${RQ_DELIM_RE} ]]; then
        rq_delims+=("${BASH_REMATCH[1]}")
        # Text only if the sub is `cat` alone up to here and the rest of the
        # line is the quoted delimiter alone.
        rq_line="${command_string:rq_pos+2}"
        rq_line="${rq_line%%$'\n'*}"
        rq_head=''
        [[ "${rq_state}" == sub ]] && rq_head="${command_string:${rq_starts[-1]}:rq_pos-${rq_starts[-1]}}"
        if [[ "${rq_state}" == sub && "${rq_head}" =~ ${RQ_CAT_HEAD_RE} &&
          "${rq_line}" =~ ${RQ_QUOTED_LINE_RE} ]]; then
          rq_hd_safe+=(1)
        else
          rq_hd_safe+=(0)
        fi
      fi
      rq_out+="${rq_two}"
      ((rq_pos++))
    elif [[ "${rq_ch}" == $'\n' ]] && ((${#rq_delims[@]})); then
      # Each body, to the line that is its delimiter, tabs before it allowed.
      rq_out+="${rq_ch}"
      for rq_delim in "${rq_delims[@]}"; do
        while ((rq_pos + 1 < ${#command_string})); do
          rq_line="${command_string:rq_pos+1}"
          rq_line="${rq_line%%$'\n'*}"
          rq_out+="${rq_line}"$'\n'
          ((rq_pos += ${#rq_line} + 1))
          [[ "${rq_line#"${rq_line%%[!$'\t']*}"}" == "${rq_delim}" ]] && break
        done
      done
      rq_delims=()
      [[ "${rq_state}" == sub && "${rq_cats[-1]}" == 1 && "${rq_hd_safe[*]}" != *0* ]] && rq_len=${#rq_out}
      rq_hd_safe=()
    elif [[ "${rq_states[-1]}" == sub && "${rq_ch}" == '(' ]]; then
      rq_out+="${rq_ch}"
      ((rq_depths[-1]++))
    elif [[ "${rq_states[-1]}" == sub && "${rq_ch}" == ')' ]] && ((rq_depths[-1] == 0)); then
      rq_out+=")'"
      unset 'rq_states[-1]' 'rq_depths[-1]' 'rq_cats[-1]' 'rq_starts[-1]'
    elif [[ "${rq_states[-1]}" == sub && "${rq_ch}" == ')' ]]; then
      rq_out+="${rq_ch}"
      ((rq_depths[-1]--))
    else
      rq_out+="${rq_ch}"
    fi
    ;;
  esac
  [[ "${rq_state}" == sub || "${rq_state}" == tick ]] && rq_live+="${rq_out:rq_len}"
done
if ((quoted_substitution)) && mentions_gated_command "${rq_live}"; then
  reason="$(jq -nc --arg c "${rq_out}" --arg d "${session_cwd}" '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d}' |
    CLAUDE_PROJECT_DIR="${PWD}" "${BASH:-bash}" "${GATE_SELF}" "${GATE_MODE[@]}" 2>&1 >/dev/null)" ||
    refuse "${QUOTED_SUBST_MSG} The reason: ${reason:-the reading failed}"
fi

# Whether the command given as the indices of its words is a shell that takes
# its program from text this string may hold: standard input (`sh`, `bash -s`),
# a process substitution or a /dev/fd path (`bash <(...)`, `source
# /dev/stdin`), or, behind xargs, the string after `-c`. A shell given `-c` or
# a script file runs that instead. `shell_at` is left at the shell's index.
shell_takes_text() {
  local idx first=-1 names=0 word owed=0 shell='' xargs=0
  for idx in "$@"; do
    ((${command_names[idx]:-0})) || continue
    first=${idx}
    names=$((names + 1))
  done
  # A command that only reads its words starts no shell (`grep sh`), unless a
  # wrapper stands in front: `flock echo sh` runs sh.
  if ((names == 1)); then
    word="${words[first]}"
    [[ "${word}" == bash ]] || ! names_gated_command "${word}" || return 1
    [[ " ${ARGUMENT_ONLY_PROGRAMS[*]} " != *" ${word##*/} "* ]] || return 1
  fi
  for idx in "$@"; do
    [[ "${kinds[idx]}" == word ]] || continue
    word="${words[idx]}"
    if [[ -z "${shell}" ]]; then
      case "${word##*/}" in
      xargs) xargs=1 ;;
      bash | sh | dash | ksh | zsh) shell=program ;;
      source | .) ((${command_names[idx]:-0})) && shell='source' ;;
      *) ;;
      esac
      [[ -n "${shell}" ]] && shell_at=${idx}
      continue
    fi
    if ((owed)); then
      owed=$((owed - 1)) # the value of an earlier -o, -O or --rcfile
      continue
    fi
    case "${word}" in
    '<(' | /dev/stdin | /dev/fd/* | /proc/self/fd/*) return 0 ;;
    --rcfile | --init-file) owed=1 ;;
    - | --) ;;
    --*) ;;
    -*c*) ((xargs)) && return 0 || return 1 ;;
    -*s*) return 0 ;;
    [-+]*)
      word="${word//[!oO]/}"
      owed=${#word}
      ;;
    *) return 1 ;;
    esac
  done
  [[ "${shell}" == program ]]
}

# The same, for a command that may set a variable to a path ending in a shell's
# name. In `NAME=./sh sh` the reading above takes the assignment for the shell
# and the real shell for its script file, so the command is read again without
# its assignments. The first reading is kept: either one counts.
command_takes_text() {
  local at plain=()
  for at in "$@"; do
    [[ "${words[at]}" =~ ^[A-Za-z_][A-Za-z0-9_]*(\[[^]]*\])?\+?= ]] || plain+=("${at}")
  done
  shell_takes_text "$@" || shell_takes_text "${plain[@]}"
}

# The backslash escapes of $1, decoded into `decoded`. `\n`, `\t` and `\\` are
# the ones modelled. One that makes a character from a code (`\160`, `\x70`),
# ends the output (`\c`) or makes another control character sets `text_unread`.
# Any other backslash is printed as it is.
decode_escapes() {
  local unprinted="$1" ch
  decoded=''
  while [[ "${unprinted}" == *\\* ]]; do
    decoded+="${unprinted%%\\*}"
    unprinted="${unprinted#*\\}"
    ch="${unprinted:0:1}"
    unprinted="${unprinted:1}"
    case "${ch}" in
    n) decoded+=$'\n' ;;
    t) decoded+=$'\t' ;;
    \\) decoded+=$'\\' ;;
    [0-7xuUcabeEfrv]) text_unread=1 ;;
    *) decoded+=$'\\'"${ch}" ;;
    esac
  done
  decoded+="${unprinted}"
}

# The text echo or printf prints, given its words after the name, into
# `printed_texts`; `text_unread` is 1 when part of it cannot be worked out.
# echo's text is read both as typed and decoded: bash's echo keeps a backslash
# unless given -e, where `--outpu\t=x` reaches the next shell as --output=x,
# and sh's echo decodes it. printf's `%s` and `%b` take the arguments in order,
# and the format is used again for those left over; any other conversion is
# not modelled. printf is not run on the text: its `%n` assigns a variable.
printed_text() {
  local program="$1" format unprinted plain left printed
  shift
  printed=''
  text_unread=0
  printed_texts=()
  if [[ "${program##*/}" == echo ]]; then
    while [[ "${1-}" =~ ^-[neE]+$ ]]; do shift; done
    decode_escapes "$*"
    printed_texts=("$*")
    [[ "${decoded}" == "$*" ]] || printed_texts+=("${decoded}")
    return 0
  fi
  [[ "${1-}" == -v* ]] && return 0 # assigns a variable and prints nothing
  [[ "${1-}" == -- ]] && shift
  format="${1-}"
  (($#)) && shift
  while :; do
    left=$#
    unprinted="${format}"
    while [[ "${unprinted}" == *[\\%]* ]]; do
      plain="${unprinted%%[\\%]*}"
      printed+="${plain}"
      unprinted="${unprinted:${#plain}}"
      case "${unprinted:0:2}" in
      '\n') printed+=$'\n' ;;
      '\t') printed+=$'\t' ;;
      $'\\\\') printed+=$'\\' ;;
      '%%') printed+='%' ;;
      '%s')
        printed+="${1-}"
        (($#)) && shift
        ;;
      '%b')
        decode_escapes "${1-}"
        printed+="${decoded}"
        (($#)) && shift
        ;;
      '%'* | \\[0-7xuUcabeEfrv\"\'?]) text_unread=1 ;;
      *) printed+="${unprinted:0:2}" ;;
      esac
      unprinted="${unprinted:2}"
    done
    printed+="${unprinted}"
    # Again while arguments are left and the last pass took one.
    (($# && $# < left)) || break
  done
  printed_texts=("${printed}")
}

# One command, given as the indices of its words in order: its program is
# the first word that names a command, and every later word is read as above.
unlisted_program_refusal() {
  local indices=("$@") pos idx first=-1 names=0 program inner cut cluster text only expanded later moved='' armed=0
  local shell_value segment_start segment_end eval_lead eval_env eval_redirects eval_dashes eval_parses eval_split
  local eval_text rest_text rest_depth eval_tick eval_subst feeder late=0 body
  local -a texts expansions feeders=()
  for idx in "${indices[@]}"; do
    ((${command_names[idx]:-0})) || continue
    ((first < 0)) && first=${idx}
    names=$((names + 1))
  done
  ((first >= 0)) || return 0
  program="${words[first]}"
  if ((names == 1)); then
    [[ "${program}" == bash ]] || ! names_gated_command "${program}" || return 0
    for only in "${ARGUMENT_ONLY_PROGRAMS[@]}"; do
      case "${raw_words[first]}" in
      "${only}" | /usr/bin/"${only}" | /bin/"${only}")
        # Text echo or printf prints is a program when a shell reads it.
        ((text_shell)) && [[ "${only}" == echo || "${only}" == printf ]] || return 0
        feeders=("${first}")
        ;;
      *) ;;
      esac
    done
  elif ((text_shell)); then
    # Behind a wrapper (`env printf '...' | sh`) every later word may be the
    # name, so each echo or printf among them is read as one.
    for idx in "${indices[@]:1}"; do
      ((${command_names[idx]:-0})) || continue
      case "${words[idx]}" in
      echo | printf | /usr/bin/echo | /usr/bin/printf | /bin/echo | /bin/printf) feeders+=("${idx}") ;;
      *) ;;
      esac
    done
  fi
  # find's -execdir and -okdir run the command from the directory of each
  # file found, which is not this checkout, so the command is read as it would
  # be after a `cd` (`find /tmp -execdir git diff -- x .env \;` runs git
  # outside any repository, where two operands are a plain-file diff).
  if [[ "${program##*/}" == find ]]; then
    for idx in "${indices[@]}"; do
      case "${words[idx]}" in
      -execdir | -okdir) moved='cd / && ' ;;
      *) ;;
      esac
    done
  fi
  # These start their command in a directory and environment of their own:
  # systemd-run as a service, in the home folder unless --working-directory
  # or -p WorkingDirectory= says otherwise, and with --setenv; bwrap at its
  # --chdir; nsenter at its --wd or -w; flatpak-spawn at its --directory and
  # with its --env. Whatever they run is read as after a `cd` out of the
  # checkout, wherever in the command they stand (`timeout 5 systemd-run
  # ...`), whatever options they are given.
  for idx in "${indices[@]}"; do
    case "${words[idx]##*/}" in
    systemd-run | bwrap | nsenter | flatpak-spawn) moved='cd / && ' ;;
    *) ;;
    esac
  done
  # A `cd`, `pushd` or `popd` earlier in the string runs before this command,
  # so what the command hands to a shell or to eval starts in whatever
  # directory it left: `cd /tmp && sh -c 'git diff -- x .env'` runs git
  # outside any repository, where two operands are a plain-file diff. The
  # string is read as it would be after a `cd`, as for find -execdir above.
  # A `cd` that provably lands in a plain subfolder of the checkout
  # (`cd_stays_inside`) is carried into that reading as written, so `cd tests
  # && sh -c 'git log -1'` still runs; any other move is read as `cd /`.
  if [[ -z "${moved}" ]]; then
    for ((pos = 0; pos < first; pos++)); do
      ((${moves_dir[pos]:-0})) || continue
      if ((${cd_stays_inside[pos]:-0})); then
        moved="cd ${raw_words[pos + 1]} && " # a later move still replaces it with `cd /`
      else
        moved='cd / && ' # the worst case: outside any repository
        break
      fi
    done
  fi
  # A shell started with allexport on (`bash -a -c '...'`, `-ac`, `-o
  # allexport`) exports every assignment its command string makes, with no
  # `set` in the string. The string is read as it would be after a `set -a`.
  # The options end at the first word that is not one, past the value `-o`,
  # `-O`, `--rcfile` and `--init-file` take.
  for ((pos = 0; pos < ${#indices[@]}; pos++)); do
    case "${words[indices[pos]]##*/}" in
    bash | sh | dash | ksh | zsh) ;;
    *) continue ;;
    esac
    shell_value=0 # the values still owed to earlier options
    for later in "${indices[@]:pos+1}"; do
      [[ "${kinds[later]}" == word ]] || continue
      if ((shell_value)); then
        shell_value=$((shell_value - 1))
        [[ "${words[later]}" == allexport ]] && armed=1
        continue
      fi
      case "${words[later]}" in
      --rcfile | --init-file) shell_value=1 ;;
      --*) ;;
      -*)
        [[ "${words[later]}" == *a* ]] && armed=1
        # One value for each `o` or `O`, wherever it stands: `-oe
        # allexport`, `-oo posix allexport`.
        cluster="${words[later]//[!oO]/}"
        shell_value=${#cluster}
        ;;
      +*)
        cluster="${words[later]//[!oO]/}"
        shell_value=${#cluster}
        ;;
      *) break ;;
      esac
    done
  done
  ((armed)) && moved="set -a; ${moved}"
  # An export earlier in the string reaches what this command runs as well:
  # `export GIT_EXTERNAL_DIFF=prog; bash -c 'git diff HEAD'` runs prog.
  # So does one written after the body of a function this command stands in,
  # when the function is called after it (`fn_late`).
  for body in "${!fn_body_names[@]}"; do
    [[ -n "${fn_body_names[body]}" && "${fn_late}" == *" ${fn_body_names[body]} "* ]] || continue
    ((first > body && first < ${fn_body_end[body]:-${#words[@]}})) && late=1
  done
  # And one written before a shell that reads this command from a here-document.
  [[ -n "${text_env}" ]] && ((body_flags[first])) && late=1
  ((late || (export_idx >= 0 && first > export_idx))) && moved="export exported; ${moved}"
  for feeder in "${feeders[@]}"; do
    texts=()
    for idx in "${indices[@]}"; do
      if ((idx > feeder)) && [[ "${kinds[idx]}" == word ]]; then
        unquote_word "${raw_words[idx]}"
        texts+=("${unquoted}")
      fi
    done
    printed_text "${words[feeder]}" "${texts[@]}"
    ((text_unread)) && refuse "${TEXT_ESCAPE_MSG}"
    for text in "${printed_texts[@]}"; do
      if mentions_gated_command "${text}"; then
        refuse_if_refused_alone "a shell reading the text of ${words[feeder]}" "${text_env}${moved}${text}"
      fi
    done
  done
  # A command that is echo or printf itself has nothing more to read.
  ((names == 1 && ${#feeders[@]})) && return 0
  # A here-string is a program when a shell reads it: `bash <<< 'git ...'`. It
  # may stand on a group or a function call around the shell (`{ bash; } <<<
  # 'git ...'`, `f() { bash; }; f <<< 'git ...'`), so every here-string of the
  # string is read. Which one reaches the shell is not traced (#631).
  if command_takes_text "${indices[@]}"; then
    for idx in "${!words[@]}"; do
      [[ "${redirects[idx]}" == *'<<<' ]] || continue
      unquote_word "${raw_words[idx]}"
      if mentions_gated_command "${unquoted}"; then
        refuse_if_refused_alone "${program}" "${text_env}${moved}${unquoted}"
      fi
    done
  fi
  # `eval` runs its words as a command line in this shell, so a directory
  # change or an assignment of HOME, PATH or the git settings variables it
  # makes holds for every command after it: `eval 'cd /tmp'; git diff -- x
  # .env` runs git outside any repository. The words eval is given are read
  # again with the rest of the string behind them, as the one command line
  # the shell runs, when that rest names a gated command. An eval that
  # changes nothing leaves the rest reading as it did. A backtick
  # substitution among eval's words is read like the `$(` one: its output is
  # the command line eval runs (eval, a backtick, `echo cd /tmp`, a backtick,
  # then `; git diff -- x .env`), so it is a word eval's text is not spelled
  # out in, and it is read as one.
  # `command -p eval`, `builtin -- eval`: the option may be the name, so it is
  # taken for one.
  if [[ "${program}" == -p || "${program}" == -- ]]; then
    for idx in "${indices[@]}"; do
      ((idx > first)) && [[ "${kinds[idx]}" == word ]] || continue
      case "${words[idx]}" in
      -p | -- | command | builtin) ;;
      eval)
        first=${idx}
        program='eval'
        break
        ;;
      *) break ;;
      esac
    done
  fi
  if [[ "${program}" == eval ]]; then
    eval_text=''
    eval_split=0 # 1 when the group reading may have cut eval's text short
    eval_dashes=1 # eval drops a `--` that comes first
    for idx in "${indices[@]}"; do
      if ((idx > first)) && [[ "${kinds[idx]}" == word ]]; then
        unquote_word "${raw_words[idx]}"
        ((eval_dashes)) && [[ "${unquoted}" == -- ]] || eval_text+="${unquoted} "
        eval_dashes=0
      fi
    done
    # Whether eval itself stands inside a backtick substitution, where the
    # next backtick closes it, and whether it is given a substitution of its
    # own, a backtick in its words before the command ends.
    eval_tick=0
    for ((pos = 0; pos < first; pos++)); do
      [[ "${kinds[pos]}" == sep && "${words[pos]}" == '`' ]] && eval_tick=$((1 - eval_tick))
    done
    eval_subst=0
    rest_depth=0
    for ((pos = first + 1; pos < ${#words[@]}; pos++)); do
      [[ "${kinds[pos]}" == sep ]] || continue
      # shellcheck disable=SC2016 # the literal `$(` and `$)` are separator names
      case "${words[pos]}" in
      '$(') ((rest_depth++)) ;;
      '$)')
        ((rest_depth == 0)) && break
        ((rest_depth--))
        ;;
      '`')
        ((rest_depth == 0)) || continue
        ((eval_tick)) || eval_subst=1
        break
        ;;
      *) ((rest_depth == 0)) && break ;;
      esac
    done
    eval_lead=''
    eval_env=''
    eval_redirects=''
    for idx in "${indices[@]}"; do
      if [[ "${kinds[idx]}" == target ]]; then
        eval_redirects+=" ${redirects[idx]}${raw_words[idx]}"
      elif ((idx < first)); then
        # Only a reserved word may stand before the `{`: after an
        # assignment, an option or `builtin` it would open no group.
        case "${raw_words[idx]}" in
        '!' | '{' | time | if | then | elif | else | while | until | do) eval_lead+="${raw_words[idx]} " ;;
        *=*) eval_env+="${raw_words[idx]} " ;;
        *) ;;
        esac
      fi
    done
    # An assignment before eval is in the environment of every command eval
    # runs, not only the first: `X=y eval 'true; git diff'`.
    if [[ -n "${eval_env}" ]] && mentions_gated_command "${eval_text}"; then
      refuse_if_refused_alone "${program}" "export ${eval_env}; ${eval_text% }"
    fi
    # An unquoted substitution among eval's words splits the command, so the
    # group reading below cannot be built. eval's own redirection is read on
    # its text alone instead.
    if ((eval_subst || indices[-1] - indices[0] + 1 != ${#indices[@]})); then
      if [[ -n "${eval_redirects}" ]] && mentions_gated_command "${eval_text}"; then
        # The `$` each `$(` leaves behind is not one of eval's words.
        text=${eval_text% }
        while [[ "${text}" == *' $' ]]; do text=${text% ?}; done
        refuse_if_refused_alone "${program}" "{ ${text}"$'\n'"}${eval_redirects}"
      fi
    # The words eval is given are a group to a redirection on eval, and to
    # every function and group around it: `eval 'git diff HEAD' >.env` writes
    # as `{ git diff HEAD; } >.env` does, `f() { git diff HEAD; }; eval f
    # >.env` as `f >.env` does, and a function eval defines is there for the
    # rest of the string. So the whole string is read once more with the first
    # eval written as that group, which the grouped-redirection scan above
    # then decides. Only the first, because that reading comes back here for
    # the next one. A bare `eval` reads nothing, so it leaves this reading to
    # a later one. Text that does not parse as a group of its own may take in
    # the commands after it when pasted into the line, so its reading does not
    # stand for the one below or for a later eval's. It is made only for a
    # string that redirects something, since each such eval would otherwise
    # double the readings. `-n` parses with this shell's default options and
    # runs nothing: an `extglob` the string turns on is one it does not have.
    elif ((!eval_group_read)) && [[ -n "${eval_text}" ]]; then
      # Every separator is recorded at the one character that ends it.
      segment_start=0
      pos=$((indices[0] - 1))
      ((pos >= 0)) && segment_start=$((sep_offsets[pos] + 1))
      # Except the one that opens `<(` or `>(`, which is recorded at the `<`
      # or `>`: the `(` after it stays with what stands before eval.
      ((pos >= 0)) && [[ "${command_string:sep_offsets[pos]:2}" == [\<\>]'(' ]] && ((segment_start++))
      segment_end=${#command_string}
      pos=$((indices[-1] + 1))
      ((pos < ${#words[@]})) && segment_end=${sep_offsets[pos]}
      eval_parses=0
      "${BASH:-bash}" -n -c "{ ${eval_text% }"$'\n'"}" >/dev/null 2>&1 && eval_parses=1
      text="${command_string:0:segment_start}${eval_lead}{ ${eval_text% }"$'\n'"}${eval_redirects}${command_string:segment_end}"
      if ((eval_parses || redirected)) && mentions_gated_command "${text}"; then
        refuse_if_refused_alone "${program}" "${text}"
      fi
      if ((eval_parses)); then
        eval_group_read=1
        # Inside a `$(...)` the split may take a `)` for the one that ends it:
        # any `)` when the string is read with the first one as the end, and
        # the one of `${x%)}` in both readings. In eval's text, unquoted by
        # that reading, it parts what the text does from the git command after
        # it: `echo "$(eval 'f() { cd /tmp; }'; f; git diff -- x .env)"`.
        # The reading below keeps the two together, so it is made as well.
        ((${#outer_commands[@]})) && [[ "${eval_text}" == *')'* ]] && eval_split=1
      elif ((redirected)) && mentions_gated_command "${eval_text}"; then
        # What the shell runs of such text before it gives up on it still
        # writes where eval's output goes: `eval 'git diff HEAD; cat <<X'
        # >.env`. A group holding a gated command stands where eval does, so
        # that a redirection on eval, or around it, is decided as one on git.
        text="${command_string:0:segment_start}${eval_lead}{ git log --stdin; }${eval_redirects}${command_string:segment_end}"
        refuse_if_refused_alone "${program}" "${text}"
      fi
    fi
    ((eval_subst)) && eval_text="\` ${eval_text}"
    rest_text=''
    rest_depth=0
    for ((pos = indices[-1] + 1; pos < ${#words[@]}; pos++)); do
      if [[ "${kinds[pos]}" != sep ]]; then
        rest_text+="${redirects[pos]}${raw_words[pos]} "
        continue
      fi
      # shellcheck disable=SC2016 # the literal `$(` and `$)` are separator names
      case "${words[pos]}" in
      '$(')
        ((rest_depth++))
        rest_text+='$( '
        ;;
      '$)')
        ((rest_depth == 0)) && break # the substitution eval stands in ends here
        ((rest_depth--))
        rest_text+=') '
        ;;
      '`')
        ((eval_tick)) && break # the substitution eval stands in ends here
        rest_text+='` '
        ;;
      *) rest_text+="${words[pos]} " ;;
      esac
    done
    # The group reading above holds the rest of the string too, so once it ran
    # neither this eval nor a later one is read again here: both readings for
    # each of several evals would take exponential time. The exception is the
    # eval whose text that reading may have cut short.
    if ((!eval_group_read || eval_split)) && [[ -n "${eval_text}" ]] && mentions_gated_command "${rest_text}"; then
      refuse_if_refused_alone "${program}" "${eval_text}${rest_text% }"
    fi
  fi
  for ((pos = 0; pos < ${#indices[@]}; pos++)); do
    idx=${indices[pos]}
    # An assignment in front of the program (`NAME=value bash -c 'git diff'`,
    # `env NAME=value sh -c '...'`) reaches what the words after it run, as an
    # earlier export does (#626).
    ((${name_assignments[idx]:-0})) && moved="export exported; ${moved}"
    if ((idx <= first)) || [[ "${kinds[idx]}" != word ]]; then
      continue
    fi
    # A wrapper behind the program is read from its own name, so its options
    # are read too: `prlimit --nofile=64 env -C /tmp git diff -- x .env`
    # starts git in /tmp, which reading only from `git` on never sees. Only
    # when a gated command follows it, so a wrapper's name as data is not read.
    case "${words[idx]##*/}" in
    command | builtin | exec | env | nohup | noglob | nice | xargs | timeout | stdbuf | sudo | doas | \
      setsid | ionice | chrt | taskset | unshare | flock)
      for later in "${indices[@]:pos+1}"; do
        if names_gated_command "${words[later]}"; then
          inner="${moved}"
          for cut in "${indices[@]:pos}"; do
            inner+="${redirects[cut]}${raw_words[cut]} "
          done
          refuse_if_refused_alone "${program}" "${inner% }"
          break
        fi
      done
      ;;
    *) ;;
    esac
    expansions=()
    if names_gated_command "${words[idx]}"; then
      expansions=('')
    else
      expands_to_gated_command "${raw_words[idx]}"
    fi
    for expanded in "${expansions[@]}"; do
      inner="${moved}"
      for cut in "${indices[@]:pos}"; do
        if ((cut == idx)) && [[ -n "${expanded}" ]]; then
          inner+="${redirects[cut]}${expanded} "
        else
          inner+="${redirects[cut]}${raw_words[cut]} "
        fi
      done
      refuse_if_refused_alone "${program}" "${inner% }"
    done
    unquote_word "${raw_words[idx]}"
    texts=()
    [[ "${unquoted}" == *[$' \t\n;&|<>()`']* ]] && texts+=("${unquoted}")
    if [[ "${unquoted}" == --*=* ]]; then
      texts+=("${unquoted#*=}")
    elif [[ "${unquoted}" =~ ^-[A-Za-z0-9]+ ]]; then
      cluster=${#BASH_REMATCH[0]}
      for ((cut = 2; cut <= cluster; cut++)); do
        texts+=("${unquoted:cut}")
      done
    fi
    for text in "${texts[@]}"; do
      if [[ -n "${text}" ]] && mentions_gated_command "${text}"; then
        refuse_if_refused_alone "${program}" "${moved}${text}"
      fi
    done
  done
}

# The commands of the string, each as its word indices. A `$(...)` or a
# backtick substitution is a command of its own, and the command around it
# goes on after it, the way the name scan reads it: in `setarch x86_64
# $(true) gh pr view ...` gh is still setarch's word.
#
# First, whether any of them is a shell that takes its program from text. Which
# pipe leads to it is not traced (`echo '...' | cat | sh`, `{ echo '...'; } |
# sh`, `bash <(echo '...')`): text that would pass as a command passes anyway.
# Text from a file, or from a program other than echo and printf, is not read.
#
# An assignment in front of such a shell (`echo '...' | NAME=value sh`) is in
# the environment of what the text runs, so the text is read as after an
# export: `text_env` goes in front of it.
#
# The assignment may stand apart from the shell: an unquoted substitution in
# its value (`NAME=$(echo prog) sh`) is split off by separators. So each
# command is also read joined up, as it stands around a `$(...)`, a `(...)` or
# a backtick pair. An assignment behind a program this gate does not list
# (`setarch x86_64 env NAME=value sh`) is not recorded in `name_assignments`,
# so any word before the shell that is shaped like one counts.
text_shell=0
text_env=''
note_text_shell() {
  local at
  if command_takes_text "$@"; then
    text_shell=1
    for at in "$@"; do
      if ((${name_assignments[at]:-0})) ||
        { ((at < shell_at)) && [[ "${words[at]}" =~ ^[A-Za-z_][A-Za-z0-9_]*(\[[^]]*\])?\+?= ]]; }; then
        text_env='export exported; '
      fi
    done
  fi
}
# A setting may be parted from the program it reaches in the same way
# (`NAME=value A=<(echo x) bash -c 'git diff'`, `NAME=value A=(x) f`). Such a
# command is kept in `setting_commands` and read whole further down, on top of
# the reading of each of its parts. $@ is the command so far, joined up around
# a `$(...)`, a `<(...)`, a `>(...)`, an array's values or a backtick pair. It is
# kept when a setting stands before the part that `current` holds.
setting_commands=()
note_setting_command() {
  local at in_env=0
  ((${#current[@]})) || return 0
  for at in "$@"; do
    ((at < current[0])) || return 0
    [[ "${words[at]##*/}" == env ]] && in_env=1
    if ((${name_assignments[at]:-0})) ||
      { ((in_env)) && [[ "${words[at]}" =~ ^[A-Za-z_][A-Za-z0-9_]*(\[[^]]*\])?\+?= ]]; }; then
      setting_commands+=("$*")
      return 0
    fi
  done
}
current=() # the words since the last separator
joined=()  # the words of the whole command, around anything nested in it
enclosing=()
around=() # the same, but a subshell, a `NAME()` or a case pattern parts it
around_enclosing=()
in_backtick=0
for ((idx = 0; idx <= ${#words[@]}; idx++)); do
  if ((idx < ${#words[@]})) && [[ "${kinds[idx]}" != sep ]]; then
    current+=("${idx}")
    joined+=("${idx}")
    around+=("${idx}")
    continue
  fi
  note_text_shell "${current[@]}"
  note_text_shell "${joined[@]}"
  note_setting_command "${around[@]}"
  current=()
  nested=0 # 1 when the command goes on after what this separator opens
  sep=''
  ((idx < ${#words[@]})) && sep=${words[idx]}
  if [[ "${sep}" == '`' ]]; then
    if ((in_backtick)); then sep=')'; else sep='('; fi
    in_backtick=$((1 - in_backtick))
    nested=1
  elif [[ "${sep}" == '(' ]]; then
    if ((${array_opens[idx]:-0})); then
      nested=1
    elif ((idx > 0)) && [[ "${kinds[idx - 1]}" != sep ]] &&
      [[ "${raw_words[idx - 1]}" == '<(' || "${raw_words[idx - 1]}" == '>(' ]]; then
      # The `<(` is no word of the joined command: written out again with no
      # `)` behind it, it would part the command once more.
      nested=1
      unset 'around[-1]'
    fi
  elif [[ "${sep}" == ')' && -z "${paren_opens[idx]:-}" ]]; then
    sep=';' # the `)` of a case pattern ends no nested command
  fi
  # shellcheck disable=SC2016 # the literal `$(` and `$)` are separator names
  case "${sep}" in
  '$(' | '(')
    enclosing+=("${joined[*]-}")
    joined=()
    [[ "${sep}" == '(' ]] && ((!nested)) && around=()
    around_enclosing+=("${around[*]-}")
    around=()
    ;;
  '$)' | ')')
    joined=()
    around=()
    if ((${#enclosing[@]})); then
      read -r -a joined <<<"${enclosing[-1]}"
      unset 'enclosing[-1]'
      read -r -a around <<<"${around_enclosing[-1]}"
      unset 'around_enclosing[-1]'
    fi
    ;;
  *)
    joined=()
    around=()
    ;;
  esac
done
# Whether a command kept above, given as the indices of its words, is git or a
# gated prefix, or calls a function that ran one, by name or through an eval.
# The scans above read the part after the nested command with no setting on it.
setting_reaches_checked() {
  local at name='' in_eval=0
  for at in "$@"; do
    ((${gated_words[at]:-0})) && return 0
    [[ "${kinds[at]}" == word ]] || continue
    if [[ -z "${name}" ]]; then
      ((${command_names[at]:-0})) || continue
      name="${words[at]}"
      call_runs "${name}"
      fn_late+="${call_seen}"
      ((call_writes)) && return 0
    elif ((in_eval)); then
      names_checked_function "${words[at]}" && return 0
    fi
    [[ "${name}" == @(eval|builtin|command) && "${words[at]}" == eval ]] && in_eval=1
  done
  return 1
}
for text in "${setting_commands[@]}"; do
  read -r -a current <<<"${text}"
  setting_reaches_checked "${current[@]}" && refuse "${GATED_ENV_MSG}"
done
# A here-document's body is read as commands by the scans above, which do not
# see an assignment on the shell it is fed to.
if [[ -n "${text_env}" ]]; then
  for idx in "${!gated_words[@]}"; do
    ((body_flags[idx])) && refuse "${GATED_ENV_MSG}"
  done
fi
# A child shell has the functions this one exports, so `export -f f; bash -c f`
# calls f there (#631, #632). A function that ran git and is named in a child
# shell's words after an export is refused as a call of it after an export is.
# Whether the export was of that function is not weighed, as it is not for a
# plain call. When some shell takes its program from text (`echo f | bash`),
# every later word may be that text.
#
# The child shell may also stand before the export, in the body of a function
# called after it (`g() { bash -c f; }; export -f f; g`), so the words of every
# body in `fn_late` are read too. Reading them can add a function to `fn_late`,
# so this goes on until no more words are marked.
if ((export_idx >= 0)); then
  late_words=() # 1 at each word of the body of a function in `fn_late`
  late_count=-1 # how many of them the last pass read
  while :; do
    for body in "${!fn_body_names[@]}"; do
      [[ -n "${fn_body_names[body]}" && "${fn_late}" == *" ${fn_body_names[body]} "* ]] || continue
      for ((idx = body + 1; idx < ${fn_body_end[body]:-${#words[@]}}; idx++)); do
        late_words[idx]=1
      done
    done
    ((${#late_words[@]} > late_count)) || break
    late_count=${#late_words[@]}
    in_shell=${text_shell}
    for ((idx = 0; idx < ${#words[@]}; idx++)); do
      if [[ "${kinds[idx]}" == sep ]] || ((idx <= export_idx && ! ${late_words[idx]:-0})); then
        in_shell=${text_shell}
      elif ((in_shell)); then
        # A file a redirection names is not text the shell runs.
        [[ "${kinds[idx]}" == word || "${redirects[idx]}" == *'<<<' ]] || continue
        names_checked_function "${words[idx]}" && refuse "${EXPORT_ENV_MSG}"
      else
        case "${words[idx]##*/}" in
        bash | sh | dash | ksh | zsh) in_shell=1 ;;
        *) ;;
        esac
      fi
    done
  done
fi
current=()
outer_commands=()
in_backtick=0
eval_group_read=0 # 1 once the string was read with its first eval as a group
redirected=0      # 1 when some command of the string has a redirection
[[ " ${kinds[*]-} " == *' target '* ]] && redirected=1
for ((idx = 0; idx < ${#words[@]}; idx++)); do
  if [[ "${kinds[idx]}" != sep ]]; then
    current+=("${idx}")
    continue
  fi
  # shellcheck disable=SC2016 # the literal `$(` and `$)` are separator names
  case "${words[idx]}" in
  '$(')
    outer_commands+=("${current[*]-}")
    current=()
    ;;
  '$)' | '`')
    if [[ "${words[idx]}" == '`' ]] && ((!in_backtick)); then
      in_backtick=1
      outer_commands+=("${current[*]-}")
      current=()
      continue
    fi
    [[ "${words[idx]}" == '`' ]] && in_backtick=0
    ((${#current[@]})) && unlisted_program_refusal "${current[@]}"
    current=()
    if ((${#outer_commands[@]})); then
      read -r -a current <<<"${outer_commands[-1]}"
      unset 'outer_commands[-1]'
    fi
    ;;
  *)
    ((${#current[@]})) && unlisted_program_refusal "${current[@]}"
    current=()
    ;;
  esac
done
((${#current[@]})) && unlisted_program_refusal "${current[@]}"
for text in "${outer_commands[@]}" "${setting_commands[@]}"; do
  read -r -a current <<<"${text}"
  ((${#current[@]})) && unlisted_program_refusal "${current[@]}"
done

# Code that runs later than it is written. A function's body runs where it is
# called, a trap's action when the trap fires, and a loop's body once more after
# its own end, so each sees a `cd` or an export written below it: `trap 'git diff
# -- a .env' EXIT; cd /tmp` prints /tmp/.env, and a loop that runs `git diff` and
# then exports GIT_EXTERNAL_DIFF runs that program on its second pass. The scans
# above read left to right and hold a command only to what stands before it. So
# when such code names a gated command and a change can reach it, the whole string
# is read once more with the change made first, and refused when that is. That
# reading takes the whole string, so it also refuses a checked command that ran
# once before the change (`git log -1; f() { podman ps; }; cd /tmp; f`). A string
# that already starts that way has nothing left to learn from it, which also ends
# the readings.
#
# shellcheck disable=SC2016 # the backticks quote command spellings for the reader
LATER_MSG='blocked: a function body, the action of a trap or the body of a loop in this string runs git or an allow-listed command after a change written below it, so the change reaches that command: `f() { git diff -- a .env; }; cd /tmp; f` runs git in /tmp. Make the change in a separate command, or run the checked command on its own. The whole string is read again, so a checked command that ran before the change is refused too. Read with the change made first, the string is refused:'

# Whether the text $1 names a gated command, or a function of this string whose
# body, or a function it calls, names one. A program that is handed git (`bash -c
# 'git diff'`) counts, which `fn_writes` does not record.
later_runs_checked() {
  local name named
  mentions_gated_command "$1" && return 0
  read -ra named <<<"${1//[$' \t\n;&|<>()\'\"`']/ }"
  for name in "${named[@]}"; do
    later_call_runs_checked "${name}" ${#words[@]} && return 0
  done
  return 1
}

# Whether a call of $1 runs such a body, one that opens before the entry $2.
later_call_runs_checked() {
  local at
  call_runs "$1"
  for at in "${!fn_body_names[@]}"; do
    [[ -n "${fn_body_names[at]}" && "${call_seen}" == *" ${fn_body_names[at]} "* ]] || continue
    ((at < $2)) || continue
    later_text "${at}"
    mentions_gated_command "${later_words}" && return 0
  done
  return 1
}

# The words of the group that the entry $1 opened, as typed, into `later_words`.
later_text() {
  local at
  later_words=''
  for ((at = $1 + 1; at < ${fn_body_end[$1]:-${#words[@]}}; at++)); do
    [[ "${kinds[at]}" == sep ]] || later_words+="${raw_words[at]} "
  done
}

# Whether a change made at the entry $1 holds at the entry $2: not when a
# subshell or a substitution around the change ends before it.
later_change_reaches() {
  local at
  for at in "${!fn_body_end[@]}"; do
    [[ "${kinds[at]}" == sep ]] || continue
    ((at < $1 && $1 < fn_body_end[at])) || continue
    ((at < $2 && $2 < fn_body_end[at])) || return 1
  done
}

later_read() {
  local reason
  reason="$(jq -nc --arg c "$1${command_string}" --arg d "${session_cwd}" '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d}' |
    CLAUDE_PROJECT_DIR="${PWD}" "${BASH:-bash}" "${GATE_SELF}" "${GATE_MODE[@]}" 2>&1 >/dev/null)" ||
    refuse "${LATER_MSG} ${reason:-the reading failed}"
}

later_moves=("${!moves_dir[@]}")
[[ "${command_string}" =~ ^('export exported; ')?'cd / && ' ]] && later_moves=()
later_export=${export_idx}
[[ "${command_string}" == 'export exported; '* ]] && later_export=-1
later_dir=0 # 1 when a directory change reaches code that runs later
later_env=0 # 1 when an export does
if ((${#later_moves[@]} || later_export >= 0 || ${#assigned_calls[@]})); then
  for idx in "${!command_names[@]}"; do
    # A trap's action. When it fires is not read, so a change anywhere counts.
    if [[ "${words[idx]}" == trap ]]; then
      for ((k = idx + 1; k < ${#words[@]}; k++)); do
        [[ "${kinds[k]}" == sep ]] && break
        later_runs_checked "${words[k]}" || continue
        ((${#later_moves[@]})) && later_dir=1
        ((later_export >= 0)) && later_env=1
        # An assignment on a call is still in place when the trap fires inside it.
        for name in "${assigned_calls[@]}"; do
          case "${name}" in
          eval | exit | source | . | mapfile | readarray) refuse "${GATED_ENV_MSG}" ;;
          *) ;;
          esac
          [[ " ${fn_body_names[*]} " == *" ${name} "* ]] && refuse "${GATED_ENV_MSG}"
        done
      done
    fi
    # A call of a function after a directory change that its body stands before.
    # An export before a call is read by the scans above.
    read_run_name "${idx}"
    for move in "${later_moves[@]}"; do
      ((move < idx)) || continue
      later_change_reaches "${move}" "${idx}" || continue
      for name in "${words[idx]}" "${run_callbacks[@]}"; do
        later_call_runs_checked "${name}" "${move}" && later_dir=1
      done
    done
  done
  # A loop. Only a change inside it reaches the next pass from below.
  for idx in "${!fn_body_names[@]}"; do
    [[ "${kinds[idx]}" == word && "${words[idx]}" == @(for|select|while|until) ]] || continue
    later_text "${idx}"
    later_runs_checked "${later_words}" || continue
    end=${fn_body_end[idx]:-${#words[@]}}
    for move in "${later_moves[@]}"; do
      ((idx < move && move < end)) && later_change_reaches "${move}" "${idx}" && later_dir=1
    done
    ((idx < later_export && later_export < end)) && later_env=1
  done
fi
((later_dir)) && later_read 'cd / && '
((later_env)) && later_read 'export exported; '

# A trap that fires between the commands of the string: DEBUG before each one,
# ERR after one fails, RETURN when a function or a sourced file ends, and CHLD
# after any program ends. Its action runs in this shell, so what it changes
# reaches the commands below it: `trap 'cd /tmp' DEBUG; git diff -- a .env`
# prints /tmp/.env. When the string names a gated command, the actions of all
# such traps are read once more, in one reading, with a git command after them.
# Bash takes a signal's name in either case, with or without SIG, and by its
# number. Where the trap stands is not read, so one below the last git counts
# too. A trap for any other signal runs at exit or when the signal arrives, so
# what its action changes is not read. A signal list bash brace-expands
# (`{DEBUG,ERR}`) is taken to hold one that fires.
#
# shellcheck disable=SC2016 # the backticks quote command spellings for the reader
MIDLINE_TRAP_MSG='blocked: the action of a DEBUG, ERR, RETURN or CHLD trap runs between the commands of this string, so what it changes reaches the git or allow-listed command here: `trap '\''cd /tmp'\'' DEBUG; git diff -- a .env` runs git in /tmp. Drop the trap, or run the checked command on its own. Read with a git command after the action, the string is refused:'
midline_text='' # the actions of the traps that fire between commands
for ((idx = 0; idx < ${#words[@]}; idx++)); do
  [[ "${kinds[idx]}" == word && "${words[idx]}" == trap ]] || continue
  ((${body_flags[idx]:-0})) && continue
  trap_operands=()
  trap_raw=()
  for ((k = idx + 1; k < ${#words[@]}; k++)); do
    [[ "${kinds[k]}" == sep ]] && break
    [[ "${kinds[k]}" == word ]] || continue
    unquote_word "${raw_words[k]}"
    ((${#trap_operands[@]} == 0)) && [[ "${unquoted}" == -- ]] && continue
    trap_operands+=("${unquoted}")
    trap_raw+=("${raw_words[k]}")
  done
  for ((k = 1; k < ${#trap_operands[@]}; k++)); do
    name="${trap_operands[k]^^}"
    brace_would_expand "${trap_raw[k]}" ||
      [[ "${name#SIG}" == CHLD || "${name}" == @(DEBUG|ERR|RETURN) || "${name}" == "$(kill -l CHLD)" ]] || continue
    midline_text+="${trap_operands[0]}"$'\n'
    break
  done
done
if [[ -n "${midline_text}" ]] && mentions_gated_command "${command_string}"; then
  reason="$(jq -nc --arg c "${midline_text}git log -1" --arg d "${session_cwd}" '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d}' |
    CLAUDE_PROJECT_DIR="${PWD}" "${BASH:-bash}" "${GATE_SELF}" "${GATE_MODE[@]}" 2>&1 >/dev/null)" ||
    refuse "${MIDLINE_TRAP_MSG} ${reason:-the reading failed}"
fi

# The other readings below are started by this one only.
((plain_case)) && exit 0

# The string is read once more with the first `)` inside a `$(...)` taken for its
# end, whatever that `)` closes, and refused when either reading refuses it.
# That was the only reading before #634. It holds words the pairing knows to be
# arguments to the name rules (`echo $((1)) $X`) and keeps a setting on the
# commands inside a function in a value, so dropping it would allow more.
if ((mixed_parens && !first_paren)); then
  reason="$(jq -nc --arg c "${command_string}" --arg d "${session_cwd}" '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d}' |
    CLAUDE_PROJECT_DIR="${PWD}" "${BASH:-bash}" "${GATE_SELF}" "${GATE_MODE[@]}" --first-paren 2>&1 >/dev/null)" ||
    refuse "${reason:-blocked: the second reading of this command failed}"
fi

# Telling the `case` statement from the word `case` takes bash's whole grammar:
# in `A=(case x in x)` and `<(echo do case in)` it is text, and a `)` taken for a
# pattern's closes nothing, so the setting before it is lost. Where a `case` was
# counted, the string is read once more with none, and refused when that reading
# refuses it.
if ((saw_case && !first_paren)); then
  reason="$(jq -nc --arg c "${command_string}" --arg d "${session_cwd}" '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d}' |
    CLAUDE_PROJECT_DIR="${PWD}" "${BASH:-bash}" "${GATE_SELF}" "${GATE_MODE[@]}" --plain-case 2>&1 >/dev/null)" ||
    refuse "${reason:-blocked: the reading of this command without case failed}"
fi

exit 0
