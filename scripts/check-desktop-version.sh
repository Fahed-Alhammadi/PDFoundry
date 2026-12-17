#!/bin/sh
# Checks that every place the desktop app's version is written says the same X.Y.Z, and with a tag, that the tag is
# desktop-<that version>. Run by .github/workflows/desktop.yml on every run (test job) and before a release:
#   scripts/check-desktop-version.sh                    the files agree with each other
#   scripts/check-desktop-version.sh desktop-X.Y.Z      ... and with the tag
# The places: desktop/package.json, desktop/src-tauri/tauri.conf.json and desktop/src-tauri/Cargo.toml (the Windows
# and Linux app), and the PDFoundryMac target's own MARKETING_VERSION in project.yml (the Mac app). The iOS app has
# its own version (the project-wide MARKETING_VERSION) and its own tags (ios-X.Y.Z), so it is not read here.
# Run from anywhere; exits 1 on any mismatch, 2 on a malformed tag.
set -eu
cd "$(dirname "$0")/.."

fail() {
  echo "::error::$1" >&2
  exit 1
}

json_version() { # <file>: the top-level "version"
  node -e 'const v = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).version; process.stdout.write(typeof v === "string" ? v : "")' "$1"
}

# Cargo.toml: `version = "X"` inside [package] only (dependencies have versions too).
cargo=$(awk '
  /^\[/ { in_package = ($0 == "[package]"); next }
  in_package && /^version[ \t]*=/ { sub(/^version[ \t]*=[ \t]*"/, ""); sub(/".*/, ""); print; exit }
' desktop/src-tauri/Cargo.toml)

# project.yml: MARKETING_VERSION inside the PDFoundryMac target (two-space indent under `targets:`) only. Exactly one,
# so a target that lost its own value (and would build with the iOS app's) is an error, not a silent pass.
mac=$(awk '
  /^targets:/ { in_targets = 1; next }
  /^[^ #]/ { in_targets = 0; in_mac = 0 }
  in_targets && /^  [^ #]/ { in_mac = ($0 ~ /^  PDFoundryMac:[ \t]*$/) }
  in_mac && /^[ \t]+MARKETING_VERSION:/ { v = $0; sub(/^[ \t]+MARKETING_VERSION:[ \t]*/, "", v); gsub(/["'\'' \t]/, "", v); print v }
' project.yml)
[ "$(printf '%s\n' "$mac" | grep -c .)" = 1 ] ||
  fail "project.yml: expected one MARKETING_VERSION in the PDFoundryMac target, found: ${mac:-none}"

package=$(json_version desktop/package.json)
tauri=$(json_version desktop/src-tauri/tauri.conf.json)

status=0
for pair in "desktop/package.json=$package" "desktop/src-tauri/tauri.conf.json=$tauri" \
  "desktop/src-tauri/Cargo.toml=$cargo" "project.yml (PDFoundryMac)=$mac"; do
  file=${pair%%=*}
  value=${pair#*=}
  if ! printf '%s\n' "$value" | grep -Eqx '[0-9]+\.[0-9]+\.[0-9]+'; then
    echo "::error::$file: version '${value}' is not X.Y.Z" >&2
    status=1
  elif [ "$value" != "$package" ]; then
    echo "::error::$file says $value, desktop/package.json says $package" >&2
    status=1
  fi
done
[ "$status" = 0 ] || exit 1

if [ $# -gt 0 ]; then
  tag=$1
  case $tag in
    desktop-*) ;;
    *) echo "usage: $0 [desktop-X.Y.Z]" >&2; exit 2 ;;
  esac
  [ "$tag" = "desktop-$package" ] || fail "Tag $tag does not match version $package of the desktop apps"
  echo "Tag $tag matches every desktop version ($package)"
else
  echo "Every desktop version is $package"
fi
