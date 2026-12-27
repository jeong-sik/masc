#!/bin/bash
# Keeps what is remembered of 156 drawn pages, in three shares at once. The first argument is where results go.
set -u
out="$1"; shares=3; came=0; at_work=()
for ((i = 0; i < shares; i++)); do
  # macOS has no timeout.
  perl -e 'alarm shift; exec @ARGV or die "$!"' 2100 node run/records.ts "$out" "$i" "$shares" > "$out/share-$i.txt" 2>&1 &
  at_work+=($!)
done
for one in "${at_work[@]}"; do wait "$one" || came=1; done
cat "$out"/share-*.txt
exit "$came"
