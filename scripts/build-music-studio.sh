#!/bin/sh
# Make the page and the programs of Music Studio in addons/music-studio/studio.
# Run it before dune: dune carries the files that are there into masc and never
# calls Node. It needs Node.js 22 or newer and pnpm.
set -eu
repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
# When a step below fails, the next build has no Studio instead of an older one.
rm -rf -- "$repo_root/addons/music-studio/studio"
pnpm --dir "$repo_root/tools/alphatex" install --frozen-lockfile
node "$repo_root/tools/alphatex/bundle-studio-package.mjs"
