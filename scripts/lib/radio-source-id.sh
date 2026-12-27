#!/bin/sh
# Name the radio source that HEAD holds: one git object name for the paths and
# contents of the files a radio package ships.
#
# A MASC build embeds the name of its own checkout (lib/dune) and the radio
# publisher writes the name of what it publishes (install-radio.py). A running
# station compares the two, so both must ask this script.
#
# Top-level Markdown is documentation the package leaves out, so a change to
# it does not make a published radio old.
#
# Usage: radio-source-id.sh DIRECTORY  the publication record as JSON
#        radio-source-id.sh --ocaml    the OCaml module, None without a checkout
set -u

radio_record() (
  root=$(git -C "$1" rev-parse --show-toplevel) || exit 1
  cd "$root" || exit 1
  head=$(git --no-replace-objects rev-parse --verify 'HEAD^{commit}') || exit 1
  files=$(git --no-replace-objects -c core.quotePath=true ls-tree -r --full-tree "$head" -- \
    addons/radio addons/protocol.py) || exit 1
  [ -n "$files" ] || exit 1
  tab=$(printf '\t')
  shipped=$(printf '%s\n' "$files" | grep -Ev "${tab}addons/radio/[^/]*\.md\$") || exit 1
  id=$(printf '%s\n' "$shipped" | git hash-object --stdin) || exit 1

  # A release version bump can follow a newer radio on main. Date the
  # shipped paths in this checkout, using the same commit as the tree.
  last=$(git --no-replace-objects log -1 --format='%H %ct %P' "$head" -- \
    addons/radio addons/protocol.py ':(exclude,glob)addons/radio/*.md') || exit 1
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
  if [ "$2" = ocaml ]; then
    printf 'let stamp : string option = Some "%s@%s"\n' "$id" "$at"
  elif [ "$at" = unknown ]; then
    printf '{"source":"%s","commit":null,"changed_at":null}\n' "$id"
  else
    printf '{"source":"%s","commit":"%s","changed_at":%s}\n' "$id" "$commit" "$at"
  fi
)

if [ "${1:-}" = "--ocaml" ]; then
  radio_record . ocaml 2>/dev/null || printf 'let stamp : string option = None\n'
  exit 0
fi

radio_record "${1:?a directory in a checkout}" json
