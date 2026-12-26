#!/bin/bash
# How long a drawing takes with each way to start the browser, and where one waits that never ends.
set -u
out="$1"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
nproc 2>/dev/null || sysctl -n hw.ncpu
for flag in "" --disable-gpu-rasterization --disable-gpu "--use-gl=angle --use-angle=swiftshader" ; do
  echo "== ${flag:-as it is started}"
  rm -rf src-started; cp -R src src-started
  if [ -n "$flag" ]; then
    more="$(for f in $flag; do printf "'%s', " "$f"; done)"
    sed -i.bak "s/'--disable-partial-raster',/'--disable-partial-raster', ${more}/" src-started/eyes/browser.ts
  fi
  grep -n -- "--disable-partial-raster" src-started/eyes/browser.ts | cut -c1-200
  limited 900 node run/hang.mjs src-started 6 2>&1 | tee -a "$out/hang.txt" | cut -c1-900
done
rm -rf src-started
