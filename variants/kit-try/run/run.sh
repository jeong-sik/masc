#!/bin/bash
# What only a browser can say before the sheet of a set of parts is built: all states of all parts in one page, really so; what opens, and
# the list of a select; and the same set as one sealed file that is pressed. The first argument is where results go.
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
if [ "$(uname)" = Linux ]; then
  # The set is in Korean, and this system has no font for it.
  { sudo apt-get update -qq && sudo apt-get install -y -qq fonts-noto-cjk; } > /tmp/apt.log 2>&1 || { tail -5 /tmp/apt.log; failed="$failed fonts-noto-cjk"; }
fi
part ask 900 node run/ask.mjs "$out/ask"
part sheet 900 node run/sheet.mjs "$out/sheet"
part live 400 node run/live.mjs "$out/live"
if [ -n "$failed" ]; then echo "== DID NOT END:$failed"; exit 1; fi
