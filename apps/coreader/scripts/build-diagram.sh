#!/bin/sh
# Rebuilds Sources/CoreaderMobile/Diagram/diagram.js: Pele + DOMPurify as one script for the
# phone's diagram view. Needs the web app's packages (npm --prefix frontend ci); pele and
# dompurify are pinned there, so the phone draws what the PWA draws.
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
modules=${FRONTEND_NODE_MODULES:-$here/../../frontend/node_modules}
[ -d "$modules/pele" ] || { echo "no $modules/pele: run npm --prefix frontend ci" >&2; exit 1; }
NODE_PATH=$modules "$modules/.bin/esbuild" "$here/scripts/diagram-entry.js" \
  --bundle --minify --format=iife --target=safari17 \
  --outfile="$here/Sources/CoreaderMobile/Diagram/diagram.js"
