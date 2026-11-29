#!/bin/bash
# Stage D (D3): the preview pipeline's steps, one copy used by preview-deploy.yml and
# preview-approve.yml. Always run from main's checkout, never from a PR or the artifact.
# Every input comes from env and is checked here. Never prints a response body, a file
# name from the PR, or anything else a PR controls: only codes, counts, IDs and fixed words.
#
# Usage: deploy-preview.sh resolve        workflow_run event -> PR number, protected or not
#        deploy-preview.sh admit          workflow_dispatch approval -> PR, SHA, build run
#        deploy-preview.sh artifact       the build run has exactly one usable preview-dist
#        deploy-preview.sh validate       main's validate-dist.sh on $RUNNER_TEMP/dist
#        deploy-preview.sh recheck        the PR is still open at SHA
#        deploy-preview.sh deploy <dir>   <dir>/alchemy.run.ts on $RUNNER_TEMP/dist, stage pr-<n>
#        deploy-preview.sh live           the deployed stage passes 3 checks in a row
#        deploy-preview.sh status <state> commit status "preview" on SHA (pending, success, failure)
#
# Env: GH_TOKEN, GITHUB_REPOSITORY, RUNNER_TEMP, GITHUB_OUTPUT, and per command:
#   resolve  CONCLUSION, EVENT, HEAD_REPO, WF_PATH, SHA, RUN_ID
#   admit    REF, ACTOR, TRIGGERING_ACTOR, ALLOWLIST, PR, SHA
#   others   PR, SHA, RUN_ID as needed; deploy also the Cloudflare and Alchemy variables
set -euo pipefail
export LC_ALL=C

HERE=$(cd "$(dirname "$0")" && pwd)
BUILD_WORKFLOW=.github/workflows/preview-build.yml
ARTIFACT=preview-dist
PREVIEW_DOMAIN=spike2-preview.workers.dev
MAX_FILES=3000

fail() {
  echo "deploy-preview: $1"
  exit 1
}
# A normal stop: nothing to deploy, and not an error
stop() {
  echo "deploy-preview: stop: $1"
  exit 0
}
out() {
  echo "$1=$2" >>"$GITHUB_OUTPUT"
}

need_repo() { [[ "${GITHUB_REPOSITORY:-}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || fail "bad GITHUB_REPOSITORY"; }
need_pr() { [[ "${PR:-}" =~ ^[0-9]{1,6}$ ]] || fail "PR must match ^[0-9]{1,6}$"; }
need_sha() { [[ "${SHA:-}" =~ ^[0-9a-f]{40}$ ]] || fail "SHA must match ^[0-9a-f]{40}$"; }
need_run() { [[ "${RUN_ID:-}" =~ ^[0-9]{1,20}$ ]] || fail "RUN_ID must be an integer"; }
need_dist_parent() { [[ "${RUNNER_TEMP:-}" == /* && -d "$RUNNER_TEMP" ]] || fail "bad RUNNER_TEMP"; }

need_repo
need_dist_parent
REPO=$GITHUB_REPOSITORY
DIST=$RUNNER_TEMP/dist
BODY=$(mktemp "$RUNNER_TEMP/api.XXXXXX")
trap 'rm -f "$BODY"' EXIT

# api METHOD PATH [JSON]: the response goes to $BODY, the HTTP code to $CODE
api() {
  local data=()
  [ $# -ge 3 ] && data=(--data-binary "$3")
  CODE=$(printf 'header = "Authorization: Bearer %s"\n' "$GH_TOKEN" |
    curl -q -s -K - -o "$BODY" -w '%{http_code}' --max-time 30 -X "$1" \
      -H 'Accept: application/vnd.github+json' -H 'X-GitHub-Api-Version: 2022-11-28' \
      "${data[@]}" "https://api.github.com$2") || CODE=none
}
api_ok() {
  api "$@"
  [ "$CODE" = 200 ] || [ "$CODE" = 201 ] || fail "$1 ${2%%\?*}: HTTP $CODE"
}

# The PR is open, in this repo, from this repo, and its head is still $SHA
pr_at_sha() {
  api_ok GET "/repos/$REPO/pulls/$1"
  jq -e --arg repo "$REPO" --arg sha "$SHA" \
    '.state == "open" and .head.sha == $sha and .head.repo.full_name == $repo and .base.repo.full_name == $repo' \
    "$BODY" >/dev/null
}

post_status() {
  local state=$1 desc=$2 json
  json=$(jq -n --arg s "$state" --arg d "$desc" --arg u "https://spike2-app-pr-$PR.$PREVIEW_DOMAIN" \
    '{state: $s, context: "preview", description: $d} + (if $s == "success" then {target_url: $u} else {} end)')
  api_ok POST "/repos/$REPO/statuses/$SHA" "$json"
  echo "status: preview $state on $SHA, HTTP $CODE"
}

cmd_resolve() {
  out deploy false
  need_sha
  need_run
  local early=""
  [ "${CONCLUSION:-}" = success ] || early="the build didn't succeed"
  [ -n "$early" ] || [ "${EVENT:-}" = pull_request ] || early="the build wasn't for a pull_request event"
  [ -n "$early" ] || [ "${HEAD_REPO:-}" = "$REPO" ] || early="the head repository isn't this repo (fork PRs never deploy)"
  [ -n "$early" ] || [ "${WF_PATH:-}" = "$BUILD_WORKFLOW" ] || early="the run wasn't from $BUILD_WORKFLOW"

  # Direct lookup: the PRs for this commit, then each PR's own head. Retried briefly in
  # case the commit isn't linked to its PR yet. Done before any stop, so every run's log
  # says how many PRs it found (stage F, R5). A failed lookup is fatal only when the run
  # would otherwise deploy; before an early stop it's reported and the run still stops.
  local nums="" try n matches=0 found lookup=ok
  for try in 1 2 3; do
    api GET "/repos/$REPO/commits/$SHA/pulls?per_page=100"
    if [ "$CODE" != 200 ]; then
      lookup="HTTP $CODE"
      break
    fi
    nums=$(jq -r '.[].number' "$BODY")
    [ -n "$nums" ] && break
    [ "$try" = 3 ] || sleep 10
  done
  if [ "$lookup" != ok ]; then
    echo "PRs for the commit: lookup failed ($lookup), open here at this head: 0"
    [ -z "$early" ] || stop "$early"
    fail "GET /repos/$REPO/commits/$SHA/pulls: $lookup"
  fi
  for n in $nums; do
    [[ "$n" =~ ^[0-9]{1,6}$ ]] || fail "bad PR number from the API"
    if pr_at_sha "$n"; then
      matches=$((matches + 1))
      PR=$n
    fi
  done
  found=$(printf '%s\n' $nums | grep -c . || true)
  echo "PRs for the commit: $found, open here at this head: $matches"
  [ -z "$early" ] || stop "$early"
  [ "$matches" = 1 ] || stop "no single open PR at this head: $found for the commit, $matches open here at it (if it moved on, its newer build deploys)"
  need_pr

  # Protected paths, from main's checkout. An entry ending in / is a prefix.
  local list="$HERE/../../.github/protected-paths.txt" entries
  [ -f "$list" ] || fail "protected-paths.txt missing from main's checkout"
  entries=$(grep -vE '^[[:space:]]*(#|$)' "$list" | jq -R . | jq -sc .)
  [ "$(jq length <<<"$entries")" -ge 1 ] || fail "protected-paths.txt has no entries"

  local page count total=0 hits=0 protected=false
  for page in $(seq 1 31); do
    api_ok GET "/repos/$REPO/pulls/$PR/files?per_page=100&page=$page"
    count=$(jq length "$BODY")
    total=$((total + count))
    # Both the new and the old name of each file, so a rename out of a protected path counts
    hits=$((hits + $(jq --argjson e "$entries" '
      [.[] | .filename, (.previous_filename // empty)
        | select(. as $f | $e | any(. as $p | if ($p | endswith("/")) then ($f | startswith($p)) else $f == $p end))]
      | length' "$BODY")))
    [ "$count" -lt 100 ] && break
  done
  echo "PR $PR: $total changed files, $hits protected-path matches"
  if [ "$total" -ge "$MAX_FILES" ]; then
    echo "PR $PR: $MAX_FILES or more files, so it's treated as protected"
    protected=true
  fi
  [ "$hits" = 0 ] || protected=true

  out pr "$PR"
  out sha "$SHA"
  out run_id "$RUN_ID"
  if [ "$protected" = true ]; then
    post_status pending "preview needs approval (protected paths)"
    stop "PR $PR touches protected paths: no automatic preview"
  fi
  out deploy true
  echo "PR $PR: not protected, deploying"
}

cmd_admit() {
  [ "${REF:-}" = refs/heads/main ] || fail "must be dispatched on main"
  local who ok entry
  for who in "${ACTOR:-}" "${TRIGGERING_ACTOR:-}"; do
    ok=false
    IFS=, read -r -a list <<<"${ALLOWLIST:-}"
    for entry in "${list[@]}"; do
      entry=${entry//[[:space:]]/}
      [ -n "$entry" ] && [ "$entry" = "$who" ] && ok=true
    done
    [ "$ok" = true ] || fail "actor isn't in AGENT_ALLOWLIST"
  done
  echo "actor and triggering actor are on the allowlist"
  need_pr
  need_sha
  pr_at_sha "$PR" || fail "stale or wrong head: PR $PR isn't open here at that SHA"
  echo "PR $PR is open at $SHA"

  api_ok GET "/repos/$REPO/actions/workflows/preview-build.yml/runs?head_sha=$SHA&event=pull_request&status=success&per_page=100"
  RUN_ID=$(jq -r --arg repo "$REPO" --arg sha "$SHA" --arg path "$BUILD_WORKFLOW" '
    [.workflow_runs[] | select(.path == $path and .head_sha == $sha and .conclusion == "success"
      and .head_repository.full_name == $repo)] | max_by(.run_number) | .id // empty' "$BODY")
  need_run
  echo "build run for that SHA: $RUN_ID"
  out pr "$PR"
  out sha "$SHA"
  out run_id "$RUN_ID"
}

cmd_artifact() {
  need_pr
  need_sha
  need_run
  [ ! -e "$DIST" ] || fail "$DIST already exists"
  api_ok GET "/repos/$REPO/actions/runs/$RUN_ID"
  jq -e --arg repo "$REPO" --arg sha "$SHA" --arg path "$BUILD_WORKFLOW" \
    '.path == $path and .event == "pull_request" and .conclusion == "success" and .head_sha == $sha and .head_repository.full_name == $repo' \
    "$BODY" >/dev/null || fail "run $RUN_ID isn't a successful preview-build of $SHA in this repo"
  api_ok GET "/repos/$REPO/actions/runs/$RUN_ID/artifacts?name=$ARTIFACT&per_page=100"
  jq -e --arg sha "$SHA" --argjson run "$RUN_ID" --arg name "$ARTIFACT" \
    '.total_count == 1 and (.artifacts | length) == 1 and (.artifacts[0] | .name == $name and .expired == false
      and .workflow_run.id == $run and .workflow_run.head_sha == $sha)' \
    "$BODY" >/dev/null || fail "run $RUN_ID doesn't have exactly one unexpired $ARTIFACT"
  echo "artifact: $(jq -r '.artifacts[0] | "id \(.id), \(.size_in_bytes) bytes"' "$BODY") from run $RUN_ID"
}

cmd_validate() {
  bash "$HERE/validate-dist.sh" "$DIST"
}

cmd_recheck() {
  need_pr
  need_sha
  pr_at_sha "$PR" || fail "PR $PR has moved on from $SHA or isn't open: not deploying"
  echo "PR $PR is still open at $SHA"
}

cmd_deploy() {
  need_pr
  local dir=${1:-}
  [[ "$dir" == /* && -f "$dir/alchemy.run.ts" ]] || fail "deploy needs an absolute app folder"
  [[ "$dir" != "$DIST"* ]] || fail "the app folder can't be inside the artifact"
  [[ "${CLOUDFLARE_ACCOUNT_ID:-}" =~ ^[0-9a-f]{32}$ ]] || fail "bad account ID"
  cd "$dir"
  STAGE="pr-$PR" DIST_DIR="$DIST" bun ./alchemy.run.ts
}

cmd_live() {
  need_pr
  local base="https://spike2-app-pr-$PR.$PREVIEW_DOMAIN" attempt passes=0
  # After a first deploy, the workers.dev name and the assets reach Cloudflare's edge
  # unevenly for a few minutes, so the full check must pass 3 times in a row
  check() {
    local ok=0 line="" path hdrs code noindex
    for path in / /api/count; do
      hdrs=$(curl -q -s -D - -o /dev/null --max-time 10 "$base$path" || true)
      code=$(printf '%s\n' "$hdrs" | head -1 | awk '{print $2}')
      noindex=$(printf '%s\n' "$hdrs" | grep -ci '^x-robots-tag: *noindex' || true)
      line="$line $path HTTP ${code:-none}, X-Robots-Tag noindex headers $noindex;"
      if [ "$code" != 200 ] || [ "$noindex" != 1 ]; then ok=1; fi
    done
    echo "attempt $attempt:$line"
    return "$ok"
  }
  for attempt in $(seq 1 48); do
    if check; then passes=$((passes + 1)); else passes=0; fi
    [ "$passes" -ge 3 ] && break
    sleep 5
  done
  if [ "$passes" -ge 3 ]; then echo "preview check: pass ($base)"; else fail "preview check: FAIL"; fi
}

cmd_status() {
  need_pr
  need_sha
  case "${1:-}" in
    pending) post_status pending "deploying preview" ;;
    success) post_status success "preview deployed" ;;
    failure) post_status failure "preview deploy failed" ;;
    *) fail "status must be pending, success or failure" ;;
  esac
}

case "${1:-}" in
  resolve) cmd_resolve ;;
  admit) cmd_admit ;;
  artifact) cmd_artifact ;;
  validate) cmd_validate ;;
  recheck) cmd_recheck ;;
  deploy) cmd_deploy "${2:-}" ;;
  live) cmd_live ;;
  status) cmd_status "${2:-}" ;;
  *) fail "unknown command" ;;
esac
