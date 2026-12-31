#!/usr/bin/env bash
# Starts the app of a built Linux package (a release build, so it has none of the self-test's hooks) and checks that
# it really came up, not only that a process started. CI runs it under a display and a session bus:
#   xvfb-run -a -s '-screen 0 1280x1024x24' dbus-run-session -- bash scripts/smoke-linux.sh <program> [picture.png] [before]
# <program> is the AppImage or the binary the .deb installed. Needs xdotool and ImageMagick (import, identify).
#
# What it proves, in order:
#  1. the window "PDFoundry" appears, and the app keeps running;
#  2. the app's setup ran: in a throwaway data folder it wrote settings.json (welcomed) and the welcome guide;
#  3. the window's page loaded and drew: in a picture of the screen, the web view (the window below its menu bar) has
#     many colours (the library with the welcome guide's card, its thumbnail and text). A page that did not load
#     leaves it one plain colour;
#     The menu bar above it can be read;
#  4. ten seconds later it still runs and nothing panicked;
#  5. File > Quit (Ctrl+Q, typed into the window) ends it: the close request goes through the app's queue and, with
#     nothing unsaved, closes the window without a question.
# [before] is the program of the version before: it is started first, with the same data folder, and what it saved
# there must still be there after <program> ran. Without it, APPEARANCE=dark starts <program> with that setting.
# If it is still running at the end (a failed check), the app is stopped by its own process id. Any failure ends
# with status 1 and the app's output.
set -euo pipefail

program=$1
picture=${2:-}
home=$(mktemp -d)
# Nothing of the runner's own home is read or written.
export HOME="$home" XDG_DATA_HOME="$home/data" XDG_CONFIG_HOME="$home/config" XDG_CACHE_HOME="$home/cache"
# Xvfb has no GPU; the AppImage runs without FUSE (none on the runners).
export WEBKIT_DISABLE_DMABUF_RENDERER=1 WEBKIT_DISABLE_COMPOSITING_MODE=1 APPIMAGE_EXTRACT_AND_RUN=1
data="$XDG_DATA_HOME/io.pdfoundry.desktop"
log="$home/app.log"
pid=
window_pid=

stop() {
  # The window's process, then the one started here (the AppImage runtime waits for the app it extracted).
  for p in $window_pid $pid; do
    kill "$p" 2>/dev/null || true
  done
  [ -z "$pid" ] || wait "$pid" 2>/dev/null || true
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

# The version before: starts once, and a setting is changed as its Settings page would.
if [ -n "${3:-}" ]; then
  "$3" >"$log" 2>&1 &
  pid=$!
  for _ in $(seq 90); do
    alive
    grep -Eqs '"welcomed": *true' "$data/settings.json" && [ -s "$data/Documents/Welcome to PDFoundry.pdf" ] && break
    sleep 1
  done
  sleep 5
  window_pid=$(xdotool getwindowpid "$(xdotool search --onlyvisible --name '^PDFoundry$' | head -n 1)" 2>/dev/null || true)
  stop
  pid=
  window_pid=
  python3 "$(dirname "$0")/smoke-data.py" change "$data"
fi

if [ -z "${3:-}" ] && [ -n "${APPEARANCE:-}" ]; then
  mkdir -p "$data"
  echo "{\"appearance\":\"$APPEARANCE\"}" >"$data/settings.json"
fi

"$program" >"$log" 2>&1 &
pid=$!

# 1. The window.
wid=
for _ in $(seq 90); do
  alive
  # Only a mapped window (GTK also makes an unmapped one with the same name).
  wid=$(xdotool search --onlyvisible --name '^PDFoundry$' 2>/dev/null | head -n 1 || true)
  [ -n "$wid" ] && break
  sleep 1
done
[ -n "$wid" ] || fail "no PDFoundry window after 90 seconds"
window_pid=$(xdotool getwindowpid "$wid" 2>/dev/null || true)
echo "window $wid (process ${window_pid:-unknown})"

# 2. The app's setup.
for _ in $(seq 30); do
  [ -s "$data/settings.json" ] && break
  sleep 1
done
grep -Eq '"welcomed": *true' "$data/settings.json" 2>/dev/null || fail "no settings.json with welcomed in $data"
[ -s "$data/Documents/Welcome to PDFoundry.pdf" ] || fail "no welcome guide in $data/Documents"
echo "data folder written: $data"

# 3. The page drew. The whole screen is pictured (no window manager: the window is the only thing on it), and the
# colours are counted in the web view only: the window below its menu bar (GTK draws the menu bar itself, so its text
# says nothing about the page). An empty web view is one colour.
shot="$home/screen.png"
eval "$(xdotool getwindowgeometry --shell "$wid")" # X, Y, WIDTH, HEIGHT
menu=40
page="$((WIDTH))x$((HEIGHT - menu))+$((X))+$((Y + menu))"
colours=0
for _ in $(seq 45); do
  alive
  if import -window root "$shot" 2>"$home/import.log"; then
    colours=$(convert "$shot" -crop "$page" +repage -format '%k' info: 2>>"$home/import.log" || true)
  fi
  [[ $colours =~ ^[0-9]+$ ]] || colours=0
  [ "$colours" -ge 64 ] && break
  sleep 2
done
if [ -n "$picture" ] && [ -s "$shot" ]; then
  mkdir -p "$(dirname "$picture")"
  cp "$shot" "$picture"
fi
if [ "$colours" -lt 64 ]; then
  cat "$home/import.log"
  fail "the web view ($page) shows $colours colours: the window's page did not draw"
fi
echo "the web view ($page) shows $colours colours"
# The menu bar can be read: its text is far lighter or darker than its background (0 to 1). The app is dark here and the
# desktop light, where 3.2.0 showed dark text on dark.
contrast=$(convert "$shot" -crop "240x22+$((X))+$((Y + 2))" +repage -colorspace Gray -format '%[fx:maxima-minima]' info:)
awk -v c="$contrast" 'BEGIN { exit !(c >= 0.4) }' || fail "the menu bar cannot be read (contrast $contrast)"
echo "the menu bar can be read (contrast $contrast)"

# 4. Still running, no panic.
sleep 10
alive
if grep -q 'panicked' "$log"; then
  fail "the app panicked"
fi

# 5. Quit. With no window manager the keyboard follows the pointer: it is put on the window, which also gets the
# focus, and Ctrl+Q is typed as real (XTEST) input.
xdotool mousemove --window "$wid" 200 200 || true
xdotool windowfocus "$wid" 2>/dev/null || true
sleep 1
xdotool key --clearmodifiers ctrl+q
for _ in $(seq 20); do
  kill -0 "$pid" 2>/dev/null || break
  sleep 1
done
if kill -0 "$pid" 2>/dev/null; then
  fail "Quit (Ctrl+Q) did not end the app within 20 seconds"
fi
if grep -q 'panicked' "$log"; then
  fail "the app panicked"
fi
if [ -n "${3:-}" ]; then
  python3 "$(dirname "$0")/smoke-data.py" check "$data" || fail "what the version before saved is not there any more"
fi
echo "ok: $program (quit by Ctrl+Q)"
