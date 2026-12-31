#!/bin/bash
# Whether an app that has Material too can use a design whose parts are called as widgets are. With the first Flutter that the package takes, and with the newest.
set -uo pipefail
out="$1"; mkdir -p "$out"
log() { echo "$(date +%T) $*" | tee -a "$out/steps.txt"; }
sdk() { mkdir -p "/tmp/sdk/$1"; curl -sSL "https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_$1-stable.tar.xz" | tar -xJ -C "/tmp/sdk/$1"; git config --global --add safe.directory "/tmp/sdk/$1/flutter"; "/tmp/sdk/$1/flutter/bin/flutter" config --no-analytics; timeout 400 "/tmp/sdk/$1/flutter/bin/flutter" --version; }
timeout 300 node run/own.ts /tmp/designs > "$out/written.txt" 2>&1; log "written: $?"; cat "$out/written.txt"
cp -R /tmp/designs/slow-bread/lib "$out/lib"; cp /tmp/designs/main.dart "$out/main.dart"; pack="$(cat /tmp/designs/package.txt)"
for version in 3.47.0 3.50.4; do (
  sdk "$version" > "$out/sdk.$version.txt" 2>&1; log "ready: $(grep -m1 -E '^Flutter ' "$out/sdk.$version.txt")"
  export PATH="/tmp/sdk/$version/flutter/bin:$PATH" CI=true PUB_CACHE="/tmp/pub/$version"; app="/tmp/apps/$version/shop"; mkdir -p "/tmp/apps/$version"
  ( cd "/tmp/apps/$version" && timeout 200 flutter create --platforms web shop > "$out/$version.made.txt" 2>&1 ); log "$version, project: $?"
  rm -rf "$app/test"; cp -R /tmp/designs/slow-bread "$app/slow-bread"; cp /tmp/designs/main.dart "$app/lib/main.dart"
  ( cd "$app" && timeout 200 flutter pub add "$pack@{path: slow-bread}" > "$out/$version.added.txt" 2>&1 ); log "$version, added: $?"; tail -3 "$out/$version.added.txt"
  ( cd "$app" && timeout 300 flutter analyze > "$out/$version.analyzed.txt" 2>&1 ); log "$version, analyzed: $? $(tail -1 "$out/$version.analyzed.txt")"; grep -E "^ *(error|warning|info) " "$out/$version.analyzed.txt" | head -20
  ( cd "$app" && timeout 500 flutter build web > "$out/$version.built.txt" 2>&1 ); log "$version, builds: $?"; tail -4 "$out/$version.built.txt"
  port=$((8100 + ${version:2:2})); ( cd "$app/build/web" 2>/dev/null && nohup python3 -m http.server $port > /dev/null 2>&1 & ); sleep 1
  timeout 120 npx --yes playwright@latest screenshot --channel=chrome --viewport-size=390,844 --wait-for-timeout=9000 "http://127.0.0.1:$port/" "$out/$version.png" > "$out/$version.look.txt" 2>&1; log "$version, picture: $?"
) & done; wait
log "ended"
