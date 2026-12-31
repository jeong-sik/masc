#!/bin/bash
# The React code of designs in projects with an older React: whether the types and the build take it, and how one looks there.
. run/common.sh; engine="$PWD"; export CI=1
log "begins"; ( sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq --no-install-recommends fonts-noto-cjk > "$out/fonts.txt" 2>&1; log "fonts of the system: $?" ) & fonts=$!
made; within 500 node --test run/all.ts > "$out/all.txt" 2>&1; log "all designs: $?"; grep -E "files|STOPPED" "$out/all.txt"; wait $fonts
( cd /tmp && within 120 npm create --yes vite@latest shop -- --template react-ts --no-interactive > "$out/made.txt" 2>&1 ); log "project: $?"
port=8100
for version in 19 18 17; do
  shop=/tmp/shop$version; port=$((port + 1)); cp -R /tmp/shop $shop
  if [ $version != 19 ]; then ( cd $shop && within 200 npm install --no-audit --no-fund react@$version react-dom@$version @types/react@$version @types/react-dom@$version > "$out/$version.npm.txt" 2>&1 ); else ( cd $shop && within 200 npm install --no-audit --no-fund > "$out/$version.npm.txt" 2>&1 ); fi
  log "React $version: $? $(node -p "require('$shop/node_modules/react/package.json').version + ' types ' + require('$shop/node_modules/@types/react/package.json').version")"
  [ $version = 17 ] && printf "import ReactDOM from 'react-dom'\nimport './index.css'\nimport App from './App.tsx'\n\nReactDOM.render(<App />, document.getElementById('root'))\n" > $shop/src/main.tsx
  node run/follow.mjs react $shop > "$out/$version.followed.txt" 2>&1; log "followed for $version: $?"
  ( cd $shop && within 200 npm run build > "$out/$version.built.txt" 2>&1 ); log "builds with $version: $?"; tail -12 "$out/$version.built.txt"
  ( cd $shop && nohup npx vite preview --port $port --host 127.0.0.1 > /dev/null 2>&1 & ); sleep 3; look http://127.0.0.1:$port/ $version
  # Every other design in the same project, by the types alone and as one build.
  mkdir -p $shop/src/all; : > $shop/src/every.tsx; n=0; uses=""
  for one in /tmp/all/*/; do name=$(basename "$one"); [ -f "$one/components/Page.tsx" ] || { log "$name has no page"; continue; }; cp -R "$one" "$shop/src/all/$name"; n=$((n + 1)); echo "import './all/$name/components/Page.css'
import { Page as P$n } from './all/$name/components/Page'" >> $shop/src/every.tsx; uses="$uses<P$n />"; done
  printf "import { createElement } from 'react'\nvoid createElement\nexport default function Every() { return <>$uses</> }\n" >> $shop/src/every.tsx
  ( cd $shop && within 200 npx tsc -p tsconfig.app.json --noEmit > "$out/$version.types.txt" 2>&1 ); log "types of all with $version: $? $(grep -c 'error TS' "$out/$version.types.txt")"
  sed -E 's/\([0-9,]+\)//' "$out/$version.types.txt" | grep "error TS" | cut -c1-220 | sort | uniq -c | sort -rn | head -25
  # The page with many attributes, and what React says of it while somebody develops.
  sed -i "s#^import './slow-bread.*##; s#^import { Page } from.*#import { Page } from './all/odd-attributes/components/Page'#" $shop/src/App.tsx; head -12 $shop/src/App.tsx
  ( cd $shop && nohup npx vite --port $((port + 50)) --host 127.0.0.1 > /dev/null 2>&1 & ); sleep 4
  node run/said.mjs "http://127.0.0.1:$((port + 50))/" "$out/$version.odd.png" > "$out/$version.said.txt" 2>&1; log "said of the odd one with $version: $?"; cut -c1-400 "$out/$version.said.txt" | head -20
done
log "ended"; exit 0
