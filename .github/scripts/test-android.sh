#!/bin/bash
# All instrumented tests on the emulator that is running. Run it in android/.
# GitHub's emulator is slow and busy after its start, and a touch that arrives late is another gesture. So it gets time
# to calm down, and a test that failed is run once more by itself. One that fails again fails the build.
set -uo pipefail

package=io.pdfoundry.app.debug
apks=app/build/outputs/apk
results=app/build/outputs/androidTest-results

# The emulator's own messages must not cover the app. A crash of the app still fails the test.
adb shell settings put global hide_error_dialogs 1
for _ in $(seq 40); do
  load=$(adb shell cat /proc/loadavg | cut -d. -f1)
  [ "${load:-9}" -lt 2 ] && break
  sleep 3
done
echo "load of the emulator: $(adb shell cat /proc/loadavg)"

rm -rf "$results"
./gradlew :app:connectedDebugAndroidTest && exit 0

# Prints class#test of each failure, and why it failed to stderr.
failed=$(find "$results" -name 'TEST-*.xml' -print0 2>/dev/null | xargs -0 -r python3 -c '
import sys, xml.etree.ElementTree as xml
for file in sys.argv[1:]:
    for case in xml.parse(file).iter("testcase"):
        for failure in case.findall("failure"):
            print(case.get("classname") + "#" + case.get("name"))
            print(case.get("classname"), case.get("name"), (failure.text or "")[:700], sep="\n", end="\n\n", file=sys.stderr)')
count=$(grep -c . <<< "$failed")
# Nothing to repeat (it did not build, or the app crashed), or too much to be chance.
if [ "$count" -eq 0 ] || [ "$count" -gt 5 ]; then
  echo "::error::The Android tests failed ($count failures)."
  exit 1
fi

adb logcat -d -v time | grep -E 'I/Screen|ANR in|TestRunner: failed' | tail -60
echo "::warning::Failed once on the emulator, run again: $(tr '\n' ' ' <<< "$failed")"
adb install -r -g "$apks/debug/app-debug.apk"
adb install -r "$apks/androidTest/debug/app-debug-androidTest.apk"
for test in $failed; do
  answer=$(adb shell am instrument -w -e class "$test" "$package.test/androidx.test.runner.AndroidJUnitRunner" < /dev/null)
  if ! grep -q '^OK (1 test)' <<< "$answer"; then
    echo "$answer"
    adb logcat -d -v time | grep -E 'I/Screen|ANR in' | tail -20
    echo "::error::$test failed twice."
    exit 1
  fi
  echo "passed the second time: $test"
done
