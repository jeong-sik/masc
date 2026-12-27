#!/bin/bash
# What becomes of a press in the engine's own browser: links, forms, folds, popovers, dialogs and fields, with a mouse and with a
# finger. Then the pages of three designs are drawn and weighed, and gone through step by step. The first argument is where results go.
set -u
# The job is ended after 45 minutes, and what was found by then is to be kept.
END=2280
out="$1"; failed=""
# part NAME SECONDS COMMAND: what it says goes to NAME.txt too. macOS has no timeout.
part() {
  local name="$1" most="$2" began=$SECONDS left=$((END - SECONDS)); shift 2
  echo; echo "######## $name"
  if [ "$left" -le 0 ]; then echo "no time is left for it"; failed="$failed $name"; return; fi
  perl -e 'alarm shift; exec @ARGV or die "$!"' $((most < left ? most : left)) "$@" 2>&1 | tee "$out/$name.txt"
  [ "${PIPESTATUS[0]}" = 0 ] || failed="$failed $name"
  echo "$name took $((SECONDS - began)) s"
}
part engine 1500 node run/engine.mjs "$out/engine"
part pages 700 node run/pages.mjs "$out" /tmp/fonts
part journeys 300 node run/journeys.mjs "$out"
if [ -n "$failed" ]; then echo "== DID NOT END:$failed"; exit 1; fi
