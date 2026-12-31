#!/bin/bash
# The page in touched.html as a module of an app for Android, on an emulator that touches everything that one can tick.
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
app=/tmp/app; API=36; sdk="$ANDROID_HOME" bin="$ANDROID_HOME/cmdline-tools/latest/bin"
export ANDROID_AVD_HOME="$HOME/.android/avd" PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$PATH" JAVA_HOME="${JAVA_HOME_21_X64:-$JAVA_HOME}"; mkdir -p "$ANDROID_AVD_HOME" $app
phone() {
  local image="system-images;android-$API;google_apis;x86_64"
  sudo chmod 666 /dev/kvm
  "$bin/sdkmanager" emulator "$image" > "$out/sdk.txt" 2>&1; log "system image $image: $?"
  echo no | "$bin/avdmanager" create avd -n phone -k "$image" -d pixel_7 > "$out/avd.txt" 2>&1; log "phone made: $?"
  nohup "$sdk/emulator/emulator" -avd phone -no-window -no-audio -no-boot-anim -no-snapshot -gpu swiftshader_indirect -memory 4096 -cores 4 > "$out/emulator.txt" 2>&1 &
  adb wait-for-device; local well=0 since=$SECONDS
  until [ $well -ge 6 ] || [ $((SECONDS - since)) -gt 420 ]; do
    if [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] && adb shell pm path android > /dev/null 2>&1; then well=$((well + 1)); else well=0; fi
    sleep 2
  done
  adb shell settings put global hide_error_dialogs 1; adb shell wm size 1170x2532; adb shell wm density 480
  for one in window_animation_scale transition_animation_scale animator_duration_scale; do adb shell settings put global $one 0; done
  log "phone is up: Android $(adb shell getprop ro.build.version.release | tr -d '\r')"
}
yes | "$bin/sdkmanager" --licenses > /dev/null 2>&1
( within 200 curl -sSL -o /tmp/gradle.zip https://services.gradle.org/distributions/gradle-9.9.4-bin.zip && unzip -q -d /tmp /tmp/gradle.zip; log "Gradle: $?" ) & tool=$!
( within 300 "$bin/sdkmanager" "platforms;android-37.1" "build-tools;36.0.0" > "$out/platform.txt" 2>&1; log "platform: $?" ) & platform=$!
within 900 phone & up=$!
made
cp -R run/app/. $app/; mkdir -p $app/app/src/androidTest/assets; cp "$out/turns.json" $app/app/src/androidTest/assets/ || log "no turns for the test"
wait $tool $platform
gradle() { /tmp/gradle-9.9.4/bin/gradle --console=plain -p $app "$@"; }
within 1300 gradle :app:assembleDebug :app:assembleDebugAndroidTest > "$out/built.txt" 2>&1; log "built: $?"
grep -E "^(e|w): |What went wrong|error:" "$out/built.txt" | sort -u | head -30
wait $up; adb logcat -c
within 900 gradle :app:connectedDebugAndroidTest > "$out/tested.txt" 2>&1; log "tested: $?"
adb logcat -d -s touched:I | sed -n 's/.*touched *: //p' | tee "$out/touched.txt"
for one in begins ends; do adb pull /data/local/tmp/$one.png "$out/$one.png" > /dev/null 2>&1; log "picture $one: $?"; done
adb logcat -b crash -d 2>/dev/null | head -200 > "$out/crash.log"
find $app/app/build -name 'TEST-*.xml' -exec cp {} "$out/" \; ; tail -30 "$out/tested.txt" | cut -c1-300
cp -R /tmp/released/touched/compose "$out/release"
log "ended"
