#!/bin/bash
# Makes again what the texts of the layers for tokens and DESIGN.md quote, by the command that they name. The first argument is where results go.
# It ends with 1 when a line that a text quotes is not in what the engine says.
set -u
out="$1"; failed=0
for file in bakery.json night.json words.md quotes.md; do
  # macOS has no timeout.
  perl -e 'alarm shift; exec @ARGV or die "$!"' 120 node cli.ts lift "run/$file" alley-bakery --out "$out/$file.d" > "$out/$file.said.txt" 2>&1 || { echo "$file: the command failed"; failed=1; }
  cat "$out/$file.said.txt"
done
node run/held.mjs run/quoted.txt "$out"/*.said.txt || failed=1
exit $failed
