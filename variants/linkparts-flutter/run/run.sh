#!/bin/bash
# Taps fields of the pages in run/pages in apps on a phone, and says whether somebody sees them above the keyboard:
# as widgets of Flutter on an emulator of Android.
set -uo pipefail
out="$1"; app=/tmp/app; engine="$PWD"; mkdir -p "$out"; FLUTTER="${FLUTTER:-3.50.4}"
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
sdk() {
  curl -sSL "https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_$FLUTTER-stable.tar.xz" | tar -xJ -C /tmp
  git config --global --add safe.directory /tmp/flutter; flutter config --no-analytics; flutter --version
  flutter create --platforms android --org design.check --project-name app $app && rm -rf $app/test $app/lib/main.dart && cp -R run/app/. $app/
}
log "begins"
export ANDROID_AVD_HOME="$HOME/.android/avd" PATH="/tmp/flutter/bin:$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$PATH" JAVA_HOME="${JAVA_HOME_21_X64:-$JAVA_HOME}" CI=true; mkdir -p "$ANDROID_AVD_HOME"
( within 700 sdk > "$out/sdk-of-flutter.txt" 2>&1; log "Flutter: $? $(grep -m1 -E '^Flutter ' "$out/sdk-of-flutter.txt")" ) & tool=$!
within 900 android & up=$!
within 240 node --test run/release.ts > "$out/released.txt" 2>&1; log "released: $?"
{ within 70 node run/turns.ts "$out/turns.json" || within 70 node run/turns.ts "$out/turns.json"; } > "$out/turns.txt" 2>&1; log "turns: $? $(tail -1 "$out/turns.txt" | cut -c1-200)"
grep -E "lost|missing|files" "$out/released.txt" | cut -c1-260
wait $tool
for page in $PAGES; do mkdir -p "$out/$page"; cp /tmp/released/$page.390.webp "$out/$page/was.webp"; mkdir -p "$out/$page/flutter"; cp -R /tmp/released/$page/pubspec.yaml /tmp/released/$page/lib "$out/$page/flutter/"; done
node run/heard.mjs /tmp/released > "$out/heard-by.txt" 2>&1; log "links that say so: $(cat "$out/heard-by.txt")"
packed() { sed -n 's/^name: //p' /tmp/released/$1/pubspec.yaml; }
{ echo 'name: app'; echo 'publish_to: none'; echo 'version: 1.0.0+1'; echo 'environment:'; echo '  sdk: ^3.13.0'; echo 'dependencies:'; echo '  flutter:'; echo '    sdk: flutter'; echo '  material_ui: ^1.14.0'
  for page in $PAGES; do printf '  %s:\n    path: /tmp/released/%s\n' "$(packed $page)" "$page"; done
  echo 'dev_dependencies:'; echo '  flutter_test:'; echo '    sdk: flutter'
  echo 'flutter:'; echo '  uses-material-design: false'; } > $app/pubspec.yaml
{ echo "import 'package:flutter/widgets.dart';"; for page in $PAGES; do p=$(packed $page); echo "import 'package:$p/$p.dart' as $p;"; done; echo; echo 'const pages = <String, Widget>{'; for page in $PAGES; do echo "  '$page': $(packed $page).$(named $page)Screen(),"; done; echo '};'; } > $app/lib/pages.dart
( cd $app && within 300 flutter pub get > "$out/packages.txt" 2>&1 ); log "packages: $?"; tail -3 "$out/packages.txt"
( cd $app && within 400 flutter analyze --no-pub --no-fatal-infos --no-fatal-warnings > "$out/analyzed.txt" 2>&1 ); log "analyzed: $? $(tail -1 "$out/analyzed.txt")"; grep -E "error •|error -" "$out/analyzed.txt" | head
( cd $app && within 300 flutter test --no-pub > "$out/told.txt" 2>&1 ); log "told: $?"; grep -E "TOLD|flags|label|actions|passed|failed" "$out/told.txt" | cut -c1-200
( cd $app && fetched within 1500 flutter build apk --debug --target-platform android-x64 ); log "app: $?"; tail -5 "$out/built.txt"
id=$(sed -nE 's/.*applicationId = "([^"]+)".*/\1/p' $app/android/app/build.gradle.kts | head -1)
wait $up
within 200 adb install -g $app/build/app/outputs/flutter-apk/app-debug.apk > "$out/installed.txt" 2>&1; log "on the phone: $? $id"
within 900 node run/press.mjs "$out" flutter; log "pressed in Flutter: $?"
adb logcat -b crash -d 2>/dev/null | head -200 > "$out/crash.log"
adb logcat -d -t 2000 2>/dev/null | grep -i -E "flutter|AndroidRuntime" | tail -100 > "$out/phone.log"
log "ended"
cat "$out/typed.txt"
exit 0
