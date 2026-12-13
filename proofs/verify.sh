#!/usr/bin/env bash
# Verify every Rocq proof suite under proofs/ and check byte-for-byte parity
# with the committed OCaml extractions under lib/.
#
# Usage:
#   bash proofs/verify.sh          # check proofs, axioms, Obj.magic, warnings, and diff
#   bash proofs/verify.sh --bless  # re-verify and overwrite committed lib/ extractions
#
# Execution environment:
# - Uses the pinned Debian trixie Coq 8.20.1 + OCaml 5.3.0 container when
#   docker is available (and not already inside the verifier container), so
#   local runs and GitHub Actions CI run the identical coqc version and emit
#   identical bytes.
# - Set MASC_ROCQ_DIRECT=1 (used inside the container or when coqc 8.20.1 and
#   ocamlopt are already installed on PATH) to run directly without Docker.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BLESS=0
for arg in "$@"; do
  case "$arg" in
    --bless) BLESS=1 ;;
    -h|--help)
      sed -n '2,15p' "$0"
      exit 0
      ;;
    *)
      echo "verify.sh: unknown argument: $arg" >&2
      exit 2
      ;;
  esac
done

BASE_IMAGE="python:3.12-slim@sha256:191083cdf6c7bda8c76158983163ead5d5cf7b77cf3033e805bb0f5296f51b4b"
VERIFIER_IMAGE="masc-rocq-verifier:debian-trixie-coq-8.20"

if [[ "${MASC_ROCQ_DIRECT:-0}" != "1" ]]; then
  if command -v docker >/dev/null 2>&1; then
    if ! docker image inspect "$VERIFIER_IMAGE" >/dev/null 2>&1; then
      echo "Building pinned Rocq verifier image ($VERIFIER_IMAGE)..." >&2
      docker build -q -t "$VERIFIER_IMAGE" - <<EOF
FROM ${BASE_IMAGE}
RUN apt-get update && apt-get install -y --no-install-recommends coq ocaml-nox diffutils grep \\
    && rm -rf /var/lib/apt/lists/*
EOF
    fi
    docker_args=(--rm --network none -e MASC_ROCQ_DIRECT=1 -v "${ROOT}:/repo")
    if [[ "$BLESS" -eq 0 ]]; then
      docker_args=(--rm --network none -e MASC_ROCQ_DIRECT=1 -v "${ROOT}:/repo:ro")
    fi
    exec docker run "${docker_args[@]}" -w /repo "$VERIFIER_IMAGE" bash proofs/verify.sh "$@"
  elif command -v coqc >/dev/null 2>&1 && command -v ocamlopt >/dev/null 2>&1; then
    MASC_ROCQ_DIRECT=1
  else
    echo "verify.sh: neither docker nor (coqc + ocamlopt) found on PATH" >&2
    exit 1
  fi
fi

# Suite registry: "<proof_dir>|<coq_logical_name>|<main_v>|<extracted_base>|<target_dir>|<expected_theorems>"
SUITES=(
  "proofs/goal_phase|MascGoalPhase|GoalPhaseLaws.v|goal_phase_laws|lib/goal|12"
  "proofs/sandbox_profile|MascSandboxProfile|SandboxProfileLaws.v|keeper_sandbox_profile_laws|lib/keeper_types_profile_sandbox|19"
  "proofs/task_lifecycle|MascTaskLifecycle|TaskLifecycleLaws.v|workspace_task_lifecycle_laws|lib/workspace|36"
  "proofs/turn_fsm|MascTurnFsm|TurnFsmLaws.v|turn_fsm_laws|lib/turn_fsm|15"
  "proofs/receipt_wait_state|MascReceiptWaitState|ReceiptWaitStateLaws.v|keeper_receipt_wait_state_laws|lib/keeper_chat_operations|42"
  "proofs/keeper_state_machine|MascKeeperStateMachine|KeeperStateMachineLaws.v|keeper_state_machine_laws|lib/keeper_registry|13"
  "proofs/turn_log|MascTurnLog|TurnLogLaws.v|keeper_turn_log_laws|lib/keeper|105"
  "proofs/turn_phase|MascTurnPhase|TurnPhaseLaws.v|keeper_turn_phase_laws|lib/keeper_registry|15"
  "proofs/chat_operation_reducer|MascChatOperationReducer|ChatOperationReducerLaws.v|keeper_chat_operation_reducer_laws|lib/keeper_chat_operations|17"
  "proofs/keeper_heartbeat|MascKeeperHeartbeat|KeeperHeartbeatLaws.v|keeper_heartbeat_laws|lib/keeper_heartbeat_laws|19"
  "proofs/server_state_product|MascServerStateProduct|ServerStateProductLaws.v|server_state_product_laws|lib/server_state_product_laws|23"
  "proofs/tool_dispatch|MascToolDispatch|ToolDispatchLaws.v|tool_dispatch_laws|lib/tool_dispatch_laws|15"
  "proofs/runtime_concurrency|MascRuntimeConcurrency|RuntimeConcurrencyLaws.v|runtime_concurrency_laws|lib/runtime_concurrency_laws|35"
  "proofs/keeper_scheduling|MascKeeperScheduling|KeeperSchedulingLaws.v|keeper_scheduling_laws|lib/keeper_scheduling_laws|24"
  "proofs/writer_questions|MascWriterQuestion|WriterQuestionLaws.v|librarian_question_laws|lib/librarian|58"
  "proofs/writer_registry|MascWriterRegistry|WriterRegistryLaws.v|librarian_registry_laws|lib/librarian|42"
  "proofs/patchbay_wake|MascPatchbayWake|PatchbayWakeLaws.v|patchbay_wake_laws|lib/patchbay|21"
  "proofs/patchbay_heard_at|MascPatchbayHeardAt|PatchbayHeardAtLaws.v|patchbay_heard_at_laws|lib/patchbay_heard_at_laws|8"
  "proofs/librarian_bottom|MascLibrarianBottom|LibrarianBottomLaws.v|librarian_bottom_laws|lib/librarian|96"
  "proofs/board_attention|MascBoardAttention|BoardAttentionLaws.v|keeper_board_attention_laws|lib/keeper_board_attention_laws|21"
  "proofs/event_queue_transition|MascEventQueueTransition|EventQueueTransitionLaws.v|keeper_event_queue_transition_laws|lib/keeper_event_queue_transition_laws|19"
  "proofs/patchbay_join|MascPatchbayJoin|PatchbayJoinLaws.v|patchbay_join_laws|lib/patchbay_join_laws|11"
  "proofs/writer_observation|MascWriterObservation|WriterObservationLaws.v|librarian_observation_laws|lib/librarian|101"
  "proofs/row_facts|MascRowFacts|RowFactsLaws.v|fact_cell_laws|lib/core|52"
  "proofs/curator_narrowing|MascCuratorNarrowing|CuratorNarrowingLaws.v|workspace_memory_narrowing_laws|lib/workspace_memory|77"
  "proofs/turn_reader|MascTurnReader|TurnReaderLaws.v|librarian_reader_laws|lib/librarian|56"
  "proofs/librarian_width|MascLibrarianWidth|LibrarianWidthLaws.v|librarian_width_laws|lib/librarian|50"
  "proofs/turn_delivery|MascTurnDelivery|TurnDeliveryLaws.v|librarian_delivery_laws|lib/librarian|130"
  "proofs/writer_recovery|MascWriterRecovery|WriterRecoveryLaws.v|librarian_recovery_laws|lib/librarian|99"
  "proofs/writer_progress|MascWriterProgress|WriterProgressLaws.v|librarian_progress_laws|lib/librarian|127"
  "proofs/runtime_standing|MascRuntimeStanding|RuntimeStandingLaws.v|runtime_standing_laws|lib/runtime_standing_laws|13"
  "proofs/writer_budget|MascWriterBudget|WriterBudgetLaws.v|keeper_memory_budget_laws|lib/keeper|65"
)

INVENTORY="$ROOT/proofs/proof_inventory.py"
if [[ "$BLESS" -eq 1 ]]; then
  python3 "$INVENTORY" registry --bless "${SUITES[@]}"
else
  python3 "$INVENTORY" registry "${SUITES[@]}"
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

coqc --version
ocamlopt -version

verify_suite() {
  local spec="$1"
  local proof_dir logical main_v base target_dir expected_theorems
  IFS='|' read -r proof_dir logical main_v base target_dir expected_theorems <<< "$spec"

  echo "=== Verifying ${proof_dir} (${logical}) ==="

  # 1. Forbid Admitted, admit, or Axiom in proof sources (stripping (* ... *) comments).
  python3 - "$ROOT/$proof_dir" <<'PY'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
def strip_comments(s: str) -> str:
    out, depth, i, n = [], 0, 0, len(s)
    while i < n:
        if i + 1 < n and s[i] == '(' and s[i+1] == '*':
            depth += 1
            i += 2
        elif depth > 0 and i + 1 < n and s[i] == '*' and s[i+1] == ')':
            depth -= 1
            i += 2
        elif depth == 0:
            out.append(s[i])
            i += 1
        else:
            i += 1
    return ''.join(out)

for vfile in sorted(root.glob("*.v")):
    code = strip_comments(vfile.read_text(encoding="utf-8"))
    for tok in (r"\bAdmitted\b", r"\badmit\b", r"\bAxiom\b", r"\bAxioms\b", r"\bParameter\b", r"\bParameters\b", r"\bConjecture\b"):
        m = re.search(tok, code)
        if m:
            print(f"ERROR: forbidden token {m.group(0)!r} found in {vfile}", file=sys.stderr)
            sys.exit(1)
PY

  local stage="$WORK/$base"
  mkdir -p "$stage"
  cp "$ROOT/$proof_dir"/*.v "$stage/"

  (
    cd "$stage"
    # 2. Prove the decision and composition units and check every named proof.
    coqc -Q . "$logical" "$main_v"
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
      coqc "${load_path[@]}" Composition.v
    fi
    coqc "${load_path[@]}" Assumptions.v > assumptions.txt
    # Compiler identities distinguish identically named lemmas in different
    # scopes. Generate checks for every proof outside the curated inventory.
    local extra total closed_count
    extra="$(python3 "$INVENTORY" supplement "$logical" "$main_v" "$expected_theorems")"
    total=$((expected_theorems + extra))
    if (( extra > 0 )); then
      coqc "${load_path[@]}" Supplement.v >> assumptions.txt
    fi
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
    coqc -Q . "$logical" Extract.v
    python3 "$INVENTORY" complete "$logical" "$main_v" "$expected_theorems" "$extra"
    printf '%s\n' "$total" > checked-count
    if grep -n 'Obj\.magic' "${base}.ml" "${base}.mli"; then
      echo "ERROR: Obj.magic found in extracted OCaml for ${base}" >&2
      exit 1
    fi

    # 4. Compile extracted OCaml under MASC's root dune strict warning flags.
    ocamlopt -w +4+32+69 -w +33+37 -warn-error +a -c "${base}.mli" "${base}.ml"
  )

  # 5. Either bless or verify byte-for-byte parity with committed lib/ files.
  for ext in mli ml; do
    local gen="${stage}/${base}.${ext}"
    local committed="${ROOT}/${target_dir}/${base}.${ext}"
    if [[ "$BLESS" -eq 1 ]]; then
      cp "$gen" "$committed"
      echo "Blessed ${target_dir}/${base}.${ext}"
    else
      if [[ ! -f "$committed" ]]; then
        echo "ERROR: missing committed extraction ${target_dir}/${base}.${ext} (run bash proofs/verify.sh --bless)" >&2
        exit 1
      fi
      diff -u "$committed" "$gen"
    fi
  done

  local verified
  verified="$(cat "$stage/checked-count")"
  echo "OK: ${proof_dir} (${verified}/${verified} proofs closed, ${expected_theorems} listed, 0 Obj.magic, warnings clean, byte-identical)"
}

for spec in "${SUITES[@]}"; do
  verify_suite "$spec"
done
