#!/usr/bin/env bash
# Verify every Rocq proof suite under proofs/ and check byte-for-byte parity
# with the committed OCaml extractions under lib/.
#
# Usage:
#   bash proofs/verify.sh          # check proofs, axioms, Obj.magic, warnings, and diff
#   bash proofs/verify.sh --with-tests # also run verifier tests under the pinned compilers
#   bash proofs/verify.sh --json   # emit a receipt to stdout after a successful check
#   bash proofs/verify.sh --composition # include the cross-suite dependency evidence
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
for arg in "$@"; do
  case "$arg" in
    --bless) BLESS=1 ;;
    --json) JSON=1 ;;
    --composition) COMPOSITION=1 ;;
    --with-tests) WITH_TESTS=1 ;;
    --capture-stage)
      # Internal handoff to the parent that owns a disposable snapshot.
      if [[ $# != 1 || "$ROOT" != "${MASC_ROCQ_CAPTURE_ROOT:-}" ]]; then
        echo "verify.sh: expected an isolated verification snapshot" >&2
        exit 2
      fi
      ;;
    -h|--help)
      sed -n '2,18p' "$0"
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

# Deprecated Rocq syntax is an error, so proofs stay in the forms of the
# pinned prover instead of collecting warnings.
ROCQ_COMPILE=(rocq compile -q -w +deprecated)

rocq --version > "$WORK/rocq.version"
ocamlopt -version > "$WORK/ocaml.version"
cat "$WORK/rocq.version" "$WORK/ocaml.version"

verify_suite() {
  local spec="$1"
  local proof_dir logical main_v base target_dir expected_theorems
  IFS='|' read -r proof_dir logical main_v base target_dir expected_theorems <<< "$spec"

  echo "=== Verifying ${proof_dir} (${logical}) ==="

  # The registry preflight also checks every proof source for assumptions.
  local stage="$WORK/$base"
  mkdir -p "$stage"
  local source="$ROOT/$proof_dir"
  cp "$source/$main_v" "$source/Assumptions.v" "$source/Extract.v" "$stage/"
  if [[ -f "$source/Composition.v" ]]; then
    cp "$source/Composition.v" "$stage/"
  fi

  (
    cd "$stage"
    # 2. Prove the decision and composition units and check every named proof.
    "${ROCQ_COMPILE[@]}" -Q . "$logical" "$main_v"
    # Cross-suite theorems use the modules just verified, in registry
    # order. Extraction still sees only the standalone decision module.
    local -a load_path=(-Q . "$logical")
    if [[ -f Composition.v ]]; then
      local dep dep_name dep_base
      for dep in "${SUITES[@]}"; do
        IFS='|' read -r _ dep_name _ dep_base _ <<< "$dep"
        [[ "$dep_base" != "$base" ]] || break
        load_path+=(-Q "$WORK/$dep_base" "$dep_name")
      done
      "${ROCQ_COMPILE[@]}" "${load_path[@]}" Composition.v
    fi
    "${ROCQ_COMPILE[@]}" "${load_path[@]}" Assumptions.v > listed.txt
    # The hand-written list remains an inventory. Only the complete set
    # of canonical compiler names contributes to the closure verdict.
    local total closed_count
    total="$(python3 -I -B "$INVENTORY" generate "$logical" "$main_v" "$expected_theorems")"
    "${ROCQ_COMPILE[@]}" "${load_path[@]}" AllAssumptions.v > assumptions.txt
    cat assumptions.txt
    closed_count="$(grep -c '^Closed under the global context$' assumptions.txt || true)"
    if [[ "$closed_count" != "$total" ]]; then
      echo "ERROR: expected ${total} 'Closed under the global context' lines, got ${closed_count}" >&2
      exit 1
    fi
    if grep -q '^Axioms:' assumptions.txt; then
      echo "ERROR: at least one theorem depends on an axiom" >&2
      exit 1
    fi

    # 3. Extract OCaml code and forbid Obj.magic.
    "${ROCQ_COMPILE[@]}" -Q . "$logical" Extract.v
    python3 -I -B "$INVENTORY" complete "$logical" "$main_v" "$total" "$base"
    printf '%s\n' "$total" > checked-count
    if grep -n 'Obj\.magic' "${base}.ml" "${base}.mli"; then
      echo "ERROR: Obj.magic found in extracted OCaml for ${base}" >&2
      exit 1
    fi

    # 4. Compile extracted OCaml under MASC's root dune strict warning flags.
    ocamlopt -w +4+32+69 -w +33+37 -warn-error +a -c "${base}.mli" "${base}.ml"
  )

  # 5. Regeneration is deferred until all suites pass.
  local verified comparison=byte-identical
  if [[ "$BLESS" -eq 1 ]]; then
    comparison="ready for regeneration"
  else
    for ext in mli ml; do
      local gen="$stage/$base.$ext"
      local committed="$ROOT/$target_dir/$base.$ext"
      if [[ ! -f "$committed" ]]; then
        echo "ERROR: missing committed extraction ${target_dir}/${base}.${ext} (run bash proofs/verify.sh --bless)" >&2
        exit 1
      fi
      diff -u "$committed" "$gen"
    done
  fi

  verified="$(cat "$stage/checked-count")"
  echo "OK: $proof_dir ($verified/$verified declarations closed, $expected_theorems listed, 0 Obj.magic, warnings clean, $comparison)"
}

for spec in "${SUITES[@]}"; do
  verify_suite "$spec"
done

if [[ "$BLESS" -eq 1 ]]; then
  python3 -I -B "$INVENTORY" install "$WORK" "${SUITES[@]}"
fi
