#!/bin/bash
# Spike 2, stage E (E0). Downloads the logs zip and every unexpired artifact zip of each
# given run of this repo into <dest>/<run-id>/, for canary-scan.py. Saves files only; never
# extracts or runs anything from them. Prints counts and HTTP outcomes, never a body.
#
# Usage: canary-fetch.sh <dest> <runs>   runs: comma-separated run IDs, each ^[0-9]{6,15}$,
#        at most 20, no repeats. Needs GH_TOKEN (actions: read) and REPO.
# Exit status: 0 every run fetched, 1 otherwise.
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
  if ! gh api "repos/$REPO/actions/runs/$id/logs" >"$d/logs.zip" 2>/dev/null; then
    echo "$id: logs download failed"
    rm -f "$d/logs.zip"
    fail=1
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
  echo "$id: artifacts $total, expired $expired, downloaded $got"
done
exit "$fail"
