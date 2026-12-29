#!/bin/bash
# Holds the drawings of the engine on main (run/old) and of this one against each other, in three shares at once. The
# first argument is where results go.
set -u
out="$1"; shares=3; came=0; at_work=()
for ((i = 0; i < shares; i++)); do
  # macOS has no timeout.
  perl -e 'alarm shift; exec @ARGV or die "$!"' 900 node run/both.ts run/old "$i" "$shares" > "$out/share-$i.txt" 2>&1 &
  at_work+=($!)
done
for one in "${at_work[@]}"; do wait "$one" || came=1; done
cat "$out"/share-*.txt
exit "$came"
