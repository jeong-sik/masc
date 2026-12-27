#!/bin/bash
# What pictures lack without the flag that keeps some browsers from ever drawing their first page. See without.ts.
set -u
out="$1"; mkdir -p "$out"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
nproc 2>/dev/null || sysctl -n hw.ncpu
limited 300 node run/without.ts first 1 "$out" 2>&1; echo "== first ended with $?"
# All at once, on a machine that has too much to do, and then those without the flag by themselves.
for way in flag none slim slim-flag; do limited 600 node run/without.ts "$way" 360 "$out" > "$out/$way.txt" 2>&1 & done; wait
for way in flag none slim slim-flag; do echo "=== $way"; head -30 "$out/$way.txt" | cut -c1-260; tail -2 "$out/$way.txt"; done
for way in none slim flag; do echo "=== $way, alone"; limited 300 node run/without.ts "$way.alone" 120 "$out" > "$out/$way.alone.txt" 2>&1; head -12 "$out/$way.alone.txt" | cut -c1-260; tail -1 "$out/$way.alone.txt"; done
echo "=== in short"; grep -h "^in short" "$out"/*.txt
# The tests once more, since a picture that lacks something now and then is found by chance.
echo "=== all tests again"; limited 900 node --test --test-timeout=300000 'test/**/*.test.ts' > "$out/tests.txt" 2>&1; echo "== they ended with $?"
grep -E '^. (tests|pass|fail|skipped|cancelled|duration_ms) ' "$out/tests.txt" | tr '\n' ' '; echo; sed -n '/failing tests/,$p' "$out/tests.txt" | cut -c1-300 | head -80
exit 0
