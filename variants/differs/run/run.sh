#!/bin/bash
# What the comparison of two drawings is asked for beside the tests. The first argument is where results go.
# It ends with 1 when a part failed or ran out of time.
set -u
out="$1"; failed=""

# part NAME SECONDS COMMAND: what it says goes to NAME.txt too, and its first lines are shown. macOS has no timeout.
part() {
  local name="$1" most="$2" began=$SECONDS; shift 2
  perl -e 'alarm shift; exec @ARGV or die "$!"' "$most" "$@" > "$out/$name.txt" 2>&1 || failed="$failed $name"
  head -60 "$out/$name.txt"
  echo "$name took $((SECONDS - began)) s"
}

echo "== the same edits, told by the engine on main and by this one"
part same-edits 300 node run/both.ts "$out"
echo "== how exact the answers are: 288 of them, over invented pages with edits that nobody chose"
part measure 1500 node run/measure.ts "$out" 16 1
echo "== the page itself changed: nothing may be told as other without a reason, and what really is has to be told"
part page 600 node run/page.ts "$out"
echo "== what it costs that a drawing can be compared"
part cost 600 node run/cost.ts "$out"
echo "== the command line"
part cli-edit 200 node cli.ts differ run/pages/menu.html '[{"old":"padding:16px;box-shadow","new":"padding:28px;box-shadow"},{"remove":"e3"}]' --foundation run/pages/menu.txt --frames 390,1440 --fonts /tmp/fonts

if [ -n "$failed" ]; then echo "== FAILED:$failed"; exit 1; fi
echo "== every part passed"
