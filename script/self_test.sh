#!/usr/bin/env bash
# Tests the check scripts that decide by pattern or by date (warning_gate.sh, forbidden_suppressions.sh,
# no_javascript.sh, check_integrity.sh, outdated_tools.sh) on examples that must fail and examples that must pass.
# Every example runs on a throwaway repository with a copy of the scripts; gh, curl, npm and pip are replaced by
# stand-ins that print prepared answers, so the test needs no network. It runs the same with GNU and BSD tools.
# A successful run prints one line; the examples (which quote what the gates look for) are printed only when one
# of them fails.
# Needs git, jq and openssl.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly root

work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT

examples=0
failed=0
output=''
# expect <pass|fail> <description> <command>...: runs the command and compares how it ends; keeps its output.
expect() {
  local want=${1} description=${2} got=pass
  shift 2
  output=$("$@" 2>&1) || got=fail
  examples=$((examples + 1))
  if [[ ${got} != "${want}" ]]; then
    failed=$((failed + 1))
    printf 'not ok: %s: expected to %s\n%s\n\n' "${description}" "${want}" "${output}"
  fi
}

# Prints the path of a new repository that holds a copy of the scripts.
sandbox() {
  local box
  box=$(mktemp -d "${work}/XXXXXX")
  mkdir "${box}/script"
  cp "${root}"/script/*.sh "${box}/script/"
  git -C "${box}" init --quiet --initial-branch=main > /dev/null 2>&1
  echo "${box}"
}

# Writes <content> to <path> of the repository <box> and stages every file.
put() {
  local box=${1} path=${2} content=${3}
  mkdir -p "$(dirname "${box}/${path}")"
  printf '%s\n' "${content}" > "${box}/${path}"
  git -C "${box}" add --all
}

# Writes an executable stand-in for a command; its body is read from the standard input.
stand_in() {
  local directory=${1} name=${2}
  mkdir -p "${directory}"
  {
    printf '#!/usr/bin/env bash\n'
    cat
  } > "${directory}/${name}"
  chmod 0755 "${directory}/${name}"
}

# --- warning_gate.sh: one job, whose log is the file named by SELF_TEST_LOG.
box=$(sandbox)
stand_in "${box}/bin" gh <<< 'printf "1\texample\n"'
stand_in "${box}/bin" curl << 'STAND_IN'
cat "${SELF_TEST_LOG}"
STAND_IN
gate() {
  env PATH="${box}/bin:${PATH}" SELF_TEST_LOG="${box}/log" GH_TOKEN=none GITHUB_REPOSITORY=owner/name \
    GITHUB_RUN_ID=1 GATE_JOB_NAME=gate "${box}/script/warning_gate.sh"
}

flagged=(
  'npm warn deprecated example@1.0.0: use another package'
  '2026-01-31T00:00:00.0000000Z Warning: something happened'
  '##[warning]Something happened'
  'WARN[0001] something happened'
  '[warn] something happened'
  'found 3 warnings'
  'Compiled with warnings.'
  '1 error, 2 warnings generated'
  '10 warnings'
  '0 warnings, 1 deprecated call'
  'example.py:3: FutureWarning: this changes soon'
  'UserWarning: something happened'
  'DeprecationWarning: this goes away'
  'The command is deprecated'
  'DEPRECATION: this goes away'
  'Node.js 20 actions are deprecated.'
  'the user was warned about it'
  $'\033[33mwarning:\033[0m in color'
  'dpkg: warning: something else happened'
)
printf '%s\n' "${flagged[@]}" > "${box}/log"
expect fail 'warning_gate.sh on lines that hold a warning' gate
hits=$(grep -cE -e '^[0-9]+:' <<< "${output}" || true)
expect pass "warning_gate.sh reports each of the ${#flagged[@]} lines (it reported ${hits})" \
  test "${hits}" -eq "${#flagged[@]}"

passing=(
  "##[group]Run node_modules/.bin/stylelint --max-warnings 0 '**/*.css'"
  'tar --warning=no-unknown-keyword -xf archive.tar'
  '  NODE_OPTIONS: --throw-deprecation'
  'script/warning_gate.sh'
  '0 warnings'
  '0 errors, 0 warnings'
  'No warnings found.'
  "dpkg: warning: while removing docker-ce, directory '/usr/libexec/docker' not empty so not removed"
  'Looking forward to the award'
)
printf '%s\n' "${passing[@]}" > "${box}/log"
expect pass 'warning_gate.sh on lines that hold no warning' gate

# --- forbidden_suppressions.sh
box=$(sandbox)
put "${box}" .github/workflows/example.yml "    if: \${{ !cancelled() }}
      - run: stylelint --max-warnings 0 '**/*.css'
      - run: shellcheck --enable=all --severity=style script/*.sh
      - run: gitleaks git --redact --verbose --exit-code 1 ."
expect pass 'forbidden_suppressions.sh on the options that the workflows use' "${box}/script/forbidden_suppressions.sh"

suppressions=(
  '.github/workflows/example.yml:        continue-on-error: true'
  '.github/workflows/example.yml:        run: npm audit --audit-level=low || true'
  '.github/workflows/example.yml:        if: false'
  '.github/workflows/example.yml:    if: $'"{{ false }}"
  '.github/workflows/example.yml:        run: shellcheck -e SC2086 script/example.sh'
  '.github/workflows/example.yml:        run: shellcheck --severity=error script/example.sh'
  '.github/workflows/example.yml:        run: pa11y --threshold 5 http://127.0.0.1:8080/'
  '.github/workflows/example.yml:        run: gitleaks git --exit-code 0 .'
  '.github/workflows/example.yml:        run: stylelint --max-warnings 99 style.css'
  '.github/workflows/example.yml:        run: yamllint -d relaxed .'
  '.github/workflows/example.yml:        run: lychee --accept 404 index.html'
  '.github/workflows/example.yml:        run: set +e'
  '.githooks/pre-commit:script/check.sh --fast || true'
  'script/example.sh:# shellcheck disable=SC2086'
  'pa11y/example.json:{ "threshold": 2 }'
  'style.css:/* stylelint-disable */'
)
for example in "${suppressions[@]}"; do
  box=$(sandbox)
  put "${box}" "${example%%:*}" "${example#*:}"
  expect fail "forbidden_suppressions.sh on ${example}" "${box}/script/forbidden_suppressions.sh"
done

# --- no_javascript.sh
box=$(sandbox)
cp "${root}"/*.html "${root}"/*.svg "${box}/"
git -C "${box}" add --all
expect pass 'no_javascript.sh on the pages of the site' "${box}/script/no_javascript.sh"

javascript=(
  'page.html:<script src="example.js"></script>'
  'page.html:<a href="example.html"onclick="run()">example</a>'
  'page.html:<svg/onload=run()>'
  $'page.html:<body\tonload=run()>'
  'page.html:<p onclick = "run()">example</p>'
  'page.html:<a href="javascript:run()">example</a>'
  'page.html:<a href="&#106;avascript:run()">example</a>'
  'page.html:<a href="java&Tab;script:run()">example</a>'
  'page.html:<iframe srcdoc="example"></iframe>'
  'page.html:<meta http-equiv="refresh" content="0; url=https://example.com/">'
  'image.svg:<svg xmlns="http://www.w3.org/2000/svg" onload="run()"></svg>'
  'example.js:run();'
)
for example in "${javascript[@]}"; do
  box=$(sandbox)
  put "${box}" "${example%%:*}" "${example#*:}"
  expect fail "no_javascript.sh on ${example}" "${box}/script/no_javascript.sh"
done

# --- check_integrity.sh
box=$(sandbox)
put "${box}" style.css 'body { margin: 0; }'
hash="sha384-$(openssl dgst -sha384 -binary "${box}/style.css" | openssl base64 -A)"
stale='sha384-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
put "${box}" page.html "<link
  rel=\"stylesheet\"
  href=\"style.css\"
  integrity=\"${hash}\"
>"
expect pass 'check_integrity.sh on a link with the hash of the stylesheet' "${box}/script/check_integrity.sh"
put "${box}" page.html "<!-- integrity=\"${hash}\" -->
<link rel=\"stylesheet\" href=\"style.css\" integrity=\"${stale}\">"
expect fail 'check_integrity.sh on a stale hash beside the right one in a comment' "${box}/script/check_integrity.sh"
put "${box}" page.html "<link rel=\"stylesheet\" href=\"style.css\" integrity=\"${hash}\">
<link rel=\"stylesheet\" href=\"other.css\">"
expect fail 'check_integrity.sh on a second stylesheet without a hash' "${box}/script/check_integrity.sh"
put "${box}" page.html "<link rel=\"stylesheet\" href=\"other.css\" integrity=\"${hash}\">"
expect fail 'check_integrity.sh on another stylesheet' "${box}/script/check_integrity.sh"
put "${box}" page.html '<p>example</p>'
expect fail 'check_integrity.sh on a page without a stylesheet' "${box}/script/check_integrity.sh"

# --- outdated_tools.sh: every release index is a prepared file of ${box}/answers.
box=$(sandbox)
answers="${box}/answers"
mkdir "${answers}"
stand_in "${box}/bin" gh << 'STAND_IN'
cat "${SELF_TEST_ANSWERS}/tool.json"
STAND_IN
stand_in "${box}/bin" npm << 'STAND_IN'
cat "${SELF_TEST_ANSWERS}/package.json"
STAND_IN
stand_in "${box}/bin" curl << 'STAND_IN'
case "${*: -1}" in
  *nodejs.org*) cat "${SELF_TEST_ANSWERS}/node.json" ;;
  *adoptium*) echo '{"most_recent_feature_release": 27}' ;;
  *python-versions*) cat "${SELF_TEST_ANSWERS}/python.json" ;;
  *) exit 1 ;;
esac
STAND_IN
# pip: the file pip-<Python version> holds what pip prints; pip fails unless the file is empty.
stand_in "${box}/bin" python3 << 'STAND_IN'
while (($# > 0)); do
  [[ ${1} != --python-version ]] || version=${2}
  shift
done
cat "${SELF_TEST_ANSWERS}/pip-${version}"
[[ ! -s "${SELF_TEST_ANSWERS}/pip-${version}" ]]
STAND_IN
outdated() {
  env PATH="${box}/bin:${PATH}" SELF_TEST_ANSWERS="${answers}" "${box}/script/outdated_tools.sh"
}
# The date of <days> days ago.
ago() {
  jq --null-input --raw-output --argjson days "${1}" 'now - $days * 86400 | todate'
}
day1=$(ago 1)
day2=$(ago 2)
day8=$(ago 8)
day10=$(ago 10)
day30=$(ago 30)
# The answers of a repository whose every pin is current. The tool has a newer release of an older series.
current() {
  mkdir -p "${box}/tools" "${box}/.github/workflows"
  printf '{ "devDependencies": { "example": "1.0.0" } }\n' > "${box}/package.json"
  printf 'shfmt 3.0.0 0000\n' > "${box}/tools/releases.txt"
  : > "${box}/tools/requirements.txt"
  printf '26.0.0\n' > "${box}/.node-version"
  printf '3.14\n' > "${box}/.python-version"
  printf '          java-version: "27"\n' > "${box}/.github/workflows/ci.yml"
  printf '      default-days: 7\n      default-days: 7\n' > "${box}/.github/dependabot.yml"
  package_releases 1.0.0 "${day30}"
  tool_releases v2.9.9 "${day10}" v3.0.0 "${day30}"
  printf '[{ "version": "v26.0.0", "date": "2026-01-01" }]\n' > "${answers}/node.json"
  printf '[{ "version": "3.14.2", "stable": true }]\n' > "${answers}/python.json"
  : > "${answers}/pip-3.14"
  : > "${answers}/pip-3.15"
}
# package_releases <version> <date>...: the answer of `npm view`; the last version is tagged as the latest.
package_releases() {
  local time='{}' latest=''
  while (($# > 0)); do
    time=$(jq --arg version "${1}" --arg date "${2%Z}.000Z" '.[$version] = $date' <<< "${time}")
    latest=${1}
    shift 2
  done
  jq --null-input --argjson time "${time}" --arg latest "${latest}" \
    '{ time: $time, "dist-tags": { latest: $latest } }' > "${answers}/package.json"
}
# tool_releases <tag> <date>...: the answer of the GitHub releases API.
tool_releases() {
  local releases='[]'
  while (($# > 0)); do
    releases=$(jq --arg tag "${1}" --arg date "${2}" \
      '. + [{ tag_name: $tag, published_at: $date, draft: false, prerelease: false }]' <<< "${releases}")
    shift 2
  done
  printf '%s\n' "${releases}" > "${answers}/tool.json"
}
no_wheel='ERROR: Could not find a version that satisfies the requirement example==1.0 (from versions: none)
ERROR: No matching distribution found for example==1.0'

current
expect pass 'outdated_tools.sh when every pin is current' outdated

current
package_releases 1.0.0 "${day30}" 1.0.1 "${day2}"
expect pass 'outdated_tools.sh on an npm release inside the cooldown' outdated
expect pass 'outdated_tools.sh names the release inside the cooldown' grep -qF '1.0.1 is newer' <<< "${output}"

current
package_releases 1.0.0 "${day30}" 1.0.1 "${day8}"
expect fail 'outdated_tools.sh on an npm release past the cooldown' outdated

current
package_releases 1.0.0 "${day30}" 1.0.1 "${day8}" 1.0.2 "${day1}"
expect fail 'outdated_tools.sh on an npm release past the cooldown that a newer one follows' outdated
expect pass 'outdated_tools.sh names the release past the cooldown' grep -qF 'but 1.0.1 has been public' <<< "${output}"

current
tool_releases v3.0.1 "${day2}" v3.0.0 "${day30}"
expect pass 'outdated_tools.sh on a tool release inside the cooldown' outdated

current
tool_releases v3.0.1 "${day8}" v3.0.0 "${day30}"
expect fail 'outdated_tools.sh on a tool release past the cooldown' outdated

current
printf '[{ "version": "v26.1.0", "date": "2026-01-02" }, { "version": "v26.0.0", "date": "2026-01-01" }]\n' \
  > "${answers}/node.json"
expect fail 'outdated_tools.sh on a Node.js release past the cooldown' outdated

current
printf '      default-days: 7\n      default-days: 3\n' > "${box}/.github/dependabot.yml"
expect fail 'outdated_tools.sh when the Dependabot cooldowns differ' outdated

current
printf '[{ "version": "3.15.0", "stable": true }]\n' > "${answers}/python.json"
expect fail 'outdated_tools.sh when the linters have wheels for the newer Python' outdated

printf '%s\n' "${no_wheel}" > "${answers}/pip-3.15"
expect pass 'outdated_tools.sh when a linter has no wheel for the newer Python' outdated

printf 'ERROR: Could not install packages due to an OSError: connection refused\n%s\n' "${no_wheel}" \
  > "${answers}/pip-3.15"
expect fail 'outdated_tools.sh when pip reports anything besides a missing wheel' outdated

printf '%s\n' "${no_wheel}" > "${answers}/pip-3.15"
printf '%s\n' "${no_wheel}" > "${answers}/pip-3.14"
expect fail 'outdated_tools.sh when the wheels for the pinned Python cannot be downloaded either' outdated

: > "${answers}/pip-3.14"
printf '[{ "version": "3.16.0", "stable": true }]\n' > "${answers}/python.json"
printf '%s\n' "${no_wheel}" > "${answers}/pip-3.16"
expect fail 'outdated_tools.sh when Python is two minor versions behind' outdated

if ((failed > 0)); then
  printf '%s of %s examples failed.\n' "${failed}" "${examples}"
  exit 1
fi
printf 'ok: %s examples\n' "${examples}"
