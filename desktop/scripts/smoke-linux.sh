#!/usr/bin/env bash
# Starts the app of a built Linux package (a release build, so it has none of the self-test's hooks) and checks that
# it really came up, not only that a process started. CI runs it under a display and a session bus:
#   xvfb-run -a -s '-screen 0 1280x1024x24' dbus-run-session -- bash scripts/smoke-linux.sh <program> [picture.png]
# <program> is the AppImage or the binary the .deb installed. Needs xdotool and ImageMagick (import, identify).
#
# What it proves, in order:
#  1. the window "PDFoundry" appears, and the app keeps running;
#  2. the app's setup ran: in a throwaway data folder it wrote settings.json (welcomed) and the welcome guide;
#  3. the window's page loaded and drew: a picture of the window has many colours (the library with the welcome
#     guide's card, its thumbnail and text). A window whose page did not load shows only its plain background;
#  4. ten seconds later it still runs and nothing panicked;
#  5. File > Quit (Ctrl+Q, typed into the window) ends it: the close request goes through the app's queue and, with
#     nothing unsaved, closes the window without a question.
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

"$program" >"$log" 2>&1 &
pid=$!
window_pid=

stop() {
  # The window's process, then the one started here (the AppImage runtime waits for the app it extracted).
  for p in $window_pid $pid; do
    kill "$p" 2>/dev/null || true
  done
  wait "$pid" 2>/dev/null || true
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

# 1. The window.
wid=
for _ in $(seq 90); do
  alive
  wid=$(xdotool search --name '^PDFoundry$' 2>/dev/null | head -n 1 || true)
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

# 3. The page drew.
colours=0
for _ in $(seq 45); do
  alive
  colours=$(import -window "$wid" png:- 2>/dev/null | identify -format '%k' - 2>/dev/null || true)
  [[ $colours =~ ^[0-9]+$ ]] || colours=0
  [ "${colours:-0}" -ge 64 ] && break
  sleep 2
done
if [ -n "$picture" ]; then
  mkdir -p "$(dirname "$picture")"
  import -window "$wid" "$picture" 2>/dev/null || true
fi
[ "${colours:-0}" -ge 64 ] || fail "the window shows ${colours:-0} colours: its page did not draw"
echo "the window shows $colours colours"

# 4. Still running, no panic.
sleep 10
alive
if grep -q 'panicked' "$log"; then
  fail "the app panicked"
fi

# 5. Quit.
xdotool windowfocus --sync "$wid" 2>/dev/null || xdotool windowfocus "$wid"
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
echo "ok: $program (quit by Ctrl+Q)"
