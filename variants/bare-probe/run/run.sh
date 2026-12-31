#!/bin/bash
# Why an app without Expo cannot find expo-asset: which packages the two lines of the window bring, and where they lie.
. run/common.sh; export CI=1 EXPO_NO_TELEMETRY=1
log "begins $(node -v) npm $(npm -v)"
( cd /tmp && within 400 npx --yes @react-native-community/cli@latest init Bare --version "${RN:-0.88.2}" --skip-git-init --install-pods false > "$out/made.txt" 2>&1 ); log "project: $?"
where() { ( cd "$1" && { npm ls expo expo-font expo-asset expo-constants expo-modules-core 2>&1; echo "-- lie at"; find node_modules -type d -name 'expo-*' -prune -o -type d -name expo -prune | sort; find node_modules -path '*/node_modules/expo-asset' -o -path '*/node_modules/expo-font'; node -p 'JSON.stringify(require("./package.json").dependencies, null, 1)'; } > "$out/$2.txt" 2>&1 ); }
packs() { ( cd "$1" && mkdir -p /tmp/res && cat > App.tsx <<'A'
import { useFonts } from 'expo-font'
import { SafeAreaProvider } from 'react-native-safe-area-context'

export default function App() {
  const [loaded] = useFonts({})
  return <SafeAreaProvider>{loaded && null}</SafeAreaProvider>
}
A
  within 200 npx react-native bundle --platform android --dev false --entry-file index.js --bundle-output /tmp/$2.js --assets-dest /tmp/res > "$out/$2.packed.txt" 2>&1 ); log "$2 packs: $?"; }
( cd /tmp/Bare && within 300 npx --yes install-expo-modules@latest --non-interactive > "$out/one.txt" 2>&1 ); log "first line: $?"; where /tmp/Bare after-one
cp -R /tmp/Bare /tmp/Other
( cd /tmp/Bare && within 300 npx expo install expo-font react-native-safe-area-context react-native-svg > "$out/two.txt" 2>&1 ); log "second line: $?"; where /tmp/Bare after-two
( cd /tmp/Other && within 300 npx expo install expo-asset expo-font react-native-safe-area-context react-native-svg > "$out/two-asset.txt" 2>&1 ); log "second line with expo-asset: $?"; where /tmp/Other after-two-asset
packs /tmp/Bare as-told; packs /tmp/Other with-asset
log "ended"; exit 0
