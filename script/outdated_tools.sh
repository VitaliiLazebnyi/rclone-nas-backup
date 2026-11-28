#!/usr/bin/env bash
# Fails while anything that the repository pins is behind a release that has been public for at least the
# Dependabot cooldown (the default-days of .github/dependabot.yml): the npm packages of package.json, the tools of
# tools/releases.txt (release binaries and npm) and Node.js (.node-version). A newer release that is still inside
# the cooldown is reported and does not fail, so this check never asks for an update that Dependabot is told to
# hold back (it rejects a dependabot.yml with any cooldown setting besides default-days, which it would not
# apply). Python (.python-version) and the Java of the Nu validator (the java-version of the CI workflow) are
# compared with the newest release directly: their indexes publish no release date.
# Run by the Security workflow (pull requests, main, weekly) and by script/check.sh.
# Needs curl, jq, npm, Python 3 with pip, and gh, authenticated (GH_TOKEN in CI).
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly root

wheels=$(mktemp -d)
trap 'rm -rf "${wheels}"' EXIT

# One cooldown for every Dependabot ecosystem, and for this check.
days=$(sed -nE 's/^ *default-days: *([0-9]+) *$/\1/p' "${root}/.github/dependabot.yml" | sort -u)
if [[ ! ${days} =~ ^[0-9]+$ ]]; then
  echo '.github/dependabot.yml must set the same cooldown default-days for every ecosystem' >&2
  exit 1
fi
# This check applies default-days alone. A longer cooldown for some releases, or a list of the packages that have
# one, would make Dependabot hold back a release that this check then demands.
if grep -qE -e '^ *(semver-(major|minor|patch)-days|include|exclude):' "${root}/.github/dependabot.yml"; then
  echo '.github/dependabot.yml must set default-days and no other cooldown setting' >&2
  exit 1
fi

status=0
compare() {
  local name=${1} pinned=${2} newest=${3}
  if [[ ${pinned} == "${newest}" ]]; then
    printf '%s %s is the newest release\n' "${name}" "${pinned}"
  else
    printf '::error::%s is pinned to %s, but the newest release is %s\n' "${name}" "${pinned}" "${newest}"
    status=1
  fi
}

# Takes the releases of <name> as a JSON array of {version, date} (the date as 2026-01-31T00:00:00Z) and fails when
# a release newer than <pinned> is at least ${days} days old. Only the releases numbered like 1.2.3 count, and
# <pinned> must be one of them: a list without it (an empty answer, tags that are written differently) says
# nothing about what is newer.
compare_aged() {
  local name=${1} pinned=${2} releases=${3}
  local due='' newest='' listed=''
  read -r due newest listed < <(jq --raw-output --arg pinned "${pinned}" --argjson days "${days}" '
    def parts: split(".") | map(tonumber);
    ($pinned | parts) as $have
    | map(select(.version | test("^[0-9]+([.][0-9]+)*$"))) as $releases
    | ($releases | map(select((.version | parts) > $have))) as $newer
    | ($newer | map(select(now - (.date | fromdateiso8601) >= $days * 86400)) | max_by(.version | parts)) as $due
    | ($newer | max_by(.version | parts)) as $newest
    | "\($due.version // "-") \($newest.version // "-") \($releases | any(.version == $pinned))"' \
    <<< "${releases}") || true
  if [[ -z ${listed} ]]; then
    printf '::error::%s: the releases could not be read\n' "${name}"
    status=1
  elif [[ ${listed} != true ]]; then
    printf '::error::%s: the pinned version %s is not among the releases\n' "${name}" "${pinned}"
    status=1
  elif [[ ${due} != - ]]; then
    printf '::error::%s is pinned to %s, but %s has been public for at least %s days\n' \
      "${name}" "${pinned}" "${due}" "${days}"
    status=1
  elif [[ ${newest} != - ]]; then
    printf '%s %s: %s is newer, but has been public for less than %s days (cooldown)\n' \
      "${name}" "${pinned}" "${newest}" "${days}"
  else
    printf '%s %s is the newest release\n' "${name}" "${pinned}"
  fi
}

fetch() {
  curl --fail --silent --show-error --location "${1}"
}

# The npm packages, up to the release that the registry tags as the latest. (Depending on its version, npm prints
# the answer as an object or as a list of one object.)
packages=$(jq --raw-output '(.dependencies // {}) + (.devDependencies // {}) | to_entries[] | "\(.key) \(.value)"' \
  "${root}/package.json")
while read -r package version; do
  [[ -n ${package} ]] || continue
  releases=$(npm view "${package}" time dist-tags --json | jq '
    def parts: split(".") | map(tonumber);
    (if type == "array" then .[0] else . end) as $package
    | ($package["dist-tags"].latest | parts) as $latest
    | $package.time | to_entries
    | map(select(.key | test("^[0-9]+[.][0-9]+[.][0-9]+$")) | select((.key | parts) <= $latest)
        | {version: .key, date: (.value | sub("[.][0-9]+Z$"; "Z"))})')
  compare_aged "${package} (npm)" "${version}" "${releases}"
done <<< "${packages}"

# The release tags read v1.2.3, or lychee-v1.2.3 for lychee. Drafts and pre-releases do not count. Every page of
# the releases is read (gh prints one JSON array for each): a repository that also publishes other packages, as
# npm/cli does, moves the pinned release off the first page within months.
tools=$("${root}/script/install_tools.sh" --list)
while read -r tool version repo; do
  releases=$(gh api --paginate "repos/${repo}/releases?per_page=100" \
    | jq --slurp --arg tool "${tool}" 'add | map(select((.draft or .prerelease) | not)
        | select(.tag_name | test("^(\($tool)-)?v[0-9]+([.][0-9]+)*$"))
        | {version: (.tag_name | sub("^(\($tool)-)?v"; "")), date: .published_at})')
  compare_aged "${tool}" "${version}" "${releases}"
done <<< "${tools}"

# The Node.js releases that are not pre-releases; the index dates them by day.
node_version=$(tr -d '[:space:]' < "${root}/.node-version")
releases=$(fetch https://nodejs.org/dist/index.json \
  | jq 'map({version: (.version | ltrimstr("v")), date: "\(.date)T00:00:00Z"})')
compare_aged Node.js "${node_version}" "${releases}"

java_latest=$(fetch https://api.adoptium.net/v3/info/available_releases | jq --raw-output .most_recent_feature_release)
java_version=$(sed -nE 's/^ *java-version: *"?([0-9]+)"?$/\1/p' "${root}/.github/workflows/ci.yml")
compare 'Java (Temurin)' "${java_version}" "${java_latest}"

# Downloads the wheels of tools/requirements.txt as CI installs them, for the Python version that the caller adds;
# pip then prints only what goes wrong.
download=(python3 -m pip download --quiet --disable-pip-version-check --no-deps --only-binary :all:
  --implementation cp --platform manylinux_2_28_x86_64 --platform manylinux_2_17_x86_64
  --platform manylinux_2_5_x86_64 --dest "${wheels}" --require-hashes -r "${root}/tools/requirements.txt")

# Python (.python-version) runs the pip-installed linters, so it may stay exactly one minor version behind the
# newest CPython, and only while a pinned distribution of tools/requirements.txt publishes no wheel for the newer
# one. "No wheel" is pip's own answer and nothing else: the same download for the pinned Python must succeed first
# (the package index is reachable and the command is valid), and any other message of pip fails the check.
python_latest=$(fetch https://raw.githubusercontent.com/actions/python-versions/main/versions-manifest.json \
  | jq --raw-output '[.[] | select(.stable)][0].version')
python_newest=${python_latest%.*}
python_version=$(tr -d '[:space:]' < "${root}/.python-version")
no_wheel='^ERROR: (Could not find a version that satisfies the requirement|No matching distribution found for) '
if [[ ${python_version} == "${python_newest}" ]]; then
  compare Python "${python_version}" "${python_newest}"
elif [[ ${python_version} != "${python_newest%.*}.$((${python_newest##*.} - 1))" ]]; then
  printf '::error::Python is pinned to %s, more than one minor version behind the newest release %s\n' \
    "${python_version}" "${python_newest}"
  status=1
elif ! output=$("${download[@]}" --python-version "${python_version}" 2>&1); then
  printf '::error::The linters of tools/requirements.txt could not be downloaded for the pinned Python %s:\n%s\n' \
    "${python_version}" "${output}"
  status=1
elif output=$("${download[@]}" --python-version "${python_newest}" 2>&1); then
  compare Python "${python_version}" "${python_newest}"
elif [[ -n ${output} ]] && ! grep -qvE -e "${no_wheel}" <<< "${output}"; then
  printf 'Python %s: held, because a linter of tools/requirements.txt has no wheel for Python %s yet:\n%s\n' \
    "${python_version}" "${python_newest}" "${output}"
else
  printf '::error::Whether the linters of tools/requirements.txt have wheels for Python %s is unknown:\n%s\n' \
    "${python_newest}" "${output}"
  status=1
fi

exit "${status}"
