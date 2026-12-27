#!/bin/bash
# Whether every picture is the same, byte by byte, without the flag that keeps some browsers from ever drawing their
# first page: twice with it, and four times without it. See same.ts. Pages with a picture that no round with the flag
# gave are drawn again in four ways, to find what has to be waited for.
set -u
out="$1"; mkdir -p "$out" /tmp/same
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
if [ "$(uname)" = Linux ]; then
  # Most pages are in Korean, and this system has no font for it.
  { sudo apt-get update -qq && sudo apt-get install -y -qq fonts-noto-cjk; } > /tmp/apt.log 2>&1 || tail -5 /tmp/apt.log
fi
cores="$(nproc 2>/dev/null || sysctl -n hw.ncpu)"; echo "$cores cores"; df -h /tmp | tail -1
limited 700 node run/same.ts bring || { echo "the fonts were not brought"; exit 1; }
rounds=(); took=0
# NAME PROGRAMS LIMIT [ONLY]: as many programs at once, each with its share of the pages.
round() {
  local began=$SECONDS i
  for ((i = 0; i < $2; i++)); do limited "$3" node run/same.ts draw "$1" "$i/$2" "$out" ${4:+"$4"} > "$out/$1.$i.txt" 2>&1 & done; wait
  took=$((SECONDS - began)); rounds+=("$1")
  echo "== $1 took $took s"; cut -c1-300 "$out/$1".*.txt | head -20
}
# The machine is taken away after 45 minutes, and what was not told by then is lost.
END=2350; TELLING=330
fits() { [ $((SECONDS + took * 23 / 20 + TELLING)) -lt $END ]; }
round flag.1 "$cores" 700
round none.1 "$cores" 700
fits && round flag.2 "$cores" 600
fits && round none.own "$cores" 600
fits && round none.2 "$cores" 600
left=$((END - TELLING - SECONDS)); [ "$left" -gt 420 ] && left=420
if [ "$left" -gt 60 ]; then
  # Every second page, on a machine that has nothing else to do.
  limited "$left" node run/same.ts draw none.quiet 0/2 "$out" > "$out/none.quiet.txt" 2>&1; echo "== none.quiet ended with $? after at most $left s"; cut -c1-300 "$out/none.quiet.txt" | head; rounds+=(none.quiet)
fi
df -h /tmp | tail -1
limited 300 node run/same.ts tell "$out" /tmp/same/only.txt "${rounds[@]}"
if [ -s /tmp/same/only.txt ] && [ $SECONDS -lt 2050 ]; then
  echo "=== these pages once more, $((SECONDS / 60)) minutes after the beginning"
  for one in none.3 flag.3 wait.1 images.1; do [ $SECONDS -lt 2250 ] && round "$one" "$cores" 100 /tmp/same/only.txt; done
  limited 150 node run/same.ts tell "$out" /tmp/same/still.txt "${rounds[@]}" > "$out/again.txt" 2>&1; sed -n '/^--- in short/,$p' "$out/again.txt"
fi
exit 0
