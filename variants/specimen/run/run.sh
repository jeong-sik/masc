#!/bin/bash
# Types, the tests of the specimen, and every design of it for every foundation
# of run/foundations. The first argument is where results go.
set -u
out="$1"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
limited 600 node node_modules/typescript/bin/tsc -p . > "$out/types.txt" 2>&1; echo "types ended with $?" | tee -a "$out/types.txt"
limited 900 node --test test/specimen.test.ts test/stray.test.ts test/drawn/specimen.test.ts > "$out/tests.txt" 2>&1; echo "tests ended with $?" | tee -a "$out/tests.txt"
limited 1200 node run/draw.ts "$out" 2>&1 | tee "$out/log.txt"
mkdir -p "$out/cli"
cli() { echo "## $*" >> "$out/cli/log.txt"; limited 240 node cli.ts "$@" --out "$out/cli" >> "$out/cli/log.txt" 2>&1; echo "ended with $?" >> "$out/cli/log.txt"; }
cli specimen run/foundations/hut.txt --frames "390,1440,1440 dark" --fonts /tmp/fonts
cli specimen run/foundations/wheel.txt run/foundations/laundry.txt --words "펑크 15분" --words "끌고 오시면 바로 봐 드려요" --fonts /tmp/fonts
cli specimen run/foundations/hut.txt --design quilt
cli specimen run/foundations/hut.txt run/foundations/wheel.txt --design hearth
for picture in "$out"/*/*.webp; do sips -s format png "$picture" --out "${picture%.webp}.png" > /dev/null 2>&1 && rm "$picture"; done
exit 0
