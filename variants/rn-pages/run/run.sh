#!/bin/bash
# The example pages as React Native: written, held against its types, drawn by React Native Web at three widths and held against Chromium.
set -uo pipefail
out="$1"; mkdir -p "$out" /tmp/pages; engine="$PWD"; PAGES="${PAGES:-order-desk odd-parts list-marks tasteful-pills tasteful-bakery plain-energy tasteful-incident tasteful-pricing tasteful-brand tasteful-energy plain-essay photos desk}"
log() { echo "$(date +%T) $*" | tee -a "$out/steps.txt"; }
log "begins"
# The page maker and the packages take their time side by side.
( cd /tmp/pages && printf '{"private":true,"type":"module"}' > package.json && timeout 240 npm install --no-audit --no-fund --ignore-scripts --legacy-peer-deps react@19 react-dom@19 react-native@0.89 react-native-web@0.22 react-native-svg@15 react-native-safe-area-context@5 @types/react@19 puppeteer-core > "$out/npm.txt" 2>&1; log "packages: $?" ) & packages=$!
timeout 200 node run/pages.rn.ts /tmp/pages $PAGES 2>&1 | tee "$out/written.txt"; log "written"
wait "$packages"
( cd /tmp/pages && node -e "for (const p of ['react','react-native','react-native-web','react-native-svg','puppeteer-core']) console.log(p, JSON.parse(require('fs').readFileSync('node_modules/' + p + '/package.json')).version)" --input-type=commonjs ) | tee -a "$out/steps.txt"
for page in $PAGES; do mkdir -p "$out/$page"; cp -R /tmp/pages/$page/*.ts* /tmp/pages/$page/*.json /tmp/pages/$page/*.txt /tmp/pages/$page/*.webp "$out/$page/" 2>/dev/null; done
cat > /tmp/pages/tsconfig.json <<'J'
{ "compilerOptions": { "target": "es2023", "lib": ["es2023", "dom"], "module": "esnext", "moduleResolution": "bundler", "jsx": "react-jsx", "strict": true, "noUncheckedIndexedAccess": true, "exactOptionalPropertyTypes": true, "noUnusedLocals": true, "noEmit": true, "skipLibCheck": true, "types": [] }, "include": ["*/*.ts", "*/*.tsx"], "exclude": ["node_modules", "*/entry.tsx"] }
J
timeout 240 node "$engine/node_modules/typescript/bin/tsc" -p /tmp/pages > "$out/types.txt" 2>&1; log "types: $? $(grep -c 'error TS' "$out/types.txt")"
# The browser has a rule for words that only iOS has among the devices.
one() {
  local page="$1" at="/tmp/pages/$1"
  sed -i 's|<Text {...whole} {...given} />|<Text {...given} style={[given.style, { wordBreak: "keep-all" } as object]} />|' "$at/theme.tsx"
  grep -q keep-all "$at/theme.tsx" || grep -q "const Words" "$at/theme.tsx" && ! grep -q keep-all "$at/theme.tsx" && log "$page: Words is written in another way"
  ( cd /tmp/pages && timeout 120 "$engine/node_modules/.bin/esbuild" "$page/entry.tsx" --bundle --jsx=automatic --alias:react-native=react-native-web --resolve-extensions=.web.tsx,.web.ts,.web.js,.tsx,.ts,.js,.json --loader:.js=jsx --loader:.ttf=file --loader:.otf=file --loader:.webp=file --loader:.png=file --loader:.jpg=file '--define:process.env.NODE_ENV="production"' --define:__DEV__=false --outfile="$page/bundle.js" ) > "$out/$page/bundled.txt" 2>&1; log "$page bundled: $?"
}
for page in $PAGES; do one "$page" & done; wait $(jobs -p)
cp run/draw.mjs /tmp/pages/draw.mjs; ( cd /tmp/pages && timeout 240 node draw.mjs "$out" $PAGES ) 2>&1 | tee "$out/drawn.txt"; log "drawn"
for page in $PAGES; do node run/compare.mjs "$out/$page" > "$out/$page/compared.txt" 2>&1; done
log "ended"
head -c 5000 "$out/types.txt"
for page in $PAGES; do echo "=== $page"; head -c 1500 "$out/$page/bundled.txt"; cat "$out/$page/compared.txt"; done
