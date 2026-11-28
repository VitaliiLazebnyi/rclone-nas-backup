#!/usr/bin/env bash
# Fails unless every page links style.css, and nothing else, as its stylesheet, with the Subresource Integrity hash
# of the committed stylesheet on every stylesheet link. A stale hash makes browsers block the stylesheet. After
# changing style.css, update the pages with the hash printed here.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

expected="sha384-$(openssl dgst -sha384 -binary style.css | openssl base64 -A)"
status=0
pages=$(git ls-files -- '*.html')
while read -r page; do
  # Every <link> element that names a stylesheet, one per line (an element may span several lines of the page,
  # and one inside a comment counts too).
  links=$(tr '\n' ' ' < "${page}" | grep -oiE -e '<link[^>]*>' \
    | grep -iE -e 'rel *= *["'\'']?[^"'\''>]*stylesheet' || true)
  unprotected=$(grep -vF -e " integrity=\"${expected}\"" <<< "${links}" || true)
  foreign=$(grep -vF -e ' href="style.css"' <<< "${links}" || true)
  if [[ -z ${links} ]]; then
    echo "${page}: no stylesheet link; style.css must be linked with integrity=\"${expected}\"" >&2
    status=1
  elif [[ -n ${unprotected} ]]; then
    printf '%s: every stylesheet link must carry integrity="%s":\n%s\n' "${page}" "${expected}" "${unprotected}" >&2
    status=1
  elif [[ -n ${foreign} ]]; then
    printf '%s: only style.css may be linked as a stylesheet:\n%s\n' "${page}" "${foreign}" >&2
    status=1
  else
    echo "${page}: style.css integrity is ${expected}"
  fi
done <<< "${pages}"
exit "${status}"
