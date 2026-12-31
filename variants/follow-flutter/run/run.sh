#!/bin/bash
# What the window says for Flutter, done as it says in the app that flutter create makes.
. run/common.sh; FLUTTER="${FLUTTER:-3.50.4}"
log "begins"
( timeout 400 bash -c "curl -sSL https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_$FLUTTER-stable.tar.xz | tar -xJ -C /tmp" > "$out/sdk.txt" 2>&1; log "Flutter: $?"
  export PATH="/tmp/flutter/bin:$PATH" CI=true; git config --global --add safe.directory /tmp/flutter; flutter config --no-analytics > /dev/null 2>&1; timeout 400 flutter --version >> "$out/sdk.txt" 2>&1; log "ready: $(grep -m1 -E '^Flutter ' "$out/sdk.txt")" ) & tool=$!
made; wait $tool; export PATH="/tmp/flutter/bin:$PATH" CI=true
( cd /tmp && within 200 flutter create --platforms web,android my_app > "$out/flutter.made.txt" 2>&1 ); log "Flutter project: $?"
( cd /tmp/my_app && within 200 flutter analyze > "$out/flutter.before.txt" 2>&1 ); log "as it was made, analyzed: $? $(tail -1 "$out/flutter.before.txt")"
follow flutter /tmp/my_app || exit 1
cp /tmp/my_app/pubspec.yaml "$out/pubspec.yaml"
( cd /tmp/my_app && within 200 flutter analyze > "$out/flutter.analyzed.txt" 2>&1 ); log "analyzed: $? $(tail -1 "$out/flutter.analyzed.txt")"; grep -E "^ *(error|warning|info) " "$out/flutter.analyzed.txt" | sed -E 's/:[0-9]+:[0-9]+ / /' | sort | uniq -c | sort -rn | head -20
( cd /tmp/my_app && within 400 flutter build web > "$out/flutter.built.txt" 2>&1 ); log "builds: $?"; tail -6 "$out/flutter.built.txt"
( cd /tmp/my_app/build/web 2>/dev/null && nohup python3 -m http.server 8104 > /dev/null 2>&1 & ); sleep 1; look http://127.0.0.1:8104/ flutter 9000
log "ended"; exit 0
