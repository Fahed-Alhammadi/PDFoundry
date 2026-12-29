#!/usr/bin/env bash
# Starts the packaged Mac app (a release build, signed for a release, so without the self-test's hooks) and checks
# that it really came up. desktop.yml runs it on the update file before anything is published:
#   .github/scripts/smoke-mac.sh <PDFoundry-X.Y.Z-macos.app.tar.gz> <any.pdf> [<the file of the version before>]
# With the version before, that one is started first with the same data folder; what it saved must still be there.
#
# What it proves, in order:
#  1. the app starts with a PDF to open and shows a window;
#  2. its setup ran: settings.json (welcomed) and the welcome guide are in its data folder;
#  3. the window's page works: only the page can ask for the waiting PDF, which then is on the recent list;
#  4. ten seconds later it still runs and nothing panicked.
# A release build ignores PDFOUNDRY_DATA, so HOME (and CFFIXED_USER_HOME, which Apple's frameworks read) point to a
# scratch folder instead. The app is stopped by its own process id. Any failure ends with status 1 and its output.
set -euo pipefail

scratch=$(cd "$(mktemp -d)" && pwd -P)
log="$scratch/app.log"
pid=
stop() {
  if [ -n "$pid" ]; then
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  fi
  rm -rf "$scratch"
}
trap stop EXIT

fail() {
  echo "::error::$1"
  echo '--- the app said:'
  cat "$log"
  exit 1
}
alive() {
  kill -0 "$pid" 2>/dev/null || fail "the app ended by itself"
}
# Waits up to 60 seconds for a command to succeed, while the app runs.
wait_for() { # <what is missing if it never does> <command...>
  local missing=$1
  shift
  for _ in $(seq 60); do
    alive
    "$@" && return 0
    sleep 1
  done
  fail "$missing after 60 seconds"
}
# The size and owner of a window can be read without the screen recording permission.
has_window() {
  [ "$(osascript -l JavaScript - "$pid" <<'JS'
ObjC.import('CoreGraphics')
function run([pid]) {
  const onScreen = $.CGWindowListCopyWindowInfo($.kCGWindowListOptionOnScreenOnly, $.kCGNullWindowID)
  return ObjC.deepUnwrap(ObjC.castRefToObject(onScreen)).some((w) =>
    w.kCGWindowOwnerPID === Number(pid) && w.kCGWindowLayer === 0 && w.kCGWindowBounds.Width >= 700)
}
JS
  )" = true ]
}
has_data() {
  grep -Eqs '"welcomed": *true' "$data/settings.json" && [ -s "$data/Documents/Welcome to PDFoundry.pdf" ]
}
has_opened() {
  grep -qs 'Smoke test.pdf' "$data/recent.json"
}

mkdir "$scratch/app" "$scratch/home"
tar -xzf "$1" -C "$scratch/app"
cp "$2" "$scratch/Smoke test.pdf"
app="$scratch/app/PDFoundry.app"
codesign --verify --deep --strict "$app"
data="$scratch/home/Library/Application Support/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")"

run() { # <PDFoundry.app>
  HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" \
    "$1/Contents/MacOS/pdfoundry" "$scratch/Smoke test.pdf" >"$log" 2>&1 &
  pid=$!
}
saved="$(dirname "$0")/../../desktop/scripts/smoke-data.py"

if [ -n "${3:-}" ]; then
  mkdir "$scratch/before"
  tar -xzf "$3" -C "$scratch/before"
  run "$scratch/before/PDFoundry.app"
  wait_for "no settings.json or welcome guide of the version before" has_data
  wait_for "the version before did not open the PDF" has_opened
  sleep 3
  kill "$pid"
  wait "$pid" 2>/dev/null || true
  python3 "$saved" change "$data"
  rm -f "$data/recent.json" # the new version must open the PDF itself
fi
run "$app"

wait_for "no PDFoundry window" has_window
echo "the window is on screen (process $pid)"
wait_for "no settings.json with welcomed, or no welcome guide, in the data folder" has_data
echo "the data folder is written"
wait_for "the window's page did not open the PDF" has_opened
echo "the window's page opened the PDF"
sleep 10
alive
if grep -q 'panicked' "$log"; then
  fail "the app panicked"
fi
if [ -n "${3:-}" ]; then
  python3 "$saved" check "$data" || fail "what the version before saved is not there any more"
fi
echo "ok: $(basename "$1")"
