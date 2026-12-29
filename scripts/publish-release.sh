#!/bin/sh
# Publishes the checked draft of a desktop release: scripts/publish-release.sh desktop-X.Y.Z <run id of the tag>
# Only when that run passed on the tag's commit and every file of the draft is the one it checked (SHA-256). Nothing is
# built or signed again. Then looks at what users get: the feed of the newest release and its files.
set -eu
tag=$1 run=$2
version=${tag#desktop-}
repo=$(gh repo view --json nameWithOwner --jq .nameWithOwner)
fail() { echo "$1" >&2; exit 1; }

[ "$(gh run view "$run" --json conclusion,headBranch --jq '.conclusion+" "+.headBranch')" = "success $tag" ] || fail "run $run did not pass for $tag"
[ "$(gh run view "$run" --json headSha --jq .headSha)" = "$(gh api "repos/$repo/commits/$tag" --jq .sha)" ] || fail "run $run is of another commit"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
gh run download "$run" --name checked-files --dir "$work"
# The signatures (.sig) are in latest.json, not files of the release.
sed 's/^\([0-9a-f]*\)  */\1 /' "$work/SHA256SUMS" | grep -v '\.sig$' | sort > "$work/checked"
gh release view "$tag" --json isDraft,assets --jq 'if .isDraft then .assets[] | (.digest | ltrimstr("sha256:")) + " " + .name else error("not a draft") end' | sort > "$work/draft"
diff "$work/checked" "$work/draft" || fail "the draft does not hold the files that were checked"
echo "the draft holds the $(grep -c . "$work/checked") files that were checked"

gh release edit "$tag" --draft=false --latest
latest="https://github.com/$repo/releases/latest/download/latest.json"
for _ in 1 2 3 4 5 6; do
  curl -fsSL "$latest" > "$work/latest.json" && grep -q "\"version\": \"$version\"" "$work/latest.json" && break
  sleep 10
done
grep -q "\"version\": \"$version\"" "$work/latest.json" || fail "the newest release does not serve the feed of $version"
grep -o 'https://[^"]*' "$work/latest.json" | sort -u | while read -r url; do
  sum=$(curl -fsSL "$url" | shasum -a 256 | cut -d' ' -f1)
  grep -q "^$sum " "$work/checked" || fail "$url is not a file that was checked"
  echo "ok: $url"
done
echo "published $tag"
