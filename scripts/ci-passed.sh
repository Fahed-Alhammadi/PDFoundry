#!/usr/bin/env bash
# Says in one status, "CI passed", how the workflows of a pull request's commit stand. Main requires this status.
#   scripts/ci-passed.sh <commit> <run id> <requested|completed>     the run that woke us, and what it did
# failure: a workflow failed or was cancelled; pending: one still runs; success: all passed or were skipped, or none had
# to start. Of a workflow that ran more than once for the commit the newest run counts.
# When GitHub gives no usable answer it ends with an error and sets nothing, so the merge stays blocked.
# Needs gh, a token that reads Actions and writes statuses, GITHUB_REPOSITORY, GITHUB_SERVER_URL and GITHUB_RUN_ID.
# PAUSE: seconds between two looks (the test sets 0).
set -euo pipefail
commit=$1 woke=$2 action=$3
pause=${PAUSE:-10}
signal=.github/workflows/pull-request.yml # tests nothing, only wakes us

# One line per run: id, workflow file, number, status, conclusion.
look() {
  gh api "repos/$GITHUB_REPOSITORY/actions/runs?head_sha=$commit&event=pull_request&per_page=100" \
    --jq '.workflow_runs[] | [.id, .path, .run_number, .status, (.conclusion // "-")] | @tsv'
}

# The list can be a moment behind the event: look again until the run that woke us is in it, and ended if it ended.
runs=''
for try in 1 2 3 4 5 6; do
  # All workflows of a pull request are made at the same moment: give the others time to appear.
  sleep "$pause"
  runs=$(look) || runs=''
  mine=$(awk -F'\t' -v id="$woke" '$1 == id { print $4 }' <<<"$runs")
  [ -n "$mine" ] && { [ "$action" != completed ] || [ "$mine" = completed ]; } && break
  [ "$try" -lt 6 ] || { echo "::error::GitHub does not list run $woke as $action"; exit 1; }
done

newest=$(awk -F'\t' -v signal="$signal" '
  $2 != signal && $3 + 0 > number[$2] + 0 { number[$2] = $3; line[$2] = $2 " " $4 " " $5 }
  END { for (path in line) print line[path] }' <<<"$runs" | sort)
echo "${newest:-no other workflow started}"

state=success text='This change starts no tests'
while read -r _ status conclusion; do
  [ -n "$status" ] || continue # the empty line of an empty list
  case "$status $conclusion" in
    'completed success' | 'completed skipped' | 'completed neutral')
      [ "$state" != success ] || text='Every workflow this change started has passed' ;;
    completed*) state=failure text='A workflow failed or was cancelled' ;;
    *) [ "$state" = failure ] || { state=pending text='Waiting for the workflows this change started'; } ;;
  esac
done <<<"$newest"

gh api -X POST "repos/$GITHUB_REPOSITORY/statuses/$commit" -f context='CI passed' -f state="$state" -f description="$text" \
  -f target_url="$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID" >/dev/null
echo "CI passed: $state ($text)"
