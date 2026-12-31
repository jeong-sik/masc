#!/bin/bash
# The React code of designs in projects with an older React: whether the types and the build take it, how one looks there, and what React makes of all.
. run/common.sh; engine="$PWD"; export CI=1
log "begins"; ( sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq --no-install-recommends fonts-noto-cjk > "$out/fonts.txt" 2>&1; log "fonts of the system: $?" ) & fonts=$!
( mkdir -p /tmp/pw && cd /tmp/pw && npm init -y > /dev/null && npm install --no-audit --no-fund playwright-core > "$out/pw.txt" 2>&1; log "what opens pages: $?" ) & opens=$!
made; within 500 node --test run/all.ts > "$out/all.txt" 2>&1; log "all designs: $?"; grep -E "files|STOPPED" "$out/all.txt"; wait $fonts $opens
for one in /tmp/all/*/; do node -e 'const r = JSON.parse(require("fs").readFileSync(process.argv[1] + "/release.json", "utf8")); console.log(process.argv[1].split("/").at(-2), JSON.stringify(r.begin.find(one => one.kit === "react").needs))' "$one"; done | tee "$out/needs.txt"; grep -n "^### In React" /tmp/all/*/DESIGN.md | sort -t: -k3 | awk -F: '{print $3}' | sort | uniq -c | tee -a "$out/needs.txt"
( cd /tmp && within 120 npm create --yes vite@latest shop -- --template react-ts --no-interactive > "$out/made.txt" 2>&1 ); log "project: $?"
port=8100
for version in 19 18 17 16; do
  shop=/tmp/shop$version; port=$((port + 1)); cp -R /tmp/shop $shop
  if [ $version != 19 ]; then ( cd $shop && within 200 npm install --no-audit --no-fund react@$version react-dom@$version @types/react@$version @types/react-dom@$version > "$out/$version.npm.txt" 2>&1 ); else ( cd $shop && within 200 npm install --no-audit --no-fund > "$out/$version.npm.txt" 2>&1 ); fi
  log "React $version: $? $(node -p "require('$shop/node_modules/react/package.json').version + ' types ' + require('$shop/node_modules/@types/react/package.json').version")"
  [ $version -le 17 ] && printf "import ReactDOM from 'react-dom'\nimport './index.css'\nimport App from './App.tsx'\n\nReactDOM.render(<App />, document.getElementById('root'))\n" > $shop/src/main.tsx
  node run/follow.mjs react $shop > "$out/$version.followed.txt" 2>&1; log "followed for $version: $?"
  ( cd $shop && within 200 npm run build > "$out/$version.built.txt" 2>&1 ); log "builds with $version: $?"; tail -5 "$out/$version.built.txt"
  ( cd $shop && nohup npx vite preview --port $port --host 127.0.0.1 > /dev/null 2>&1 & ); sleep 3; look http://127.0.0.1:$port/ $version
  # Every other design in the same project, by the types and on one page. What is for a phone needs React Native.
  mkdir -p $shop/src/all; : > $shop/src/every.tsx; n=0; uses=""
  for one in /tmp/all/*/; do name=$(basename "$one"); [ -f "$one/components/Page.tsx" ] || { log "$name has no page"; continue; }; cp -R "$one" "$shop/src/all/$name"; rm -rf "$shop/src/all/$name/react-native"; n=$((n + 1)); echo "import './all/$name/components/Page.css'
import { Page as P$n } from './all/$name/components/Page'" >> $shop/src/every.tsx; uses="$uses<P$n />"; done
  printf "\nexport default function Every() { return <>$uses</> }\n" >> $shop/src/every.tsx
  ( cd $shop && within 200 npx tsc -p tsconfig.app.json --noEmit > "$out/$version.types.txt" 2>&1 ); log "types of $n designs with $version: $? $(grep -c 'error TS' "$out/$version.types.txt")"
  grep "error TS" "$out/$version.types.txt" | cut -c1-200 | head -8
  printf "import Every from './every'\n\nexport default function App() {\n  return <Every />\n}\n" > $shop/src/App.tsx
  ( cd $shop && nohup npx vite --port $((port + 50)) --host 127.0.0.1 > /dev/null 2>&1 & ); sleep 4
  node run/said.mjs "http://127.0.0.1:$((port + 50))/" "$out/$version.every" > "$out/$version.said.txt" 2>&1; log "all on one page with $version: $?"; cut -c1-400 "$out/$version.said.txt" | head -20
  [ $version != 19 ] && { diff "$out/19.every.html" "$out/$version.every.html" > "$out/$version.differs.txt"; log "lines that are otherwise than with 19: $(grep -c '^[<>]' "$out/$version.differs.txt")"; head -12 "$out/$version.differs.txt" | cut -c1-240; }
done
log "ended"; exit 0
