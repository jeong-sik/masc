#!/bin/bash
# The example pages as Jetpack Compose on an emulator of Android: each as the module that a release is, all of them in one app.
set -uo pipefail
out="$1"; app=/tmp/app; engine="$PWD"; mkdir -p "$out" $app/pages
PAGES="${PAGES:-$(cat run/pages 2>/dev/null || echo order-desk odd-parts list-marks oven-note desk photos tasteful-bakery tasteful-brand tasteful-energy tasteful-incident tasteful-pills tasteful-pricing tasteful-essay tasteful-poster plain-essay plain-bakery plain-energy)}"
API="$(cat run/api 2>/dev/null || echo 36)"
within() { local most="$1"; shift; "$@" & local it=$!; ( sleep "$most"; kill -9 "$it" 2>/dev/null && echo "$(date +%T) stopped after ${most}s: $*" >> "$out/steps.txt" ) > /dev/null 2>&1 & local dog=$!; wait "$it"; local how=$?; kill "$dog" 2>/dev/null; return $how; }
log() { echo "$(date +%T) $*" | tee -a "$out/steps.txt"; }
sdk="$ANDROID_HOME" bin="$ANDROID_HOME/cmdline-tools/latest/bin"
export ANDROID_AVD_HOME="$HOME/.android/avd" PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$PATH" JAVA_HOME="${JAVA_HOME_21_X64:-$JAVA_HOME}"; mkdir -p "$ANDROID_AVD_HOME"
phone() {
  local kind=google_apis; [ "$API" -ge 28 ] || kind=default
  local image="system-images;android-$API;$kind;x86_64"
  sudo chmod 666 /dev/kvm
  "$bin/sdkmanager" emulator "$image" > "$out/sdk.txt" 2>&1; log "system image $image: $?"
  echo no | "$bin/avdmanager" create avd -n phone -k "$image" -d pixel_7 > "$out/avd.txt" 2>&1; log "phone made: $?"
  nohup "$sdk/emulator/emulator" -avd phone -no-window -no-audio -no-boot-anim -no-snapshot -gpu swiftshader_indirect -memory 4096 -cores 4 -change-locale ko-KR > "$out/emulator.txt" 2>&1 &
  # Once it is up it takes the language, for which it starts over: it is ready when it has been for a while.
  adb wait-for-device; local well=0 since=$SECONDS
  until [ $well -ge 6 ] || [ $((SECONDS - since)) -gt 420 ]; do
    if [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] && [ "$(adb shell getprop persist.sys.locale 2>/dev/null | tr -d '\r')" = ko-KR ] && adb shell pm path android > /dev/null 2>&1; then well=$((well + 1)); else well=0; fi
    sleep 2
  done
  # As many points as the drawing has, three pixels each.
  adb shell settings put global hide_error_dialogs 1; adb shell wm size 1170x2532; adb shell wm density 480; adb shell settings put secure navigation_mode 2
  adb shell cmd overlay enable-exclusive --category com.android.internal.systemui.navbar.gestural
  adb reverse tcp:9099 tcp:9099
  log "phone is up: Android $(adb shell getprop ro.build.version.release | tr -d '\r') in $(adb shell getprop persist.sys.locale | tr -d '\r')"
}
log "begins"
yes | "$bin/sdkmanager" --licenses > /dev/null 2>&1
cp -R run/app/. $app/
( within 700 node run/pages.compose.ts $app/pages $PAGES > "$out/written.txt" 2>&1; log "written: $?" ) & written=$!
( within 200 curl -sSL -o /tmp/gradle.zip https://services.gradle.org/distributions/gradle-9.9.4-bin.zip && unzip -q -d /tmp /tmp/gradle.zip; log "Gradle: $?" ) & tool=$!
( within 300 "$bin/sdkmanager" "platforms;android-37.1" "build-tools;36.0.0" > "$out/platform.txt" 2>&1; log "platform: $?" ) & platform=$!
within 900 phone & up=$!
wait $written $tool $platform
cat "$out/written.txt" | tail -20
for page in $PAGES; do mkdir -p "$out/$page"; ( cd $app/pages/$page 2>/dev/null && cp -R compose build.gradle.kts screen.json was.json words.json was.390.webp lost.txt "$out/$page/" ); done
gradle() { /tmp/gradle-9.9.4/bin/gradle --console=plain --warning-mode=all -p $app "$@"; }
# All of them first, so that one that does not compile tells of itself alone.
: > $app/shown.txt; mkdir -p $app/app/src/main/kotlin; printf 'package design.check.app\nval pages = emptyMap<String, Page>()\n' > $app/app/src/main/kotlin/Pages.kt
within 1300 gradle $(for page in $PAGES; do [ -f $app/pages/$page/build.gradle.kts ] && echo ":$page:compileDebugKotlin"; done) --continue > "$out/compiled.txt" 2>&1; log "compiled: $?"
grep -oE "Execution failed for task ':[^']+" "$out/compiled.txt" | sort -u | tee "$out/failed.txt"
GOOD=$(for page in $PAGES; do [ -f $app/pages/$page/was.json ] && ! grep -q "':$page:" "$out/failed.txt" && echo $page; done); log "compile: $(echo $GOOD)"
echo "$GOOD" > $app/shown.txt
node -e '
  const { readFileSync, readdirSync, writeFileSync } = require("fs"), at = n => { const file = readdirSync(`/tmp/app/pages/${n}/compose`).find(f => f.endsWith("Screen.kt")); return `${/^package (.+)$/m.exec(readFileSync(`/tmp/app/pages/${n}/compose/${file}`, "utf8"))[1]}.${file.slice(0, -9)}` }
  writeFileSync("/tmp/app/app/src/main/kotlin/Pages.kt", `package design.check.app\n\nimport androidx.compose.ui.graphics.Color\n\nval pages = mapOf(\n${process.argv.slice(1).map(n => `    "${n}" to Page(Color(0xFF${JSON.parse(readFileSync(`/tmp/app/pages/${n}/screen.json`, "utf8")).ground.slice(1, 7)}), { ${at(n)}Screen() }, { ${at(n)}Content(it) }),`).join("\n")}\n)\n`)' $GOOD
within 900 gradle :app:assembleDebug > "$out/assembled.txt" 2>&1; log "app: $?"
wait $up
apk=$app/app/build/outputs/apk/debug/app-debug.apk
[ -f $apk ] || { log "no app"; tail -40 "$out/assembled.txt"; exit 0; }
unzip -l $apk | grep -E "assets/" > "$out/assets.txt"; ls -l $apk
within 200 adb install -g $apk > "$out/installed.txt" 2>&1; log "installed: $?"
adb logcat -c
within 1100 node run/control.mjs "$out" $GOOD; log "shown"
for page in $GOOD; do
  node run/compare.mjs "$out/$page" > "$out/$page/compared.txt" 2>&1
  for one in "$out/$page"/*.png; do [ -f "$one" ] && command -v convert > /dev/null && convert "$one" -quality 85 "${one%.png}.jpg" && rm "$one"; done
done
adb logcat -b crash -d 2>/dev/null | head -400 > "$out/crash.log"
adb logcat -d 2>/dev/null | grep -E "design.check|StrictMode" | tail -300 > "$out/phone.log"
# An app that goes out is built with more checks than one that is tried.
[ -f run/release ] && { within 900 gradle :app:assembleRelease > "$out/release.txt" 2>&1; log "app that goes out: $?"; }
log "ended"
grep -E "^(e|w): |Problem found" "$out/compiled.txt" | sed "s#file:///tmp/app/pages/##" | sort -u | head -80
for page in $GOOD; do echo "=== $page"; head -14 "$out/$page/compared.txt"; done
exit 0
