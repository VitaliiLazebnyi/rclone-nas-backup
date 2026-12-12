#!/usr/bin/env bash
# Fails when the log of any other job of the current workflow run contains a warning or a deprecation notice.
# Run by the "Warning gate" job; the repository tolerates no warnings.
#
# Needs GH_TOKEN (actions: read), GITHUB_REPOSITORY, GITHUB_RUN_ID and GATE_JOB_NAME (the name of the gate job
# itself, whose own log quotes the pattern).
set -euo pipefail

: "${GH_TOKEN:?}" "${GITHUB_REPOSITORY:?}" "${GITHUB_RUN_ID:?}" "${GATE_JOB_NAME:?}"

# The log is read as bytes: a line that holds a byte that is no valid UTF-8 is searched like any other (in a UTF-8
# locale, GNU grep drops such a line as binary and BSD sed stops at it), and the classes below mean ASCII.
export LC_ALL=C

# Written without GNU extensions (no \b, \w or lookaround), so that GNU grep (CI) and BSD grep (macOS) agree. A
# line matches when it holds:
# - "warn", "warns", "warned", "warning" or "warnings" in any case, as a whole word: "npm warn", "[warn]",
#   "Warning:", "WARNING", "::warning", "##[warning]", "found 3 warnings", "Compiled with warnings.";
# - the name of a warning class, written as capitalized words that end in "Warning": "FutureWarning",
#   "UserWarning", "ExperimentalWarning", "PendingDeprecationWarning";
# - a word, in any case, that starts with "deprecate", "deprecating" or "deprecation": "deprecated", "DEPRECATION"
#   and GitHub's "Node.js 20 actions are deprecated".
# A word that is part of a longer name does not match: an option or a variable (the word follows a "-" or a "_",
# or a "_" follows it), as in "--max-warnings 0", tar's "--warning=...", "--throw-deprecation" (NODE_OPTIONS,
# echoed by the runner for every step) or "script/warning_gate.sh"; and a camelCase key that only ends in the
# word, as in "suppressesMissingFileBaselineWarning" of the configuration that github/codeql-action prints.
word='[Ww][Aa][Rr][Nn]([Ss]|[Ee][Dd]|[Ii][Nn][Gg][Ss]?)?'
class='([[:upper:]][[:lower:][:digit:]]+)+Warning'
deprecation='[Dd][Ee][Pp][Rr][Ee][Cc][Aa][Tt]([Ee]|[Ii][Nn][Gg]|[Ii][Oo][Nn])'
pattern="(^|[^-[:alnum:]_])((${word}|${class})(\$|[^[:alnum:]_])|${deprecation})"
# A count of zero is not a warning: "0 warnings", "0 errors, 0 warnings" and "no warnings" are removed from a
# matching line before it is judged again. Only these exact forms: "10 warnings" and "1.0 warnings" still fail, and
# so do the rest of the line ("0 warnings, 1 deprecated"), a message that the word starts ("exited 0 warning:
# disk full") and the other ways to write the count ("warnings: 0").
zero='(^|[^[:alnum:]_.,-])(0|[Nn][Oo]) +[Ww][Aa][Rr][Nn][Ii][Nn][Gg][Ss]?($|[^[:alnum:]_:])'
# Upstream output that is not a warning about this repository; nothing else is skipped:
# - harden-runner's disable-sudo-and-containers removes the docker-ce package, and dpkg notes that a directory of
#   it was left in place. Only this exact message is skipped; any other dpkg warning still fails.
# - Lighthouse names the step of its trace engine that collects the warnings of the trace ("Warnings") in a
#   progress line of every run. Only this exact line is skipped; what the step finds is in the report's
#   runWarnings, which fail script/browser_audit.sh.
# - github/codeql-action/init prints, in its "Validating workflow" and "Load language configuration" groups, the JSON
#   of the extractor options of `codeql resolve languages`, whose descriptions say "DEPRECATED" and list the word
#   "warnings" as a verbosity level. Only the JSON lines of those groups are skipped.
# - ossf/scorecard-action prints the JSON of the triggering event (commit messages included) and of its SARIF
#   results, in which every check has `"problem.severity": "warning"`; the findings themselves go to code
#   scanning. Only the JSON lines of that step (those that start with a quote or a bracket) are skipped; its log
#   messages are still checked.
upstream="(dpkg: warning: while removing docker-ce, directory '/usr/libexec/docker' not empty so not removed"
upstream+='| LH:status Trace Engine parse:Warnings:finalize)$'

# Prints the lines of a log (stdin) that hold a warning, each with its line number.
warnings() {
  local hit rest
  # Without the terminal colors: in "ESC[33mwarning", the "m" would make the word part of a longer one.
  sed -e $'s/\033\\[[0-9;]*[A-Za-z]//g' | { grep -anE -e "${pattern}" || true; } \
    | { grep -avE -e "${upstream}" || true; } | while IFS= read -r hit; do
      # The separator keeps the words on both sides of a removed count apart.
      rest=$(sed -E -e "s/${zero}/ | /g" <<< "${hit#*:}")
      if grep -aqE -e "${pattern}" <<< "${rest}"; then
        printf '%s\n' "${hit}"
      fi
    done
}

jobs=$(gh api --paginate "repos/${GITHUB_REPOSITORY}/actions/runs/${GITHUB_RUN_ID}/jobs?per_page=100" \
  --jq ".jobs[] | select(.name != \"${GATE_JOB_NAME}\" and .conclusion != \"skipped\") | \"\(.id)\t\(.name)\"")

status=0
while IFS=$'\t' read -r id name; do
  [[ -n ${id} ]] || continue
  # Downloaded with curl: depending on its version, gh refuses to print a log that contains terminal escape
  # sequences (colored tool output).
  log=$(curl --fail --silent --show-error --location \
    --header "Authorization: Bearer ${GH_TOKEN}" --header 'Accept: application/vnd.github+json' \
    "${GITHUB_API_URL:-https://api.github.com}/repos/${GITHUB_REPOSITORY}/actions/jobs/${id}/logs")
  # Blank out (keeping the line numbers) the JSON lines of the scorecard-action step and of the "Validating workflow"
  # and "Load language configuration" groups of github/codeql-action/init.
  log=$(printf '%s\n' "${log}" | awk '
    / ##\[group\]Run / { scorecard = index($0, "##[group]Run ossf/scorecard-action@") > 0 }
    / ##\[group\](Validating workflow|Load language configuration)$/ { validating = 1 }
    / ##\[endgroup\]$/ { validating = 0 }
    (scorecard || validating) && /^[0-9TZ:.-]+ ([0-9\/]+ [0-9:]+ )?[ ]*["{}[\]]/ { print ""; next }
    { print }')
  hits=$(printf '%s\n' "${log}" | warnings)
  if [[ -n ${hits} ]]; then
    printf '::error::Warnings in the log of job "%s"\n%s\n\n' "${name}" "${hits}"
    status=1
  else
    printf 'No warnings in the log of job "%s"\n' "${name}"
  fi
done <<< "${jobs}"

exit "${status}"
