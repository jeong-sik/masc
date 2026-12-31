#!/bin/bash
# The example pages as widgets of Flutter: each as the package that a release is, all of them in one app, read by the analyzer, drawn at three widths and held against Chromium.
set -uo pipefail
out="$1"; app=/tmp/app; mkdir -p "$out" $app/pages
FLUTTER="${FLUTTER:-3.50.4}"; PAGES="${PAGES:-$(cat run/pages 2>/dev/null || echo order-desk odd-parts list-marks oven-note desk photos tasteful-bakery tasteful-brand tasteful-energy tasteful-incident tasteful-pills tasteful-pricing tasteful-essay tasteful-poster plain-essay plain-bakery plain-energy)}"
log() { echo "$(date +%T) $*" | tee -a "$out/steps.txt"; }
log "begins"
cp -R run/app/. $app/
( timeout 400 bash -c "curl -sSL https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_$FLUTTER-stable.tar.xz | tar -xJ -C /tmp" > "$out/sdk.txt" 2>&1; log "Flutter: $?"; [ -x /tmp/flutter/bin/flutter ] || { timeout 300 git clone -q --depth 1 --branch "$FLUTTER" https://github.com/flutter/flutter.git /tmp/flutter >> "$out/sdk.txt" 2>&1; log "Flutter from its source: $?"; }
  export PATH="/tmp/flutter/bin:$PATH" CI=true; git config --global --add safe.directory /tmp/flutter; flutter config --no-analytics > /dev/null 2>&1; timeout 400 flutter --version >> "$out/sdk.txt" 2>&1; log "ready: $(grep -m1 -E '^Flutter ' "$out/sdk.txt")" ) & tool=$!
timeout 700 node run/pages.flutter.ts $app/pages $PAGES > "$out/written.txt" 2>&1; log "written: $?"
tail -20 "$out/written.txt"
wait $tool
export PATH="/tmp/flutter/bin:$PATH" CI=true
for page in $PAGES; do mkdir -p "$out/$page"; ( cd $app/pages/$page 2>/dev/null && cp -R lib pubspec.yaml screen.json was.json words.json was.390.webp lost.txt "$out/$page/" ); done
{ echo 'name: app'; echo 'publish_to: none'; echo 'environment:'; echo '  sdk: ^3.13.0'; echo 'dependencies:'; echo '  flutter:'; echo '    sdk: flutter'; echo '  check:'; echo '    path: check'
  for page in $PAGES; do [ -f $app/pages/$page/package.txt ] && printf '  %s:\n    path: pages/%s\n' "$(cat $app/pages/$page/package.txt)" "$page"; done
  echo 'dev_dependencies:'; echo '  flutter_test:'; echo '    sdk: flutter'; echo '  flutter_lints: any'; echo 'flutter:'; echo '  uses-material-design: false'; } > $app/pubspec.yaml
( cd $app && timeout 300 flutter pub get > "$out/packages.txt" 2>&1 ); log "packages: $?"; tail -5 "$out/packages.txt"
grep -A2 -E "^  (flutter_svg|material_ui|flutter_lints|vector_graphics):" $app/pubspec.lock > "$out/locked.txt" 2>/dev/null; grep -E "^  [a-z_]+:|version:" $app/pubspec.lock | paste - - | grep -E "flutter_svg|material_ui|flutter_lints" | tee -a "$out/steps.txt"
( cd $app && timeout 400 flutter analyze --no-pub --no-fatal-infos --no-fatal-warnings pages > "$out/analyzed.txt" 2>&1 ); log "analyzed: $? $(tail -1 "$out/analyzed.txt")"
# As the formatter of this Dart has it.
cp -R $app/pages /tmp/formatted; ( cd /tmp/formatted && timeout 200 dart format --language-version=3.13 . > "$out/formatted.txt" 2>&1 ); log "formatted: $? $(tail -1 "$out/formatted.txt")"
diff -ru $app/pages /tmp/formatted > "$out/formatted.diff"; log "lines that the formatter has another way: $(grep -cE '^[-+][^-+]' "$out/formatted.diff")"
GOOD=$(for page in $PAGES; do [ -f $app/pages/$page/was.json ] && ! grep -E "^ *error " "$out/analyzed.txt" | grep -q "pages/$page/" && echo $page; done); log "without an error: $(echo $GOOD)"
node -e '
  const { readFileSync, writeFileSync, readdirSync } = require("fs"), all = process.argv.slice(1).map(name => { const pack = readFileSync(`/tmp/app/pages/${name}/package.txt`, "utf8"), file = readdirSync(`/tmp/app/pages/${name}/lib/src`).find(one => one.endsWith("_screen.dart")); return { name, pack, type: /class (\w+)Screen extends/.exec(readFileSync(`/tmp/app/pages/${name}/lib/src/${file}`, "utf8"))[1], ground: JSON.parse(readFileSync(`/tmp/app/pages/${name}/screen.json`, "utf8")).ground } })
  writeFileSync("/tmp/app/test/pages.dart", [`import ${JSON.stringify("package:flutter/widgets.dart")};`, ...all.map(({ pack }) => `import "package:${pack}/${pack}.dart" as ${pack};`), "", "class Page {", "  const Page(this.ground, this.screen, this.content);", "  final Color ground;", "  final Widget screen;", "  final Widget content;", "}", "", "const pages = <String, Page>{", ...all.map(({ name, pack, type, ground }) => `  "${name}": Page(Color(0xFF${ground.slice(1, 7).toUpperCase()}), ${pack}.${type}Screen(), ${pack}.${type}Content()),`), "};", ""].join("\n"))' $GOOD
( cd $app && OUT="$out" timeout 900 flutter test --no-pub test/pages_test.dart > "$out/tests-of-pages.txt" 2>&1 ); log "drawn: $?"; tail -40 "$out/tests-of-pages.txt" | cut -c1-400
for page in $GOOD; do
  node run/compare.mjs "$out/$page" > "$out/$page/compared.txt" 2>&1
  for one in "$out/$page"/*.png; do [ -f "$one" ] && command -v convert > /dev/null && convert "$one" -quality 88 "${one%.png}.jpg" && rm "$one"; done
done
log "ended"
grep -E "^ *(error|warning|info) " "$out/analyzed.txt" | sed -E 's/ • pages\/[^ ]+ • / • /' | sort | uniq -c | sort -rn | head -60
for page in $GOOD; do echo "=== $page"; head -14 "$out/$page/compared.txt"; head -c 700 "$out/$page/said.txt" 2>/dev/null; done
exit 0
