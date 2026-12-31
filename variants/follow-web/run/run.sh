#!/bin/bash
# What the window says for a site, for React and for React Native with Expo, done as it says in the empty projects that their own tools make.
. run/common.sh; engine="$PWD"; export CI=1 EXPO_NO_TELEMETRY=1
log "begins"; ( sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq --no-install-recommends fonts-noto-cjk > "$out/fonts.txt" 2>&1; log "fonts of the system: $?" ) & fonts=$!
made; wait $fonts

mkdir -p /tmp/site && cat > /tmp/site/index.html <<'H'
<!doctype html>
<html lang="ko">
<head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>다른 가게</title></head>
<body>
<h1>다른 가게의 글</h1>
<!-- here -->
<p>그 아래의 글</p>
</body>
</html>
H
follow web /tmp/site && { ( cd /tmp/site && nohup python3 -m http.server 8101 > /dev/null 2>&1 & ); sleep 1; look http://127.0.0.1:8101/ web; log "address: $(cat /tmp/address.txt)"; look "http://127.0.0.1:8101/$(cat /tmp/address.txt)" web.page; }

( cd /tmp && within 120 npm create --yes vite@latest shop -- --template react-ts --no-interactive > "$out/react.made.txt" 2>&1 ); log "React project: $?"
( cd /tmp/shop && within 200 npm install --no-audit --no-fund > "$out/react.npm.txt" 2>&1 ); log "its packages: $? $(node -p 'const p = require("/tmp/shop/package.json"); [p.dependencies.react, p.devDependencies.vite, p.devDependencies.typescript].join(" ")')"
follow react /tmp/shop && {
  ( cd /tmp/shop && within 200 npm run build > "$out/react.built.txt" 2>&1 ); log "React builds: $?"; tail -12 "$out/react.built.txt"
  ( cd /tmp/shop && within 100 npm run lint > "$out/react.lint.txt" 2>&1 ); log "its lint: $?"; tail -5 "$out/react.lint.txt"
  ( cd /tmp/shop && nohup npx vite preview --port 8102 --host 127.0.0.1 > /dev/null 2>&1 & ); sleep 3; look http://127.0.0.1:8102/ react; }

( cd /tmp && within 300 npx --yes create-expo-app@latest app --template blank-typescript@sdk-58 --yes > "$out/expo.made.txt" 2>&1 ); log "Expo project: $? $(node -p 'const p = require("/tmp/app/package.json"); [p.dependencies.expo, p.dependencies["react-native"]].join(" ")')"
follow react-native /tmp/app && {
  ( cd /tmp/app && within 100 npx tsc --noEmit > "$out/expo.types.txt" 2>&1 ); log "Expo types: $?"; tail -5 "$out/expo.types.txt"
  ( cd /tmp/app && within 300 npx expo export --platform android --platform ios --output-dir /tmp/exported > "$out/expo.exported.txt" 2>&1 ); log "Expo packs both phones: $?"; tail -12 "$out/expo.exported.txt"
  # Only to see it here: the web is another target that this app can have.
  ( cd /tmp/app && within 200 npx expo install react-dom react-native-web @expo/metro-runtime > "$out/expo.web.txt" 2>&1 && within 200 npx expo export --platform web --output-dir /tmp/expo-web >> "$out/expo.web.txt" 2>&1 ); log "Expo for the web: $?"
  ( cd /tmp/expo-web 2>/dev/null && nohup python3 -m http.server 8103 > /dev/null 2>&1 & ); sleep 1; look http://127.0.0.1:8103/ expo 4000; }
log "ended"; exit 0
