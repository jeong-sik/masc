#!/bin/bash
# What the window says for Android, done as it says in the app that Android Studio makes for an empty activity, and shown by an emulator.
. run/common.sh; app=/tmp/android; API=36; sdk="$ANDROID_HOME" bin="$ANDROID_HOME/cmdline-tools/latest/bin"
export ANDROID_AVD_HOME="$HOME/.android/avd" PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$PATH" JAVA_HOME="${JAVA_HOME_21_X64:-$JAVA_HOME}"; mkdir -p "$ANDROID_AVD_HOME"
log "begins"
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
  adb shell settings put global hide_error_dialogs 1; adb shell wm size 1170x2532; adb shell wm density 480; adb shell settings put secure show_ime_with_hard_keyboard 1
  log "phone is up: Android $(adb shell getprop ro.build.version.release | tr -d '\r')"
}
yes | "$bin/sdkmanager" --licenses > /dev/null 2>&1
( within 200 curl -sSL -o /tmp/gradle.zip https://services.gradle.org/distributions/gradle-9.9.4-bin.zip && unzip -q -d /tmp /tmp/gradle.zip; log "Gradle: $?" ) & tool=$!
( within 300 "$bin/sdkmanager" "platforms;android-37.1" "build-tools;36.0.0" > "$out/platform.txt" 2>&1; log "platform: $?" ) & platform=$!
within 900 phone & up=$!
made; cp -R run/android $app; follow compose $app || exit 1
wait $tool $platform
within 1300 /tmp/gradle-9.9.4/bin/gradle --console=plain -p $app :app:assembleDebug > "$out/android.built.txt" 2>&1; log "builds: $?"
grep -E "^(e|w): |What went wrong|error:|BUILD" "$out/android.built.txt" | sort -u | head -30
wait $up; adb install -r $app/app/build/outputs/apk/debug/app-debug.apk > "$out/installed.txt" 2>&1; log "installed: $?"
adb shell am start -W -n com.example.myapplication/.MainActivity > "$out/started.txt" 2>&1; sleep 8
adb exec-out screencap -p > "$out/android.png"; log "picture: $?"
# Whoever taps the field sees it over the keyboard.
adb shell uiautomator dump /sdcard/w.xml > /dev/null 2>&1; adb shell cat /sdcard/w.xml > "$out/window.xml"
where=$(grep -oE '<node[^>]*class="android.widget.EditText"[^>]*' "$out/window.xml" | head -1 | grep -oE 'bounds="\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]"' | grep -oE '[0-9]+' | tr '\n' ' '); set -- $where; log "field at: $where"
[ $# = 4 ] && { adb shell input tap $((($1 + $3) / 2)) $((($2 + $4) / 2)); sleep 5; adb exec-out screencap -p > "$out/android.typed.png"; }
adb logcat -b crash -d 2>/dev/null | head -100 > "$out/crash.txt"
log "ended"; exit 0
