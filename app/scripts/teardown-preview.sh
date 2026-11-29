#!/bin/bash
# Stage F (F2, F3): removes PR preview stacks. One copy used by preview-teardown.yml (a PR
# closed) and preview-sweep.yml (orphans). Always run from main's checkout, never from a PR.
# Every input comes from env or arguments and is checked here. Never prints a response body:
# only codes, counts, PR numbers and names of the exact form spike2-(app|db)-pr-<n>.
#
# Usage: teardown-preview.sh check <pr>              the PR is closed and from this repo -> go, sha
#        teardown-preview.sh plan                    orphan stacks in the preview account -> destroy list
#        teardown-preview.sh destroy <pr> [direct]   destroy stage pr-<n>, then read back
#        teardown-preview.sh status <pr> <sha>       commit status "preview" success, "preview torn down"
#
# destroy runs main's alchemy.run.ts with --destroy. Alchemy's destroy phase exits 0 even
# when it fails, so its result is never trusted: Cloudflare and the state store are read
# before and after. With "direct", a Worker or D1 database still there afterwards is deleted
# through Cloudflare's API (it has no state, or Alchemy failed), then read back.
#
# Env: GH_TOKEN, GITHUB_REPOSITORY, RUNNER_TEMP, GITHUB_OUTPUT; plan and destroy also
#      CLOUDFLARE_ACCOUNT_ID, CLOUDFLARE_API_TOKEN, ALCHEMY_STATE_TOKEN; destroy also
#      ALCHEMY_PASSWORD and GITHUB_WORKSPACE.
set -euo pipefail
export LC_ALL=C

CF_API=https://api.cloudflare.com/client/v4
STATE_URL=https://spike2-state.spike2-preview.workers.dev
APP=spike2-app
GRACE_MINUTES=30
MAX_STACKS=50

# To stderr too, so a failure inside $(...) still reaches the log
fail() {
  echo "teardown-preview: $1" >&2
  exit 1
}
out() {
  echo "$1=$2" >>"$GITHUB_OUTPUT"
}

[[ "${GITHUB_REPOSITORY:-}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || fail "bad GITHUB_REPOSITORY"
[[ "${RUNNER_TEMP:-}" == /* && -d "$RUNNER_TEMP" ]] || fail "bad RUNNER_TEMP"
REPO=$GITHUB_REPOSITORY
BODY=$(mktemp "$RUNNER_TEMP/api.XXXXXX")
trap 'rm -f "$BODY"' EXIT

need_pr() { [[ "$1" =~ ^[0-9]{1,6}$ ]] || fail "PR must match ^[0-9]{1,6}$"; }
need_cf() { [[ "${CLOUDFLARE_ACCOUNT_ID:-}" =~ ^[0-9a-f]{32}$ ]] || fail "bad account ID"; }

# gh_api METHOD PATH [JSON] / cf_api METHOD PATH / state_rpc METHOD CHAIN_JSON:
# the response goes to $BODY, the HTTP code to $CODE. Tokens reach curl on stdin only.
gh_api() {
  local data=()
  [ $# -ge 3 ] && data=(--data-binary "$3")
  CODE=$(printf 'header = "Authorization: Bearer %s"\n' "$GH_TOKEN" |
    curl -q -s -K - -o "$BODY" -w '%{http_code}' --max-time 30 -X "$1" \
      -H 'Accept: application/vnd.github+json' -H 'X-GitHub-Api-Version: 2022-11-28' \
      "${data[@]}" "https://api.github.com$2") || CODE=none
}
cf_api() {
  CODE=$(printf 'header = "Authorization: Bearer %s"\n' "$CLOUDFLARE_API_TOKEN" |
    curl -q -s -K - -o "$BODY" -w '%{http_code}' --max-time 30 -X "$1" \
      "$CF_API/accounts/$CLOUDFLARE_ACCOUNT_ID$2") || CODE=none
}
state_rpc() {
  local json
  json=$(jq -nc --arg m "$1" --argjson c "$2" '{method: $m, params: [], context: {chain: $c}}')
  CODE=$(printf 'header = "Authorization: Bearer %s"\n' "$ALCHEMY_STATE_TOKEN" |
    curl -q -s -K - -o "$BODY" -w '%{http_code}' --max-time 30 -X POST \
      -H 'Content-Type: application/json' --data-binary "$json" "$STATE_URL") || CODE=none
  [ "$CODE" = 200 ] && jq -e '.success == true' "$BODY" >/dev/null 2>&1 ||
    fail "state store $1: HTTP $CODE"
}

# worker_present N: 0 if spike2-app-pr-N exists, 1 if not; fails on any other answer
worker_present() {
  cf_api GET "/workers/scripts/spike2-app-pr-$1/settings"
  case "$CODE" in
    200) return 0 ;;
    404) return 1 ;;
    *) fail "Worker lookup spike2-app-pr-$1: HTTP $CODE" ;;
  esac
}
# d1_ids N: the UUIDs of D1 databases named exactly spike2-db-pr-N, one per line
d1_ids() {
  cf_api GET "/d1/database?name=spike2-db-pr-$1&per_page=100"
  [ "$CODE" = 200 ] || fail "D1 lookup spike2-db-pr-$1: HTTP $CODE"
  jq -r --arg n "spike2-db-pr-$1" '.result[] | select(.name == $n) | .uuid
    | select(test("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"))' "$BODY"
}
# state_count N: resources Alchemy's state holds for stage pr-N
state_count() {
  state_rpc count "[\"$APP\",\"pr-$1\"]"
  jq -r '.result | if type == "number" then . else error("not a number") end' "$BODY" ||
    fail "state store count: unexpected answer"
}

# What's left of stack pr-N, as one line, and LEFT = how many of the three remain
inventory() {
  local w=0 ids d s
  if worker_present "$1"; then w=1; fi
  ids=$(d1_ids "$1")
  d=$(printf '%s\n' "$ids" | grep -c . || true)
  s=$(state_count "$1")
  LEFT=$((w + (d > 0 ? 1 : 0) + (s > 0 ? 1 : 0)))
  echo "pr-$1: Worker $w, D1 $d, state entries $s"
  WORKER=$w D1=$d STATE=$s
}

cmd_check() {
  local pr=$1
  need_pr "$pr"
  out go false
  gh_api GET "/repos/$REPO/pulls/$pr"
  [ "$CODE" = 200 ] || fail "PR lookup: HTTP $CODE"
  local state merged ours sha
  state=$(jq -r '.state' "$BODY")
  merged=$(jq -r '.merged' "$BODY")
  ours=$(jq -r --arg r "$REPO" '.head.repo.full_name == $r and .base.repo.full_name == $r' "$BODY")
  sha=$(jq -r '.head.sha' "$BODY")
  [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || fail "bad head SHA from the API"
  echo "PR $pr: state $state, merged $merged, from this repo: $ours, head $sha"
  if [ "$ours" != true ]; then
    echo "teardown-preview: stop: PR $pr isn't from this repo: not ours, nothing to do"
    return 0
  fi
  if [ "$state" != closed ]; then
    echo "teardown-preview: stop: PR $pr is $state again: nothing to do"
    return 0
  fi
  out go true
  out sha "$sha"
}

cmd_plan() {
  need_cf
  local nums w d s n
  # Workers and D1 databases named exactly for a PR stack; other names are counted only
  cf_api GET "/workers/scripts"
  [ "$CODE" = 200 ] || fail "Workers list: HTTP $CODE"
  w=$(jq -r '.result[].id | capture("^spike2-app-pr-(?<n>[1-9][0-9]{0,5})$").n' "$BODY")
  echo "Workers: $(jq '.result | length' "$BODY") in all, $(printf '%s\n' "$w" | grep -c . || true) PR stacks"
  local page dl="" got
  for page in 1 2 3 4 5; do
    cf_api GET "/d1/database?per_page=100&page=$page"
    [ "$CODE" = 200 ] || fail "D1 list: HTTP $CODE"
    got=$(jq -r '.result[].name | capture("^spike2-db-pr-(?<n>[1-9][0-9]{0,5})$").n' "$BODY")
    dl=$(printf '%s\n%s' "$dl" "$got")
    [ "$(jq '.result | length' "$BODY")" -lt 100 ] && break
  done
  echo "D1 PR databases: $(printf '%s\n' "$dl" | grep -c . || true)"
  # Stages in the state store: names are only trusted in the exact pr-<n> form
  state_rpc listScopes "[\"$APP\"]"
  s=$(jq -r '.result[] | strings | capture("^pr-(?<n>[1-9][0-9]{0,5})$").n' "$BODY")
  echo "state stages: $(jq '.result | length' "$BODY") in all, $(printf '%s\n' "$s" | grep -c . || true) of the form pr-<n>"

  nums=$(printf '%s\n%s\n%s\n' "$w" "$dl" "$s" | grep -E '^[1-9][0-9]{0,5}$' | sort -un || true)
  [ "$(printf '%s\n' "$nums" | grep -c . || true)" -le "$MAX_STACKS" ] || fail "more than $MAX_STACKS stacks: stopping"

  local keep=0 destroy=0 skip=0 list=() now closed age state ours
  now=$(date -u +%s)
  for n in $nums; do
    need_pr "$n"
    gh_api GET "/repos/$REPO/pulls/$n"
    case "$CODE" in
      404)
        echo "DESTROY pr-$n (no such PR)"
        destroy=$((destroy + 1)); list+=("$n"); continue ;;
      200) ;;
      *) fail "PR $n lookup: HTTP $CODE" ;;
    esac
    state=$(jq -r '.state' "$BODY")
    ours=$(jq -r --arg r "$REPO" '.head.repo.full_name == $r and .base.repo.full_name == $r' "$BODY")
    if [ "$state" = open ] && [ "$ours" = true ]; then
      echo "KEEP pr-$n (open)"
      keep=$((keep + 1)); continue
    fi
    if [ "$ours" != true ]; then
      echo "DESTROY pr-$n (not from this repo)"
      destroy=$((destroy + 1)); list+=("$n"); continue
    fi
    closed=$(jq -r '.closed_at // empty' "$BODY")
    [[ "$closed" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$ ]] || fail "PR $n: closed without a closed_at"
    age=$(((now - $(date -u -d "$closed" +%s)) / 60))
    if [ "$age" -lt "$GRACE_MINUTES" ]; then
      echo "SKIP pr-$n (closed ${age}m ago, grace)"
      skip=$((skip + 1))
    else
      echo "DESTROY pr-$n (closed ${age}m ago)"
      destroy=$((destroy + 1)); list+=("$n")
    fi
  done
  echo "plan: keep $keep, destroy $destroy, skip $skip"
  out destroy "$(jq -nc '$ARGS.positional | map(tonumber)' --args "${list[@]}")"
  out count "$destroy"
  out keep "$keep"
  out skip "$skip"
}

cmd_destroy() {
  local pr=$1 mode=${2:-alchemy}
  need_pr "$pr"
  need_cf
  [[ "$mode" == alchemy || "$mode" == direct ]] || fail "mode must be direct or empty"
  echo "before:"
  inventory "$pr"
  if [ "$LEFT" = 0 ]; then
    echo "pr-$pr: nothing to destroy"
    return 0
  fi

  if [ "$STATE" -gt 0 ]; then
    # alchemy.run.ts checks DIST_DIR before anything else, but the destroy phase ends inside
    # alchemy() before any resource is declared, so an empty stub is enough
    local stub="$RUNNER_TEMP/teardown-dist"
    [ ! -e "$stub" ] || fail "$stub already exists"
    mkdir -p "$stub/assets" "$stub/migrations"
    : >"$stub/worker.js"
    [[ "${GITHUB_WORKSPACE:-}" == /* && -f "$GITHUB_WORKSPACE/app/alchemy.run.ts" ]] || fail "no main checkout"
    echo "pr-$pr: alchemy destroy"
    (cd "$GITHUB_WORKSPACE/app" && STAGE="pr-$pr" DIST_DIR="$stub" ALCHEMY_TELEMETRY_DISABLED=1 DO_NOT_TRACK=1 \
      bun ./alchemy.run.ts --destroy) || echo "pr-$pr: alchemy exited non-zero"
    rm -rf "$stub"
    echo "after alchemy:"
    inventory "$pr"
  else
    echo "pr-$pr: no state, so alchemy has nothing to destroy"
  fi

  if [ "$mode" = direct ] && { [ "$WORKER" = 1 ] || [ "$D1" -gt 0 ]; }; then
    if [ "$WORKER" = 1 ]; then
      cf_api DELETE "/workers/scripts/spike2-app-pr-$pr?force=true"
      echo "pr-$pr: direct delete spike2-app-pr-$pr: HTTP $CODE"
    fi
    local id ids
    ids=$(d1_ids "$pr")
    for id in $ids; do
      cf_api DELETE "/d1/database/$id"
      echo "pr-$pr: direct delete spike2-db-pr-$pr ($id): HTTP $CODE"
    done
    echo "after direct deletes:"
    inventory "$pr"
  fi

  [ "$WORKER" = 0 ] || fail "pr-$pr: spike2-app-pr-$pr is still there"
  [ "$D1" = 0 ] || fail "pr-$pr: spike2-db-pr-$pr is still there"
  [ "$STATE" = 0 ] && echo "pr-$pr: torn down" ||
    echo "pr-$pr: torn down; $STATE state entries left with no resources"
}

cmd_status() {
  local pr=$1 sha=$2 json
  need_pr "$pr"
  [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || fail "SHA must match ^[0-9a-f]{40}$"
  json=$(jq -nc '{state: "success", context: "preview", description: "preview torn down"}')
  gh_api POST "/repos/$REPO/statuses/$sha" "$json"
  [ "$CODE" = 201 ] || fail "status: HTTP $CODE"
  echo "status: preview success (preview torn down) on $sha, HTTP $CODE"
}

case "${1:-}" in
  check) cmd_check "${2:-}" ;;
  plan) cmd_plan ;;
  destroy) cmd_destroy "${2:-}" "${3:-}" ;;
  status) cmd_status "${2:-}" "${3:-}" ;;
  *) fail "unknown command" ;;
esac
