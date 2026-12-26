#!/bin/bash
# Types and tests of every tree in .trees, one after another. They find the modules in the folder above.
set -u
out="$1"; here="$(pwd)"; bad=0
for tree in run/.trees/*/; do
  name="$(basename "$tree")"
  echo "== $name types"
  (cd "$tree" && node "$here/node_modules/typescript/bin/tsc" -p .) | sed "s|^|$name: |" | tee "$out/$name.types.txt"
  [ "${PIPESTATUS[0]}" = 0 ] || bad=1
done
for tree in run/.trees/*/; do
  name="$(basename "$tree")"
  [ -f "run/.trees/$name.types-only" ] && continue
  echo "== $name tests"
  (cd "$tree" && node --test 'test/**/*.test.ts') > "$out/$name.tests.txt" 2>&1 || bad=1
  grep -E '^ℹ (tests|pass|fail)' "$out/$name.tests.txt" | tr '\n' ' '; echo
  sed -n '/failing tests:/,$p' "$out/$name.tests.txt" | head -150
done
exit $bad
