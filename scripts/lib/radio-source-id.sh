#!/bin/sh
# Name the radio source that HEAD holds: one git object name for the paths and
# contents of the files a radio package ships, including the OCaml decider
# programs (masc-radio-decide, masc-radio-recording) bundled into the package
# and their transitive local Dune libraries.
#
# A MASC build embeds the name of its own checkout (lib/radio_source/dune) and the radio
# publisher writes the name of what it publishes (install-radio.py). A running
# station compares the two, so both must ask this script.
#
# Top-level Markdown under addons/radio/ and unit-test subtrees under
# lib/*/test/ are left out of the package and binaries, so changes to them do
# not make a published radio old.
#
# Usage: radio-source-id.sh DIRECTORY  the publication record as JSON
#        radio-source-id.sh --ocaml    no stamp for unknown or modified program inputs
#        radio-source-id.sh --paths    the tracked source paths, one per line
set -u

radio_record() (
  dir=$1
  mode=$2
  if [ "$mode" != paths ]; then
    root=$(git -C "$dir" rev-parse --show-toplevel) || exit 1
    cd "$root" || exit 1
    head=$(git --no-replace-objects rev-parse --verify 'HEAD^{commit}') || exit 1
  fi
  # The bundled OCaml decider executables
  # (bin/masc_radio_decide.exe, bin/masc_radio_recording.exe) and their
  # transitive Dune library dependencies. Verified against Dune stanzas by
  # addons/tests/test_radio_build_version.py.
  set -- \
    bin/masc_radio_decide.ml \
    bin/masc_radio_decide.mli \
    bin/masc_radio_recording.ml \
    bin/masc_radio_recording.mli \
    lib/json_encode \
    lib/radio_clock_laws \
    lib/radio_clock_report \
    lib/radio_clock_wire \
    lib/radio_recording \
    lib/radio_recording_laws \
    lib/radio_recording_wire \
    lib/radio_source
  tests=':(exclude,glob)lib/*/test/**'
  if [ "$mode" = ocaml ]; then
    # The publisher can check the staged Python files against Git, but it
    # cannot inspect the sources of a binary after its checkout is restored.
    git --no-replace-objects diff --quiet "$head" -- "$@" "$tests" || exit 1
    extra=$(git ls-files --others -- "$@" "$tests") || exit 1
    [ -z "$extra" ] || exit 1
  fi
  set -- addons/radio addons/protocol.py "$@"
  if [ "$mode" = paths ]; then
    printf '%s\n' "$@"
    exit 0
  fi
  files=$(git --no-replace-objects -c core.quotePath=true ls-tree -r --full-tree "$head" -- "$@") || exit 1
  [ -n "$files" ] || exit 1
  tab=$(printf '\t')
  shipped=$(printf '%s\n' "$files" | grep -Ev "${tab}(addons/radio/[^/]*\.md\$|lib/[^/]+/test/)") || exit 1
  id=$(printf '%s\n' "$shipped" | git hash-object --stdin) || exit 1

  # A release version bump can follow a newer radio on main. Date the
  # shipped paths in this checkout, using the same commit as the tree.
  last=$(git --no-replace-objects log -1 --format='%H %ct %P' "$head" -- \
    "$@" ':(exclude,glob)addons/radio/*.md' "$tests") || exit 1
  # Git reports no parents at a shallow boundary. Its apparent root
  # might not be the change that introduced this radio.
  read -r commit at parents <<EOF
$last
EOF
  [ -n "$commit" ] && [ -n "$at" ] || exit 1
  if [ -z "$parents" ]; then
    shallow=$(git rev-parse --is-shallow-repository) || exit 1
    if [ "$shallow" = true ]; then at=unknown; fi
  fi
  if [ "$mode" = ocaml ]; then
    printf 'let stamp : string option = Some "%s@%s"\n' "$id" "$at"
  elif [ "$at" = unknown ]; then
    printf '{"source":"%s","commit":null,"changed_at":null}\n' "$id"
  else
    printf '{"source":"%s","commit":"%s","changed_at":%s}\n' "$id" "$commit" "$at"
  fi
)

if [ "${1:-}" = "--paths" ]; then
  radio_record . paths
  exit 0
fi

if [ "${1:-}" = "--ocaml" ]; then
  radio_record . ocaml 2>/dev/null || printf 'let stamp : string option = None\n'
  exit 0
fi

radio_record "${1:?a directory in a checkout}" json
