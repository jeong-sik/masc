#!/bin/bash
# The parts of a draft beside each other, drawn by the engine itself: a set in two looks, by day and in the dark, with parts that lack something and
# with parts that are awkward to show; nine designs of models; a photograph in many cells; the same through the line of the add-on. The first
# argument is where results go.
set -u
# The job is ended after 45 minutes, the tests before this take some of them, and what was found by then is to be kept.
END=1500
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
if [ "$(uname)" = Linux ]; then
  # The set is in Korean, and this system has no font for it.
  { sudo apt-get update -qq && sudo apt-get install -y -qq fonts-noto-cjk; } > /tmp/apt.log 2>&1 || { tail -5 /tmp/apt.log; failed="$failed fonts-noto-cjk"; }
fi
part sheets 700 node run/sheets.mjs "$out/sheets"
part changes 500 node run/changes.mjs "$out/changes"
part serve 300 node run/serve.mjs "$out/serve"
part designs 700 node run/designs.mjs "$out/designs"
part heavy 400 node run/heavy.mjs "$out/heavy"
part fonts 400 node run/fonts.mjs "$out/fonts"
if [ -n "$failed" ]; then echo "== DID NOT END:$failed"; exit 1; fi
