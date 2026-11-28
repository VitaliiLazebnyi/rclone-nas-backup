#!/usr/bin/env bash
# Audits every page (every tracked .html file) of the site served at <base-url> in Chrome:
# - pa11y with axe-core (WCAG 2.0, 2.1 and 2.2 A and AA, best practices) and with HTML_CodeSniffer (WCAG 2 AA),
#   warnings included (not the notices, which HTML_CodeSniffer emits as manual checks on every page);
# - Lighthouse, whose every category (performance, accessibility, best practices, SEO, agentic browsing) must
#   score 100 with no run warning.
# Needs the npm dependencies and Chrome (CHROME_PATH and PUPPETEER_EXECUTABLE_PATH).
# Usage: script/browser_audit.sh <base-url>
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly root
base=${1%/}
bin="${root}/node_modules/.bin"
reports=$(mktemp -d)
trap 'rm -rf "${reports}"' EXIT

status=0
pages=$(git -C "${root}" ls-files -- '*.html')
while read -r page; do
  url="${base}/${page}"
  [[ ${page} != index.html ]] || url="${base}/"
  echo "== ${url}"

  for runner in axe htmlcs; do
    "${bin}/pa11y" --config "${root}/pa11y/${runner}.json" "${url}" < /dev/null || status=1
  done

  report="${reports}/${page%.html}.json"
  # Lighthouse logs at its default level, so that any warning of its own reaches the CI warning gate. Only its
  # progress lines that name the audit being run are dropped: titles such as "Auditing: Avoids deprecated APIs"
  # are not warnings. The run's own problems are in the report's runWarnings, which fail the check below.
  # A Lighthouse run that fails, or that writes no report, fails the audit of this page; the next page is still
  # audited.
  if ! "${bin}/lighthouse" "${url}" --chrome-flags=--headless=new --output=json --output-path="${report}" \
    < /dev/null 2>&1 | sed -e '/ LH:status Auditing: /d'; then
    echo "  Lighthouse failed on ${url}" >&2
    status=1
  fi
  if ! jq --exit-status '.categories | length > 0' "${report}" > /dev/null 2>&1; then
    echo "  Lighthouse wrote no report for ${url}" >&2
    status=1
    continue
  fi
  # Lighthouse leaves the score of a category empty when one of its audits could not be computed.
  jq --raw-output '.categories[] | "  \(.title): \(if .score == null then "no score" else .score * 100 end)"' \
    "${report}"
  jq --raw-output '.audits[] | select(.score != null and .score < 1) | "  audit below 100: \(.id) (\(.title))"' \
    "${report}"
  jq --raw-output '.runWarnings[] | "  run problem: \(.)"' "${report}"
  jq --exit-status '([.categories[].score] | all(. == 1)) and (.runWarnings | length == 0)' "${report}" \
    > /dev/null || status=1
done <<< "${pages}"

exit "${status}"
