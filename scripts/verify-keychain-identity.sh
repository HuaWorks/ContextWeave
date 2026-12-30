#!/bin/bash
set -euo pipefail

# Compiled designated requirement of the signed 0.1.5 app, not a certificate
# fingerprint or a hash of the executable. Same-team Developer ID renewals work.
expected=8c9823c6fbcafbf447ca5e437ba3d2a9360e540c55d8fc545ed177fbd35966ab
app=${1:?Expected a signed ContextWeave application bundle}
codesign --verify --deep --strict "$app"
work=$(mktemp -d)
trap 'rm -f "$work/requirement"; rmdir "$work"' EXIT
codesign -d -r- "$app" 2>&1 | sed -n 's/^designated => //p' | csreq -r- -b "$work/requirement"
actual=$(shasum -a 256 "$work/requirement" | awk '{print $1}')
if [[ "$actual" != "$expected" ]]; then
    echo "Release identity differs from ContextWeave 0.1.5. Check the signing team, bundle ID and designated requirement before publishing." >&2
    exit 1
fi
