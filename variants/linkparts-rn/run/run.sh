#!/bin/bash
# Taps fields of the pages in run/pages in apps on a phone, and says whether somebody sees them above the keyboard:
# as an app of React Native that is built as people ship one, on an emulator of Android.
set -uo pipefail
out="$1"; app=/tmp/app; engine="$PWD"; mkdir -p "$out" $app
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
  for one in window_animation_scale transition_animation_scale animator_duration_scale; do adb shell settings put global $one 1; done
  adb reverse tcp:9099 tcp:9099
  log "phone is up: Android $(adb shell getprop ro.build.version.release | tr -d '\r')"
}
log "begins"
export ANDROID_AVD_HOME="$HOME/.android/avd" PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$PATH" JAVA_HOME="${JAVA_HOME_17_X64:-$JAVA_HOME}" CI=1 EXPO_NO_TELEMETRY=1; mkdir -p "$ANDROID_AVD_HOME"
cp -R run/app/. $app/
( cd $app && within 300 npm install --no-audit --no-fund --legacy-peer-deps > "$out/npm.txt" 2>&1; log "packages: $?" ) & packages=$!
within 300 node --test run/release.ts > "$out/released.txt" 2>&1; log "released: $?"
{ within 70 node run/turns.ts "$out/turns.json" || within 70 node run/turns.ts "$out/turns.json"; } > "$out/turns.txt" 2>&1; log "turns: $? $(tail -1 "$out/turns.txt" | cut -c1-200)"
grep -E "lost|missing|files" "$out/released.txt" | cut -c1-260
mkdir -p $app/pages; for page in $PAGES; do mkdir -p "$out/$page"; cp /tmp/released/$page.390.webp "$out/$page/was.webp"; cp -R /tmp/released/$page/react-native "$out/$page/"; cp -R /tmp/released/$page $app/pages/$page; done
node run/heard.mjs $app/pages > "$out/heard-by.txt" 2>&1; log "links that say so: $(cat "$out/heard-by.txt")"
: > $app/pages.ts; n=0; all=""
for page in $PAGES; do t=$(named $page); echo "import { ${t}Screen } from './pages/$page/react-native/${t}Screen'" >> $app/pages.ts; echo "import { fontFiles as f$n } from './pages/$page/react-native/theme'" >> $app/pages.ts; all="$all '$page': { Screen: ${t}Screen, fontFiles: f$n },"; n=$((n + 1)); done
echo "export const pages: Record<string, { Screen: () => any; fontFiles: Record<string, number> }> = {$all }" >> $app/pages.ts
wait $packages
( cd $app && within 300 npx expo prebuild --platform android --no-install > "$out/prebuilt.txt" 2>&1 ); log "native project: $?"; tail -3 "$out/prebuilt.txt"
sed -i 's/<application /<application android:usesCleartextTraffic="true" /' $app/android/app/src/main/AndroidManifest.xml; cp $app/android/app/src/main/AndroidManifest.xml "$out/manifest.xml"; cp $(find $app/android/app/src/main/java -name 'MainActivity.kt') "$out/MainActivity.kt.txt"
grep -n -E "windowSoftInputMode|usesCleartext" "$out/manifest.xml" | cut -c1-300
yes | "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" --licenses > /dev/null 2>&1
( cd $app/android && fetched within 1700 ./gradlew --console=plain --no-daemon -PreactNativeArchitectures=x86_64 :app:assembleRelease ); log "app: $?"
grep -E "^(e|w): |What went wrong|error:|FAILED|BUILD" "$out/built.txt" | sort -u | head -20
within 900 android
within 200 adb install -g $app/android/app/build/outputs/apk/release/app-release.apk > "$out/installed.txt" 2>&1; log "on the phone: $?"
within 900 node run/press.mjs "$out" react-native-app; log "pressed in React Native: $?"
adb logcat -b crash -d 2>/dev/null | head -200 > "$out/crash.log"; adb logcat -d -t 3000 2>/dev/null | grep -i -E "ReactNative|AndroidRuntime" | tail -100 > "$out/phone.log"
log "ended"
cat "$out/typed.txt"
exit 0
