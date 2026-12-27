#!/bin/bash
# Design Studio as a whole: the worker and the engine of this tree are built, and
# whole/host.ts calls the worker in the place of masc.
#
#   whole/run.sh build      makes whole/built/masc-addon-worker and addons/design-studio/engine
#   whole/run.sh play OUT   calls the worker, and leaves in OUT all that it answered
#   whole/run.sh tests      runs the OCaml tests of the worker
#
# Where whole/calls is there, whole/desk.ts makes these calls instead, and the tests are left out.
#
# Both are for a machine of GitHub's: whole/whole.yml runs them there. It needs
# opam with the packages of masc.opam.locked, Node.js 24, pnpm and a Chrome.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
cd "$root"

build() {
  # Neither needs the other. The worker comes first, so that dune does not walk
  # through the packages that pnpm puts under tools/design.
  if [ -x "$here/built/masc-addon-worker" ]; then
    echo "the worker of $(cat "$here/worker.txt") is here already"
  else
    opam exec -- dune build --root . ./bin/masc_addon_worker.exe
    mkdir -p "$here/built"
    install -m 755 _build/default/bin/masc_addon_worker.exe "$here/built/masc-addon-worker"
  fi
  scripts/build-design-studio.sh
  ls -la addons/design-studio/engine
}

play() {
  out="$1"
  # As it is installed: beside the repository, with nothing of it around.
  room="$(mktemp -d)"
  mkdir "$room/design-studio"
  cp addons/design-studio/lane.toml "$room/design-studio/"
  cp -R addons/design-studio/engine "$room/design-studio/"
  failed=0
  play="$here/host.ts"; [ ! -d "$here/calls" ] || play="$here/desk.ts"
  node "$play" --worker "$here/built/masc-addon-worker" --package "$room/design-studio" --out "$out" || failed=1
  echo "::group::What the Keepers were told, in the order of the calls"
  cat "$out/transcript.txt"
  echo "::endgroup::"
  echo "::group::What the worker and the engine wrote beside it"
  cat "$out/worker.log"
  echo "::endgroup::"
  return "$failed"
}

tests() {
  [ ! -d "$here/calls" ] || { echo "only calls that somebody wrote are played"; return 0; }
  suites="$(for file in test/test_design_studio_*.ml; do basename "$file" .ml; done | paste -sd, -)"
  echo "the suites: $suites"
  TARGET_SUITES="$suites" opam exec -- scripts/ci-run-targeted-tests.sh
}

case "${1:-}" in
  build) build ;;
  tests) tests ;;
  play) play "${2:?the folder for what comes back}" ;;
  *) echo "usage: whole/run.sh build | play OUT | tests" >&2; exit 2 ;;
esac
