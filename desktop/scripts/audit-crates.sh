#!/usr/bin/env bash
# cargo audit of a lock file (needs cargo, cargo-audit and the network):
#   audit-crates.sh [Cargo.lock]
# Fails on a vulnerability, and when something could not be checked: cargo audit itself only prints a line when it cannot
# ask crates.io whether a crate was withdrawn (yanked), and passes. A withdrawn crate is a warning, like an unmaintained
# one: it is no vulnerability, and often only another crate's next version can replace it.
# In GitHub Actions it writes vulnerable=true to GITHUB_OUTPUT for a vulnerability and yanked=true for a withdrawn crate:
# the weekly run opens an issue for them, and none for a failed download.
set -euo pipefail

lock="${1:-$(dirname "$0")/../src-tauri/Cargo.lock}"

code=0
log="$(cargo-audit audit --color never --file "$lock" 2>&1)" || code=$?
printf '%s\n' "$log"

if grep -Eq '^error: [0-9]+ vulnerabilit(y|ies) found' <<<"$log"; then
  echo "vulnerable=true" >>"${GITHUB_OUTPUT:-/dev/null}"
fi
# "Crate:" and "Version:" come before "Warning:   yanked".
yanked="$(awk '/^Crate:/ { c = $2 } /^Version:/ { v = $2 } /^Warning: +yanked/ { print "::warning::" c " " v " was withdrawn (yanked) from crates.io" }' <<<"$log")"
if [ -n "$yanked" ]; then
  echo "$yanked"
  echo "yanked=true" >>"${GITHUB_OUTPUT:-/dev/null}"
fi

if ! grep -q 'Updating crates.io index' <<<"$log" || grep -Eq "^(warning|error): couldn't " <<<"$log"; then
  echo "::error::cargo audit could not check every crate for being withdrawn (yanked)"
  exit 1
fi
exit "$code"
