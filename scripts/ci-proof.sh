#!/usr/bin/env bash
# Finds out whether a run still has to test, so that nothing is tested twice. When unsure, it has
# to. Needs bash, git (with the whole history and the tags) and gh with a token
# that may read Actions.
#
#   scripts/ci-proof.sh same-files WORKFLOW TAGS [release]
#       Writes tested=true|false to GITHUB_OUTPUT. True for a push to main when
#       - a pull request run of WORKFLOW passed with exactly these files, or
#       - this commit has a release tag like TAGS ("desktop-[0-9]*"): the run of the tag sees to it.
#       With "release" the first one also counts for a tag, and for a run by hand with UPLOAD=true.
#       Always false for a pull request and any other run by hand: only those runs are a proof.
# Tested by scripts/ci-proof-test.sh, in the workflow ci-scripts.yml.
set -euo pipefail

runs() { gh api "repos/$GITHUB_REPOSITORY/actions/workflows/$1/runs?$2" --jq "$3"; }

same_files() { # WORKFLOW TAGS [release]
  local tree head before
  case "$GITHUB_EVENT_NAME/$GITHUB_REF_TYPE" in
    push/branch) ;;
    push/tag) [ "${3:-}" = release ] || return 1 ;;
    workflow_dispatch/*) [ "${3:-}" = release ] && [ "${UPLOAD:-}" = true ] || return 1 ;;
    *) return 1 ;;
  esac
  if [ "$GITHUB_EVENT_NAME/$GITHUB_REF_TYPE" = push/branch ] && [ -n "$(git tag --points-at HEAD --list "$2")" ]; then
    echo "This commit has a release tag: the run of the tag tests everything."
    return 0
  fi
  before="$(git rev-parse --verify --quiet 'HEAD^')" || return 1
  tree="$(git rev-parse 'HEAD^{tree}')" || return 1
  head="$(runs "$1" "event=pull_request&status=success&per_page=30" \
    "[.workflow_runs[] | select(.head_commit.tree_id == \"$tree\") | .head_sha] | first // empty")" || return 1
  # Only a commit is a yes: on an error gh prints GitHub's answer here too.
  [[ "$head" =~ ^[0-9a-f]{40}$ ]] || return 1
  # The run tested the pull request merged into main. Those are these files only if the pull
  # request already held all of main as it was before this commit.
  case "$(gh api "repos/$GITHUB_REPOSITORY/compare/$before...$head" --jq .status || true)" in
    ahead | identical) echo "The pull request run of $head passed with the same files." ;;
    *) return 1 ;;
  esac
}

case "${1:-}" in
  same-files)
    if same_files "$2" "$3" "${4:-}"; then tested=true; else tested=false; fi
    echo "tested=$tested" | tee -a "$GITHUB_OUTPUT"
    ;;
  *)
    sed -n '2,/^set /p' "$0" | sed '$d'
    exit 2
    ;;
esac
