#!/bin/bash
# Runs the board's own code for fetching pictures, as it is on main and as it is on the branch, against a stand-in for
# the way there and back, the worker and the bandwidth. The first argument is where results go.
set -eu
out="$1"; here="$PWD/run"; was=cc0b8ccb061e26ead56b9a6eaf1acfa000c03224; is=1b95297c724c6de555a1a1ba601e3cbc2b9f0fb7
top="$(git rev-parse --show-toplevel)"
git -C "$top" fetch -q --depth 1 origin "$was" "$is"
for one in was is; do mkdir -p "/tmp/$one"; git -C "$top" archive "${!one}" dashboard tools/alphatex | tar -x -C "/tmp/$one"; done
(cd /tmp/is/dashboard && pnpm install --frozen-lockfile --ignore-scripts) > "$out/install.txt" 2>&1 || { tail -30 "$out/install.txt"; exit 1; }
# They wait far more than they work, so both can go on at once.
node --experimental-transform-types --no-warnings "$here/measure.mjs" before /tmp/was /tmp/is > "$out/before.txt" 2>&1 & first=$!
node --experimental-transform-types --no-warnings "$here/measure.mjs" after /tmp/is /tmp/is > "$out/after.txt" 2>&1 & second=$!
came=0; wait "$first" || came=1; wait "$second" || came=1
cat "$out/before.txt" "$out/after.txt"
exit "$came"
