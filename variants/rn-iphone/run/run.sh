#!/bin/bash
# Presses through the pages in run/pages in an app of React Native on a simulator of the iPhone, in Expo Go.
set -uo pipefail
out="$1"; app=/tmp/app; engine="$PWD"; mkdir -p "$out" $app /tmp/go
PAGES="$(cd run/pages && ls *.html | sed 's/\.html$//' | tr '\n' ' ')"
within() { local most="$1"; shift; "$@" & local it=$!; ( sleep "$most"; kill -9 "$it" 2>/dev/null && echo "$(date +%T) stopped after ${most}s: $*" >> "$out/steps.txt" ) > /dev/null 2>&1 & local dog=$!; wait "$it"; local how=$?; kill "$dog" 2>/dev/null; return $how; }
log() { echo "$(date +%T) $*" | tee -a "$out/steps.txt"; }
named() { node -e 'console.log(process.argv[1].split("-").map(w => w[0].toUpperCase() + w.slice(1)).join(""))' "$1"; }
# Whoever builds has to know the phone before it is up.
picked() {
  within 300 xcrun simctl list devices available -j > "$out/devices.json"
  node -e '
    const all = Object.entries(JSON.parse(require("fs").readFileSync(process.argv[1])).devices).filter(([os]) => os.includes("iOS")).sort(([a], [b]) => a.localeCompare(b, "en", { numeric: true })).flatMap(([os, some]) => some.map(one => ({ os, ...one }))).reverse(), one = all.find(one => one.name === "iPhone 17e") ?? all.find(one => one.name === "iPhone 16e") ?? all[0]
    require("fs").writeFileSync("/tmp/udid", one.udid); console.log(one.name, one.os)' "$out/devices.json" > "$out/phone.txt"
  log "phone: $(cat "$out/phone.txt")"
}
iphone() {
  local udid; udid=$(cat /tmp/udid); local rules="$HOME/Library/Developer/CoreSimulator/Devices/$udid/data/Library/Preferences"; mkdir -p "$rules"
  /usr/libexec/PlistBuddy -c "Add :com.apple.CoreSimulator.CoreSimulatorBridge-->exp string host.exp.Exponent" "$rules/com.apple.launchservices.schemeapproval.plist" > "$out/rules.txt" 2>&1
  defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool false
  within 400 xcrun simctl boot "$udid"; within 400 xcrun simctl bootstatus "$udid" > "$out/boot.txt" 2>&1; log "phone is up: $?"
}
metro() {
  mkdir -p $app/pages; for page in $PAGES lists-was; do cp -R /tmp/released/$page $app/pages/$page; done
  node "$engine/node_modules/typescript/bin/tsc" -p $app > "$out/types.txt" 2>&1; log "types: $? $(grep -c 'error TS' "$out/types.txt")"; head -20 "$out/types.txt"
  : > $app/pages.ts; local n=0 all=""
  for page in $PAGES; do local t; t=$(named $page); echo "import { ${t}Screen } from './pages/$page/react-native/${t}Screen'" >> $app/pages.ts; echo "import { fontFiles as f$n } from './pages/$page/react-native/theme'" >> $app/pages.ts; all="$all '$page': { Screen: ${t}Screen, fontFiles: f$n },"; n=$((n + 1)); done
  echo "import { ListsScreen as ListsWasScreen } from './pages/lists-was/react-native/ListsScreen'" >> $app/pages.ts; echo "import { fontFiles as fw } from './pages/lists-was/react-native/theme'" >> $app/pages.ts; all="$all 'lists-was': { Screen: ListsWasScreen, fontFiles: fw },"
  echo "export const pages: Record<string, { Screen: () => any; fontFiles: Record<string, number> }> = {$all }" >> $app/pages.ts
  ( cd $app && CI=1 EXPO_NO_TELEMETRY=1 EXPO_NO_TYPESCRIPT_SETUP=1 EXPO_NO_DEPENDENCY_VALIDATION=1 nohup npx expo start --no-dev --port 8081 --localhost > "$out/metro.txt" 2>&1 & )
  for n in $(seq 60); do curl -sf http://127.0.0.1:8081/status > /dev/null && break; sleep 1; done; log "metro is up after ${n}s"
  curl -s -H "expo-platform: ios" -H "accept: application/expo+json,application/json" http://127.0.0.1:8081/ > "$out/manifest.json"
  local code; code=$(node -e 'try { console.log(JSON.parse(require("fs").readFileSync(process.argv[1])).launchAsset.url) } catch { console.log("") }' "$out/manifest.json")
  [ -n "$code" ] && { within 240 curl -s "$code" -o /tmp/code.js; log "code: $? $(wc -c < /tmp/code.js) bytes"; }
}
log "begins"
cp -R run/app/. $app/
within 500 node --test run/release.ts > "$out/released.txt" 2>&1; log "released: $?"
grep -E "lost|missing|files" "$out/released.txt" | cut -c1-260
for page in $PAGES; do
  { within 70 node run/turns-$page.ts "$out/$page.json" || within 70 node run/turns-$page.ts "$out/$page.json"; } > "$out/turns-$page.txt" 2>&1; log "turns of $page: $? $(tail -1 "$out/turns-$page.txt" | cut -c1-120)"
  mkdir -p "$out/$page"; cp /tmp/released/$page.390.webp "$out/$page/was.webp"; cp -R /tmp/released/$page/react-native "$out/$page/"
done
# The same page again, with a list that does not say how else the screen can lie.
cp -R /tmp/released/lists /tmp/released/lists-was; perl -pi -e 's/ supportedOrientations=\{\[[^\]]*\]\}//' /tmp/released/lists-was/react-native/choice.tsx; log "said of the screen: $(grep -c supportedOrientations /tmp/released/lists/react-native/choice.tsx) and $(grep -c supportedOrientations /tmp/released/lists-was/react-native/choice.tsx)"
mkdir -p "$out/lists-was"; cp "$out/lists.json" "$out/lists-was.json"
( cd $app && within 300 npm install --no-audit --no-fund --legacy-peer-deps > "$out/npm.txt" 2>&1; log "packages: $?" ) & packages=$!
( cd /tmp/go && for n in 1 2 3; do within 300 npx --yes expo-go@0.2.0 download ios 58 >> "$out/go.txt" 2>&1; ls /tmp/go | grep -q . && break; sleep 10; done; log "Expo Go: $(ls /tmp/go | tr '\n' ' ')" ) & go=$!
picked; wait $packages $go
for n in 1 2 3; do HOMEBREW_NO_AUTO_UPDATE=1 within 240 brew install xcodegen >> "$out/brew.txt" 2>&1; command -v xcodegen > /dev/null && break; sleep 5; done; log "xcodegen: $(command -v xcodegen)"
within 900 iphone & up=$!
metro
cp -R run/swift /tmp/pressing; cd /tmp/pressing || exit 1
xcodegen generate > "$out/xcodegen.txt" 2>&1; log "project: $?"; udid=$(cat /tmp/udid)
within 900 xcodebuild -project Pressing.xcodeproj -scheme Pressing -destination "id=$udid" -derivedDataPath /tmp/built CODE_SIGNING_ALLOWED=NO build-for-testing > "$out/built.txt" 2>&1; log "the test: $?"
grep -nE "error:" "$out/built.txt" | sort -u | head -20
wait $up; within 200 xcrun simctl install "$udid" "$(find /tmp/go -maxdepth 2 -name '*.app' | head -1)"; log "Expo Go is on the phone: $?"
( cd "$engine" && nohup node run/host.mjs "$out" > "$out/host.txt" 2>&1 & )
within 1300 xcodebuild -project Pressing.xcodeproj -scheme Pressing -destination "id=$udid" -derivedDataPath /tmp/built CODE_SIGNING_ALLOWED=NO test-without-building > "$out/tested.txt" 2>&1; log "tested: $?"
grep -E "error:|Test Case|Executed" "$out/tested.txt" | cut -c1-300 | head -40
for one in "$out"/*/*.png; do [ -f "$one" ] && sips -s format jpeg -s formatOptions 85 -Z 1200 "$one" --out "${one%.png}.jpg" > /dev/null && rm "$one"; done
log "ended"
cat "$out/typed.txt"
exit 0
