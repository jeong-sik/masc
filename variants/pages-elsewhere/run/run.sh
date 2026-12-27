#!/bin/bash
# The pages of three designs in one file that needs no script, made in two ways, and in a frame as a dashboard could hold them:
# pressed through in Chrome, Firefox, WebKit and Safari, and held against the pages themselves. The first argument is where results go.
set -u
# The job is ended after 45 minutes, and what was found by then is to be kept.
END=2280
out="$1"; failed=""; packages="$(mktemp -d)"
part() {
  local name="$1" most="$2" began=$SECONDS left=$((END - SECONDS)); shift 2
  echo; echo "######## $name"
  if [ "$left" -le 0 ]; then echo "no time is left for it"; failed="$failed $name"; return; fi
  perl -e 'alarm shift; exec @ARGV or die "$!"' $((most < left ? most : left)) "$@" 2>&1 | tee "$out/$name.txt"
  [ "${PIPESTATUS[0]}" = 0 ] || failed="$failed $name"
  echo "$name took $((SECONDS - began)) s"
}
# A package that is only taken out of its file runs nothing.
mkdir -p "$packages/playwright-core"
(cd "$packages" && npm pack --silent --ignore-scripts playwright-core@1.61.1 > /dev/null && tar -xzf ./*.tgz -C playwright-core --strip-components=1) || failed="$failed playwright-core"
if [ "$(uname)" = Linux ]; then more="--with-deps"; else more=""; fi
part browsers 420 node "$packages/playwright-core/cli.js" install $more firefox webkit
# The driver of Safari answers nobody before it is let. Only on a machine that is thrown away afterwards.
if [ "$(uname)" = Darwin ] && [ -n "${GITHUB_ACTIONS:-}" ]; then sudo -n safaridriver --enable || echo "safaridriver is not let"; fi
chrome="$(node --input-type=module -e 'import { findBrowser } from "./src/find-browser.ts"; console.log(await findBrowser(undefined))')"
echo "$chrome"
part pages 600 node run/pages.mjs "$out" /tmp/fonts
part others 2100 node run/others.mjs "$out" "$packages" "$chrome"
if [ -n "$failed" ]; then echo "== DID NOT END:$failed"; exit 1; fi
