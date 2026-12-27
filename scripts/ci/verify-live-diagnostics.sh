#!/usr/bin/env bash
set -euo pipefail
dest="$PWD/artifacts/dashboard/looks/diagnostics"
mkdir -p "$dest"
cmp previous-station/addons/tests/radio_ci_requirements.txt addons/tests/radio_ci_requirements.txt
cmp previous-station/pyrightconfig.json pyrightconfig.json
packages=$(python -c 'import site; print(site.getsitepackages()[0])')
files=(addons/radio/{web,store_panel,site_routes}.py addons/tests/test_radio_{broadcast_station,listener_pages_in_ocaml,reading_slot,web}.py)
for tree in before candidate; do
  if [[ "$tree" == before ]]; then
    pushd previous-station
  else
    pushd .
    files+=(addons/radio/live_voice.py addons/tests/radio_retry_browser.py)
  fi
  printf '%s\n' "$PWD/addons/radio" "$PWD/addons" "$PWD/addons/tests" > "$packages/station.pth"
  lint=0
  types=0
  ruff check --no-cache --output-format json "${files[@]}" > "$dest/$tree-ruff.json" || lint=$?
  pyright --outputjson --threads 1 --pythonpath "$(command -v python)" "${files[@]}" > "$dest/$tree-pyright.json" || types=$?
  (( lint < 2 && types < 2 ))
  jq '.summary' "$dest/$tree-pyright.json"
  jq -r --arg p "$PWD/" '.[] | [(.filename|ltrimstr($p)),.code,.message] | @tsv' "$dest/$tree-ruff.json" > "$dest/$tree.txt"
  jq -r --arg p "$PWD/" '.generalDiagnostics[] | [(.file|ltrimstr($p)),.severity,.rule,(.message|split($p)|join(""))] | @tsv' "$dest/$tree-pyright.json" >> "$dest/$tree.txt"
  LC_ALL=C sort -o "$dest/$tree.txt" "$dest/$tree.txt"
  echo "$tree ruff=$lint pyright=$types"
  cut -f 1 "$dest/$tree.txt" | uniq -c
  popd
done
LC_ALL=C comm -13 "$dest/before.txt" "$dest/candidate.txt" > "$dest/added.txt"
LC_ALL=C comm -23 "$dest/before.txt" "$dest/candidate.txt" > "$dest/removed.txt"
wc -l "$dest"/*.txt
head -40 "$dest/added.txt"
test ! -s "$dest/added.txt"
