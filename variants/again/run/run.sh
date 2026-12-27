#!/bin/bash
# Why some pages of a release are drawn a hair otherwise than their drawings: the same again and again, the fonts
# changed over, and the place of every letter. Runs in tools/design. The first argument is where results go.
set -u
out="$1"; failed=0; site=/tmp/site
mkdir -p "$out"; rm -rf "$site" && mkdir "$site"
(cd "$site" && npm init -y > /dev/null && npm install --no-audit --no-fund react@19 react-dom@19 @types/react@19 @types/react-dom@19)
for name in hard plain-essay tasteful-essay tasteful-brand tasteful-pricing; do
  if [ "$name" = hard ]; then file=run/hard/page.html; parts=(--parts run/hard/parts); else file="scripts/planted/$name.html"; parts=(); fi
  echo "== $name"
  node cli.ts carry "$file" "$name@1.0.0" ${parts[@]+"${parts[@]}"} --frames '390,1440' --fonts /tmp/fonts --out /tmp/right > "$out/$name.txt" 2>&1 || { echo "$name was not carried"; tail -20 "$out/$name.txt"; failed=1; continue; }
  tar -xf "/tmp/right/$name-1.0.0.tar" -C "$site"
  node run/open.ts "$site/$name" "$out/$name"
  node run/site.ts "$site" "$name" "$out/$name"
  node run/again.ts "$site" "$name" "$out/$name" || failed=1
done
exit $failed
