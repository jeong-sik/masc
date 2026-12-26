#!/bin/bash
# What this run is asked for beside the tests. The first argument is where results go.
set -u
out="$1"
# macOS has no timeout.
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }

echo "== pages: the same picture with names in the place of values"
limited 1800 node run/lift.ts "$out" 2>&1 | tee "$out/pages.txt"

echo "== style sheets of real design systems, as npm has them"
systems="$(mktemp -d)"
while read -r folder package; do
  mkdir -p "$systems/$folder"
  # A package that is only taken out of its file runs nothing.
  (cd "$systems" && npm pack --silent --ignore-scripts "$package" > /dev/null && tar -xzf ./*.tgz -C "$folder" --strip-components=1 && rm ./*.tgz) || echo "$package did not come"
done <<'LIST'
radix-ui-colors @radix-ui/colors@3.0.0
open-props open-props@1.7.23
primer-primitives @primer/primitives@11.10.1
shopify-polaris-tokens @shopify/polaris-tokens@9.4.2
bootstrap bootstrap@5.3.9
picocss-pico @picocss/pico@2.1.1
shoelace-style-shoelace @shoelace-style/shoelace@2.20.1
salt-ds-theme @salt-ds/theme@1.50.0
dtcg-examples dtcg-examples@1.1.3
tailwindcss tailwindcss@4.3.5
fumadocs-ui fumadocs-ui@17.0.7
flowbite flowbite@5.0.0
heroui-styles @heroui/styles@3.2.9
LIST
limited 600 node run/css.ts "$out" "$systems" 2>&1 | tee "$out/css.txt"

echo "== tokens of real design systems, against another reader of the same files"
limited 400 node run/tokens.ts "$out" "$systems" 2>&1 | tee "$out/tokens.txt"

echo "== themes of Tailwind, against what Tailwind itself makes of them"
limited 300 node run/themes.ts "$out" "$systems" 2>&1 | tee "$out/themes.txt"

echo "== the command line: a page, and then its own foundation under it"
limited 200 node cli.ts lift run/pages/korean.html alley-books --lang ko --out "$out/cli" 2>&1 | tee "$out/cli-page.txt"
limited 200 node cli.ts draw "$out/cli/alley-books.html" --foundation "$out/cli/alley-books.txt" --lang ko --frames 390,1440 --fonts /tmp/fonts --out "$out/cli/drawn" 2>&1 | tee "$out/cli-draw.txt"
limited 200 node cli.ts lift run/tokens.css field --out "$out/cli" 2>&1 | tee "$out/cli-css.txt"
