#!/bin/bash
# The pages and themes that were off in run 51950503417, once more. The first argument is where results go.
set -u
out="$1"
# macOS has no timeout.
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }

echo "== pages: the same picture with names in the place of values"
limited 900 node run/lift.ts "$out" 2>&1 | tee "$out/pages.txt"

echo "== themes of Tailwind, against what Tailwind itself makes of them"
systems="$(mktemp -d)"
while read -r folder package; do
  mkdir -p "$systems/$folder"
  # A package that is only taken out of its file runs nothing.
  (cd "$systems" && npm pack --silent --ignore-scripts "$package" > /dev/null && tar -xzf ./*.tgz -C "$folder" --strip-components=1 && rm ./*.tgz) || echo "$package did not come"
done <<'LIST'
tailwindcss tailwindcss@4.3.5
fumadocs-ui fumadocs-ui@17.0.7
flowbite flowbite@5.0.0
heroui-styles @heroui/styles@3.2.9
LIST
limited 400 node run/themes.ts "$out" "$systems" 2>&1 | tee "$out/themes.txt"
