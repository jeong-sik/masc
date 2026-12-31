#!/bin/bash
# The example pages as widgets of Flutter on a phone: an emulator of Android on Linux, and a simulator of the iPhone on a Mac.
set -uo pipefail
out="$1"; app=/tmp/app; mkdir -p "$out" $app
FLUTTER="${FLUTTER:-3.50.4}"; PAGES="${PAGES:-$(cat run/pages 2>/dev/null || echo order-desk odd-parts list-marks oven-note desk photos tasteful-bakery tasteful-brand tasteful-energy tasteful-incident tasteful-pills tasteful-pricing tasteful-essay plain-essay plain-energy)}"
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
  # As many points as the drawing has, three pixels each.
  adb shell settings put system font_scale 1.3; adb shell wm size 1170x2532; adb shell wm density 480; adb shell settings put secure navigation_mode 2
  adb shell cmd overlay enable-exclusive --category com.android.internal.systemui.navbar.gestural
  adb reverse tcp:9099 tcp:9099
  log "phone is up: Android $(adb shell getprop ro.build.version.release | tr -d '\r') in $(adb shell getprop persist.sys.locale | tr -d '\r')"
}
iphone() {
  xcrun simctl list devices available -j > "$out/devices.json"
  local udid; udid=$(node -e '
    const all = Object.entries(JSON.parse(require("fs").readFileSync(process.argv[1])).devices).filter(([os]) => os.includes("iOS")).sort(([a], [b]) => a.localeCompare(b, "en", { numeric: true })).flatMap(([os, some]) => some.map(one => ({ os, ...one }))).reverse()
    console.log((all.find(one => one.name === "iPhone 17e") ?? all.find(one => one.name === "iPhone 16e") ?? all[0]).udid)' "$out/devices.json")
  xcrun simctl boot "$udid"; xcrun simctl bootstatus "$udid" > "$out/boot.txt" 2>&1; log "phone is up: $?"
}
log "begins"
if [ "$(uname)" = Darwin ]; then phone=ios; make=iphone; else
  phone=android; make=android
  # The tool that makes the emulator follows XDG_CONFIG_HOME, and the emulator does not.
  export ANDROID_AVD_HOME="$HOME/.android/avd" PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$PATH" JAVA_HOME="${JAVA_HOME_21_X64:-$JAVA_HOME}"; mkdir -p "$ANDROID_AVD_HOME"
fi
export PATH="/tmp/flutter/bin:$PATH" CI=true
sdk() {
  local from=https://storage.googleapis.com/flutter_infra_release/releases/stable
  if [ $phone = ios ]; then curl -sSL -o /tmp/flutter.zip "$from/macos/flutter_macos_arm64_$FLUTTER-stable.zip" && unzip -q -d /tmp /tmp/flutter.zip; else curl -sSL "$from/linux/flutter_linux_$FLUTTER-stable.tar.xz" | tar -xJ -C /tmp; fi
  git config --global --add safe.directory /tmp/flutter; flutter config --no-analytics; flutter --version
  flutter create --platforms $phone --org design.check --project-name app $app && rm -rf $app/test $app/lib/main.dart && cp -R run/app/. $app/
}
( within 700 sdk > "$out/sdk-of-flutter.txt" 2>&1; log "Flutter: $? $(grep -m1 -E '^Flutter ' "$out/sdk-of-flutter.txt")" ) & tool=$!
( within 700 node run/pages.flutter.ts /tmp/pages $PAGES > "$out/written.txt" 2>&1; log "written: $?" ) & written=$!
within 900 $make & up=$!
wait $written $tool
tail -20 "$out/written.txt"; rm -rf $app/pages; cp -R /tmp/pages $app/pages
for page in $PAGES; do mkdir -p "$out/$page"; ( cd $app/pages/$page 2>/dev/null && cp -R lib pubspec.yaml screen.json was.json words.json was.390.webp lost.txt "$out/$page/" ); done
{ echo 'name: app'; echo 'publish_to: none'; echo 'version: 1.0.0+1'; echo 'environment:'; echo '  sdk: ^3.13.0'; echo 'dependencies:'; echo '  flutter:'; echo '    sdk: flutter'; echo '  material_ui: ^1.14.0'; echo '  check:'; echo '    path: check'
  for page in $PAGES; do [ -f $app/pages/$page/package.txt ] && printf '  %s:\n    path: pages/%s\n' "$(cat $app/pages/$page/package.txt)" "$page"; done
  echo 'flutter:'; echo '  uses-material-design: false'; } > $app/pubspec.yaml
( cd $app && within 300 flutter pub get > "$out/packages.txt" 2>&1 ); log "packages: $?"; tail -5 "$out/packages.txt"
( cd $app && within 400 flutter analyze --no-pub --no-fatal-infos --no-fatal-warnings pages > "$out/analyzed.txt" 2>&1 ); log "analyzed: $? $(tail -1 "$out/analyzed.txt")"
GOOD=$(for page in $PAGES; do [ -f $app/pages/$page/was.json ] && ! grep -E "^ *error " "$out/analyzed.txt" | grep -q "pages/$page/" && echo $page; done); log "without an error: $(echo $GOOD)"
node -e '
  const { readFileSync, writeFileSync, readdirSync } = require("fs"), all = process.argv.slice(1).map(name => { const pack = readFileSync(`/tmp/app/pages/${name}/package.txt`, "utf8"), file = readdirSync(`/tmp/app/pages/${name}/lib/src`).find(one => one.endsWith("_screen.dart")); return { name, pack, type: /class (\w+)Screen extends/.exec(readFileSync(`/tmp/app/pages/${name}/lib/src/${file}`, "utf8"))[1], ground: JSON.parse(readFileSync(`/tmp/app/pages/${name}/screen.json`, "utf8")).ground } })
  writeFileSync("/tmp/app/lib/pages.dart", [`import ${JSON.stringify("package:flutter/widgets.dart")};`, ...all.map(({ pack }) => `import "package:${pack}/${pack}.dart" as ${pack};`), "", "class Shown {", "  const Shown(this.ground, this.screen, this.content);", "  final Color ground;", "  final Widget screen;", "  final Widget content;", "}", "", "const pages = <String, Shown>{", ...all.map(({ name, pack, type, ground }) => `  "${name}": Shown(Color(0xFF${ground.slice(1, 7).toUpperCase()}), ${pack}.${type}Screen(), ${pack}.${type}Content()),`), "};", ""].join("\n"))' $GOOD
if [ $phone = ios ]; then ( cd $app && within 1200 flutter build ios --simulator --debug > "$out/built.txt" 2>&1 ); how=$?; it=$app/build/ios/iphonesimulator/Runner.app
  id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' $it/Info.plist 2>/dev/null)
else ( cd $app && within 1500 flutter build apk --debug --target-platform android-x64 > "$out/built.txt" 2>&1 ); how=$?; it=$app/build/app/outputs/flutter-apk/app-debug.apk; id=$(sed -nE 's/.*applicationId = "([^"]+)".*/\1/p' $app/android/app/build.gradle.kts | head -1); fi
log "built: $how, $id"; [ -e "$it" ] || { tail -60 "$out/built.txt"; exit 0; }
sed -i.bak "s/APP = 'design.check.app'/APP = '$id'/" run/control.mjs
wait $up
if [ $phone = ios ]; then within 200 xcrun simctl install booted "$it"; else within 200 adb install -g "$it" > "$out/installed.txt" 2>&1; fi; log "installed: $?"
[ $phone = ios ] || adb logcat -c
within 1200 node run/control.mjs "$out" $GOOD; log "shown"
for page in $GOOD; do
  node run/compare.mjs "$out/$page" > "$out/$page/compared.txt" 2>&1
  for one in "$out/$page"/*.png; do [ -f "$one" ] || continue; if [ $phone = ios ]; then sips -s format jpeg -s formatOptions 85 "$one" --out "${one%.png}.jpg" > /dev/null && rm "$one"; elif command -v convert > /dev/null; then convert "$one" -quality 85 "${one%.png}.jpg" && rm "$one"; fi; done
done
[ $phone = ios ] || adb logcat -d -t 3000 2>/dev/null | grep -i -E "flutter|AndroidRuntime" | tail -200 > "$out/phone.log"
log "ended"
for page in $GOOD; do echo "=== $page"; head -14 "$out/$page/compared.txt"; done
exit 0
