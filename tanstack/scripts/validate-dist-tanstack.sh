#!/bin/bash
# Checks a TanStack Start build output folder (from scripts/build.sh) before anything deploys
# it. Built on the same principles as app/scripts/validate-dist.sh: the folder may come from
# untrusted PR code, so it trusts nothing in it. It refuses:
#   - anything that isn't a regular file or a folder: symlinks, devices, FIFOs, sockets
#   - hard links (a regular file with more than one link)
#   - a .vite folder, a wrangler config, or a source map (.map) anywhere
#   - a top level other than exactly client/ and server/ (folders)
#   - a server/ other than exactly index.js (file) and assets/ (folder)
#   - in server/assets/, anything but top-level .js files, or a .js file that index.js
#     doesn't import directly or through other chunks: Alchemy uploads every server .js as
#     Worker code (item 129), so client JS planted there would run as Worker code
#   - client/_headers or client/_redirects: Alchemy's Assets reads them as config for asset
#     responses, which this app doesn't use
#   - names outside [A-Za-z0-9._-], ".", "..", paths deeper than MAX_DEPTH, node_modules
#   - any name starting with "." except the one folder client/.well-known
#   - a file over MAX_FILE bytes, more than MAX_FILES files, or over MAX_TOTAL bytes in all
# Prints counts and a verdict only, never file contents or names from the folder.
#
# Usage: validate-dist-tanstack.sh <dir>     exit 0 accepted, 1 refused
# Works with bash 3.2 and the find/grep/wc of both macOS and Linux.
set -u
export LC_ALL=C
MAX_FILE=$((5 * 1024 * 1024))
MAX_TOTAL=$((10 * 1024 * 1024))
MAX_FILES=500
MAX_DEPTH=8

refuse() {
  echo "validate-dist-tanstack: REFUSED: $1"
  exit 1
}

[ $# = 1 ] || refuse "usage: validate-dist-tanstack.sh <dir>"
D=${1%/}
[ -n "$D" ] && [ -d "$D" ] && [ ! -L "$D" ] || refuse "not a plain folder"

# find never follows symlinks here (-P is the default), so -type sees the link itself
odd=$(find "$D" ! -type f ! -type d -print | wc -l | tr -d ' ')
[ "$odd" = 0 ] || refuse "$odd entries are not regular files or folders"
hard=$(find "$D" -type f -links +1 -print | wc -l | tr -d ' ')
[ "$hard" = 0 ] || refuse "$hard files are hard links"

# Build leftovers that build.sh strips, each with its own message
n=$(find "$D" -name .vite -print | wc -l | tr -d ' ')
[ "$n" = 0 ] || refuse "$n .vite entries (Vite manifest folder)"
n=$(find "$D" \( -name wrangler.json -o -name wrangler.jsonc -o -name wrangler.toml \) -print | wc -l | tr -d ' ')
[ "$n" = 0 ] || refuse "$n wrangler config files"
n=$(find "$D" -name '*.map' -print | wc -l | tr -d ' ')
[ "$n" = 0 ] || refuse "$n source maps (.map)"

top=$(cd "$D" && find . -mindepth 1 -maxdepth 1 -print | sort | tr '\n' ' ')
[ "$top" = "./client ./server " ] || refuse "top level must be exactly client/, server/"
[ -d "$D/client" ] && [ -d "$D/server" ] || refuse "client and server must be folders"

srv=$(cd "$D/server" && find . -mindepth 1 -maxdepth 1 -print | sort | tr '\n' ' ')
[ "$srv" = "./assets ./index.js " ] || refuse "server/ must be exactly index.js, assets/"
[ -f "$D/server/index.js" ] && [ -d "$D/server/assets" ] || refuse "wrong type in server/"

[ ! -e "$D/client/_headers" ] && [ ! -e "$D/client/_redirects" ] ||
  refuse "client/_headers or client/_redirects (Assets config files)"

n=$(find "$D/server/assets" -mindepth 1 \( -type d -o ! -name '*.js' \) -print | wc -l | tr -d ' ')
[ "$n" = 0 ] || refuse "server/assets/ must hold only top-level .js files ($n other entries)"

# Server chunks reachable from index.js. index.js names chunks "./assets/<name>.js" and chunks
# name each other "./<name>.js". Names are checked against the files present, so a string
# that only looks like an import adds nothing.
refs() {
  grep -oE "\"\\./$2[A-Za-z0-9._-]+\\.js\"" "$1" | sed -e "s|^\"\\./$2||" -e 's|"$||' | sort -u
}
reached=""
queue=$(refs "$D/server/index.js" "assets/")
while [ -n "$queue" ]; do
  next=""
  for name in $queue; do
    [ -f "$D/server/assets/$name" ] || continue
    printf '%s\n' "$reached" | grep -qxF "$name" && continue
    reached="$reached$name"$'\n'
    next="$next $(refs "$D/server/assets/$name" "" | tr '\n' ' ')"
  done
  queue=$next
done
total_js=$(find "$D/server/assets" -type f | wc -l | tr -d ' ')
reached_js=$(printf '%s' "$reached" | grep -c . || true)
[ "$reached_js" = "$total_js" ] ||
  refuse "server/assets/ holds $((total_js - reached_js)) .js files that index.js never imports"

files=0
total=0
while IFS= read -r -d '' p; do
  rel=${p#"$D"/}
  IFS=/ read -r -a parts <<<"$rel"
  [ "${#parts[@]}" -le "$MAX_DEPTH" ] || refuse "a path is deeper than $MAX_DEPTH"
  i=0
  for part in "${parts[@]}"; do
    [[ "$part" =~ ^[A-Za-z0-9._-]+$ ]] || refuse "a name has characters outside [A-Za-z0-9._-]"
    [ "$part" != . ] && [ "$part" != .. ] || refuse "a name is . or .."
    [ "$part" != node_modules ] || refuse "a node_modules folder"
    # One hidden name is allowed: the folder client/.well-known (RFC 8615)
    if [ "${part:0:1}" = . ]; then
      [ "$i" = 1 ] && [ "${parts[0]}" = client ] && [ "$part" = .well-known ] &&
        [ -d "$D/client/.well-known" ] || refuse "a hidden name other than the folder client/.well-known"
    fi
    i=$((i + 1))
  done
  # A name with a newline would split into two lines above; this catches it
  [ "$(printf '%s' "$rel" | wc -l | tr -d ' ')" = 0 ] || refuse "a name contains a newline"
  if [ -f "$p" ]; then
    size=$(wc -c <"$p" | tr -d ' ')
    [ "$size" -le "$MAX_FILE" ] || refuse "a file is over $MAX_FILE bytes"
    files=$((files + 1))
    total=$((total + size))
    [ "$files" -le "$MAX_FILES" ] || refuse "more than $MAX_FILES files"
    [ "$total" -le "$MAX_TOTAL" ] || refuse "over $MAX_TOTAL bytes in all"
  fi
done < <(find "$D" -mindepth 1 -print0)

client_files=$(find "$D/client" -type f | wc -l | tr -d ' ')
[ "$client_files" -ge 1 ] || refuse "client/ holds no files"
echo "validate-dist-tanstack: OK, $files files ($((total_js + 1)) server, $client_files client), $total bytes"
