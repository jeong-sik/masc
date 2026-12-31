#!/bin/bash
# What the window says for React Native, done as it says in an app that was made without Expo, and built for Android.
. run/common.sh; export CI=1 EXPO_NO_TELEMETRY=1
log "begins"; made
( cd /tmp && within 400 npx --yes @react-native-community/cli@latest init Bare --version "${RN:-0.88.2}" --skip-git-init --install-pods false > "$out/bare.made.txt" 2>&1 ); log "React Native project: $? $(node -p 'const p = require("/tmp/Bare/package.json"); [p.dependencies.react, p.dependencies["react-native"]].join(" ")')"
tail -5 "$out/bare.made.txt"
follow react-native /tmp/Bare --without-expo || exit 1
( cd /tmp/Bare && git init -q . 2>/dev/null; within 100 npx tsc --noEmit > "$out/bare.types.txt" 2>&1 ); log "types: $?"; tail -5 "$out/bare.types.txt"; grep -E "IPHONEOS_DEPLOYMENT_TARGET|platform :ios" -r /tmp/Bare/ios --include=Podfile --include=project.pbxproj | sort | uniq -c > "$out/bare.ios.txt"; cat "$out/bare.ios.txt"
( cd /tmp/Bare && mkdir -p /tmp/res && within 200 npx react-native bundle --platform android --dev false --entry-file index.js --bundle-output /tmp/bare.js --assets-dest /tmp/res > "$out/bare.packed.txt" 2>&1 ); log "packed: $? $(wc -c < /tmp/bare.js 2>/dev/null) bytes, $(find /tmp/res -type f | wc -l) files"; tail -4 "$out/bare.packed.txt"
export JAVA_HOME="${JAVA_HOME_21_X64:-$JAVA_HOME}"; yes | "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" --licenses > /dev/null 2>&1
( cd /tmp/Bare/android && within 1700 ./gradlew --console=plain :app:assembleDebug -PreactNativeArchitectures=x86_64 > "$out/bare.built.txt" 2>&1 ); log "Android builds: $?"; grep -E "^(e|w): |What went wrong|error:|BUILD" "$out/bare.built.txt" | sort -u | head -20
grep -hE "xpo" /tmp/Bare/android/settings.gradle /tmp/Bare/android/app/src/main/java/com/bare/MainApplication.kt 2>/dev/null | head -20 > "$out/bare.changed.txt"
log "ended"; exit 0
