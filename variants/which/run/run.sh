#!/bin/bash
# Each way for a while, four at a time. Those with which nothing was ever late come again and for longer. See which.mjs.
set -u
out="$1"; mkdir -p "$out"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
rm -rf src-any; cp -R src src-any
python3 - <<'PY' || exit 1
import pathlib
p = pathlib.Path('src-any/eyes/browser.ts'); t = p.read_text()
for old, new in (('const FLAGS = [', 'export const OURS: readonly string[] = ['),
                 ('spawn(program, [...FLAGS,', "spawn(program, [...((globalThis as { eyesFlags?: readonly string[] }).eyesFlags ?? OURS),"),
                 ("{ url: 'about:blank', browserContextId }", "{ url: 'about:blank', browserContextId, ...((globalThis as { eyesTarget?: object }).eyesTarget ?? {}) }"),
                 (", 'about:blank'],", ", ...((globalThis as { eyesStart?: readonly string[] }).eyesStart ?? ['about:blank'])],")):
    assert t.count(old) == 1, f'{old} is written otherwise now'
    t = t.replace(old, new)
p.write_text(t)
PY
nproc 2>/dev/null || sysctl -n hw.ncpu
ways=(); while IFS= read -r way; do ways+=("$way"); done < <(node run/which.mjs list)
good=()
together() { # SECONDS ROUND WAY...
  local seconds="$1" round="$2" way pids=() i; shift 2
  for way in "$@"; do limited $((seconds + 60)) node run/which.mjs "$way" "$seconds" "$round" > "$out/${way// /-}.$round.txt" 2>&1 & pids+=($!); done
  i=0; for way in "$@"; do if wait "${pids[$i]}"; then good+=("$way"); fi; i=$((i + 1)); head -5 "$out/${way// /-}.$round.txt" | cut -c1-420; done
}
echo "=== each for 75 s"; for ((i = 0; i < ${#ways[@]}; i += 4)); do together 75 1 "${ways[@]:i:4}"; done
echo "=== with which nothing was late: ${good[*]:-none}"
again=("${good[@]:0:8}"); good=()
for ((i = 0; i < ${#again[@]}; i += 4)); do together 200 2 "${again[@]:i:4}"; done
echo "=== still nothing late: ${good[*]:-none}"
rm -rf src-any
exit 0
