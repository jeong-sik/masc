#!/bin/sh
# Make the program that draws for Design Studio in addons/design-studio/engine.
# Run it before dune: dune carries the files that are there into masc and never
# calls Node. It needs Node.js 22.18 or newer and pnpm.
set -eu
repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
# When a step below fails, the next build has no engine instead of an older one.
rm -rf -- "$repo_root/addons/design-studio/engine"
pnpm --dir "$repo_root/tools/design" install --frozen-lockfile
node "$repo_root/tools/design/scripts/bundle.ts"
