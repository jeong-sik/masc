#!/bin/bash
# Each part with its own folder of pages, one after the other. The first argument is where results go.
set -u
out="$1"; failed=0; parts="$(mktemp -d)"; mv run/*/ "$parts"/
for part in "$parts"/*/; do
  name="$(basename "$part")"; rm -rf run; cp -R "$part" run; mkdir -p "$out/$name"
  echo "######## $name"; started=$SECONDS
  bash run/run.sh "$out/$name"; ended=$?
  echo "######## $name ended with $ended after $((SECONDS - started)) s"
  case "$name:$ended" in *:0 | afar:* | text:* | core:*) ;; *) failed=1 ;; esac
done
exit $failed
