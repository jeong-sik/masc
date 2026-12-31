#!/bin/bash
# Whether an app can take a design that is called as the app is, as a package that the app has already, or as a word of Dart.
set -uo pipefail
out="$1"; mkdir -p "$out"; FLUTTER="${FLUTTER:-3.50.4}"; ALL="slow-bread:slow_bread web:shop path:shop flutter:shop material-ui:shop class:shop"
log() { echo "$(date +%T) $*" | tee -a "$out/steps.txt"; }
sdk() { curl -sSL "https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_$FLUTTER-stable.tar.xz" | tar -xJ -C /tmp; git config --global --add safe.directory /tmp/flutter; /tmp/flutter/bin/flutter config --no-analytics; timeout 400 /tmp/flutter/bin/flutter --version; }
( sdk > "$out/sdk.txt" 2>&1; log "ready: $(grep -m1 -E '^Flutter ' "$out/sdk.txt")" ) & tool=$!
timeout 200 node run/names.ts /tmp/designs $(for one in $ALL; do echo "${one%%:*}"; done) > "$out/written.txt" 2>&1; log "written: $?"; cat "$out/written.txt"
wait $tool; export PATH="/tmp/flutter/bin:$PATH" CI=true
for one in $ALL; do
  name="${one%%:*}"; own="${one#*:}"; app="/tmp/apps/$name"; mkdir -p "$app/lib"; cp -R "/tmp/designs/$name" "$app/$name"; pack="$(cat "$app/$name/package.txt")"; screen="$(grep -ohE 'class [A-Z]\w*Screen ' -r "$app/$name/lib/src" | head -1 | cut -d' ' -f2)"
  printf 'name: %s\npublish_to: none\nenvironment:\n  sdk: ^3.13.0\ndependencies:\n  flutter:\n    sdk: flutter\n  %s:\n    path: %s\n' "$own" "$pack" "$name" > "$app/pubspec.yaml"
  printf "import 'package:flutter/widgets.dart';\nimport 'package:%s/%s.dart';\n\nvoid main() => runApp(const Directionality(textDirection: TextDirection.ltr, child: %s()));\n" "$pack" "$pack" "$screen" > "$app/lib/main.dart"
  ( cd "$app" && timeout 120 flutter pub get > "$out/$name.packages.txt" 2>&1 ); got=$?
  [ $got = 0 ] && { ( cd "$app" && timeout 120 flutter analyze --no-pub lib > "$out/$name.analyzed.txt" 2>&1 ); read=$?; } || read=-
  log "design $name, package $pack, app $own: packages $got, analyzed $read"
  [ $got = 0 ] || sed 's/^/    /' "$out/$name.packages.txt" | tail -8 | tee -a "$out/steps.txt"
  [ "$read" = 0 ] || [ "$read" = - ] || sed 's/^/    /' "$out/$name.analyzed.txt" | head -8 | tee -a "$out/steps.txt"
done
log "ended"
