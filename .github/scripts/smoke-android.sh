#!/usr/bin/env bash
# Installs the release build (shrunk by R8, as Google Play gets it) on the running emulator and uses it as a person
# would. android.yml runs it:
#   .github/scripts/smoke-android.sh <app-release.apk> [<apk of the version before>]
#
# What it proves, in order:
#  1. the app installs and starts, and its library shows the welcome guide it wrote;
#  2. the guide opens in the reader;
#  3. a duplicated page is saved to the file: the PDF library still works after R8 removed what looks unused;
#  4. after a restart the changed guide opens again, and nothing crashed.
# With a second app, that one is installed and used first, and the first is installed over it: what was saved before the
# update must still be there.
# Any failure ends with status 1, what the screen showed and the crash log. ADB_SERIAL picks one of several emulators.
set -euo pipefail

package=io.pdfoundry.app
guide='Welcome to PDFoundry'
adb() { command adb ${ADB_SERIAL:+-s "$ADB_SERIAL"} "$@"; }

screen() { # the screen's elements, one per line
  adb exec-out uiautomator dump /dev/tty 2>/dev/null | tr '>' '\n' || true
}
fail() {
  echo "::error::$1"
  echo '--- on screen:'
  screen | grep -oE '(text|content-desc)="[^"]+"' || true
  echo '--- crash log:'
  adb logcat -d -b crash | tail -n 60
  exit 1
}
# The middle of the first element with this text or description, waited for up to a minute.
find_on_screen() { # <label, a regular expression>
  local box until=$((SECONDS + 60))
  while [ "$SECONDS" -lt "$until" ]; do
    box=$(screen | grep -E "(text|content-desc)=\"$1\"" | head -n 1 | grep -oE 'bounds="[^"]+"' | grep -oE '[0-9]+' || true)
    if [ -n "$box" ]; then
      # shellcheck disable=SC2086 # four numbers
      set -- $box
      echo "$((($1 + $3) / 2)) $((($2 + $4) / 2))"
      return 0
    fi
    sleep 2
  done
  return 1
}
see() { find_on_screen "$1" >/dev/null || fail "\"$1\" is not on the screen"; }
tap() {
  local at
  at=$(find_on_screen "$1") || fail "\"$1\" is not on the screen"
  # shellcheck disable=SC2086 # x and y
  adb shell input tap $at
}
start() {
  local said
  said=$(adb shell am start -W -n "$package/.MainActivity")
  [[ $said == *'Status: ok'* ]] || fail "the app did not start: $said"
}

# Opens the guide, duplicates its first page and starts the app again.
duplicate_a_page() { # <pages the guide has after it>
  start
  tap "$guide"
  see 'Page 1'
  echo 'the welcome guide is open'

  tap 'Pages'
  see 'Rotate Left'
  tap 'Page 1'
  see 'Page 1, selected'
  tap 'Duplicate'
  see "Page $1"
  tap 'Done'
  see 'Page 1'
  echo 'a page is duplicated'

  adb shell am force-stop "$package"
  start
  see "$guide, $1 pages.*"
}

installed_version() { adb shell dumpsys package "$package" | sed -n 's/^ *versionName=//p'; }

adb logcat -b crash -c
pages=2
if [ -n "${2:-}" ]; then
  adb install -r "$2"
  pages=3
  duplicate_a_page "$pages"
  adb shell am force-stop "$package"
  before=$(installed_version)
  adb install -r "$1"
  echo "installed over it: $before, now $(installed_version)"
  start
  see "$guide, $pages pages.*"
  echo 'the document changed before the update is still there'
  adb shell am force-stop "$package"
else
  adb install -r "$1"
fi
duplicate_a_page "$((pages + 1))"
tap "$guide"
see 'Page 1'
sleep 5
adb shell pidof "$package" >/dev/null || fail 'the app is not running any more'
crashes=$(adb logcat -d -b crash)
if [[ $crashes == *"Process: $package"* ]]; then
  fail 'the app crashed'
fi
echo "ok: $(basename "$1") saved the change and opened it again"
