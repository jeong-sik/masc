#!/bin/bash
# As swift-pages, with the code that phones older than iOS 26 take: written, compiled, drawn at three widths and held against Chromium.
set -uo pipefail
out="$1"; mkdir -p "$out" /tmp/pages; PAGES="${PAGES:-tasteful-pills tasteful-bakery plain-energy tasteful-incident tasteful-pricing tasteful-brand tasteful-energy plain-essay photos desk}"
within() { local most="$1"; shift; "$@" & local it=$!; ( sleep "$most"; kill -9 "$it" 2>/dev/null && echo "$(date +%T) stopped after ${most}s: $*" >> "$out/steps.txt" ) > /dev/null 2>&1 & local dog=$!; wait "$it"; local how=$?; kill "$dog" 2>/dev/null; return $how; }
log() { echo "$(date +%T) $*" | tee -a "$out/steps.txt"; }
export -f within
log "begins"
within 120 node run/pages.eyes.ts /tmp/pages $PAGES 2>&1 | tee "$out/written.txt"
touch /tmp/pages/written; log "written"
one() {
  local page="$1" at="/tmp/pages/$1" b="/tmp/pages/$1/Design.bundle/Contents"
  mkdir -p "$b/Resources" "$out/$page"
  printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>design.%s</string><key>CFBundlePackageType</key><string>BNDL</string></dict></plist>' "$page" > "$b/Info.plist"
  cp "$at"/Fonts/* "$at"/Pictures/* "$b/Resources/" 2>/dev/null
  within 200 xcrun actool "$at/Design.xcassets" --compile "$b/Resources" --platform macosx --minimum-deployment-target 26.0 --output-format human-readable-text > "$out/$page/actool.txt" 2>&1
  sed -i '' '/static let design = Bundle.module/d' "$at/Theme.swift"
  sed -i '' 's/if #available(iOS 26, [^{]*{/if ProcessInfo.processInfo.arguments.isEmpty {/' "$at/DesignViews.swift"; grep -c 'arguments.isEmpty' "$at/DesignViews.swift" >> "$out/steps.txt"
  cp "$at"/*.swift "$at/was.json" "$at/screen.json" "$at/was.390.webp" "$at/lost.txt" "$out/$page/"
  within 400 swiftc -Onone "$at"/*.swift run/check.swift -o "$at/app" > "$out/$page/compiled.txt" 2>&1; log "$page compiled: $?"
  within 90 "$at/app" "$at/Design.bundle" "$out/$page" > "$out/$page/drawn.txt" 2>&1; log "$page drawn: $?"
  node run/compare.mjs "$out/$page" > "$out/$page/compared.txt" 2>&1
}
for page in $PAGES; do one "$page" & done
wait
log "ended"
for page in $PAGES; do echo "=== $page"; rg -n "error" "$out/$page/compiled.txt" 2>/dev/null | head -20 || grep -n "error" "$out/$page/compiled.txt" | head -20; cat "$out/$page/drawn.txt" "$out/$page/compared.txt"; done
