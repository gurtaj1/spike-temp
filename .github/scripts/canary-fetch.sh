#!/bin/bash
# Spike 2, stage E (E0). Downloads the logs zip and every unexpired artifact zip of each
# given run of this repo into <dest>/<run-id>/, for canary-scan.py. Saves files only; never
# extracts or runs anything from them. Prints counts and HTTP outcomes, never a body.
#
# Usage: canary-fetch.sh <dest> <runs>   runs: comma-separated run IDs, each ^[0-9]{6,15}$,
#        at most 20, no repeats. Needs GH_TOKEN (actions: read) and REPO.
# A run in which no step started and that has no artifacts (a refused or invalid workflow)
# gets a marker file <dest>/<run-id>/no-steps instead, and a missing or empty logs zip is
# then not a failure: canary-scan.py reports it as skipped (stage F, R6).
# Exit status: 0 every run fetched or marked, 1 otherwise.
set -uo pipefail
dest=$1
runs=$2
[[ "$REPO" == "gurtaj1/spike-temp" ]] || { echo "unexpected repository"; exit 1; }
[[ "$runs" =~ ^[0-9,]+$ ]] || { echo "runs: only digits and commas"; exit 1; }
IFS=, read -r -a ids <<<"$runs"
[ "${#ids[@]}" -ge 1 ] && [ "${#ids[@]}" -le 20 ] || { echo "runs: 1 to 20 IDs"; exit 1; }
for id in "${ids[@]}"; do
  [[ "$id" =~ ^[0-9]{6,15}$ ]] || { echo "runs: each ID must match ^[0-9]{6,15}\$"; exit 1; }
done
[ "$(printf '%s\n' "${ids[@]}" | sort -u | wc -l)" -eq "${#ids[@]}" ] || { echo "runs: repeated ID"; exit 1; }
echo "runs to fetch: ${#ids[@]}"

fail=0
for id in "${ids[@]}"; do
  d="$dest/$id"
  mkdir -p "$d"
  # Steps that started, across all of the run's jobs (any attempt)
  if ! started=$(gh api --paginate "repos/$REPO/actions/runs/$id/jobs?filter=all&per_page=100" \
    --jq '[.jobs[].steps[]? | select(.started_at != null)] | length' 2>/dev/null); then
    echo "$id: jobs lookup failed"
    fail=1
    continue
  fi
  started=$(printf '%s\n' "$started" | awk '{s += $1} END {print s + 0}')
  if ! gh api "repos/$REPO/actions/runs/$id/logs" >"$d/logs.zip" 2>/dev/null; then
    rm -f "$d/logs.zip"
    logs=missing
  else
    logs=downloaded
  fi
  # With --jq, gh prints error JSON to stdout: keep the output only on success
  if ! list=$(gh api --paginate "repos/$REPO/actions/runs/$id/artifacts?per_page=100" \
    --jq '.artifacts[] | "\(.id) \(.expired)"' 2>/dev/null); then
    echo "$id: artifact list failed"
    fail=1
    continue
  fi
  total=0 expired=0 got=0
  while read -r aid exp; do
    [ -n "$aid" ] || continue
    total=$((total + 1))
    [[ "$aid" =~ ^[0-9]+$ ]] || { echo "$id: unexpected artifact ID"; fail=1; continue; }
    if [ "$exp" = true ]; then
      expired=$((expired + 1))
      continue
    fi
    if gh api "repos/$REPO/actions/artifacts/$aid/zip" >"$d/art-$aid.zip" 2>/dev/null; then
      got=$((got + 1))
    else
      echo "$id: an artifact download failed"
      rm -f "$d/art-$aid.zip"
      fail=1
    fi
  done <<<"$list"
  echo "$id: steps started $started, logs $logs, artifacts $total, expired $expired, downloaded $got"
  if [ "$started" = 0 ] && [ "$total" = 0 ]; then
    : >"$d/no-steps"
    echo "$id: no step started and no artifacts: marked no-steps"
  elif [ "$logs" = missing ]; then
    echo "$id: logs download failed"
    fail=1
  fi
done
exit "$fail"
