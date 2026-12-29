#!/usr/bin/env bash
# Downloads a file of the newest published version, for the check that an update keeps what the user had:
#   version-before.sh <what follows the version in the file's name> <folder>
# e.g. windows-x64.exe. Prints the path of the file.
set -euo pipefail

releases=https://github.com/Fahed-Alhammadi/PDFoundry/releases
get() { curl -fsSL --retry 5 --retry-all-errors --retry-delay 5 "$@"; }
version=$(get "$releases/latest/download/latest.json" | sed -n 's/^ *"version": *"\([0-9.]*\)".*/\1/p' | head -n 1)
[ -n "$version" ] || { echo "::error::the newest version is not in latest.json" >&2; exit 1; }
mkdir -p "$2"
file="$2/PDFoundry-$version-$1"
get -o "$file" "$releases/download/desktop-$version/PDFoundry-$version-$1"
chmod +x "$file"
echo "$file"
