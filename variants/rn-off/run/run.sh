#!/bin/bash
# The page in touched.html as React Native, drawn by React Native Web in a browser where everything that one can tick is touched.
set -uo pipefail
out="$1"; mkdir -p "$out"
# What watches the time must not hold the pipe that a command writes to: whoever reads that would wait for the whole time.
within() { local most="$1"; shift; "$@" & local it=$!; ( sleep "$most"; kill -9 "$it" 2>/dev/null && echo "$(date +%T) stopped after ${most}s: $*" >> "$out/steps.txt" ) > /dev/null 2>&1 & local dog=$!; wait "$it"; local how=$?; kill "$dog" 2>/dev/null; return $how; }
log() { echo "$(date +%T) $*" | tee -a "$out/steps.txt"; }
made() {
  within 240 node --test run/release.ts > "$out/released.txt" 2>&1; log "released: $?"
  within 120 node run/turns.ts "$out/turns.json" > "$out/turns.txt" 2>&1; log "turns: $? $(tail -1 "$out/turns.txt")"
  [ -d /tmp/released/touched ] && [ -s "$out/turns.json" ] || { log "nothing to touch"; cat "$out/released.txt" "$out/turns.txt" | tail -40; exit 1; }
  cp /tmp/released/touched.390.webp "$out/"; grep lost "$out/released.txt"
}
log "begins"
engine="$PWD"; mkdir -p /tmp/app
( cd /tmp/app && printf '{"private":true,"type":"module"}' > package.json && timeout 240 npm install --no-audit --no-fund --ignore-scripts --legacy-peer-deps react@19 react-dom@19 react-native@0.89 react-native-web@0.22 react-native-svg@15 react-native-safe-area-context@5 @types/react@19 puppeteer-core > "$out/npm.txt" 2>&1; log "packages: $?" ) & packages=$!
made
wait "$packages"
cp -R /tmp/released/touched/react-native /tmp/app/touched; mkdir -p /tmp/app/fonts /tmp/app/pictures; cp -R /tmp/released/touched/fonts /tmp/released/touched/pictures /tmp/app/ 2>/dev/null
cat > /tmp/app/tsconfig.json <<'J'
{ "compilerOptions": { "target": "es2023", "lib": ["es2023", "dom"], "module": "esnext", "moduleResolution": "bundler", "jsx": "react-jsx", "strict": true, "noUncheckedIndexedAccess": true, "exactOptionalPropertyTypes": true, "noUnusedLocals": true, "noEmit": true, "skipLibCheck": true, "types": [] }, "include": ["touched/*.ts", "touched/*.tsx"] }
J
timeout 240 node "$engine/node_modules/typescript/bin/tsc" -p /tmp/app > "$out/types.txt" 2>&1; log "types: $? $(grep -c 'error TS' "$out/types.txt")"; head -20 "$out/types.txt"
cat > /tmp/app/entry.tsx <<'J'
import { AppRegistry } from 'react-native'
import { SafeAreaProvider } from 'react-native-safe-area-context'
import { TouchedScreen } from './touched/TouchedScreen'

const Page = () => <SafeAreaProvider initialMetrics={{ insets: { top: 0, right: 0, bottom: 0, left: 0 }, frame: { x: 0, y: 0, width: 390, height: 844 } }}><TouchedScreen /></SafeAreaProvider>
AppRegistry.registerComponent('Screen', () => Page)
AppRegistry.runApplication('Screen', { rootTag: document.getElementById('root')! as never })
J
( cd /tmp/app && timeout 120 "$engine/node_modules/.bin/esbuild" entry.tsx --bundle --jsx=automatic --alias:react-native=react-native-web --resolve-extensions=.web.tsx,.web.ts,.web.js,.tsx,.ts,.js,.json --loader:.js=jsx --loader:.ttf=dataurl --loader:.otf=dataurl --loader:.webp=dataurl --loader:.png=dataurl '--define:process.env.NODE_ENV="production"' --define:__DEV__=false --outfile=bundle.js ) > "$out/bundled.txt" 2>&1; log "bundled: $?"; head -20 "$out/bundled.txt"
cp run/touch.mjs /tmp/app/; ( cd /tmp/app && timeout 240 node touch.mjs "$out" ) 2>&1 | tee "$out/touched.txt"
cp -R /tmp/released/touched/react-native "$out/release"
log "ended"
