#!/bin/bash
# Builds the app into dist/ holding only what deploys:
#   dist/server/index.js      the Worker entry (src/server.ts around TanStack's handler)
#   dist/server/assets/*.js   the server chunks it imports
#   dist/client/              hashed client assets and public files, for Workers Assets
# Vite builds into .build/ first. Only those files are copied out of it: source maps,
# wrangler.json, .vite/, .assetsignore and any other dotfile stay behind (except the folder
# client/.well-known). Symlinks are never copied. Then .build/ is removed.
# Needs bun on PATH and node_modules installed. Runs none of the app's code.
set -euo pipefail
export LC_ALL=C
cd "$(dirname "$0")/.."
[ -f package.json ] && [ -f vite.config.ts ] && [ -f src/server.ts ] || { echo "build: not in the app folder" >&2; exit 1; }

rm -rf dist .build
bunx --bun vite build
[ -d dist ] || { echo "build: vite wrote no dist/" >&2; exit 1; }
mv dist .build
[ -f .build/server/index.js ] && [ -d .build/server/assets ] && [ -d .build/client ] ||
  { echo "build: vite output lacks server/index.js, server/assets/ or client/" >&2; exit 1; }

mkdir -p dist/server/assets dist/client
cp .build/server/index.js dist/server/index.js
find .build/server/assets -maxdepth 1 -type f -name '*.js' -exec cp {} dist/server/assets/ \;
while IFS= read -r -d '' f; do
  rel=${f#./}
  case "/$rel" in
    /.well-known/*) ;;
    */.*) continue ;;
  esac
  mkdir -p "dist/client/$(dirname "$rel")"
  cp ".build/client/$rel" "dist/client/$rel"
done < <(cd .build/client && find . -type f ! -name '*.map' -print0)

# Everything vite wrote that wasn't copied, by kind (our own build output, so names are safe)
maps=$(find .build -type f -name '*.map' | wc -l | tr -d ' ')
echo "build: left out $maps source maps"
(cd .build && find . -type f ! -name '*.map' -print) | sed 's|^\./||' | sort | while IFS= read -r rel; do
  [ -f "dist/$rel" ] || echo "build: left out $rel"
done
rm -rf .build

echo "build: server $(find dist/server -type f | wc -l | tr -d ' ') files," \
  "$(cat dist/server/index.js dist/server/assets/*.js | wc -c | tr -d ' ') bytes;" \
  "client $(find dist/client -type f | wc -l | tr -d ' ') files"
