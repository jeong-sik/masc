#!/bin/sh
# Name the radio source that HEAD holds: one git object name for the paths and
# contents of the files a radio package ships, including the OCaml decider
# programs (masc-radio-decide, masc-radio-recording) bundled into the package
# and their transitive local Dune libraries.
#
# A MASC build embeds the name of its own checkout (lib/radio_source/dune) and
# the radio publisher records the name of what it publishes (Radio_install_source).
# A running station compares the two, so both must ask this script.
#
# In --ocaml mode (used when compiling working-tree inputs), any unstaged,
# staged, or untracked change in a shipped radio path or decider build rule
# emits None so a dirty binary cannot report HEAD's source ID.
#
# Top-level Markdown under addons/radio/ and unit-test subtrees under
# lib/*/test/ are left out of the package and binaries, so changes to them do
# not make a published radio old.
#
# Usage: radio-source-id.sh DIRECTORY [COMMIT]  the publication record as JSON
#        radio-source-id.sh --ocaml             the OCaml module, None without a clean checkout
#        radio-source-id.sh --paths             the tracked source paths, one per line
set -u

radio_record() (
  dir=$1
  mode=$2
  rev=${3:-HEAD}
  export GIT_OPTIONAL_LOCKS=0
  # Shipped Python radio sources, bundled OCaml decider executables
  # (bin/masc_radio_decide.exe, bin/masc_radio_recording.exe), their
  # transitive Dune libraries, and their Dune/codegen build inputs.
  # Verified against Dune stanzas by addons/tests/test_radio_source_paths.py.
  set -- \
    addons/radio \
    addons/protocol.py \
    bin/dune \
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
    lib/radio_source \
    scripts/embed-setup.py
  if [ "$mode" = paths ]; then
    printf '%s\n' "$@"
    exit 0
  fi
  ex_md=':(exclude,glob)addons/radio/*.md'
  ex_test=':(exclude,glob)lib/*/test/**'
  root=$(git -C "$dir" rev-parse --show-toplevel) || exit 1
  cd "$root" || exit 1
  unset GIT_DIFF_OPTS GIT_EXTERNAL_DIFF GIT_EXTERNAL_DIFF_TRUST_EXIT_CODE \
    GIT_LITERAL_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_GLOB_PATHSPECS GIT_ICASE_PATHSPECS
  head=$(git --no-replace-objects rev-parse --verify "${rev}^{commit}") || exit 1
  if [ "$mode" = ocaml ]; then
    # Dune compiles the working tree, not HEAD. Emit Some only when every
    # shipped radio input and decider build input matches HEAD cleanly so a
    # dirty binary cannot impersonate HEAD's --source-id.
    git --no-replace-objects --no-optional-locks diff --quiet --no-ext-diff --no-textconv "$head" -- \
      "$@" "$ex_md" "$ex_test" >/dev/null 2>&1 || exit 1
    git --no-replace-objects --no-optional-locks diff --cached --quiet --no-ext-diff --no-textconv "$head" -- \
      "$@" "$ex_md" "$ex_test" >/dev/null 2>&1 || exit 1
    untracked=$(git --no-replace-objects --no-optional-locks -c core.quotePath=true \
      ls-files --others --exclude-standard -- \
      "$@" "$ex_md" "$ex_test") || exit 1
    [ -z "$untracked" ] || exit 1
  fi
  # Filter via git pathspecs before quoting paths so non-ASCII or special
  # filenames in excluded subtrees (e.g. lib/*/test/자료.ml, addons/radio/안내.md)
  # match the exact same rules as git diff, ls-files, and log -1.
  # -O/dev/null cancels diff.orderFile. The publisher and build machine
  # can have different preferences for displaying the same changes.
  empty_tree=$(git --no-replace-objects --no-optional-locks hash-object -t tree /dev/null) || exit 1
  shipped=$(git --no-replace-objects --no-optional-locks -c core.quotePath=true \
    diff-tree -r --raw --no-abbrev --no-renames --ignore-submodules=none \
    --no-ext-diff --no-textconv --no-color -O/dev/null \
    "$empty_tree" "$head" -- "$@" "$ex_md" "$ex_test") || exit 1
  [ -n "$shipped" ] || exit 1
  id=$(printf '%s\n' "$shipped" | git --no-replace-objects hash-object --stdin) || exit 1

  # A release version bump can follow a newer radio on main. Date the
  # shipped paths in this checkout, using the same commit as the tree.
  last=$(git --no-replace-objects log -1 --format='%H %ct %P' "$head" -- \
    "$@" "$ex_md" "$ex_test") || exit 1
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

radio_record "${1:?a directory in a checkout}" json "${2:-HEAD}"
