#!/usr/bin/env bash
# Tests scripts/ci-proof.sh, which decides whether tests are skipped: a mistake there would go
# unseen. Needs bash and git; GitHub's answers are faked.
set -euo pipefail

PROOF="$(cd "$(dirname "$0")" && pwd)/ci-proof.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
failed=0
expect() { # NAME WANT GOT
  if [ "$2" = "$3" ]; then echo "ok    $1"; else
    echo "FAIL  $1: want $2, got $3" >&2
    failed=1
  fi
}

mkdir "$WORK/bin" "$WORK/repo"
# The fake gh: FAKE_PR ("number commit"), FAKE_COMPARE, FAKE_RUNS ("number id commit" lines) and FAKE_JOBS are the filtered
# answers, "error" a failed call.
cat >"$WORK/bin/gh" <<'FAKE'
#!/usr/bin/env bash
case "$2" in
  *"/t.yml/runs?event=pull_request&status=success"*)
    if [[ "$4" == *head_sha* && "$4" != *tree_id* ]]; then
      printf '%s\n' "$FAKE_RUNS"
      [ "$FAKE_RUNS" != error ]
      exit
    fi
    # The question must be about the files that are checked out.
    [[ "$4" == *"$(git rev-parse 'HEAD^{tree}')"* ]] || exit 2
    answer="$FAKE_PR" ;;
  "repos/o/r/compare/$(git rev-parse 'HEAD^')...$PR_HEAD") answer="$FAKE_COMPARE" ;;
  "repos/o/r/actions/runs/7/jobs?per_page=100")
    # With a list of jobs the real filter is used, otherwise the answer is given.
    if [[ "$FAKE_JOBS" == {* ]]; then jq -r "$4" <<<"$FAKE_JOBS"; exit; fi
    answer="$FAKE_JOBS" ;;
  *) echo "unexpected: $*" >&2; exit 2 ;;
esac
if [ "$answer" = error ]; then echo '{"message":"Server Error"}'; exit 1; fi
printf '%s\n' "$answer"
FAKE
chmod +x "$WORK/bin/gh"
export PATH="$WORK/bin:$PATH" GITHUB_REPOSITORY=o/r GITHUB_OUTPUT="$WORK/out"
export FAKE_PR="" FAKE_COMPARE=ahead GITHUB_EVENT_NAME=push GITHUB_REF_TYPE=branch
export GITHUB_RUN_NUMBER=50 UPLOAD=false FAKE_RUNS="" FAKE_JOBS=1 PR_HEAD=2222222222222222222222222222222222222222
BAD=3333333333333333333333333333333333333333

cd "$WORK/repo"
g() { git -c user.name=test -c user.email=test@example.com -c commit.gpgsign=false "$@"; }
g init -q -b main .
commit() { # FILE
  mkdir -p "$(dirname "$1")"
  echo "$RANDOM $RANDOM" >>"$1"
  g add -A
  g commit -qm "$1"
  g rev-parse HEAD
}
commit app/a.rs >/dev/null
commit app/a.rs >/dev/null

same() { # NAME WANT [release | product]
  : >"$GITHUB_OUTPUT"
  bash "$PROOF" same-files t.yml 'desktop-[0-9]*' ${3:+"$3"} >"$WORK/log" 2>&1 || true
  expect "$1" "tested=$2" "$(cat "$GITHUB_OUTPUT")"
}
same "no pull request run with these files" false
FAKE_PR="40 $PR_HEAD"
same "a pull request run passed with these files" true
FAKE_PR="60 $PR_HEAD" same "not one from after this run" false
FAKE_PR="60 $BAD
40 $PR_HEAD" same "but an earlier one behind it" true
GITHUB_RUN_NUMBER="" same "not when this run has no number" false
FAKE_COMPARE=identical
same "a pull request merged as it is" true
for FAKE_COMPARE in diverged behind error ""; do
  same "not when the pull request was not up to date with main ($FAKE_COMPARE)" false
done
FAKE_COMPARE=ahead
for GITHUB_EVENT_NAME in pull_request workflow_dispatch schedule; do same "never for $GITHUB_EVENT_NAME" false; done
GITHUB_EVENT_NAME=push
FAKE_PR=error
same "an error is no yes" false
FAKE_PR='{"message":"Not Found"}'
same "an error text is no yes" false
FAKE_PR="40 $PR_HEAD"

# A release: only where the workflow allows it, and only on a pull request's word.
GITHUB_REF_TYPE=tag same "a release tag relies on the pull request" true release
GITHUB_REF_TYPE=tag same "not where the workflow does not allow it" false
FAKE_COMPARE=diverged GITHUB_REF_TYPE=tag same "nor on an old pull request" false release
FAKE_PR=error GITHUB_REF_TYPE=tag same "nor on an error" false release
GITHUB_EVENT_NAME=workflow_dispatch
UPLOAD=true same "so does an upload by hand" true release
UPLOAD=true same "not where the workflow does not allow it (upload)" false
same "a run by hand without an upload tests" false release
GITHUB_EVENT_NAME=pull_request UPLOAD=true same "a pull request tests" false release
GITHUB_EVENT_NAME=push

FAKE_PR=""
g tag android-1.0.0
same "a tag of another app is not this one" false
g tag desktop-1.0.0
same "a commit with a release tag is left to the tag's run" true
GITHUB_REF_TYPE=tag same "a tag is no proof for its own run" false release
GITHUB_EVENT_NAME=workflow_dispatch UPLOAD=true same "nor for an upload of a tagged commit" false release
GITHUB_REF_TYPE=branch
GITHUB_EVENT_NAME=workflow_dispatch same "nor for a run by hand of a tagged commit" false
GITHUB_EVENT_NAME=push
commit app/a.rs >/dev/null
same "nor for a commit after it" false
FAKE_PR="40 $PR_HEAD"
g checkout -q "$(g rev-list --max-parents=0 HEAD)"
same "not without a commit before this one" false

# Other files than the product's changed: GitHub's answer about the whole tree is no.
g checkout -q main
FAKE_PR=""
mkdir -p .github/workflows
cat >.github/workflows/t.yml <<'YML'
on:
  push:
    branches: [main]
    paths: &paths
      - 'app/**'
      # A comment, and a file of its own.
      - "LICENSE" # shown in the app
      - '!app/README.md'
  pull_request:
    paths: *paths
YML
commit app/b.rs >/dev/null
# A pull request with one commit to FILE, then each FILE after it goes to main first, then the
# pull request is merged as one commit.
pull() { # FILE [FILE ON MAIN]...
  local file=$1 head
  shift
  g checkout -q -B pr main
  head=$(commit "$file")
  FAKE_RUNS="40 7 $head"
  g checkout -q main
  while [ $# -gt 0 ]; do
    if [ "$1" = revert ]; then g revert --no-edit HEAD >/dev/null; else commit "$1" >/dev/null; fi
    shift
  done
  g merge -q --squash pr >/dev/null
  g commit -qm "merged"
}
pull app/a.rs Website/index.html
same "only other files changed in between" true
FAKE_RUNS="6${FAKE_RUNS#4}" same "not when that run is from after this one" false
FAKE_JOBS=0 same "not when that run skipped its tests" false
FAKE_JOBS=error same "nor when its jobs are not known" false
FAKE_RUNS=error same "nor on an error" false
FAKE_RUNS="40 7 $BAD" same "nor when its commit is not found" false
GITHUB_REF_TYPE=tag same "nor for a release tag" false release
GITHUB_EVENT_NAME=workflow_dispatch UPLOAD=true same "nor for an upload" false release
FAKE_RUNS="41 8 $BAD
$FAKE_RUNS" same "a commit that is not found does not hide the next run" true
# A release that may rely on the same files of the product: only when every job of that run passed.
jobs() { # NAME=CONCLUSION...
  printf '%s\n' "$@" | jq -Rnc '{jobs: [inputs | split("=") | {name: .[0], conclusion: .[1]}]}'
}
ALL="$(jobs plan=success test=success "package (linux)=success" macos=success release=skipped)"
GITHUB_REF_TYPE=tag
FAKE_JOBS="$ALL" same "a release tag relies on the same files of the product" true product
FAKE_JOBS="$ALL" same "not where the workflow does not allow it (product)" false
for job in test "package (linux)" macos; do
  for end in skipped failure cancelled null; do
    FAKE_JOBS="${ALL/"\"$job\",\"conclusion\":\"success\""/"\"$job\",\"conclusion\":\"$end\""}"
    [ "$FAKE_JOBS" != "$ALL" ] || { echo "the job $job was not changed" >&2; failed=1; }
    same "not when $job was $end" false product
  done
done
FAKE_JOBS="$(jobs release=success)" same "not when no other job is listed" false product
FAKE_JOBS='{"message":"Not Found"}' same "nor on an error text" false product
FAKE_JOBS=error same "nor when its jobs are not known (tag)" false product
FAKE_JOBS="$ALL"
FAKE_RUNS="6${FAKE_RUNS#4}" same "nor on a run from after this one (tag)" false product
GITHUB_EVENT_NAME=workflow_dispatch same "a run by hand on a tag tests" false product
g tag desktop-1.1.0
same "the tag's own run still asks for the pull request" true product
FAKE_RUNS="" same "and without a run it tests" false product
g tag -d desktop-1.1.0 >/dev/null
pull app/a.rs app/other.rs
same "a release tag tests when the product changed in between" false product
pull app/a.rs
commit app/version >/dev/null
same "a release tag tests when the version was raised after the run" false product
pull app/a.rs Website/index.html
commit Website/index.html >/dev/null
same "a release tag later than the merge tests" false product
GITHUB_REF_TYPE=branch FAKE_JOBS=1

pull app/a.rs app/README.md
same "a file the workflow leaves out is another file" true
pull app/a.rs app/other.rs
same "the product changed in between" false
pull app/a.rs LICENSE revert
same "the product changed in between and was taken back" false
pull app/a.rs Website/index.html
commit app/a.rs >/dev/null
same "not for a change after the merge" false
# The pull request's branch is gone, but the server still has the commit.
pull app/a.rs Website/index.html
g clone -q --single-branch --no-local "$WORK/repo" "$WORK/clone"
g config uploadpack.allowAnySHA1InWant true
cd "$WORK/clone"
! git cat-file -e "${FAKE_RUNS##* }" 2>/dev/null || { echo "the clone has the commit" >&2; failed=1; }
git remote set-url origin "$WORK/nowhere"
same "a commit that cannot be fetched" false
git remote set-url origin "$WORK/repo"
same "a commit that has to be fetched" true
cd "$WORK/repo"
# A list this script does not read for certain.
sed -i.bak "s/- 'app\/\*\*'/- app\/**/" .github/workflows/t.yml
same "a path without quotes" false
mv .github/workflows/t.yml.bak .github/workflows/t.yml
echo "      - 'late/**'" >"$WORK/late"
sed -i.bak "/README.md/r $WORK/late" .github/workflows/t.yml
same "a path after an exclusion" false
sed -i.bak "s/ &paths//" .github/workflows/t.yml
same "no list" false
mv .github/workflows/t.yml .github/workflows/t.yml.gone
same "no workflow file" false

[ "$failed" = 0 ] || { echo "ci-proof test failed" >&2; exit 1; }
echo "ci-proof test passed"
