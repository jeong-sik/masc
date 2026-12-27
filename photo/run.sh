#!/usr/bin/env bash
# Photographs the design board with a stand-in studio behind it, and tries what a person does there.
#   bash run.sh <folder for the pictures>
# DASHBOARD is the dashboard's folder with its packages and Playwright's Chromium installed. Without it, the one beside
# this folder.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out=${1:?where the pictures go}
export DASHBOARD=${DASHBOARD:-$(cd "$here/../dashboard" && pwd)}
mkdir -p "$out" "$here/built"
# The dashboard's own plugins name their files without an ending, which node alone does not find.
"$DASHBOARD/node_modules/.bin/tsx" "$here/build.mts" "$here/built" 2>&1 | tail -40
node "$here/shoot.mjs" "$here/built" "$out"
