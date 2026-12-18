#!/bin/sh
# GitHub release of the PDFoundry desktop apps. Run by .github/workflows/desktop.yml when a desktop-X.Y.Z tag is pushed
# (needs GH_TOKEN, GITHUB_REPOSITORY; ASSETS=<dir> with the files below):
#   scripts/github-release.sh desktop-X.Y.Z
# The release is on that tag, titled vX.Y.Z and marked Latest. It carries exactly these files, and refuses to start
# when one is missing:
#   - the Mac app (scripts/mac-package.sh): PDFoundry-X.Y.Z.dmg, PDFoundry-X.Y.Z.zip (what Sparkle downloads) and
#     appcast.xml (its Sparkle feed);
#   - the Windows and Linux app (Tauri, desktop/): PDFoundry-X.Y.Z-windows-x64.exe, -windows-arm64.exe (NSIS
#     installers), -linux-x64.AppImage, -linux-arm64.AppImage, -linux-x64.deb, -linux-arm64.deb, and latest.json, the
#     feed their updater reads (signed by desktop/scripts/tauri-update.mjs).
# Installed apps read releases/latest/download/appcast.xml or latest.json, so every release marked Latest must carry
# both. The notes list the commits that touched desktop/, PDFoundryMac/ or the shared code the Mac app is built from
# (PDFoundry/Core, PDFoundry/Features/Reader, PDFoundry/Features/Tools) since the previous desktop tag.
# A re-run replaces the files of the release it already made.
# Only the desktop apps have GitHub releases: the phone apps ship through their stores.
set -e
tag=$1
version=${tag#desktop-}
echo "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' && [ "$tag" = "desktop-$version" ] ||
  { echo "usage: $0 desktop-X.Y.Z" >&2; exit 2; }
[ -n "$ASSETS" ] && [ -d "$ASSETS" ] || { echo "::error::ASSETS is not a folder" >&2; exit 1; }
case $ASSETS in *[[:space:]]*) echo "::error::ASSETS must not contain spaces" >&2; exit 1 ;; esac

v=$version
set -- "PDFoundry-$v.dmg" "PDFoundry-$v.zip" appcast.xml \
  "PDFoundry-$v-windows-x64.exe" "PDFoundry-$v-windows-arm64.exe" \
  "PDFoundry-$v-linux-x64.AppImage" "PDFoundry-$v-linux-arm64.AppImage" \
  "PDFoundry-$v-linux-x64.deb" "PDFoundry-$v-linux-arm64.deb" \
  latest.json
files=
missing=
for name in "$@"; do
  if [ -s "$ASSETS/$name" ]; then files="$files $ASSETS/$name"; else missing="$missing $name"; fi
done
[ -z "$missing" ] || { echo "::error::missing from $ASSETS:$missing" >&2; exit 1; }
if gh release view "$tag" >/dev/null 2>&1; then # a re-run
  # shellcheck disable=SC2086 # one file per word; ASSETS and the names have no spaces
  gh release upload "$tag" $files --clobber
  echo "Replaced the files of release $tag"
  exit 0
fi

# Previous desktop release = the highest desktop-X.Y.Z tag below this one.
notes=$(mktemp)
prev=$(git tag -l 'desktop-*' | sed 's/^desktop-//' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' |
  { cat; echo "$version"; } | sort -uV | grep -B1 -x "$version" | head -1)
[ "$prev" = "$version" ] && prev=
{
  echo "## What's changed"
  git log --no-merges --format='- %s (%h)' ${prev:+"desktop-$prev"..}"$tag" -- desktop PDFoundryMac \
    PDFoundry/Core PDFoundry/Features/Reader PDFoundry/Features/Tools
  [ -n "$prev" ] && echo && echo "Since v$prev."
} > "$notes"
# shellcheck disable=SC2086 # one file per word; ASSETS and the names have no spaces
gh release create "$tag" $files --verify-tag --title "v$version" --notes-file "$notes" --latest
rm -f "$notes"
echo "Released $tag as v$version"
