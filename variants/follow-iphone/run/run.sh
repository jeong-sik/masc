#!/bin/bash
# What the window says for iOS, done as it says in the app that Xcode makes, with the folder as a local package.
. run/common.sh
log "begins"; xcodebuild -version | tr '\n' ' '
( HOMEBREW_NO_AUTO_UPDATE=1 within 240 brew install xcodegen > "$out/brew.txt" 2>&1; log "xcodegen: $?" ) & tool=$!
xcrun simctl list devices available -j > "$out/devices.json"
phone=$(node -e '
  const all = Object.entries(JSON.parse(require("fs").readFileSync(process.argv[1])).devices).filter(([os]) => os.includes("iOS")).sort(([a], [b]) => a.localeCompare(b, "en", { numeric: true })).flatMap(([os, some]) => some.map(one => ({ os, ...one }))).reverse()
  const one = ["iPhone 17e", "iPhone 16e", "iPhone 14"].map(name => all.find(one => one.name === name)).find(Boolean) ?? all.find(one => one.name.startsWith("iPhone"))
  console.log(one.udid, one.name.replaceAll(" ", "-"), one.os.split(".").at(-1))' "$out/devices.json"); set -- $phone; log "phone: $*"
made
( within 400 xcrun simctl boot "$1"; within 400 xcrun simctl bootstatus "$1" > "$out/boot.txt" 2>&1; log "phone is up: $?" ) & up=$!
mkdir -p /tmp/shop/App; cp run/ContentView.swift run/ShopApp.swift /tmp/shop/App/; follow swiftui /tmp/shop || exit 1
cat > /tmp/shop/project.yml <<'Y'
name: Shop
options: { bundleIdPrefix: com.example }
packages:
  SlowBreadDesign: { path: slow-bread }
targets:
  Shop:
    type: application
    platform: iOS
    deploymentTarget: "18.0"
    sources: [App]
    dependencies: [{ package: SlowBreadDesign }]
    info: { path: Info.plist, properties: { UILaunchScreen: {} } }
Y
wait "$tool"; ( cd /tmp/shop && xcodegen generate > "$out/xcodegen.txt" 2>&1 ); log "project: $?"
( cd /tmp/shop && within 900 xcodebuild -project Shop.xcodeproj -scheme Shop -destination "id=$1" -derivedDataPath /tmp/built CODE_SIGNING_ALLOWED=NO build > "$out/iphone.built.txt" 2>&1 ); log "builds: $?"
grep -E "error:|warning:" "$out/iphone.built.txt" | sort | uniq -c | sort -rn | head -20; log "warnings: $(grep -c "warning:" "$out/iphone.built.txt"), of files that nobody named: $(grep -cE "Invalid Exclude|unhandled" "$out/iphone.built.txt" "$out/xcodegen.txt" | tr "\n" " ")"
wait "$up"; app=/tmp/built/Build/Products/Debug-iphonesimulator/Shop.app
within 120 xcrun simctl install "$1" "$app"; log "installed: $?"
within 60 xcrun simctl launch "$1" "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Info.plist")"; sleep 7
within 60 xcrun simctl io "$1" screenshot "$out/iphone.png" 2>&1 | tail -1
log "ended"; exit 0
