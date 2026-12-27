#!/bin/bash
# The first use of Design Studio, walked in a masc that was built and installed
# as its operator does it. For a machine of GitHub's: first-use.yml runs it there.
#
#   first-use/run.sh fits         says whether the masc in BUILT runs on this machine
#   first-use/run.sh build        builds this tree, and installs it into BUILT
#   first-use/run.sh walk OUT     walks the way, and leaves in OUT what was seen
#
# BUILT is a folder outside of the repository, so that the tree stays as it is.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
built="${BUILT:?the folder for the installed masc}"
image=python:3.13-slim-bookworm
cd "$root"

fits() {
  [ -x "$built/masc" ] || return 1
  # It was linked with libraries that this machine may not have.
  for program in "$built"/masc "$built"/masc-addon-worker; do
    if ldd "$program" | grep 'not found'; then return 1; fi
  done
}

build() {
  mkdir -p "$built"
  # The workspace is not there yet, as on a computer that never had a masc.
  opam exec -- scripts/install-local-build.sh --prefix "$built" --base-path "$HOME/not-there-yet/MASC" 2>&1 | tee "$RUNNER_TEMP/install.txt"
  cp "$RUNNER_TEMP/install.txt" "$built/install.txt"
  ls -la "$built"
}

walk() {
  out="$1"
  mkdir -p "$out"
  cp "$built/install.txt" "$out/install.txt"
  . scripts/lib/net-retry.sh
  docker_pull_anonymous "$image"
  failed=0
  SANDBOX_IMAGE="$image" node "$here/walk.ts" --prefix "$built" --out "$out" || failed=1
  for file in requests/sizes.tsv calls.tsv carried.txt browser.txt commands.txt; do
    [ -f "$out/$file" ] || continue
    echo "::group::$file"
    cat "$out/$file"
    echo "::endgroup::"
  done
  return "$failed"
}

case "${1:-}" in
  fits) fits ;;
  build) build ;;
  walk) walk "${2:?the folder for what was seen}" ;;
  *) echo "usage: first-use/run.sh fits | build | walk OUT" >&2; exit 2 ;;
esac
