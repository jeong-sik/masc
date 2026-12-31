#!/bin/bash
# The example pages as React Native on a phone, in Expo Go: an emulator of Android on Linux, and a simulator of the iPhone on a Mac.
set -uo pipefail
out="$1"; app=/tmp/app; engine="$PWD"; mkdir -p "$out" $app/pages /tmp/go
PAGES="${PAGES:-part-run part-pick part-row part-art part-slide part-typed part-stripes part-group part-style part-table}"
within() { local most="$1"; shift; "$@" & local it=$!; ( sleep "$most"; kill -9 "$it" 2>/dev/null && echo "$(date +%T) stopped after ${most}s: $*" >> "$out/steps.txt" ) > /dev/null 2>&1 & local dog=$!; wait "$it"; local how=$?; kill "$dog" 2>/dev/null; return $how; }
log() { echo "$(date +%T) $*" | tee -a "$out/steps.txt"; }
android() {
  local sdk="$ANDROID_HOME" bin="$ANDROID_HOME/cmdline-tools/latest/bin" image="system-images;android-36;google_apis;x86_64"
  sudo chmod 666 /dev/kvm; ls -l /dev/kvm
  yes | "$bin/sdkmanager" --licenses > /dev/null 2>&1
  "$bin/sdkmanager" emulator "$image" > "$out/sdk.txt" 2>&1; log "system image: $?"
  echo no | "$bin/avdmanager" create avd -n phone -k "$image" -d pixel_7 > "$out/avd.txt" 2>&1; log "phone made: $?"
  nohup "$sdk/emulator/emulator" -avd phone -no-window -no-audio -no-boot-anim -no-snapshot -gpu swiftshader_indirect -memory 4096 -cores 4 -change-locale ko-KR > "$out/emulator.txt" 2>&1 &
  # Once it is up it takes the language, for which it starts over: it is ready when it has been for a while.
  adb wait-for-device; local well=0
  until [ $well -ge 6 ]; do
    if [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] && [ "$(adb shell getprop persist.sys.locale 2>/dev/null | tr -d '\r')" = ko-KR ] && adb shell pm path android > /dev/null 2>&1; then well=$((well + 1)); else well=0; fi
    sleep 2
  done
  adb root; sleep 4; adb wait-for-device
  # As many points as the drawing has, three pixels each.
  adb shell settings put global hide_error_dialogs 1; adb shell wm size 1170x2532; adb shell wm density 480; adb shell settings put secure navigation_mode 2
  adb shell cmd overlay enable-exclusive --category com.android.internal.systemui.navbar.gestural
  adb reverse tcp:8081 tcp:8081; adb reverse tcp:9099 tcp:9099
  log "phone is up: Android $(adb shell getprop ro.build.version.release | tr -d '\r') in $(adb shell getprop persist.sys.locale | tr -d '\r')"
}
iphone() {
  xcrun simctl list devices available -j > "$out/devices.json"
  local udid; udid=$(node -e '
    const all = Object.entries(JSON.parse(require("fs").readFileSync(process.argv[1])).devices).filter(([os]) => os.includes("iOS")).sort(([a], [b]) => a.localeCompare(b, "en", { numeric: true })).flatMap(([os, some]) => some.map(one => ({ os, ...one }))).reverse()
    console.log((all.find(one => one.name === "iPhone 17e") ?? all.find(one => one.name === "iPhone 16e") ?? all[0]).udid)' "$out/devices.json")
  local rules="$HOME/Library/Developer/CoreSimulator/Devices/$udid/data/Library/Preferences"; mkdir -p "$rules"
  /usr/libexec/PlistBuddy -c "Add :com.apple.CoreSimulator.CoreSimulatorBridge-->exp string host.exp.Exponent" "$rules/com.apple.launchservices.schemeapproval.plist" > "$out/rules.txt" 2>&1
  xcrun simctl boot "$udid"; xcrun simctl bootstatus "$udid" > "$out/boot.txt" 2>&1; log "phone is up: $?"
}
log "begins"
if [ "$(uname)" = Darwin ]; then phone=ios; make=iphone; else
  phone=android; make=android
  # The tool that makes the emulator follows XDG_CONFIG_HOME, and the emulator does not.
  export ANDROID_AVD_HOME="$HOME/.android/avd" PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$PATH"; mkdir -p "$ANDROID_AVD_HOME"
fi
cp -R run/app/. $app/
( within 700 node run/pages.rn.ts $app/pages $PAGES > "$out/written.txt" 2>&1; log "written: $?" ) & written=$!
( cd $app && within 300 npm install --no-audit --no-fund --legacy-peer-deps > "$out/npm.txt" 2>&1; log "packages: $?" ) & packages=$!
( cd /tmp/go && within 300 npx --yes expo-go@0.2.0 download $phone 58 > "$out/go.txt" 2>&1; log "Expo Go: $? $(ls /tmp/go | tr '\n' ' ')" ) & go=$!
within 600 $make & up=$!
wait $written $packages
for page in $PAGES; do
  mkdir -p "$out/$page"; ( cd $app/pages/$page && rm -f entry.tsx faces.css && cp *.tsx *.ts was.json over.json was.390.webp lost.txt "$out/$page/" 2>/dev/null )
  perl -pi -e "s#'\.\./fonts/#'./fonts/#" $app/pages/$page/theme.tsx
done
node "$engine/node_modules/typescript/bin/tsc" -p $app > "$out/types.txt" 2>&1; log "types: $? $(grep -c 'error TS' "$out/types.txt")"
# Its own name for a view goes where the page can read it.
perl -pi -e "s#from 'react-native'#from '../../kit'# if /^import .*ScrollView/" $app/pages/*/*Screen.tsx; perl -pi -e "s#\btestID\b#nativeID#g" $app/pages/*/*.tsx
PAGES=$(for page in $PAGES; do [ -f $app/pages/$page/was.json ] && echo $page; done | tr '\n' ' '); log "pages: $PAGES"
node -e '
  const { readdirSync } = require("fs"), names = process.argv.slice(1), at = n => readdirSync(`/tmp/app/pages/${n}`).find(f => f.endsWith("Screen.tsx")).slice(0, -4)
  console.log(names.map((n, i) => `import { ${at(n)} } from "./pages/${n}/${at(n)}"\nimport { fontFiles as f${i} } from "./pages/${n}/theme"`).join("\n"))
  console.log(`export const pages: Record<string, { Screen: () => any; fontFiles: Record<string, number> }> = { ${names.map((n, i) => `"${n}": { Screen: ${at(n)}, fontFiles: f${i} }`).join(", ")} }`)' $PAGES > $app/pages.ts
( cd $app && CI=1 EXPO_NO_TELEMETRY=1 EXPO_NO_TYPESCRIPT_SETUP=1 EXPO_NO_DEPENDENCY_VALIDATION=1 nohup npx expo start --no-dev --port 8081 --localhost > "$out/metro.txt" 2>&1 & )
for n in $(seq 60); do curl -sf http://127.0.0.1:8081/status > /dev/null && break; sleep 1; done; log "metro is up after ${n}s"
curl -s -H "expo-platform: $phone" -H "accept: application/expo+json,application/json" http://127.0.0.1:8081/ > "$out/manifest.json"
code=$(node -e 'try { console.log(JSON.parse(require("fs").readFileSync(process.argv[1])).launchAsset.url) } catch (e) { console.log("") }' "$out/manifest.json")
[ -n "$code" ] && { within 240 curl -s "$code" -o /tmp/code.js; log "code: $? $(wc -c < /tmp/code.js) bytes"; head -c 600 /tmp/code.js > "$out/code.head.txt"; }
wait $go $up
if [ $phone = ios ]; then it=$(find /tmp/go -maxdepth 2 -name '*.app' | head -1); within 200 xcrun simctl install booted "$it"; else within 200 adb install -g "$(ls /tmp/go/*.apk | head -1)" > "$out/installed.txt" 2>&1; fi; log "installed: $?"
within 1200 node run/control.mjs "$out" $PAGES; log "shown"
for page in $PAGES; do
  node run/compare.mjs "$out/$page" > "$out/$page/compared.txt" 2>&1
  for one in "$out/$page"/*.png; do [ -f "$one" ] || continue; if [ $phone = ios ]; then sips -s format jpeg -s formatOptions 85 "$one" --out "${one%.png}.jpg" > /dev/null && rm "$one"; elif command -v convert > /dev/null; then convert "$one" -quality 85 "${one%.png}.jpg" && rm "$one"; fi; done
done
[ $phone = ios ] || adb pull /data/anr "$out/anr" > /dev/null 2>&1; [ $phone = ios ] || adb logcat -d -t 3000 2>/dev/null | grep -i -E "ReactNative|exponent|AndroidRuntime" | tail -200 > "$out/phone.log"
log "ended"
head -c 3000 "$out/types.txt"; tail -c 1500 "$out/metro.txt"
for page in $PAGES; do echo "=== $page"; cat "$out/$page/compared.txt"; done
exit 0
