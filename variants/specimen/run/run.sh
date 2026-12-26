#!/bin/bash
# Types, the tests of the specimen and of all that it touches, and the specimen
# of every foundation of run/foundations. The first argument is where results go.
set -u
out="$1"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
limited 600 node node_modules/typescript/bin/tsc -p . > "$out/types.txt" 2>&1; echo "types ended with $?" | tee -a "$out/types.txt"
limited 1200 node --test --test-concurrency=2 test/specimen.test.ts test/pageless.test.ts test/stray.test.ts test/release.test.ts test/laid.test.ts test/habits.test.ts test/promises.test.ts test/serve.test.ts test/unpacked.test.ts test/states.test.ts test/drawn/specimen.test.ts > "$out/tests.txt" 2>&1; echo "tests ended with $?" | tee -a "$out/tests.txt"
limited 1500 node run/draw.ts "$out" 2>&1 | tee "$out/log.txt"
mkdir -p "$out/cli"
cli() { echo "## $*" >> "$out/cli/log.txt"; limited 240 node cli.ts "$@" --out "$out/cli" --fonts /tmp/fonts >> "$out/cli/log.txt" 2>&1; echo "ended with $?" >> "$out/cli/log.txt"; }
# A draft without a page, as the add-on has it: drawn, held against the next one, seen from afar, and handed over.
cli draw run/foundations/hut.txt --frames "390,1440,1440 dark"
sed -e 's/^  head\.size .*/  head.size    = 26px..30px/' -e 's/^  dusk .*/  dusk         = oklch(0.8 0.09 330)/' run/foundations/hut.txt > /tmp/hut-after.txt
cli differ run/foundations/hut.txt --after /tmp/hut-after.txt
cli look run/foundations/wheel.txt --far
cli carry run/foundations/f4.txt week-clock@1.0.0
cli draw run/foundations/nothing.txt
# Small enough to be fetched in a minute.
for picture in "$out"/*/*.webp; do sips -s format jpeg -s formatOptions 82 "$picture" --out "${picture%.webp}.jpg" > /dev/null 2>&1 && rm "$picture"; done
exit 0
