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
# Usage: radio-source-id.sh DIRECTORY  the name, for a directory in a checkout
#        radio-source-id.sh --ocaml    the OCaml module, None without a checkout
set -u

radio_source_id() (
  files=$(git -c core.quotePath=true -C "$1" ls-tree -r --full-tree HEAD -- \
    addons/radio addons/protocol.py) || exit 1
  [ -n "$files" ] || exit 1
  tab=$(printf '\t')
  shipped=$(printf '%s\n' "$files" | grep -Ev "${tab}addons/radio/[^/]*\.md\$") || exit 1
  printf '%s\n' "$shipped" | git -C "$1" hash-object --stdin
)

if [ "${1:-}" = "--ocaml" ]; then
  id=$(radio_source_id . 2>/dev/null) || id=""
  if [ -n "$id" ]; then
    printf 'let id : string option = Some "%s"\n' "$id"
  else
    printf 'let id : string option = None\n'
  fi
  exit 0
fi

radio_source_id "${1:?a directory in a checkout}"
