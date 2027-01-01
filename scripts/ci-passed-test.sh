#!/usr/bin/env bash
# Tries scripts/ci-passed.sh with a stand-in for gh, and checks that ci-passed.yml listens to every workflow that runs
# for pull requests. Needs nothing but bash.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"
# The list is $tmp/list, or $tmp/list.N for the Nth look when that exists; a status is written to $tmp/sent.
cat > "$tmp/bin/gh" <<'GH'
#!/usr/bin/env bash
if [ "$2" = -X ]; then for a in "$@"; do case "$a" in state=*) echo "${a#state=}" >> "$T/sent";; esac; done; exit 0; fi
n=$(($(cat "$T/looks" 2>/dev/null || echo 0) + 1)); echo "$n" > "$T/looks"
[ -f "$T/list.$n" ] && exec cat "$T/list.$n"
[ -f "$T/list" ] && exec cat "$T/list"
exit 1
GH
chmod +x "$tmp/bin/gh"
export T=$tmp PATH="$tmp/bin:$PATH" PAUSE=0 GITHUB_REPOSITORY=o/r GITHUB_SERVER_URL=https://x GITHUB_RUN_ID=1

bad=0 count=0
run() { printf '%s\t.github/workflows/%s.yml\t%s\t%s\t%s\n' "$@"; } # id, workflow, number, status, conclusion
check() { # <what> <wanted state, or "none"> <run id> <action>; the list is in $tmp/list
  local got
  if scripts/ci-passed.sh abc "$3" "$4" > "$tmp/out" 2>&1; then got=$(cat "$tmp/sent" 2>/dev/null || echo nothing); else
    got=none; [ ! -f "$tmp/sent" ] || got="error, but sent $(cat "$tmp/sent")"; fi
  count=$((count + 1))
  if [ "$got" = "$2" ]; then echo "ok   $1"; else echo "BAD  $1: wanted $2, got $got"; cat "$tmp/out"; bad=$((bad + 1)); fi
  rm -f "$tmp"/list* "$tmp/sent" "$tmp/looks"
}
signal() { run 1 pull-request 7 completed success; }

signal > "$tmp/list"; check 'only texts' success 1 completed
{ signal; run 2 desktop 9 queued -; } > "$tmp/list"; check 'tests are queued' pending 2 requested
{ signal; run 2 desktop 9 in_progress -; } > "$tmp/list"; check 'tests run' pending 1 completed
{ signal; run 2 desktop 9 completed success; } > "$tmp/list"; check 'tests passed' success 2 completed
{ signal; run 2 desktop 9 completed success; run 3 ios 4 in_progress -; } > "$tmp/list"; check 'one passed, one runs' pending 2 completed
{ signal; run 2 desktop 9 completed success; run 3 ios 4 completed skipped; } > "$tmp/list"; check 'one passed, one skipped' success 3 completed
for end in failure cancelled timed_out startup_failure action_required; do
  { signal; run 2 desktop 9 completed "$end"; run 3 ios 4 completed success; } > "$tmp/list"; check "one ended with $end" failure 3 completed
done
{ signal; run 2 desktop 9 completed failure; run 3 ios 4 in_progress -; } > "$tmp/list"; check 'one failed, one still runs' failure 2 completed
{ signal; run 2 desktop 9 completed cancelled; run 5 desktop 10 completed success; } > "$tmp/list"; check 'cancelled, then a newer run passed' success 5 completed
{ signal; run 5 desktop 10 completed failure; run 2 desktop 9 completed success; } > "$tmp/list"; check 'passed, then a newer run failed' failure 5 completed
{ signal; run 2 desktop 9 in_progress -; } > "$tmp/list.1"; { signal; run 2 desktop 9 completed success; } > "$tmp/list"
check 'the list is behind: still running in it' success 2 completed
signal > "$tmp/list.1"; { signal; run 2 desktop 9 queued -; } > "$tmp/list"; check 'the list is behind: the run is missing' pending 2 requested
signal > "$tmp/list"; check 'the run never appears' none 2 requested
check 'GitHub does not answer' none 1 completed

# Every workflow with a pull_request trigger is in the list of ci-passed.yml, under its exact name.
listed=$(sed -n 's/^    workflows: \[\(.*\)\]$/\1/p' .github/workflows/ci-passed.yml | sed 's/, /\n/g' | sort)
there=$(grep -lE '^  pull_request:' .github/workflows/*.yml | xargs sed -n 's/^name: //p' | sort)
count=$((count + 1))
if [ -n "$listed" ] && [ "$listed" = "$there" ]; then echo 'ok   ci-passed.yml listens to every workflow of a pull request'; else
  echo "BAD  ci-passed.yml listens to:"; diff <(echo "$listed") <(echo "$there") || true; bad=$((bad + 1)); fi

echo "$count checks, $bad bad"
[ "$bad" = 0 ]

exit 1 # broken on purpose, never merged
