#!/usr/bin/env bash
#
# Exercises the Chunkah custom manager against every checked-in pin (workflow,
# e2e script, README; the set is re-derived from the tracked files) and the
# ignorePaths that could hide one, then that Renovate is the only dependency
# bot and owns the GitHub Actions pins, then the cosign CLI release manager, then
# that every release a workflow downloads has a manager, and last when Renovate
# rebases its own branches.
#
# Renovate uses RE2's JavaScript-style named captures; Python's equivalent is
# substituted below so the repository's existing Python dependency can run the
# same expression without requiring a Renovate installation.

set -uo pipefail

TEST_NAME="test-renovate"
TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${TEST_DIR}/.." && pwd)"

# shellcheck source=tests/lib/assert.sh
source "${TEST_DIR}/lib/assert.sh"

CONFIG="${REPO_ROOT}/renovate.json"

if jq empty "${CONFIG}" >/dev/null 2>&1; then
    _pass "renovate.json is valid JSON"
else
    _fail "renovate.json is valid JSON" "jq could not parse ${CONFIG}"
    finish
    exit
fi

analysis=""
if analysis=$(python3 - "${CONFIG}" "${REPO_ROOT}" <<'PY'
import subprocess
import json
import pathlib
import re
import sys

config_path = pathlib.Path(sys.argv[1])
repo_root = pathlib.Path(sys.argv[2])
config = json.loads(config_path.read_text())

managers = [
    manager
    for manager in config.get("customManagers", [])
    if manager.get("customType") == "regex"
    and manager.get("description") == "Track stable Chunkah container releases"
]
if len(managers) != 1:
    raise SystemExit(f"expected one Chunkah regex manager, found {len(managers)}")

manager = managers[0]
match_strings = manager.get("matchStrings", [])
if not match_strings:
    raise SystemExit("expected at least one Chunkah match string, found none")

# Python and JavaScript spell named capture groups differently. The rest of
# each expression uses syntax common to Python's re and Renovate's RE2 engine.
# Renovate's default matchStringsStrategy ("any") runs every string against
# every selected file, so the combined alternation is what a file sees.
matcher = re.compile(
    "|".join(
        "(?:"
        + re.sub(r"\(\?<([A-Za-z][A-Za-z0-9_]*)>", r"(?P<\1>", expression)
        .replace("(?P<currentValue>", f"(?P<currentValue{index}>")
        .replace("(?P<currentDigest>", f"(?P<currentDigest{index}>")
        + ")"
        for index, expression in enumerate(match_strings)
    )
)


def current_value_group(match):
    return next(
        name
        for name, value in match.groupdict().items()
        if value is not None and name.startswith("currentValue")
    )


def pinned_reference(match):
    # The version and, once Renovate has added one, the digest after it. Two
    # pins that agree on the tag but not the digest are two different images.
    index = current_value_group(match)[len("currentValue") :]
    digest = match.groupdict().get(f"currentDigest{index}")
    return match.group(f"currentValue{index}") + (f"@{digest}" if digest else "")


def digest_span_end(match):
    # Where Renovate's rewrite of this pin stops: after the digest when the pin
    # carries one, since a release moves tag and digest together, otherwise
    # after the version.
    index = current_value_group(match)[len("currentValue") :]
    group = f"currentDigest{index}"
    if match.groupdict().get(group) is not None:
        return match.end(group)
    return match.end(f"currentValue{index}")


# A file matched by ignorePaths is skipped before any manager runs, so a pin
# file under an ignored directory is never updated, whatever managerFilePatterns
# says. repository-level ignorePaths replaces the preset's list (mergeable:
# false); without one, config:best-practices ignores **/tests/** among others.
ignore_paths = config.get("ignorePaths")
if ignore_paths is None:
    ignore_paths = ["**/tests/**"]


def glob_regex(pattern):
    # The subset of minimatch (dot: true) that an ignorePaths entry here uses:
    # "**" as a whole segment spans any number of directories, "*" and "?" stay
    # inside one segment, and every other character is literal. Anything this
    # does not model raises, so a new entry cannot be misread as "not ignored".
    if re.search(r"[\[\]{}()!+@\\]", pattern):
        raise SystemExit(f"ignorePaths entry outside the modeled glob subset: {pattern!r}")
    segments = pattern.split("/")
    out = ""
    for index, segment in enumerate(segments):
        last = index == len(segments) - 1
        if segment == "**":
            out += ".*" if last else "(?:[^/]+/)*"
            continue
        out += "".join(
            "[^/]*" if char == "*" else "[^/]" if char == "?" else re.escape(char)
            for char in segment
        )
        if not last:
            out += "/"
    return re.compile(out + r"\Z")


def entry_matches(pattern, relative_path):
    # Renovate documents an ignorePaths entry as "a string or glob pattern".
    # A path counts as ignored under either reading: as a glob matched against
    # the whole repository-relative path, or as a plain string it contains.
    return pattern in relative_path or bool(glob_regex(pattern).match(relative_path))


def ignored(relative_path):
    return any(entry_matches(pattern, relative_path) for pattern in ignore_paths)


# Known answers, so the matcher above cannot drift into calling everything
# "not ignored". Each glob row is minimatch(path, pattern, {dot: true})'s own
# answer; "e2e/" is the one row that only the plain-string reading matches.
for pattern, path, expected in (
    ("e2e/", "tests/e2e/run-e2e.sh", True),
    ("**/*.md", "README.md", True),
    (".github/**", ".github/workflows/build.yml", True),
    ("*.md", "docs/x.md", False),
    ("tests/*", "tests/e2e/run-e2e.sh", False),
    ("**/tests/**", "tests/e2e/run-e2e.sh", True),
    ("tests/e2e/**", "tests/e2e/run-e2e.sh", True),
    ("tests/**", "tests/e2e/run-e2e.sh", True),
    ("README.md", "README.md", True),
    ("**/test/**", "tests/e2e/run-e2e.sh", False),
    ("**/__tests__/**", "tests/e2e/run-e2e.sh", False),
    ("**/tests/**", "README.md", False),
    ("**/vendor/**", ".github/workflows/build.yml", False),
):
    if entry_matches(pattern, path) is not expected:
        raise SystemExit(f"glob model disagrees with minimatch: {pattern!r} on {path!r}")

file_patterns = []
for raw_pattern in manager.get("managerFilePatterns", []):
    if len(raw_pattern) < 2 or not raw_pattern.startswith("/") or not raw_pattern.endswith("/"):
        raise SystemExit(f"unsupported manager file pattern: {raw_pattern!r}")
    file_patterns.append(re.compile(raw_pattern[1:-1]))

# {ref} is the reference a release writes: the new version, followed by a new
# digest when the pin already carries one, so quay.io/coreos/chunkah:v9.8.7 or
# that with @sha256:fff... after it.
NEW_DIGEST = "sha256:" + "f" * 64
files = (
    (".github/workflows/build.yml", "CHUNKAH_IMAGE: quay.io/coreos/chunkah:{ref}"),
    (
        "tests/e2e/run-e2e.sh",
        'CHUNKAH_IMAGE="${{CHUNKAH_IMAGE:-quay.io/coreos/chunkah:{ref}}}"',
    ),
    ("README.md", "`quay.io/coreos/chunkah:{ref}`"),
)

for relative_path, expected_replacement in files:
    text = (repo_root / relative_path).read_text()
    matches = list(matcher.finditer(text))
    eligible = any(pattern.search(relative_path) for pattern in file_patterns) and not ignored(
        relative_path
    )
    values = ",".join(pinned_reference(match) for match in matches)

    def new_reference(match):
        return "v9.8.7" + ("@" + NEW_DIGEST if "@" in pinned_reference(match) else "")

    def replace_version(match):
        start, end = match.start(current_value_group(match)), digest_span_end(match)
        return (
            match.group(0)[: start - match.start()]
            + new_reference(match)
            + match.group(0)[end - match.start() :]
        )

    updated = matcher.sub(replace_version, text)
    replacement_preserved_syntax = bool(matches) and all(
        expected_replacement.format(ref=new_reference(match)) in updated for match in matches
    )
    print(
        relative_path,
        str(eligible).lower(),
        len(matches),
        values,
        str(replacement_preserved_syntax).lower(),
        sep="\t",
    )

# The three files above are a hand-typed list. Derive the real one: every
# tracked file that names a versioned Chunkah image is a pin Renovate has to
# move, and one missing from the list above is a pin nothing checks. This file
# is exempt by name, because its replacement fixtures name v9.8.7.
EXEMPT = "tests/test-renovate.sh"
pin_reference = re.compile(r"quay\.io/coreos/chunkah:v\d+\.\d+\.\d+")
tracked = subprocess.run(
    ["git", "-C", str(repo_root), "ls-files", "-z"],
    check=True,
    capture_output=True,
).stdout.decode().split("\0")
pinning = sorted(
    path
    for path in tracked
    if path
    and (repo_root / path).is_file()
    and pin_reference.search((repo_root / path).read_text(errors="ignore"))
)
print("@pin-files", ",".join(path for path in pinning if path != EXEMPT), sep="\t")
print("@listed-files", ",".join(sorted(path for path, _ in files)), sep="\t")
print("@exempt-still-pins", str(EXEMPT in pinning).lower(), sep="\t")
# Every tracked file ignorePaths hides from every manager, for the cosign cases
# below: a cosign pin in one of these is a pin Renovate never opens.
print("@ignored-tracked", ",".join(path for path in tracked if path and ignored(path)), sep="\t")

# A match string with no currentDigest group gives Renovate nowhere to write a
# digest, and with digest pinning on that errors the whole update branch (this
# is what happened in #18 before digest updates were turned off for Chunkah).
print(
    "@strings-without-digest",
    str(sum("(?<currentDigest>" not in expression for expression in match_strings)),
    sep="\t",
)
PY
); then
    _pass "Chunkah manager can be evaluated"
else
    _fail "Chunkah manager can be evaluated" "failed to load or compile its configuration"
    finish
    exit
fi

mapfile -t rows < <(grep -v '^@' <<<"${analysis}")
assert_eq "all three Chunkah pin files were analyzed" "3" "${#rows[@]}"

declare -A DERIVED=()
while IFS=$'\t' read -r derived_key derived_value; do
    DERIVED["${derived_key}"]="${derived_value}"
done < <(grep '^@' <<<"${analysis}")

assert_eq "every tracked file pinning a Chunkah version is one this test checks" \
    "${DERIVED[@listed-files]}" "${DERIVED[@pin-files]}"
assert_eq "the fixture exemption still applies to a file that names a version" \
    "true" "${DERIVED[@exempt-still-pins]}"
assert_eq "every Chunkah match string can capture the digest Renovate writes" \
    "0" "${DERIVED[@strings-without-digest]}"

IFS=$'\t' read -r workflow_path workflow_eligible workflow_matches workflow_value workflow_replaced <<<"${rows[0]}"
assert_eq "first result is the workflow pin" ".github/workflows/build.yml" "${workflow_path}"
assert_eq "workflow path is selected by managerFilePatterns" "true" "${workflow_eligible}"
assert_eq "workflow contains exactly one Chunkah match" "1" "${workflow_matches}"
assert_eq "workflow replacement changes only the version capture" "true" "${workflow_replaced}"

IFS=$'\t' read -r script_path script_eligible script_matches script_value script_replaced <<<"${rows[1]}"
assert_eq "second result is the e2e script pin" "tests/e2e/run-e2e.sh" "${script_path}"
assert_eq "e2e script path is selected by managerFilePatterns and not ignored" "true" "${script_eligible}"
assert_eq "e2e script contains exactly one Chunkah match" "1" "${script_matches}"
assert_eq "e2e replacement preserves Bash parameter expansion" "true" "${script_replaced}"
assert_eq "workflow and e2e Chunkah pins agree" "${workflow_value}" "${script_value}"

IFS=$'\t' read -r readme_path readme_eligible readme_matches readme_value readme_replaced <<<"${rows[2]}"
assert_eq "third result is the README pin" "README.md" "${readme_path}"
assert_eq "README path is selected by managerFilePatterns and not ignored" "true" "${readme_eligible}"
assert_eq "README contains exactly one Chunkah match" "1" "${readme_matches}"
assert_eq "README replacement keeps the backticked pin" "true" "${readme_replaced}"
assert_eq "workflow and README Chunkah pins agree" "${workflow_value}" "${readme_value}"

# =============================================================================
# Who updates what: Renovate alone, GitHub Actions included
# =============================================================================
#
# Until 2026-11 Dependabot owned GitHub Actions updates and renovate.json
# disabled its github-actions manager. The hive cannot drive Dependabot (it
# ignores `@dependabot` commands from the hive's GitHub App), so a Dependabot
# PR that fell behind waited for the owner. Renovate now owns the Actions pins
# too, and .github/dependabot.yml is gone.
#
# Drift is silent either way. A Dependabot config coming back means duplicate
# pull requests. Renovate's github-actions manager switched off with no
# Dependabot config means the full-SHA `uses:` pins that
# tests/lib/workflow_pins.py requires stop being moved by anything and go stale
# with the suite green -- the pins stay valid, so nothing fails. The cases below
# assert the ownership, not just the presence of a file. A Dependabot config, if
# one reappears, is still read so the collision it would cause is named.

WORKFLOW_PYTHON="${WORKFLOW_PYTHON:-python3}"

if ! "${WORKFLOW_PYTHON}" -c 'import yaml' >/dev/null 2>&1; then
    _fail "the dependency-ownership cases require Python 3 with PyYAML" \
        "install python3-yaml (Debian/Ubuntu) or python3-pyyaml (Fedora)," \
        "or install PyYAML in the interpreter selected by WORKFLOW_PYTHON"
    finish
    exit 1
fi

bot_facts=""
if ! bot_facts=$("${WORKFLOW_PYTHON}" -B - "${REPO_ROOT}" "${DERIVED[@pin-files]}" <<'PY'
import json
import pathlib
import sys

import yaml

repo_root = pathlib.Path(sys.argv[1])
chunkah_pin_files = sorted(filter(None, sys.argv[2].split(",")))
renovate = json.loads((repo_root / "renovate.json").read_text())

sys.path.insert(0, str(repo_root / "tests" / "lib"))
from renovate_rules import decide  # noqa: E402
dependabot_path = repo_root / ".github" / "dependabot.yml"
dependabot = yaml.safe_load(dependabot_path.read_text()) if dependabot_path.is_file() else {}
dependabot = dependabot or {}

# Dependabot names an ecosystem, Renovate names a manager, and the two
# vocabularies differ. An ecosystem missing from this table is reported rather
# than assumed harmless: adding one has to come with a decision about which bot
# owns it, and that decision is what these cases exist to hold.
ECOSYSTEM_TO_MANAGER = {
    "bundler": "bundler",
    "cargo": "cargo",
    "composer": "composer",
    "docker": "dockerfile",
    "github-actions": "github-actions",
    "gitsubmodule": "git-submodules",
    "gomod": "gomod",
    "gradle": "gradle",
    "maven": "maven",
    "npm": "npm",
    "nuget": "nuget",
    "pip": "pip_requirements",
    "terraform": "terraform",
}

updates = dependabot.get("updates") or []
ecosystems = [entry.get("package-ecosystem") for entry in updates]

# A packageRules entry disables a manager outright only when nothing else
# narrows it. One that also carried matchFileNames or matchUpdateTypes would
# leave the manager live everywhere it did not name, which is not the same
# thing as handing the ecosystem to the other bot.
blanket_disabled = set()
for rule in renovate.get("packageRules", []):
    if rule.get("enabled") is not False:
        continue
    if [key for key in rule if key.startswith("match") and key != "matchManagers"]:
        continue
    blanket_disabled.update(rule.get("matchManagers", []))

managers = [
    manager
    for manager in renovate.get("customManagers", [])
    if manager.get("description") == "Track stable Chunkah container releases"
]
chunkah_manager = managers[0] if len(managers) == 1 else {}
chunkah_dep_name = chunkah_manager.get("depNameTemplate", "")

# Every rule replayed in order against every update Renovate can open for each
# pin: a release (major, minor, patch, which also moves the digest), a re-pushed
# tag (digest), and adding a digest to a bare tag (pin, pinDigest). A rule that
# only names the package is not the only way to switch one off: matchDepNames,
# matchDatasources ["docker"], matchFileNames or a bare matchUpdateTypes reach
# it just as well.
chunkah_disabled = []
for relative in chunkah_pin_files:
    for update_type in ("major", "minor", "patch", "digest", "pin", "pinDigest"):
        enabled, _ = decide(
            renovate,
            {
                "name": chunkah_dep_name,
                "manager": "custom.regex",
                "datasource": chunkah_manager.get("datasourceTemplate", ""),
                # The regex manager sets no depType without depTypeTemplate.
                "dep_type": chunkah_manager.get("depTypeTemplate"),
                "type": update_type,
                "file": relative,
            },
        )
        if enabled is False:
            chunkah_disabled.append(f"{relative}:{update_type}")

renovate_owns_actions = "github-actions" not in blanket_disabled
dependabot_owns_actions = "github-actions" in ecosystems
owner = {
    (True, False): "renovate",
    (False, True): "dependabot",
    (True, True): "both",
    (False, False): "neither",
}[(renovate_owns_actions, dependabot_owns_actions)]

# Every place a dependency bot can be configured in this repository. A second
# Renovate config would be read alongside renovate.json and is not covered by
# anything here, so its appearance has to fail rather than pass unseen.
candidates = (
    "renovate.json",
    "renovate.json5",
    ".renovaterc",
    ".renovaterc.json",
    ".github/renovate.json",
    ".github/renovate.json5",
    ".github/dependabot.yml",
    ".github/dependabot.yaml",
)
bot_configs = [name for name in candidates if (repo_root / name).is_file()]

tier_rows = [
    line
    for line in (repo_root / "docs" / "risk-tiers.md").read_text().splitlines()
    if line.startswith("| **2 ")
]
tier_row = tier_rows[0] if len(tier_rows) == 1 else ""

readme = (repo_root / "README.md").read_text()
pin_claim = [
    paragraph
    for paragraph in readme.split("\n\n")
    if "pinned by tag and digest" in paragraph
]
stale_pin_claim = [
    paragraph
    for paragraph in readme.split("\n\n")
    if "disables digest and pin updates" in paragraph or "semver tag only" in paragraph
]

facts = {
    # One line per github-actions entry, so a second copy of it -- two entries
    # opening the same update twice -- reads differently from one.
    "github_actions_updates": ",".join(
        "{}|{}".format(
            entry.get("directory"),
            (entry.get("schedule") or {}).get("interval"),
        )
        for entry in updates
        if entry.get("package-ecosystem") == "github-actions"
    ),
    "github_actions_owner": owner,
    "unknown_ecosystems": ",".join(
        sorted(set(ecosystems) - set(ECOSYSTEM_TO_MANAGER))
    ),
    "ecosystems_renovate_still_owns": ",".join(
        sorted(
            eco
            for eco in ecosystems
            if eco in ECOSYSTEM_TO_MANAGER
            and ECOSYSTEM_TO_MANAGER[eco] not in blanket_disabled
        )
    ),
    "dockerfile_manager_disabled": str("dockerfile" in blanket_disabled).lower(),
    "containerfile_ecosystems": ",".join(
        sorted(eco for eco in ecosystems if ECOSYSTEM_TO_MANAGER.get(eco) == "dockerfile")
    ),
    "chunkah_dep_name": chunkah_dep_name,
    "chunkah_datasource": chunkah_manager.get("datasourceTemplate", ""),
    "chunkah_replayed_files": ",".join(chunkah_pin_files),
    "chunkah_disabled": " ".join(chunkah_disabled),
    "bot_configs": ",".join(bot_configs),
    "bot_configs_missing_from_tier_2": ",".join(
        name for name in bot_configs if name not in tier_row
    ),
    "readme_pin_claims": str(len(pin_claim)),
    "readme_stale_pin_claims": str(len(stale_pin_claim)),
    "readme_pin_claim_names_package": str(
        len(pin_claim) == 1 and bool(chunkah_dep_name) and chunkah_dep_name in pin_claim[0]
    ).lower(),
}

for key in sorted(facts):
    print(key, facts[key], sep="\t")
PY
); then
    _fail "the two bot configurations can be read together" \
        "failed to load renovate.json or the documents it is held against"
    finish
    exit 1
fi
_pass "the two bot configurations can be read together"

declare -A FACT=()
while IFS=$'\t' read -r fact_key fact_value; do
    [[ -n "${fact_key}" ]] || continue
    FACT["${fact_key}"]="${fact_value}"
done <<<"${bot_facts}"

assert_eq "no Dependabot entry updates GitHub Actions" \
    "" "${FACT[github_actions_updates]}"

assert_eq "GitHub Actions updates have exactly one owner, and it is Renovate" \
    "renovate" "${FACT[github_actions_owner]}"

# Patch and minor action updates with green CI merge without the owner, and
# sigstore/cosign-installer's bump never runs on its own pull request (its step
# is main-only). A compromised action release is usually found and pulled
# within days; the wait is the window to catch it before it reaches the
# signing job. Scoped to the github-actions manager: the Chunkah digest
# updates may carry no release date, and a wait could stall them.
release_age_rules=$(jq -c '[.packageRules[] | select(has("minimumReleaseAge"))]' "${CONFIG}")
assert_eq "exactly one packageRule sets a release-age wait" \
    "1" "$(jq 'length' <<<"${release_age_rules}")"
assert_eq "and it applies to the github-actions manager only" \
    '["github-actions"]' "$(jq -c '.[0].matchManagers' <<<"${release_age_rules}")"
assert_eq "and holds a new GitHub Actions release back three days" \
    '"3 days"' "$(jq -c '.[0].minimumReleaseAge' <<<"${release_age_rules}")"
assert_eq "and narrows nothing else" \
    '["description","matchManagers","minimumReleaseAge"]' \
    "$(jq -c '.[0] | keys' <<<"${release_age_rules}")"
assert_eq "and no top-level release-age wait reaches the Chunkah updates" \
    "false" "$(jq 'has("minimumReleaseAge")' "${CONFIG}")"

assert_eq "every Dependabot ecosystem maps to a known Renovate manager" \
    "" "${FACT[unknown_ecosystems]}"

assert_eq "no Dependabot ecosystem duplicates a manager Renovate still runs" \
    "" "${FACT[ecosystems_renovate_still_owns]}"

# The Containerfile's image ARGs are hand-managed and the weekly build tracks
# :stable on purpose. Renovate's dockerfile manager is off for that reason;
# a docker ecosystem here would start opening the pull requests it refuses to.
assert_eq "Renovate's dockerfile manager stays disabled" \
    "true" "${FACT[dockerfile_manager_disabled]}"
assert_eq "and no Dependabot ecosystem updates the Containerfile either" \
    "" "${FACT[containerfile_ecosystems]}"

# Chunkah rewrites the image right before it is pushed and signed, so its pin
# carries a digest, and Renovate has to be free to add and move it. A rule that
# turns digest or pin updates off for the package leaves a bare tag bare, and
# the README's promise below with nothing behind it.
assert_eq "the Chunkah manager tracks the image the workflow pins" \
    "quay.io/coreos/chunkah" "${FACT[chunkah_dep_name]}"
assert_eq "and reads its releases from the image registry" \
    "docker" "${FACT[chunkah_datasource]}"
assert_eq "every Chunkah pin file is replayed against the packageRules" \
    "${DERIVED[@pin-files]}" "${FACT[chunkah_replayed_files]}"
assert_eq "no packageRule, applied in order, turns a Chunkah update off in any pin file" \
    "" "${FACT[chunkah_disabled]}"

assert_eq "the repository configures exactly one dependency bot, Renovate" \
    "renovate.json" "${FACT[bot_configs]}"
assert_eq "and docs/risk-tiers.md rates it Tier 2" \
    "" "${FACT[bot_configs_missing_from_tier_2]}"

# README.md tells a reader the Chunkah pin carries a digest. That claim is true
# only for as long as renovate.json leaves digest updates on, and the two are
# edited separately.
assert_eq "README.md states the tag-and-digest pin exactly once" \
    "1" "${FACT[readme_pin_claims]}"
assert_eq "and names the package it pins" \
    "true" "${FACT[readme_pin_claim_names_package]}"
assert_eq "and no longer says the pin is a tag only" \
    "0" "${FACT[readme_stale_pin_claims]}"

# =============================================================================
# The cosign CLI release: build.yml signs with it, the nightly check verifies
# =============================================================================
#
# sigstore/cosign-installer's `cosign-release` input is a plain string inside a
# `with:` block. Renovate's github-actions manager moves the action's SHA and
# never reads the input,
# so without a custom manager the release that signs every published image
# stays wherever it was last typed. That happened once already: the pin sat at
# the template's v2.6.1 while v2.6.2 to v2.6.5 shipped.
#
# Every `cosign-release:` line in a tracked file is derived here rather than
# listed, so a new signing or verifying step is checked the day it lands.
cosign_facts=""
if cosign_facts=$(python3 -B - "${CONFIG}" "${REPO_ROOT}" "${DERIVED[@ignored-tracked]-}" <<'PY'
import json
import pathlib
import re
import subprocess
import sys

config = json.loads(pathlib.Path(sys.argv[1]).read_text())
repo_root = pathlib.Path(sys.argv[2])
sys.path.insert(0, str(repo_root / "tests" / "lib"))
from renovate_rules import decide  # noqa: E402

ignored_files = set(filter(None, sys.argv[3].split(",")))

managers = [
    manager
    for manager in config.get("customManagers", [])
    if manager.get("customType") == "regex"
    and manager.get("depNameTemplate") == "sigstore/cosign"
]
print(f"manager_count\t{len(managers)}")
manager = managers[0] if len(managers) == 1 else {}
print(f"datasource\t{manager.get('datasourceTemplate', '')}")

file_patterns = [
    re.compile(pattern.strip("/")) for pattern in manager.get("managerFilePatterns", [])
]
matchers = [
    re.compile(re.sub(r"\(\?<([A-Za-z][A-Za-z0-9_]*)>", r"(?P<\1>", expression))
    for expression in manager.get("matchStrings", [])
]

tracked = subprocess.run(
    ["git", "-C", str(repo_root), "ls-files"], check=True, capture_output=True, text=True
).stdout.splitlines()
pin_line = re.compile(r"^\s*cosign-release:\s*(\S+)(?:\s+#.*)?$")

pins = []
pin_files = []
unmatched = []
for relative in tracked:
    path = repo_root / relative
    if not path.is_file():
        continue
    try:
        lines = path.read_text().splitlines()
    except UnicodeDecodeError:
        continue
    for number, line in enumerate(lines, 1):
        found = pin_line.match(line)
        if not found:
            continue
        pins.append(found.group(1).strip("'\""))
        pin_files.append(relative)
        selected = any(pattern.search(relative) for pattern in file_patterns)
        captured = [
            match.group("currentValue")
            for matcher in matchers
            for match in [matcher.search(line)]
            if match
        ]
        if not selected or captured != [found.group(1).strip("'\"")]:
            unmatched.append(f"{relative}:{number}")

print(f"pin_count\t{len(pins)}")
print(f"unmatched\t{' '.join(unmatched)}")
print(f"ignored\t{' '.join(sorted(set(pin_files) & ignored_files))}")


# Every rule replayed in order, for a major, minor and patch bump of each
# pin; see tests/lib/renovate_rules.py.
disabled = []
automerged = []
for relative in sorted(set(pin_files)):
    for update_type in ("major", "minor", "patch"):
        update = {
            "name": "sigstore/cosign",
            "manager": "custom.regex",
            "datasource": manager.get("datasourceTemplate", ""),
            # The regex manager sets no depType without depTypeTemplate.
            "dep_type": manager.get("depTypeTemplate"),
            "type": update_type,
            "file": relative,
        }
        enabled, automerge = decide(config, update)
        if enabled is False:
            disabled.append(f"{relative}:{update_type}")
        if automerge is True:
            automerged.append(f"{relative}:{update_type}")
print(f"disabled\t{' '.join(disabled)}")
print(f"automerged\t{' '.join(automerged)}")

automerge = None
for rule in config.get("packageRules", []):
    if "sigstore/cosign" in rule.get("matchPackageNames", []) and "automerge" in rule:
        automerge = rule["automerge"]
print(f"last_automerge\t{json.dumps(automerge)}")
PY
); then
    _pass "the cosign manager can be evaluated"
else
    _fail "the cosign manager can be evaluated" "failed to load renovate.json or the tracked files"
fi

declare -A COSIGN=()
while IFS=$'\t' read -r key value; do
    [[ -n "${key}" ]] && COSIGN["${key}"]="${value}"
done <<<"${cosign_facts}"

assert_eq "exactly one regex manager tracks the cosign CLI release" \
    "1" "${COSIGN[manager_count]:-}"
assert_eq "and reads its versions from cosign's GitHub releases" \
    "github-releases" "${COSIGN[datasource]:-}"
assert_eq "the tree still pins the cosign release in both workflows" \
    "2" "${COSIGN[pin_count]:-}"
assert_eq "every cosign-release pin is selected and captured by that manager" \
    "" "${COSIGN[unmatched]-missing}"
# The signature format is what README.md's `cosign verify` and the nightly
# check depend on, so a new release is reviewed, never merged by the bot.
assert_eq "the last packageRule that decides it never automerges a cosign bump" \
    "false" "${COSIGN[last_automerge]:-}"
# The same question asked of every rule, in order, for a major, minor and patch
# bump of each pin: the one that names cosign can be overridden by a later rule
# that reaches it another way, and a rule that turns it off is as silent as no
# manager at all.
assert_eq "no cosign-release pin sits in a path ignorePaths hides from Renovate" \
    "" "${COSIGN[ignored]-missing}"
assert_eq "no packageRule turns a cosign bump off, in any workflow, for any update type" \
    "" "${COSIGN[disabled]-missing}"
assert_eq "and none, applied in order, leaves a cosign bump set to automerge" \
    "" "${COSIGN[automerged]-missing}"

# =============================================================================
# Release downloads: every one a workflow makes has a manager
# =============================================================================
#
# A release URL inside a `run:` block is a pin no built-in Renovate manager
# reads. boot-test.yml's bcvk download had none, so it stayed at v0.19.0 while
# newer releases shipped. Every download is derived from the workflows, so a new
# one fails here until a manager reads both its version and its checksum.
# `releases/latest/download/` names no version, so nothing can track it and it
# fails too.
download_facts=""
if download_facts=$(python3 -B - "${CONFIG}" "${REPO_ROOT}" "${DERIVED[@ignored-tracked]-}" <<'PY'
import json
import pathlib
import re
import subprocess
import sys

config = json.loads(pathlib.Path(sys.argv[1]).read_text())
repo_root = pathlib.Path(sys.argv[2])
sys.path.insert(0, str(repo_root / "tests" / "lib"))
from renovate_rules import decide  # noqa: E402

ignored_files = set(filter(None, sys.argv[3].split(",")))
url = re.compile(r"github\.com/([\w.-]+/[\w.-]+)/releases/(?:latest/download|download/([^/\s\"']+))/")
managers = {
    manager["depNameTemplate"]: manager
    for manager in config.get("customManagers", [])
    if manager.get("customType") == "regex" and "depNameTemplate" in manager
}

tracked = subprocess.run(
    ["git", "-C", str(repo_root), "ls-files", ".github/workflows"],
    check=True, capture_output=True, text=True,
).stdout.splitlines()

downloads = []
untracked = []
disabled = []
for relative in tracked:
    path = repo_root / relative
    if not path.is_file():
        continue
    text = path.read_text()
    code = "\n".join(line for line in text.splitlines() if not line.lstrip().startswith("#"))
    for repository, version in sorted(set(url.findall(code))):
        downloads.append(repository)
        manager = managers.get(repository, {})
        selected = relative not in ignored_files and any(
            re.search(pattern.strip("/"), relative)
            for pattern in manager.get("managerFilePatterns", [])
        )
        captured = [
            match.groupdict()
            for expression in manager.get("matchStrings", [])
            for match in re.finditer(re.sub(r"\(\?<(?=[A-Za-z])", "(?P<", expression), text)
        ]
        # The checksum has to move with the version, or the update fails
        # sha256sum on every run.
        if not (
            selected
            and any(c.get("currentValue") == version and c.get("currentDigest") for c in captured)
        ):
            untracked.append(f"{relative}:{repository}")
        for update_type in ("major", "minor", "patch"):
            enabled, _ = decide(config, {
                "name": repository,
                "manager": "custom.regex",
                "datasource": manager.get("datasourceTemplate", ""),
                "dep_type": manager.get("depTypeTemplate"),
                "type": update_type,
                "file": relative,
            })
            if enabled is False:
                disabled.append(f"{relative}:{repository}:{update_type}")

print(f"downloads\t{' '.join(downloads)}")
print(f"untracked\t{' '.join(untracked)}")
print(f"disabled\t{' '.join(disabled)}")
bcvk = managers.get("bootc-dev/bcvk", {})
print(f"bcvk_datasource\t{bcvk.get('datasourceTemplate', '')}")
allowed = [
    rule["allowedVersions"].strip("/")
    for rule in config.get("packageRules", [])
    if "bootc-dev/bcvk" in rule.get("matchPackageNames", []) and "allowedVersions" in rule
]
offered = [
    tag for tag in ("v0.22.0", "v0.22.0-rc1")
    if len(allowed) == 1 and re.search(allowed[0], tag)
]
print(f"bcvk_offered\t{' '.join(offered)}")
PY
); then
    _pass "the workflows' release downloads can be evaluated"
else
    _fail "the workflows' release downloads can be evaluated" "failed to load renovate.json or a workflow"
fi

declare -A DOWNLOADS=()
while IFS=$'\t' read -r key value; do
    [[ -n "${key}" ]] && DOWNLOADS["${key}"]="${value}"
done <<<"${download_facts}"

assert_eq "the boot test's bcvk download is found" \
    "bootc-dev/bcvk" "${DOWNLOADS[downloads]:-}"
assert_eq "a manager reads the version and checksum of every release a workflow downloads" \
    "" "${DOWNLOADS[untracked]-missing}"
assert_eq "no packageRule turns one of those updates off" \
    "" "${DOWNLOADS[disabled]-missing}"
# github-releases has no file checksum to offer; this datasource computes it.
assert_eq "the bcvk manager reads its checksum from the release's files" \
    "github-release-attachments" "${DOWNLOADS[bcvk_datasource]:-}"
assert_eq "and offers final bcvk releases only" \
    "v0.22.0" "${DOWNLOADS[bcvk_offered]:-}"

# =============================================================================
# The hive-review label on routine updates
# =============================================================================
#
# The hive merges a green Renovate pull request on its own only when the pull
# request carries hive-review. Routine updates (minor, patch, digest, pin,
# pinDigest) get it; a major update and every package whose rule turns
# automerge off must end with no such label. Every rule is replayed in order, so
# a labelling rule placed after the one that clears a package's labels fails
# here. See tests/lib/renovate_rules.py.
label_facts=""
if label_facts=$(python3 - "${CONFIG}" "${REPO_ROOT}" <<'PY'
import json
import pathlib
import sys

config = json.loads(pathlib.Path(sys.argv[1]).read_text())
sys.path.insert(0, str(pathlib.Path(sys.argv[2]) / "tests" / "lib"))
from renovate_rules import labels_for  # noqa: E402

LABEL = "hive-review"
ROUTINE = ("minor", "patch", "digest", "pin", "pinDigest")
ALL_TYPES = ("major",) + ROUTINE


def update(name, manager, datasource, update_type):
    return {
        "name": name,
        "manager": manager,
        "datasource": datasource,
        "dep_type": None,
        "type": update_type,
        "file": ".github/workflows/build.yml",
    }


# Packages whose rule turns automerge off, derived so a new one is covered.
excluded = sorted(
    {
        name
        for rule in config.get("packageRules", [])
        if rule.get("automerge") is False
        for name in rule.get("matchPackageNames", [])
    }
)
print(f"excluded\t{' '.join(excluded)}")

routine_missing = []
for manager, datasource, name in (
    ("github-actions", "github-tags", "actions/checkout"),
    ("custom.regex", "docker", "quay.io/coreos/chunkah"),
):
    for update_type in ROUTINE:
        labels = labels_for(config, update(name, manager, datasource, update_type))
        if LABEL not in labels:
            routine_missing.append(f"{name}:{update_type}")
print(f"routine_missing\t{' '.join(routine_missing)}")

major_labelled = []
for manager, datasource, name in (
    ("github-actions", "github-tags", "actions/checkout"),
    ("custom.regex", "docker", "quay.io/coreos/chunkah"),
    ("custom.regex", "github-releases", "sigstore/cosign"),
):
    labels = labels_for(config, update(name, manager, datasource, "major"))
    if LABEL in labels:
        major_labelled.append(name)
print(f"major_labelled\t{' '.join(major_labelled)}")

excluded_labelled = []
for name in excluded:
    for update_type in ALL_TYPES:
        labels = labels_for(config, update(name, "custom.regex", "github-releases", update_type))
        if LABEL in labels:
            excluded_labelled.append(f"{name}:{update_type}")
print(f"excluded_labelled\t{' '.join(excluded_labelled)}")
PY
); then
    _pass "the hive-review labelling can be evaluated"
else
    _fail "the hive-review labelling can be evaluated" "failed to load renovate.json"
fi

declare -A LABELS=()
while IFS=$'\t' read -r key value; do
    [[ -n "${key}" ]] && LABELS["${key}"]="${value}"
done <<<"${label_facts}"

assert_eq "the package whose rule turns automerge off is still sigstore/cosign" \
    "sigstore/cosign" "${LABELS[excluded]:-}"
assert_eq "every routine update gets the hive-review label" \
    "" "${LABELS[routine_missing]-missing}"
assert_eq "a major update gets no hive-review label" \
    "" "${LABELS[major_labelled]-missing}"
assert_eq "no update of a package with automerge off gets the hive-review label" \
    "" "${LABELS[excluded_labelled]-missing}"

# =============================================================================
# The safety page names the label that lets Hive merge
# =============================================================================
#
# docs/SECURITY-AI.md's "Labels carry authority" section says automation must
# never apply a label that means approval. renovate.json applies hive-review,
# which lets Hive merge, so that section has to name it outside the fenced
# approval list. Every other label renovate.json applies must stay off that
# list.
page_facts=""
if page_facts=$(python3 -B - "${CONFIG}" "${REPO_ROOT}/docs/SECURITY-AI.md" <<'PY'
import json
import pathlib
import re
import sys

# Labels that let Hive merge a pull request.
MERGE_LABELS = {"hive-review"}


def applied(node):
    """Yield every label any "labels" or "addLabels" key in the config applies."""
    if isinstance(node, dict):
        for key, value in node.items():
            if key in ("labels", "addLabels"):
                yield from value
            else:
                yield from applied(value)
    elif isinstance(node, list):
        for value in node:
            yield from applied(value)


labels = set(applied(json.loads(pathlib.Path(sys.argv[1]).read_text())))
page = pathlib.Path(sys.argv[2]).read_text()
found = re.search(r"^## Labels carry authority[^\n]*\n(.*?)(?=^## |\Z)", page, re.M | re.S)
section = found.group(1) if found else ""
fence = re.compile(r"^[ \t]*```[^\n]*\n(.*?)^[ \t]*```", re.M | re.S)
approval = {label for block in fence.findall(section) for label in block.split()}
prose = fence.sub("", section)

merging = labels & MERGE_LABELS
print(f"merging\t{' '.join(sorted(merging))}")
print(f"unnamed\t{' '.join(sorted(x for x in merging if f'`{x}`' not in prose))}")
print(f"approval_read\t{str(bool(approval)).lower()}")
print(f"other_approval\t{' '.join(sorted((labels - MERGE_LABELS) & approval))}")
PY
); then
    _pass "the safety page's label section can be evaluated"
else
    _fail "the safety page's label section can be evaluated" \
        "failed to load renovate.json or docs/SECURITY-AI.md"
fi

declare -A PAGE=()
while IFS=$'\t' read -r key value; do
    [[ -n "${key}" ]] && PAGE["${key}"]="${value}"
done <<<"${page_facts}"

assert_eq "renovate.json applies the label that lets Hive merge" \
    "hive-review" "${PAGE[merging]:-}"
assert_eq "docs/SECURITY-AI.md's label section names every applied label that lets Hive merge" \
    "" "${PAGE[unnamed]-missing}"
assert_eq "the section's approval list was read" \
    "true" "${PAGE[approval_read]:-}"
assert_eq "no other label renovate.json applies is on that approval list" \
    "" "${PAGE[other_approval]-missing}"

# =============================================================================
# When Renovate rewrites its own branches
# =============================================================================
#
# Renovate opens a minor and a major PR for the same pin side by side, both
# editing the same line. Once one merges the other conflicts, and with
# rebaseWhen "never" it stays conflicted until someone ticks its rebase
# checkbox: the cosign v3 PR did exactly that after the v2.6.5 one merged.
# "conflicted" regenerates a branch only when it conflicts, so a branch that is
# merely behind main costs no extra CI run. Not "auto", which turns into
# "behind-base-branch" once automerge or required up-to-date branches appear.
assert_eq "Renovate rebases a pull request only once it conflicts with main" \
    "conflicted" "$(jq -r '.rebaseWhen // "unset"' "${CONFIG}")"

finish
