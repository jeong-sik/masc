#!/usr/bin/env bash
# Verify every Rocq proof suite under proofs/ and check that the committed OCaml
# extractions under lib/ are the code the proofs extract to.
#
# Usage:
#   bash proofs/verify.sh          # check proofs, axioms, Obj.magic, warnings, and diff
#   bash proofs/verify.sh --with-tests # also run verifier tests under the pinned compilers
#   bash proofs/verify.sh --json   # emit a receipt to stdout after a successful check
#   bash proofs/verify.sh --composition # include the cross-suite dependency evidence
#   bash proofs/verify.sh --since=COMMIT # check only what a change since COMMIT can affect
#   bash proofs/verify.sh --bless  # re-verify and overwrite committed lib/ extractions
#
# Execution environment:
# - Uses the official Rocq 9.3.1 + OCaml 5.3.0 image, pinned by digest, when
#   docker is available (and not already inside the verifier container), so
#   local runs and GitHub Actions CI run the identical prover and emit
#   identical bytes.
# - Set MASC_ROCQ_DIRECT=1 (used inside the container or when Rocq 9.3.1 and
#   ocamlopt are already installed on PATH) to run directly without Docker.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BLESS=0
JSON=0
COMPOSITION=0
WITH_TESTS=0
SINCE=""
for arg in "$@"; do
  case "$arg" in
    --bless) BLESS=1 ;;
    --json) JSON=1 ;;
    --composition) COMPOSITION=1 ;;
    --with-tests) WITH_TESTS=1 ;;
    --since=?*) SINCE="${arg#--since=}" ;;
    --capture-stage)
      # Internal handoff to the parent that owns a disposable snapshot.
      if [[ $# != 1 || "$ROOT" != "${MASC_ROCQ_CAPTURE_ROOT:-}" ]]; then
        echo "verify.sh: expected an isolated verification snapshot" >&2
        exit 2
      fi
      ;;
    -h|--help)
      sed -n '2,19p' "$0"
      exit 0
      ;;
    *)
      echo "verify.sh: unknown argument: $arg" >&2
      exit 2
      ;;
  esac
done

if [[ "$COMPOSITION" == 1 && ( "$BLESS" == 1 || "$JSON" == 1 ) ]]; then
  echo "verify.sh: --composition is a separate read-only JSON report" >&2
  exit 2
fi

if [[ "$BLESS" == 1 && "$JSON" == 1 ]]; then
  echo "verify.sh: a receipt requires a separate byte comparison after --bless" >&2
  exit 2
fi

if [[ -n "$SINCE" && $((BLESS + JSON + COMPOSITION)) != 0 ]]; then
  echo "verify.sh: --since leaves suites out; --bless, --json and --composition speak for all of them" >&2
  exit 2
fi

# The verifier container gets the checkout without its Git history, so the
# changed files are listed here. Nothing below passes the list on: the tests
# run this script on checkouts of their own.
CHANGED="${MASC_ROCQ_CHANGED-}"
if [[ -n "$SINCE" && -z "${MASC_ROCQ_CHANGED+listed}" ]]; then
  CHANGED="$(python3 -I -B "$ROOT/proofs/changed_suites.py" since "$SINCE")"
fi
unset MASC_ROCQ_CHANGED

# The image ships Rocq 9.3.1, rocq-stdlib 9.2.0, OCaml 5.3.0+flambda and
# Python 3.11. It is published for linux/amd64 only; Apple silicon runs it
# under emulation.
VERIFIER_IMAGE="rocq/rocq-prover:9.3.1-ocaml-5.3.0-flambda@sha256:d394424a68ae68936c5497b74db6606f7d984fb0974c1805c0f74a649ac85c38"
VERIFIER_PLATFORM="linux/amd64"
# The image's entrypoint is `opam exec`, which looks for the opam root under
# $HOME and fails for any other uid. Put the switch's binaries on PATH instead.
VERIFIER_PATH="/home/rocq/.opam/5.3.0+flambda/bin:/usr/local/bin:/usr/bin:/bin"

if [[ "${MASC_ROCQ_DIRECT:-0}" != "1" ]]; then
  if command -v docker >/dev/null 2>&1; then
    if ! docker image inspect "$VERIFIER_IMAGE" >/dev/null 2>&1; then
      echo "Pulling pinned Rocq verifier image ($VERIFIER_IMAGE)..." >&2
      docker pull -q --platform "$VERIFIER_PLATFORM" "$VERIFIER_IMAGE" >&2
    fi
    docker_args=(--rm --network none --platform "$VERIFIER_PLATFORM" --entrypoint ""
                 -e MASC_ROCQ_DIRECT=1 -e "PATH=$VERIFIER_PATH")
    if [[ "$BLESS" -eq 1 ]]; then
      # Written extractions keep the caller's ownership on Linux hosts.
      docker_args+=(--user "$(id -u):$(id -g)" -e HOME=/tmp -v "$ROOT:/repo")
    else
      docker_args+=(-v "${ROOT}:/repo:ro")
    fi
    if [[ -n "$SINCE" ]]; then docker_args+=(-e "MASC_ROCQ_CHANGED=$CHANGED"); fi
    exec docker run "${docker_args[@]}" -w /repo "$VERIFIER_IMAGE" bash proofs/verify.sh "$@"
  elif command -v rocq >/dev/null 2>&1 && command -v ocamlopt >/dev/null 2>&1; then
    MASC_ROCQ_DIRECT=1
  else
    echo "verify.sh: neither docker nor (rocq + ocamlopt) found on PATH" >&2
    exit 1
  fi
fi

# Direct and container checks use the same compiler flags and local Python modules.
unset OCAMLPARAM COQPATH COQFLAGS COQEXTRAFLAGS COQLIB COQCORELIB ROCQPATH ROCQLIB ROCQRUNTIMELIB \
  OCAMLFIND_CONF OCAMLLIB CAMLLIB PYTHONPATH PYTHONHOME
for control in suites.tsv verify.sh proof_inventory.py verification_report.py composition_report.py; do
  if [[ -L "$ROOT/proofs" || -L "$ROOT/proofs/$control" || ! -f "$ROOT/proofs/$control" ]]; then
    echo "verify.sh: expected a regular verifier input: $control" >&2
    exit 1
  fi
done

# Directory, logical namespace, entry point, extraction, target, listed proofs.
if [[ ! -s "$ROOT/proofs/suites.tsv" ]]; then
  echo "verify.sh: empty proof registry" >&2
  exit 1
fi
SUITES=()
while IFS= read -r row || [[ -n "$row" ]]; do
  if [[ "$row" == *'|'* ]]; then
    echo "verify.sh: expected a tab-separated registry" >&2
    exit 1
  fi
  SUITES+=("${row//$'\t'/|}")
done < "$ROOT/proofs/suites.tsv"

INVENTORY="$ROOT/proofs/proof_inventory.py"
if [[ "$BLESS" -eq 1 ]]; then
  python3 -I -B "$INVENTORY" registry --bless "${SUITES[@]}"
else
  python3 -I -B "$INVENTORY" registry "${SUITES[@]}"
fi

if [[ "$WITH_TESTS" == 1 ]]; then
  # Keep the real extraction fixture on the same toolchain as this run.
  # -B prevents writes but still reads existing caches in a local checkout.
  (
    cache="$(mktemp -d)"
    trap 'rm -rf "$cache"' EXIT
    python3 -I -B -X "pycache_prefix=$cache" -m unittest discover \
      -s "$ROOT/scripts/ci/tests" -p 'test_rocq_*.py' >&2
  )
fi

REPORT="$ROOT/proofs/verification_report.py"
if [[ "$JSON" == 1 || "$COMPOSITION" == 1 ]]; then
  # Run the complete verifier from the same snapshot as the proof inputs.
  # A concurrent edit to this script must not affect a later shell read.
  operation=run
  if [[ "$COMPOSITION" == 1 ]]; then operation=composition; fi
  exec python3 -I -B "$REPORT" "$operation" "${SUITES[@]}"
fi

if [[ "${1:-}" == "--capture-stage" ]]; then
  # The parent owns this private copy, reads the staged artifacts and
  # removes the entire copy after reporting. No report comes from stdout.
  WORK="$ROOT/.rocq-stage"
  mkdir "$WORK"
  exec 1>&2
else
  WORK="$(mktemp -d)"
  trap 'rm -rf "$WORK"' EXIT
fi

rocq --version > "$WORK/rocq.version"
ocamlopt -version > "$WORK/ocaml.version"
cat "$WORK/rocq.version" "$WORK/ocaml.version"

# Suites that are checked at the same time. The CI runner has four cores.
# The three largest proofs take 3.7, 2.2 and 1.7 GB of memory, every other one
# about 0.5 GB. They are far apart in the registry, so they seldom meet.
JOBS=4
# Every step reads the registry as it was at the start of the run, and finds
# the folders of the suites here. No step makes a folder: when a run is
# stopped and has removed them, the steps that are left end at once.
printf '%s\n' "${SUITES[@]}" > "$WORK/suites"
cut -d '|' -f 4 "$WORK/suites" | (cd "$WORK" && xargs mkdir)
export ROOT WORK BLESS INVENTORY

# A file named after each step lists the suites the step is for, in registry
# order. A run on the whole registry lists every suite.
if [[ -n "$SINCE" ]]; then
  echo "=== Comparing with $SINCE ==="
  python3 -I -B "$ROOT/proofs/changed_suites.py" plan "$WORK" <<< "$CHANGED"
else
  cp "$WORK/suites" "$WORK/prove_decision"
  cp "$WORK/suites" "$WORK/check_suite"
  for spec in "${SUITES[@]}"; do
    if [[ -f "$ROOT/${spec%%|*}/Composition.v" ]]; then echo "$spec"; fi
  done > "$WORK/prove_composition"
fi

# Runs a step for the suites it is for, JOBS suites at a time and in registry
# order. Each suite gets a shell of its own, where a command that fails ends
# the step, and xargs fails when one of the suites did.
side_by_side() {
  local suites
  suites="$(< "$WORK/$1")"
  [[ -n "$suites" ]] || return 0
  printf '%s\n' "$suites" | tr '\n' '\0' |
    xargs -0 -n 1 -P "$JOBS" "$BASH" -euo pipefail -c '"$0" "$1"' "$1"
}

# Enters the stage of a suite. The step writes when it begins and ends, so the
# log of a run that was stopped shows where it was. The compilers name a file
# without its suite, so a step that fails says which suite it was. It ends with
# 1 whatever its command ended with: at 255 xargs would stop and leave the
# suites that are still running behind.
enter_suite() {
  IFS='|' read -r proof_dir logical main_v base target_dir expected_theorems <<< "$1"
  step="${FUNCNAME[1]} $proof_dir"
  echo "begin $step"
  trap '[[ $? == 0 ]] || { echo "ERROR: ${proof_dir} is not verified" >&2; exit 1; }; echo "end $step"' EXIT
  cd "$WORK/$base"
}

# Deprecated Rocq syntax is an error, so proofs stay in the forms of the
# pinned prover instead of collecting warnings.
rocq_compile() {
  rocq compile -q -w +deprecated "$@"
}

# Cross-suite theorems use the modules of the suites registered before
# theirs. Extraction still sees only the standalone decision module.
use_load_path() {
  load_path=(-Q . "$logical")
  [[ -f Composition.v ]] || return 0
  local name other
  while IFS='|' read -r _ name _ other _; do
    [[ "$other" != "$base" ]] || break
    load_path+=(-Q "$WORK/$other" "$name")
  done < "$WORK/suites"
}

# 2. Prove the decision and composition units and check every named proof.
# The registry preflight also checks every proof source for assumptions.
prove_decision() {
  enter_suite "$1"
  local source="$ROOT/$proof_dir"
  cp "$source/$main_v" "$source/Assumptions.v" "$source/Extract.v" .
  if [[ -f "$source/Composition.v" ]]; then
    cp "$source/Composition.v" .
  fi
  rocq_compile -Q . "$logical" "$main_v"
}

prove_composition() {
  enter_suite "$1"
  use_load_path
  rocq_compile "${load_path[@]}" Composition.v
}

# Rocq emits doc comments that can wrap differently across platforms. Disable
# docstring attachment in the compiler lexer so comparisons preserve literals
# and explicit attributes without comparing the generated documentation.
build_syntax_tree() (
  local build_dir
  build_dir="$(mktemp -d)"
  trap 'rm -rf "$build_dir"' EXIT
  cd "$build_dir"
  cat > syntax_tree.ml <<'OCAML'
let () =
  let path = Sys.argv.(1) in
  Lexer.handle_docstrings := false;
  Clflags.locations := false;
  Warnings.parse_options false "-a" |> ignore;
  try
    In_channel.with_open_bin path (fun input ->
      let lexbuf = Lexing.from_channel input in
      Location.init lexbuf path;
      if Filename.check_suffix path ".mli" then
        Printast.interface Format.std_formatter (Parse.interface lexbuf)
      else
        Printast.implementation Format.std_formatter (Parse.implementation lexbuf));
    Format.pp_print_flush Format.std_formatter ()
  with error ->
    Location.report_exception Format.err_formatter error;
    exit 1
OCAML
  ocamlopt -I +compiler-libs ocamlcommon.cmxa syntax_tree.ml -o "$WORK/syntax_tree"
)

syntax_tree() {
  "$WORK/syntax_tree" "$1" 2>&1
}

check_suite() {
  enter_suite "$1"
  use_load_path
  rocq_compile "${load_path[@]}" Assumptions.v > listed.txt
  # The hand-written list remains an inventory. Only the complete set
  # of canonical compiler names contributes to the closure verdict.
  local total closed_count
  total="$(python3 -I -B "$INVENTORY" generate "$logical" "$main_v" "$expected_theorems")"
  rocq_compile "${load_path[@]}" AllAssumptions.v > assumptions.txt
  closed_count="$(grep -c '^Closed under the global context$' assumptions.txt || true)"
  if [[ "$closed_count" != "$total" ]]; then
    echo "ERROR: expected ${total} 'Closed under the global context' lines, got ${closed_count}" >&2
    grep -v '^Closed under the global context$' assumptions.txt >&2
    exit 1
  fi
  if grep -q '^Axioms:' assumptions.txt; then
    echo "ERROR: at least one theorem depends on an axiom" >&2
    exit 1
  fi

  # 3. Extract OCaml code and forbid Obj.magic.
  rocq_compile -Q . "$logical" Extract.v
  python3 -I -B "$INVENTORY" complete "$logical" "$main_v" "$total" "$base"
  printf '%s\n' "$total" > checked-count
  if grep -n 'Obj\.magic' "${base}.ml" "${base}.mli"; then
    echo "ERROR: Obj.magic found in extracted OCaml for ${base}" >&2
    exit 1
  fi

  # 4. Compile extracted OCaml under MASC's root dune strict warning flags.
  ocamlopt -w +4+32+69 -w +33+37 -warn-error +a -c "${base}.mli" "${base}.ml"

  # 5. Regeneration is deferred until all suites pass.
  local comparison="same code as committed" committed expected found
  if [[ "$BLESS" -eq 1 ]]; then
    comparison="ready for regeneration"
  else
    for ext in mli ml; do
      committed="$ROOT/$target_dir/$base.$ext"
      if [[ ! -f "$committed" ]]; then
        echo "ERROR: missing committed extraction ${target_dir}/${base}.${ext} (run bash proofs/verify.sh --bless)" >&2
        exit 1
      fi
      if ! expected="$(syntax_tree "$committed")"; then
        printf '%s\n' "$expected" >&2
        echo "ERROR: ${target_dir}/${base}.${ext} is not OCaml" >&2
        exit 1
      fi
      found="$(syntax_tree "$base.$ext")"
      if [[ "$expected" != "$found" ]]; then
        diff -u -w "$committed" "$base.$ext" || true
        echo "ERROR: ${target_dir}/${base}.${ext} is not the extracted code (run bash proofs/verify.sh --bless)" >&2
        exit 1
      fi
      # The report publishes the committed file, now known to be this code.
      cp "$committed" "$base.$ext"
    done
  fi

  echo "OK: $proof_dir ($total/$total declarations closed, $expected_theorems listed, 0 Obj.magic, warnings clean, $comparison)"
}

export -f enter_suite rocq_compile use_load_path prove_decision syntax_tree check_suite

# A decision module reads only its own folder. A composition may use every
# composition registered before it, so these go one after another. What is
# left reads only modules that are finished by then.
echo "=== Proving the decision modules ==="
side_by_side prove_decision
echo "=== Proving the compositions in registry order ==="
while IFS= read -r spec <&3; do
  (prove_composition "$spec")
done 3< "$WORK/prove_composition"
echo "=== Checking assumptions and extractions ==="
if [[ "$BLESS" == 0 && -s "$WORK/check_suite" ]]; then
  build_syntax_tree
fi
side_by_side check_suite

if [[ "$BLESS" -eq 1 ]]; then
  python3 -I -B "$INVENTORY" install "$WORK" "${SUITES[@]}"
fi
