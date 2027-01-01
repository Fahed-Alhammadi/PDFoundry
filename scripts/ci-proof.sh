#!/usr/bin/env bash
# Finds out whether a run still has to test, so that nothing is tested twice. When unsure, it has
# to. Needs bash, git (with the whole history and the tags) and gh with a token
# that may read Actions.
#
#   scripts/ci-proof.sh same-files WORKFLOW TAGS [release | product]
#       Writes tested=true|false to GITHUB_OUTPUT. True for a push to main when
#       - a pull request run of WORKFLOW passed with exactly these files, or
#       - one passed with the same files of the product (the `paths` that start WORKFLOW), and main
#         did not touch those in between, or
#       - this commit has a release tag like TAGS ("desktop-[0-9]*"): the run of the tag sees to it.
#       With "release" the first one, all files the same, also counts for a tag, and for a run by
#       hand with UPLOAD=true.
#       With "product" the second one also counts for a tag, when every job of that run really ran and
#       passed: all but `release`, which only a tag has.
#       Always false for a pull request and any other run by hand: only those runs are a proof.
# Tested by scripts/ci-proof-test.sh, in the workflow ci-scripts.yml.
set -euo pipefail

# Only runs from before this one count (GitHub numbers the runs of a workflow). A later pull request
# run was merged into a later main, which may hold what this commit lacks. That matters when an old
# run is started again.
earlier() { [[ "$1" =~ ^[0-9]+$ && "${GITHUB_RUN_NUMBER:-}" =~ ^[0-9]+$ ]] && ((10#$1 < 10#$GITHUB_RUN_NUMBER)); }

runs() { gh api "repos/$GITHUB_REPOSITORY/actions/workflows/$1/runs?$2" --jq "$3"; }

same_files() { # WORKFLOW TAGS [release]
  local tree found number head before
  case "$GITHUB_EVENT_NAME/$GITHUB_REF_TYPE" in
    push/branch) ;;
    push/tag) [ "${3:-}" = release ] || return 1 ;;
    workflow_dispatch/*) [ "${3:-}" = release ] && [ "${UPLOAD:-}" = true ] || return 1 ;;
    *) return 1 ;;
  esac
  if [ "$GITHUB_EVENT_NAME/$GITHUB_REF_TYPE" = push/branch ] && [ -n "$(git tag --points-at HEAD --list "$2")" ]; then
    echo "This commit has a release tag: the run of the tag sees to the tests."
    return 0
  fi
  before="$(git rev-parse --verify --quiet 'HEAD^')" || return 1
  tree="$(git rev-parse 'HEAD^{tree}')" || return 1
  found="$(runs "$1" "event=pull_request&status=success&per_page=30" \
    ".workflow_runs[] | select(.head_commit.tree_id == \"$tree\") | \"\(.run_number) \(.head_sha)\"")" || return 1
  head=
  while read -r number head; do
    ! earlier "$number" || break
    head=
  done <<<"$found"
  # Only a commit is a yes: on an error gh prints GitHub's answer here too.
  [[ "$head" =~ ^[0-9a-f]{40}$ ]] || return 1
  # The run tested the pull request merged into main. Those are these files only if the pull
  # request already held all of main as it was before this commit.
  case "$(gh api "repos/$GITHUB_REPOSITORY/compare/$before...$head" --jq .status || true)" in
    ahead | identical) echo "The pull request run of $head passed with the same files." ;;
    *) return 1 ;;
  esac
}

# The `paths: &paths` list of a workflow as git pathspecs, one per line. It is the only list of a
# product's files. Fails on anything it does not read for certain. Later lines win on GitHub, and in
# git an exclusion always does: so no path may follow one.
product_paths() { # WORKFLOW
  awk -v quotes="'\"" '
    /^ *paths: *&paths *$/ { on = 1; next }
    !on || /^ *#/ { next }
    !/^ *- / { exit }
    {
      sub(/^ *- */, "")
      quote = substr($0, 1, 1)
      rest = substr($0, 2)
      end = index(rest, quote)
      if (!index(quotes, quote) || end < 2) { bad = 1; exit }
      path = substr(rest, 1, end - 1)
      if (path ~ /^!/) { excluded = 1; print ":(exclude,glob)" substr(path, 2) }
      else if (excluded) { bad = 1; exit }
      else { found = 1; print ":(glob)" path }
    }
    END { exit bad || !found }' ".github/workflows/$1"
}

# The product's files are those a pull request run of WORKFLOW passed with, whatever else changed.
same_product() { # WORKFLOW [product]
  local list path found number id head touched ran jobs
  local paths=()
  # Counts the jobs that passed, but is 0 for a release when one did not run.
  jobs='[.jobs[] | select(.name == "test" and .conclusion == "success")] | length'
  case "$GITHUB_EVENT_NAME/$GITHUB_REF_TYPE" in
    push/branch) ;;
    push/tag)
      [ "${2:-}" = product ] || return 1
      jobs='[.jobs[] | select(.name != "release") | .conclusion] | if all(. == "success") then length else 0 end'
      ;;
    *) return 1 ;;
  esac
  list="$(product_paths "$1")" || return 1
  while IFS= read -r path; do paths+=("$path"); done <<<"$list"
  git rev-parse --verify --quiet 'HEAD^' >/dev/null || return 1
  found="$(runs "$1" "event=pull_request&status=success&per_page=30" \
    '.workflow_runs[] | "\(.run_number) \(.id) \(.head_sha)"')" || return 1
  while read -r number id head; do
    earlier "$number" || continue
    [[ "$id" =~ ^[0-9]+$ && "$head" =~ ^[0-9a-f]{40}$ ]] || continue
    # The branch may be deleted: its commit is then not in the clone, but GitHub still has it.
    git cat-file -e "$head^{commit}" 2>/dev/null ||
      git fetch --quiet --no-tags origin "$head" </dev/null 2>/dev/null || continue
    git diff --quiet "$head" HEAD -- "${paths[@]}" || continue
    # The run tested the pull request merged into main. Every commit main had and the pull request
    # did not: one that touched the product counts, also when it was taken back.
    touched="$(git rev-list --full-history --max-count=1 'HEAD^' "^$head" -- "${paths[@]}")" || continue
    [ -z "$touched" ] || continue
    # A run whose tests were skipped passes too.
    ran="$(gh api "repos/$GITHUB_REPOSITORY/actions/runs/$id/jobs?per_page=100" \
      --jq "$jobs" </dev/null)" || continue
    [[ "$ran" =~ ^[1-9][0-9]*$ ]] || continue
    echo "The pull request run $id of $head passed with the same files of this product."
    return 0
  done <<<"$found"
  return 1
}

case "${1:-}" in
  same-files)
    if same_files "$2" "$3" "${4:-}" || same_product "$2" "${4:-}"; then tested=true; else tested=false; fi
    echo "tested=$tested" | tee -a "$GITHUB_OUTPUT"
    ;;
  *)
    sed -n '2,/^set /p' "$0" | sed '$d'
    exit 2
    ;;
esac
