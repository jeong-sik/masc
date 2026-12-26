#!/bin/bash
# Pages in several cases beside each other: a page for a phone and a wide one, one element, and what the designer
# of the hut wanted to see at once. The first argument is where results go. It ends with 1 when a question got no
# answer, or when the same question gave another picture the second time.
set -u
out="$1"; failed=0; mkdir -p "$out/again"
# macOS has no timeout.
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' 600 "$@"; }
# name, page, frames, cases, and what else goes with it.
ask() {
  local name="$1" page="$2" frames="$3" cases="$4" began=$SECONDS; shift 4
  echo "=== $name"; mkdir -p "$out/$name"
  limited node cli.ts look "$page" --cases "$cases" --frames "$frames" "$@" --fonts /tmp/fonts --out "$out/$name" 2>&1 | tee "$out/$name.txt"; [ "${PIPESTATUS[0]}" = 0 ] || failed=1
  echo "$name took $((SECONDS - began)) s for $frames"
}
bread=(--foundation run/pages/bread.txt); hut=(--foundation run/pages/hut/foundation.txt --parts run/pages/hut/parts)

all='[{"state":"checked"},{"state":"wrong"},{"state":"disabled"},{"state":"open"},{"stress":"empty"},{"state":"checked","at":"e6"}]'
ask bread-all run/pages/bread.html 390,1280 "$all" "${bread[@]}"
# The second of the buttons at the end shows no focus.
ask bread-hands run/pages/bread.html 390,1280 '[{"state":"hover"},{"state":"focus"},{"state":"pressed"}]' "${bread[@]}"
ask bread-buttons run/pages/bread.html 390 '[{"state":"hover","at":"e47"},{"state":"pressed","at":"e47"},{"state":"focus","at":"e48"},{"state":"disabled"}]' --at e46 "${bread[@]}"
ask bread-list run/pages/bread.html 390 '[{"state":"checked","at":"e11"},{"state":"checked"},{"stress":"empty"},{"stress":"many"}]' --at e8 "${bread[@]}"
# One that cannot be drawn among others, and one that is so at rest.
ask bread-some run/pages/bread.html 390 '[{"state":"wrong","at":"e2"},{"state":"checked","at":"e21"},{"stress":"long"}]' "${bread[@]}"

ask hut-evening run/pages/hut/page.html '390,1280,1280 dark' '[{"state":"focus","at":"e32"},{"state":"hover","at":"e29"},{"stress":"empty"},{"stress":"long"}]' "${hut[@]}"
ask hut-row run/pages/hut/page.html '390,1280' '[{"state":"hover","at":"e29"},{"state":"focus","at":"e32"},{"state":"disabled"},{"stress":"long"}]' --at e16 "${hut[@]}"
ask month run/pages/month.html 390,1440 '[{"stress":"many"},{"stress":"empty"},{"stress":"large"}]'

echo "=== the same once more"
limited node cli.ts look run/pages/bread.html --cases "$all" --frames 390,1280 "${bread[@]}" --fonts /tmp/fonts --out "$out/again" > "$out/again.txt" 2>&1 || failed=1
for picture in "$out"/bread-all/*.webp; do
  if cmp "$picture" "$out/again/$(basename "$picture")"; then echo "$(basename "$picture"): the same twice"; else failed=1; fi
done
rm -r "$out/again"

# Pictures that every program can open, where there is a tool for that.
if command -v sips > /dev/null; then for picture in "$out"/*/*.webp; do sips -s format png "$picture" --out "${picture%.webp}.png" > /dev/null 2>&1 || true; done; fi
exit $failed
