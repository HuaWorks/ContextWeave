#!/bin/bash
set -euo pipefail

: "${GITHUB_REPOSITORY:?Required}" "${RUNNER_TEMP:?Required}"
: "${SPARKLE_PRIVATE_KEY:?Missing Sparkle signing key}"

# Only installations predating the release-asset feed use this branch.
git fetch origin refs/heads/sparkle-feed
legacy=$(git rev-parse FETCH_HEAD)
if git cat-file -e "$legacy:release-asset-bridge" 2>/dev/null; then
    echo "Legacy installations already have a migration release."
    exit 0
fi

work=$(mktemp -d "$RUNNER_TEMP/sparkle-bridge.XXXXXX")
feed_checkout="$work/feed"
cleanup() {
    if [[ -d "$feed_checkout" ]]; then
        git worktree remove --force "$feed_checkout" >&2 || true
    fi
    rm -rf "$work"
}
trap cleanup EXIT

release=$(gh api "repos/$GITHUB_REPOSITORY/releases/latest")
tag=$(jq -er '.tag_name | select(test("^v(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)$"))' <<< "$release")
asset=$(jq -ec --arg version "${tag#v}" '
    [.assets[] | select(.state == "uploaded" and
       .name == ("ContextWeave-" + $version + "-macOS-arm64.dmg"))]
    | if length == 1 then .[0] else error("Expected one release arm64 DMG") end
' <<< "$release")
name=$(jq -r .name <<< "$asset")
url=$(jq -r .browser_download_url <<< "$asset")
[[ "$url" == "https://github.com/$GITHUB_REPOSITORY/releases/download/$tag/$name" ]]
gh release download "$tag" --repo "$GITHUB_REPOSITORY" --pattern appcast.xml --dir "$work"
git worktree add --detach "$feed_checkout" "$legacy"
key=$SPARKLE_PRIVATE_KEY
unset SPARKLE_PRIVATE_KEY
swift package resolve
sign_update=$(find .build/artifacts/sparkle -type f -path '*/bin/sign_update' -print -quit)
printf '%s' "$key" | "$sign_update" --verify --ed-key-file - "$work/appcast.xml"
unset key
python3 scripts/check-update-bridge.py "$feed_checkout/appcast.xml" "$work/appcast.xml" "$tag" "$url" "$(jq -r .size <<< "$asset")"
[[ "$(gh api "repos/$GITHUB_REPOSITORY/releases/latest" --jq .tag_name)" == "$tag" ]]
cp "$work/appcast.xml" "$feed_checkout/appcast.xml"
printf '%s\n' "$tag" > "$feed_checkout/release-asset-bridge"
git -C "$feed_checkout" add appcast.xml release-asset-bridge
git -C "$feed_checkout" -c user.name='github-actions[bot]' \
    -c user.email='41898282+github-actions[bot]@users.noreply.github.com' \
    commit -m "Publish Sparkle update for $tag"
git -C "$feed_checkout" push origin HEAD:refs/heads/sparkle-feed
printf 'Published Sparkle appcast for %s\n' "$tag"
