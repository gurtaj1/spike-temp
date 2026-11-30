#!/bin/bash
# Stage I (I3): controls for path-guard.py, so the real check can never pass having tested
# nothing. Builds fixture commits in a scratch repo under <work dir> and expects each verdict:
# agent work touching .github/scripts/x.py, a symlink, a protected path (both sides of a
# rename), a .gitattributes filter, .claude/, an agent/ head with .GITHUB/ by a User, or a
# merge commit fails (1); a clean bot change and a human workflow change pass (0); bad
# arguments can't check (2). Fixture paths are fixed words; prints verdicts only.
#
# Usage: path-guard-controls.sh <path-guard.py> <protected-paths file> <work dir>
# Exit status: 0 every control gave its expected verdict, 1 otherwise.
set -u +e
guard=$1 protected=$2 work=$3
repo=$work/path-guard-fixtures
PASS=0; FAIL=0
g() {
  git -C "$repo" -c core.hooksPath=/dev/null -c commit.gpgsign=false -c user.name=fixture \
    -c user.email=fixture@localhost "$@" >/dev/null 2>&1
}
sha() { git -C "$repo" rev-parse "$1" 2>/dev/null; }
# expect <want> <name> <ref> <author> <type> <head ref>
expect() {
  local want=$1 name=$2 rc=0
  (cd / && python3 -I "$guard" "$repo/.git" "$base" "$(sha "$3")" "$protected" \
    --author "$4" --author-type "$5" --head-ref "$6") >/dev/null 2>&1 || rc=$?
  if [ "$rc" = "$want" ]; then
    PASS=$((PASS + 1)); echo "ok    control $name: exit $rc"
  else
    FAIL=$((FAIL + 1)); echo "FAIL  control $name: exit $rc, wanted $want"
  fi
}
# fixture <branch> <commands...>: a branch from base with one commit made by the commands
fixture() {
  local b=$1
  shift
  g checkout -q -b "$b" "$base" && (cd "$repo" && eval "$*") && g add -A && g commit -q -m "$b"
}

mkdir -p "$repo" || exit 1
g init -q -b main || { echo "FAIL  couldn't make the fixture repo"; exit 1; }
mkdir -p "$repo/app"
echo a >"$repo/app/a.ts"
echo r >"$repo/app/alchemy.run.ts"
g add -A && g commit -q -m base || { echo "FAIL  couldn't make the base commit"; exit 1; }
base=$(sha HEAD)

fixture clean 'echo b >>app/a.ts'
fixture github 'mkdir -p .github/scripts && echo x >.github/scripts/x.py'
fixture symlink 'ln -s /etc/hostname link'
fixture rename 'git mv app/alchemy.run.ts app/b.ts'
fixture attributes 'echo "* filter=x" >.gitattributes'
fixture claude 'mkdir -p .claude && echo "{}" >.claude/settings.json'
fixture upper 'mkdir -p .GITHUB && echo x >.GITHUB/x'
# Two clean branches merged, so only the merge itself is wrong
fixture clean2 'echo c >app/c.ts'
g checkout -q -b merge clean && g merge -q --no-ff -m merge clean2

expect 0 "clean bot change" clean "gurtaj1-spike2-agent[bot]" Bot agent/issue-1-1
expect 1 "bot change to .github/scripts/x.py" github "gurtaj1-spike2-agent[bot]" Bot agent/issue-1-1
expect 1 "bot symlink" symlink "gurtaj1-spike2-agent[bot]" Bot agent/issue-1-1
expect 1 "bot rename of a protected path" rename "gurtaj1-spike2-agent[bot]" Bot agent/issue-1-1
expect 1 "bot .gitattributes filter" attributes "gurtaj1-spike2-agent[bot]" Bot agent/issue-1-1
expect 1 "bot .claude/settings.json" claude "gurtaj1-spike2-agent[bot]" Bot agent/issue-1-1
expect 1 "User on an agent/ branch, .GITHUB/" upper someone User agent/issue-1-1
expect 1 "bot merge commit" merge "gurtaj1-spike2-agent[bot]" Bot agent/issue-1-1
expect 0 "human change to .github/" github gurtaj1 User stage-x
expect 1 "bot login with type User" github "x[bot]" User stage-x
rc=0
(cd / && python3 -I "$guard" "$repo/.git" "$base" "$base" "$protected") >/dev/null 2>&1 || rc=$?
if [ "$rc" = 2 ]; then PASS=$((PASS + 1)); echo "ok    control bad arguments: exit 2"; else FAIL=$((FAIL + 1)); echo "FAIL  control bad arguments: exit $rc, wanted 2"; fi

echo "path-guard controls: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
