#!/usr/bin/env bash
# Fails when the site gains any JavaScript: a script file, a <script> element, an inline event handler (whatever
# precedes the attribute: `"x"onclick=`, `<svg/onload=`), a javascript: URL, or a way to hide one of them from this
# check or to load a document that this check does not read (a character reference such as &#106; or &Tab;, an
# <iframe srcdoc>, a <meta http-equiv="refresh">).
# The patterns read the files line by line, so they are one barrier among several (html-validate and the Nu
# validator read the pages as documents): an attribute whose "=" is on the next line is not seen here.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

status=0
scripts=$(git ls-files -- '*.js' '*.mjs' '*.cjs' '*.jsx' '*.ts' '*.mts' '*.cts' '*.tsx')
if [[ -n ${scripts} ]]; then
  printf 'JavaScript files:\n%s\n\n' "${scripts}"
  status=1
fi

inline=$(git ls-files -z -- '*.html' '*.svg' \
  | xargs -0 -r grep -nEHi -e '<script|(^|[^[:alnum:]_-])on[a-z]+[[:space:]]*=|javascript:' \
    -e '&#|&(Tab|NewLine|colon);|srcdoc|http-equiv[[:space:]]*=[[:space:]]*["'\'']?refresh' -- || true)
if [[ -n ${inline} ]]; then
  printf 'Inline JavaScript:\n%s\n\n' "${inline}"
  status=1
fi

exit "${status}"
