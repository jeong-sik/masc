#!/bin/bash
# Taps fields of the pages in run/pages in apps on a phone, and says whether somebody sees them above the keyboard:
# as Jetpack Compose and React Native on an emulator of Android, as SwiftUI and React Native on a simulator of the iPhone.
set -uo pipefail
out="$1"; app=/tmp/app; engine="$PWD"; mkdir -p "$out" $app /tmp/go
PAGES="$(cd run/pages && ls *.html | sed 's/\.html$//' | tr '\n' ' ')"
fetched() { local n; for n in 1 2 3; do "$@" > "$out/built.txt" 2>&1 && return 0; local how=$?; grep -qE "was not found in any of the following sources|Could not (resolve|GET|download)|Read timed out|status code 5[0-9][0-9]" "$out/built.txt" || return $how; echo "$(date +%T) the portal did not answer, $n" >> "$out/steps.txt"; sleep $((n * 20)); done; return 1; }
within() { local most="$1"; shift; "$@" & local it=$!; ( sleep "$most"; kill -9 "$it" 2>/dev/null && echo "$(date +%T) stopped after ${most}s: $*" >> "$out/steps.txt" ) > /dev/null 2>&1 & local dog=$!; wait "$it"; local how=$?; kill "$dog" 2>/dev/null; return $how; }
log() { echo "$(date +%T) $*" | tee -a "$out/steps.txt"; }
named() { node -e 'console.log(process.argv[1].split("-").map(w => w[0].toUpperCase() + w.slice(1)).join(""))' "$1"; }
android() {
  local sdk="$ANDROID_HOME" bin="$ANDROID_HOME/cmdline-tools/latest/bin" image="system-images;android-36;google_apis;x86_64"
  sudo chmod 666 /dev/kvm
  yes | "$bin/sdkmanager" --licenses > /dev/null 2>&1
  "$bin/sdkmanager" emulator "$image" "platforms;android-37.1" "build-tools;36.0.0" > "$out/sdk.txt" 2>&1; log "system image and platform: $?"
  echo no | "$bin/avdmanager" create avd -n phone -k "$image" -d pixel_7 > "$out/avd.txt" 2>&1; log "phone made: $?"
  nohup "$sdk/emulator/emulator" -avd phone -no-window -no-audio -no-boot-anim -no-snapshot -gpu swiftshader_indirect -memory 4096 -cores 4 > "$out/emulator.txt" 2>&1 &
  adb wait-for-device; local well=0 since=$SECONDS
  until [ $well -ge 6 ] || [ $((SECONDS - since)) -gt 420 ]; do
    if [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] && adb shell pm path android > /dev/null 2>&1; then well=$((well + 1)); else well=0; fi
    sleep 2
  done
  adb shell settings put global hide_error_dialogs 1; adb shell wm size 1170x2532; adb shell wm density 480; adb shell settings put secure navigation_mode 2
  adb shell cmd overlay enable-exclusive --category com.android.internal.systemui.navbar.gestural
  adb shell settings put secure show_ime_with_hard_keyboard 1
  for one in window_animation_scale transition_animation_scale animator_duration_scale; do adb shell settings put global $one 0; done
  adb reverse tcp:8081 tcp:8081; adb reverse tcp:9099 tcp:9099
  log "phone is up: Android $(adb shell getprop ro.build.version.release | tr -d '\r')"
}
# Whoever builds has to know the phone before it is up.
picked() {
  if [ -f run/old ]; then
    local old how turn runtime; old=$(cat run/old)
    for turn in 1 2 3 4 5; do
      within 120 xcrun simctl list runtimes > /dev/null 2>&1
      within 1200 xcodebuild -downloadPlatform iOS -buildVersion "$old" >> "$out/platform.txt" 2>&1; how=$?; log "iOS $old: $how"; [ $how -eq 0 ] && break; sleep 20
    done
    runtime=$(xcrun simctl list runtimes | grep "iOS $old" | grep -o 'com.apple.CoreSimulator.SimRuntime[^ ]*' | head -1); log "$runtime"
    within 1200 xcrun simctl runtime dyld_shared_cache update "$runtime" >> "$out/cache.txt" 2>&1; log "cache asked for: $?"
    sleep 10; for turn in $(seq 1 120); do pgrep -f update_dyld_sim_shared_cache > /dev/null || break; sleep 5; done
    xcrun simctl create Old com.apple.CoreSimulator.SimDeviceType.iPhone-16e "$runtime" > /tmp/udid; log "phone: $(cat /tmp/udid)"
    return
  fi
  within 300 xcrun simctl list devices available -j > "$out/devices.json"
  node -e '
    const all = Object.entries(JSON.parse(require("fs").readFileSync(process.argv[1])).devices).filter(([os]) => os.includes("iOS")).sort(([a], [b]) => a.localeCompare(b, "en", { numeric: true })).flatMap(([os, some]) => some.map(one => ({ os, ...one }))).reverse()
    console.log((all.find(one => one.name === "iPhone 17e") ?? all.find(one => one.name === "iPhone 16e") ?? all[0]).udid)' "$out/devices.json" > /tmp/udid
  log "phone: $(cat /tmp/udid)"
}
iphone() {
  local udid; udid=$(cat /tmp/udid); local rules="$HOME/Library/Developer/CoreSimulator/Devices/$udid/data/Library/Preferences"; mkdir -p "$rules"
  /usr/libexec/PlistBuddy -c "Add :com.apple.CoreSimulator.CoreSimulatorBridge-->exp string host.exp.Exponent" "$rules/com.apple.launchservices.schemeapproval.plist" > "$out/rules.txt" 2>&1
  defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool false
  within 400 xcrun simctl boot "$udid"; within 400 xcrun simctl bootstatus "$udid" > "$out/boot.txt" 2>&1; log "phone is up: $?"
}
metro() {
  mkdir -p $app/pages; for page in $PAGES; do cp -R /tmp/released/$page $app/pages/$page; done
  node "$engine/node_modules/typescript/bin/tsc" -p $app > "$out/types.txt" 2>&1; log "types: $? $(grep -c 'error TS' "$out/types.txt")"; head -20 "$out/types.txt"
  : > $app/pages.ts; local n=0 all=""
  for page in $PAGES; do local t; t=$(named $page); echo "import { ${t}Screen } from './pages/$page/react-native/${t}Screen'" >> $app/pages.ts; echo "import { fontFiles as f$n } from './pages/$page/react-native/theme'" >> $app/pages.ts; all="$all '$page': { Screen: ${t}Screen, fontFiles: f$n },"; n=$((n + 1)); done
  echo "export const pages: Record<string, { Screen: () => any; fontFiles: Record<string, number> }> = {$all }" >> $app/pages.ts
  ( cd $app && CI=1 EXPO_NO_TELEMETRY=1 EXPO_NO_TYPESCRIPT_SETUP=1 EXPO_NO_DEPENDENCY_VALIDATION=1 nohup npx expo start --no-dev --port 8081 --localhost > "$out/metro.txt" 2>&1 & )
  for n in $(seq 60); do curl -sf http://127.0.0.1:8081/status > /dev/null && break; sleep 1; done; log "metro is up after ${n}s"
  curl -s -H "expo-platform: $1" -H "accept: application/expo+json,application/json" http://127.0.0.1:8081/ > "$out/manifest.json"
  local code; code=$(node -e 'try { console.log(JSON.parse(require("fs").readFileSync(process.argv[1])).launchAsset.url) } catch { console.log("") }' "$out/manifest.json")
  [ -n "$code" ] && { within 240 curl -s "$code" -o /tmp/code.js; log "code: $? $(wc -c < /tmp/code.js) bytes"; }
}
log "begins"
if [ "$(uname)" = Darwin ]; then phone=ios; make=iphone; else
  phone=android; make=android
  export ANDROID_AVD_HOME="$HOME/.android/avd" PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$PATH" JAVA_HOME="${JAVA_HOME_21_X64:-$JAVA_HOME}"; mkdir -p "$ANDROID_AVD_HOME"
fi
released() { within 500 node --test run/release.ts > "$out/released.txt" 2>&1; log "released: $?"; { within 70 node run/turns.ts "$out/turns.json" || within 70 node run/turns.ts "$out/turns.json"; } > "$out/turns.txt" 2>&1; log "turns: $? $(tail -1 "$out/turns.txt" | cut -c1-200)"; }
[ $phone = ios ] && released
tools() {
  local n; for n in 1 2 3; do HOMEBREW_NO_AUTO_UPDATE=1 within 240 brew install xcodegen >> "$out/brew.txt" 2>&1; command -v xcodegen > /dev/null && break; sleep 5; done; log "xcodegen: $(command -v xcodegen)"
}
[ $phone = android ] && { ( within 200 curl -fsSL --retry 6 --retry-all-errors -o /tmp/gradle.zip https://services.gradle.org/distributions/gradle-9.9.4-bin.zip && unzip -q -d /tmp /tmp/gradle.zip; log "Gradle: $?" ) & tool=$!; }
if [ $phone = ios ]; then picked; tools; tool=; fi
within 900 $make & up=$!
[ $phone = ios ] || released
grep -E "lost|missing|files" "$out/released.txt" | cut -c1-260
for page in $PAGES; do mkdir -p "$out/$page"; cp /tmp/released/$page.390.webp "$out/$page/was.webp"; cp -R /tmp/released/$page/react-native /tmp/released/$page/compose /tmp/released/$page/swift "$out/$page/" 2>/dev/null; done
node run/heard.mjs /tmp/released > "$out/heard-by.txt" 2>&1; log "links that say so: $(cat "$out/heard-by.txt")"
if [ $phone = android ]; then
  cd /tmp/released || exit 1; cp -R "$engine/run/compose" /tmp/compose
  : > /tmp/compose/shown.txt; for page in $PAGES; do echo $page >> /tmp/compose/shown.txt; done
  { echo "package design.check.app"; echo; for page in $PAGES; do p=$(sed -n 's/^package //p' /tmp/released/$page/compose/$(named $page)Screen.kt); echo "import $p.$(named $page)Screen"; done; echo; echo "val pages = mapOf<String, @androidx.compose.runtime.Composable () -> Unit>("; for page in $PAGES; do echo "    \"$page\" to { $(named $page)Screen() },"; done; echo ")"; } > /tmp/compose/app/src/main/kotlin/Pages.kt
  wait $tool $up
  fetched within 1300 /tmp/gradle-9.9.4/bin/gradle --console=plain -p /tmp/compose :app:assembleDebug; log "Compose app: $?"
  grep -E "^(e|w): |What went wrong|error:" "$out/built.txt" | sort -u | head -20
  cd "$engine" || exit 1
  within 200 adb install -g /tmp/compose/app/build/outputs/apk/debug/app-debug.apk > "$out/installed.txt" 2>&1; log "Compose app is on the phone: $?"
  within 200 adb install -g "$(ls /tmp/go/*.apk | head -1)" >> "$out/installed.txt" 2>&1; log "Expo Go is on the phone: $?"
  within 700 node run/typing.mjs "$out" compose; log "typed in Compose: $?"
  within 900 node run/typing.mjs "$out" react-native; log "typed in React Native: $?"
  adb logcat -b crash -d 2>/dev/null | head -200 > "$out/crash.log"
else
  cp -R run/swift /tmp/typing; mkdir -p /tmp/typing/tests; cd /tmp/typing || exit 1
  { echo "name: Typing"; echo "options: { bundleIdPrefix: design.try }"; echo "packages:"; for page in $PAGES; do echo "  $(named $page)Design: { path: ../released/$page }"; done
    echo "targets:"; echo "  Typing:"; echo "    type: application"; echo "    platform: iOS"; echo '    deploymentTarget: "18.0"'; echo "    sources: [app]"; echo "    dependencies:"; for page in $PAGES; do echo "      - package: $(named $page)Design"; done
    cat rest.yml; } > project.yml
  { echo "import SwiftUI"; for page in $PAGES; do echo "import $(named $page)Design"; done; echo; echo "struct Pages: View {"; echo "  let name: String"; echo "  @ViewBuilder var body: some View {"; echo "    switch name {"; for page in $PAGES; do echo "    case \"$page\": $(named $page)Screen()"; done; echo "    case \"colours\": Colours()"; echo "    default: Text(name)"; echo "    }"; echo "  }"; echo "}"; } > app/Pages.swift
  xcodegen generate > "$out/xcodegen.txt" 2>&1; log "project: $?"; udid=$(cat /tmp/udid)
  within 900 xcodebuild -project Typing.xcodeproj -scheme Typing -destination "id=$udid" -derivedDataPath /tmp/built CODE_SIGNING_ALLOWED=NO build-for-testing > "$out/built.txt" 2>&1; log "SwiftUI app: $?"
  grep -nE "error:" "$out/built.txt" | sort -u | head -20
  pressed() {
    within 1500 xcodebuild -project Typing.xcodeproj -scheme Typing -destination "id=$1" -derivedDataPath /tmp/built CODE_SIGNING_ALLOWED=NO test-without-building > "$out/tested.$2.txt" 2>&1; log "pressed on iOS $2: $?"
    grep -E "error:|Test Case|Executed" "$out/tested.$2.txt" | cut -c1-300 | head -40
    sed "s/^/$2 /" "$out/typed.txt" >> "$out/typed.all.txt"; mv "$out/typed.txt" "$out/typed.$2.txt"; mv "$out/tree.txt" "$out/tree.$2.txt"
    local one; for one in "$out"/links/swiftui.*.png; do mv "$one" "${one/swiftui./$2.}"; done
  }
  wait $up; pressed "$udid" "$(cat run/old 2>/dev/null || cat "$engine/run/old" 2>/dev/null || echo 26)"
  for one in "$out"/*/*.png; do [ -f "$one" ] && sips -s format jpeg -s formatOptions 85 -Z 1200 "$one" --out "${one%.png}.jpg" > /dev/null && rm "$one"; done
fi
log "ended"
[ $phone = ios ] && mv "$out/typed.all.txt" "$out/typed.txt"
cat "$out/typed.txt"
exit 0
