#!/bin/bash
# The layer that draws a foundation without a page, by itself: the specimen of
# every foundation of run/foundations, and such a draft from the command line,
# drawn, compared and handed over. Its tests run before this. The first argument
# is where results go. It ends with 1 when anything of it did not work.
set -u
out="$1"; wrong=0
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
mkdir -p "$out/cli"
limited 1500 node run/draw.ts "$out" 2>&1 | tee "$out/log.txt"
[ "${PIPESTATUS[0]}" -eq 0 ] || wrong=1
grep -q FAILED "$out/summary.txt" && wrong=1
cli() { local ended; echo "## $*" >> "$out/cli/log.txt"; limited 240 node cli.ts "$@" --out "$out/cli" --fonts /tmp/fonts >> "$out/cli/log.txt" 2>&1; ended=$?; echo "ended with $ended" >> "$out/cli/log.txt"; [ "$ended" -eq 0 ] || wrong=1; }
cli draw run/foundations/hut.txt --frames "390,1440,1440 dark"
sed -e 's/^  head\.size .*/  head.size    = 26px..30px/' -e 's/^  dusk .*/  dusk         = oklch(0.8 0.09 330)/' run/foundations/hut.txt > /tmp/hut-after.txt
cli differ run/foundations/hut.txt --after /tmp/hut-after.txt
cli carry run/foundations/f4.txt week-clock@1.0.0
cli draw run/foundations/nothing.txt
# The same lines give the same sheet.
limited 240 node cli.ts draw run/foundations/hut.txt --frames "390,1440,1440 dark" --out /tmp/again --fonts /tmp/fonts > /dev/null 2>&1
cmp "$out/cli/hut.page.html" /tmp/again/hut.page.html && echo "the same sheet, drawn twice" || { echo "ANOTHER SHEET"; wrong=1; }
cat "$out/cli/log.txt" | cut -c1-300
# Small enough to be fetched in a minute.
for picture in "$out"/*/*.webp; do sips -s format jpeg -s formatOptions 82 "$picture" --out "${picture%.webp}.jpg" > /dev/null 2>&1 && rm "$picture"; done
exit $wrong
