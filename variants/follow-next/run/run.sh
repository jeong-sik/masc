#!/bin/bash
# What the window says for React, done in the projects that the tool of Next.js makes: with its app router, with Tailwind as the guide says it, and with its pages router.
. run/common.sh; export CI=1 NEXT_TELEMETRY_DISABLED=1
log "begins"; ( sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq --no-install-recommends fonts-noto-cjk > "$out/fonts.txt" 2>&1; log "fonts of the system: $?" ) & fonts=$!
( cd /tmp && within 280 npx --yes create-next-app@latest shop --yes --use-npm --disable-git > "$out/next.made.txt" 2>&1 ); log "Next.js project: $? $(node -p 'const p = require("/tmp/shop/package.json"); [p.dependencies.next, p.dependencies.react, p.devDependencies.tailwindcss].join(" ")')"
( cd /tmp && within 280 npx --yes create-next-app@latest shop-pages --yes --no-app --use-npm --disable-git > "$out/next.pages.made.txt" 2>&1 ); log "with the pages router: $?"
made; wait $fonts; cp -R /tmp/shop /tmp/shop-tailwind
cat /tmp/shop/app/globals.css > "$out/globals.css"; cat /tmp/shop/app/layout.tsx > "$out/layout.tsx"
site() { # <router> <app> <port>
  SITE="$1" follow react "$2" || return
  ( cd "$2" && within 280 npm run build > "$out/$1.built.txt" 2>&1 ); log "$1 builds: $?"; tail -14 "$out/$1.built.txt"
  ( cd "$2" && within 100 npm run lint > "$out/$1.lint.txt" 2>&1 ); log "$1, its lint: $?"; tail -8 "$out/$1.lint.txt"
  ( cd "$2" && nohup npx next start -p "$3" > "$out/$1.server.txt" 2>&1 & ); sleep 5; look "http://127.0.0.1:$3/" "$1"
  within 20 curl -s "http://127.0.0.1:$3/" > "$out/$1.html"; grep -o '<img[^>]*>' "$out/$1.html" | head -3
}
site app /tmp/shop 8201
site tailwind /tmp/shop-tailwind 8202
site pages /tmp/shop-pages 8203
log "ended"; exit 0
