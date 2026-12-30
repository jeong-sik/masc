#!/bin/sh
# Make tools/browser/dist/masc-browser, the browser program that is installed
# beside masc. It needs Node.js 22.18 or newer and pnpm.
set -eu
repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
# When a step below fails, there is no program instead of an older one.
rm -f -- "$repo_root/tools/browser/dist/masc-browser"
pnpm --dir "$repo_root/tools/browser" install --frozen-lockfile
node "$repo_root/tools/browser/scripts/bundle.ts"
