#!/usr/bin/env bash
# Coding-outcome eval runner.
#
# One isolated server admits a dedicated Docker Keeper for each case, model
# and repeat. The native corpus uses its local oracle. SWE-bench Verified
# exports the Keeper's patch for independent upstream grading.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CASES_DIR="${CODING_EVAL_CASES_DIR:-${ROOT_DIR}/benchmarks/coding/cases}"
BENCHMARK=corpus
SWEBENCH_TOOL="${ROOT_DIR}/scripts/harness/lib/coding_eval_swebench.py"
OUT_DIR="${CODING_EVAL_OUT_DIR:-}"
MODELS="${CODING_EVAL_MODELS:-}"
CASE_IDS="${CODING_EVAL_CASE_IDS:-}"
REPEATS="${CODING_EVAL_REPEATS:-}"
PASS_AT_K="${CODING_EVAL_K:-1}"
MEMORY_MODE="${CODING_EVAL_MEMORY_MODE:-}"
EXECUTION_MODE="${CODING_EVAL_EXECUTION_MODE:-live}"
MANIFEST="${CODING_EVAL_MANIFEST:-}"
PORT="${CODING_EVAL_PORT:-}"
POLL_INTERVAL_SEC="${CODING_EVAL_POLL_INTERVAL_SEC:-2}"
TIMEOUT_SEC="${CODING_EVAL_MCP_TIMEOUT_SEC:-30}"
BUILD_DIR="${DUNE_BUILD_DIR:-_build}"
if [[ "${BUILD_DIR}" != /* ]]; then BUILD_DIR="${ROOT_DIR}/${BUILD_DIR}"; fi
SERVER_EXE="${BUILD_DIR}/default/bin/main_eio.exe"
CLI_EXE="${BUILD_DIR}/default/test/coding_eval_report_cli.exe"
REGISTERED_ASSIGNMENTS=()

SERVER_PID=""
LIVE_RUN_DIR=""
TARGET_DIR=""
MCP_SESSION_HEADER_FILE=""
CONFIG_DIR=""
SERVER_LOG=""
GRADER_IMAGE_ID=""
EXPERIMENT_DIGEST=""
PENDING_KEEPER_SHUTDOWN=()

usage() {
  cat >&2 <<'EOF'
Usage:
  scripts/harness_coding_eval.sh --models provider:model[,provider:model]
                                 [--benchmark corpus|swebench-verified]
                                 [--cases DIR] [--case-ids CSV] [--repeats N]
                                 [--out DIR] [--k N] [--port N]
                                 [--memory-mode seeded|verified|filtered|source-bound|off]
                                 [--execution-mode live|matrix]
                                 [--manifest FILE]

Runs each selected case on a dedicated Docker Keeper and records its receipt.
The corpus produces runs.jsonl and a coding report. SWE-bench Verified
produces swebench-predictions/index.json and one official predictions JSONL
per model and repeat. A new experiment requires a new --out directory.
Set CODING_EVAL_SKIP_BUILD=1 to use existing server and report executables.
EOF
}

# shellcheck source=scripts/harness/lib/test_framework.sh
source "${ROOT_DIR}/scripts/harness/lib/test_framework.sh"
# shellcheck source=scripts/harness/lib/server_bootstrap.sh
source "${ROOT_DIR}/scripts/harness/lib/server_bootstrap.sh"
# shellcheck source=scripts/harness/lib/mcp_call.sh
source "${ROOT_DIR}/scripts/harness/lib/mcp_call.sh"
# shellcheck source=scripts/harness/lib/coding_eval_evidence.sh
source "${ROOT_DIR}/scripts/harness/lib/coding_eval_evidence.sh"

release_episode_keeper() {
  [[ -n "${PENDING_KEEPER_SHUTDOWN[0]:-}" ]] || return 0
  if ! request_keeper_shutdown "${PENDING_KEEPER_SHUTDOWN[@]}"; then
    echo "Keeper shutdown request unconfirmed: ${PENDING_KEEPER_SHUTDOWN[0]}" >&2
    return 1
  fi
  PENDING_KEEPER_SHUTDOWN=()
}

cleanup() {
  release_episode_keeper || true
  [[ -z "$MCP_SESSION_HEADER_FILE" ]] || rm -f -- "$MCP_SESSION_HEADER_FILE"
  harness_stop_server "${SERVER_PID}" 10
}
trap cleanup EXIT

while [[ $# -gt 0 ]]; do
  case "$1" in
    --cases) CASES_DIR="$2"; shift 2 ;;
    --benchmark) BENCHMARK="$2"; shift 2 ;;
    --out) OUT_DIR="$2"; shift 2 ;;
    --models) MODELS="$2"; shift 2 ;;
    --case-ids) CASE_IDS="$2"; shift 2 ;;
    --repeats) REPEATS="$2"; shift 2 ;;
    --k) PASS_AT_K="$2"; shift 2 ;;
    --memory-mode) MEMORY_MODE="$2"; shift 2 ;;
    --execution-mode) EXECUTION_MODE="$2"; shift 2 ;;
    --manifest) MANIFEST="$2"; shift 2 ;;
    --port) PORT="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; usage; exit 2 ;;
  esac
done

case "${BENCHMARK}" in
  corpus) REPEATS="${REPEATS:-2}"; MEMORY_MODE="${MEMORY_MODE:-seeded}" ;;
  swebench-verified)
    REPEATS="${REPEATS:-1}"
    MEMORY_MODE="${MEMORY_MODE:-off}"
    if [[ "${MEMORY_MODE}" != off ]]; then
      echo "SWE-bench cases have no synthetic memory seed; use --memory-mode off" >&2
      exit 2
    fi
    ;;
  *) echo "unknown benchmark: ${BENCHMARK}" >&2; exit 2 ;;
esac

if [[ "${MEMORY_MODE}" != "seeded" && "${MEMORY_MODE}" != "verified" && "${MEMORY_MODE}" != "filtered" && "${MEMORY_MODE}" != "source-bound" && "${MEMORY_MODE}" != "off" ]]; then
  echo "--memory-mode must be seeded, verified, filtered, source-bound, or off, got: ${MEMORY_MODE}" >&2
  exit 2
fi

if [[ "${EXECUTION_MODE}" != "live" && "${EXECUTION_MODE}" != "matrix" ]]; then
  echo "--execution-mode must be live or matrix, got: ${EXECUTION_MODE}" >&2
  exit 2
fi

require_cmd jq
require_cmd curl
require_cmd python3

if [[ -z "${MODELS}" ]]; then
  echo "--models is required (example: --models ollama:qwen3-coder)" >&2
  usage
  exit 2
fi
if [[ ! -d "${CASES_DIR}" ]]; then
  echo "case corpus not found: ${CASES_DIR}" >&2
  exit 2
fi
if [[ -z "${OUT_DIR}" ]]; then
  OUT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/coding-eval.XXXXXX")"
fi
mkdir -p "${OUT_DIR}/runs"
OUT_DIR="$(cd -- "${OUT_DIR}" && pwd -P)"
RUNS_JSONL="${OUT_DIR}/runs.jsonl"

ensure_cli_built() {
  if [[ "${CODING_EVAL_SKIP_BUILD:-0}" == "1" ]]; then
    local binary
    for binary in "${SERVER_EXE}" "${CLI_EXE}"; do
      if [[ ! -x "${binary}" ]]; then
        echo "coding eval failed: prebuilt executable missing: ${binary}" >&2
        return 1
      fi
    done
  else
    (cd "${ROOT_DIR}" && DUNE_BUILD_DIR="${BUILD_DIR}" scripts/dune-local.sh build ./test/coding_eval_report_cli.exe ./bin/main_eio.exe >/dev/null)
  fi
}

selected_case_dirs() {
  local dir case_id
  if [[ "${BENCHMARK}" == swebench-verified ]]; then
    jq -r --arg root "${CASES_DIR}" '.case_ids[] | $root + "/" + .' "${OUT_DIR}/swebench-plan.json"
    return
  fi
  for dir in "${CASES_DIR}"/*/; do
    [[ -f "${dir}/case.json" ]] || continue
    case_id="$(jq -r '.id' "${dir}/case.json")"
    if [[ -n "${CASE_IDS}" ]]; then
      case ",${CASE_IDS}," in
        *",${case_id},"*) printf '%s\n' "${dir%/}" ;;
        *) ;;
      esac
    else
      printf '%s\n' "${dir%/}"
    fi
  done
}

context_recovery_cases_selected() {
  [[ "${BENCHMARK}" == corpus ]] || return 1
  local case_dir
  while IFS= read -r case_dir; do
    if [[ -f "${case_dir}/memory.json" || -f "${case_dir}/source-memory.json" ]]; then
      return 0
    fi
  done < <(selected_case_dirs)
  return 1
}

# A binding the copied config already declares is used as configured. Any
# other request is bound by its complete original identity: replacing
# punctuation would merge distinct provider/model names into one runtime.
model_alias_of() {
  python3 "${ROOT_DIR}/scripts/harness/lib/coding_eval_inputs.py" model-alias \
    --runtime-config "${CONFIG_DIR}/runtime.toml" --provider "$1" --model "$2"
}

run_id_of() {
  python3 "${ROOT_DIR}/scripts/harness/lib/coding_eval_inputs.py" run-id \
    --provider "$1" --model "$2" --case-id "$3" --run-index "$4" \
    --experiment-digest "${EXPERIMENT_DIGEST}" --memory-mode "${MEMORY_MODE}"
}

# The server dispatches only runtimes declared in runtime.toml, so a model
# asked for on the command line must exist there as a binding. The
# declaration goes into this invocation's isolated config copy only; the repo
# config is not touched.
declare_requested_runtimes() {
  local runtime_toml="${CONFIG_DIR}/runtime.toml"
  local entry provider model alias
  local -a entries
  IFS=',' read -r -a entries <<< "${MODELS}"
  for entry in "${entries[@]}"; do
    provider="${entry%%:*}"
    model="${entry#*:}"
    alias="$(model_alias_of "${provider}" "${model}")"
    if grep -qF "[${provider}.${alias}]" "${runtime_toml}" \
      || grep -qF "[${provider}.\"${alias}\"]" "${runtime_toml}"; then
      continue
    fi
    if ! grep -qF "[models.${alias}]" "${runtime_toml}" \
      && ! grep -qF "[models.\"${alias}\"]" "${runtime_toml}"; then
      printf '\n[models."%s"]\napi-name = "%s"\nmax-context = 32768\ntools-support = true\nstreaming = true\n' \
        "${alias}" "${model}" >> "${runtime_toml}"
    fi
    printf '\n[%s."%s"]\nmax-concurrent = 1\n' \
      "${provider}" "${alias}" >> "${runtime_toml}"
    echo "[coding-eval] declared runtime ${provider}.${alias} (api-name ${model}) in the isolated config copy" >&2
  done
}

freeze_executables() {
  local bin_dir="${LIVE_RUN_DIR}/bin"
  mkdir -m 700 "${bin_dir}"
  python3 "${ROOT_DIR}/scripts/harness/lib/coding_eval_inputs.py" freeze-executable "${SERVER_EXE}" "${bin_dir}/masc" || return 1
  python3 "${ROOT_DIR}/scripts/harness/lib/coding_eval_inputs.py" freeze-executable "${CLI_EXE}" "${bin_dir}/coding_eval_report" || return 1
  SERVER_EXE="${bin_dir}/masc"
  CLI_EXE="${bin_dir}/coding_eval_report"
}

# Context-recovery cases run with memory recall on and the Librarian off
# (#31913). Memory OS reads both from runtime.toml only, so they go into this
# invocation's config copy before experiment_inputs freezes it.
declare_context_recovery_memory() {
  context_recovery_cases_selected || return 0
  if ! MASC_CONFIG_DIR="${CONFIG_DIR}" "${SERVER_EXE}" config set --base-path "${TARGET_DIR}" \
    memory_os.recall=true memory_os.librarian=false >/dev/null; then
    echo "coding eval failed: could not set [memory_os] recall and librarian in ${CONFIG_DIR}/runtime.toml" >&2
    exit 1
  fi
}

# The copied config ships `https_port = 8938`, the port an installed server
# already holds. The server reads that port from runtime.toml only, so the
# isolated server turns its TLS listener off in this copy.
turn_off_https_listener() {
  if ! MASC_CONFIG_DIR="${CONFIG_DIR}" "${SERVER_EXE}" config set --base-path "${TARGET_DIR}" \
    transport.https_port=0 >/dev/null; then
    echo "coding eval failed: could not set [transport] https_port in ${CONFIG_DIR}/runtime.toml" >&2
    exit 1
  fi
}

prepare_live_environment() {
  require_cmd docker
  local run_suffix
  run_suffix="$(date +%Y%m%d_%H%M%S)-$$"
  LIVE_RUN_DIR="${OUT_DIR}/live-${run_suffix}"
  TARGET_DIR="${LIVE_RUN_DIR}/target"
  CONFIG_DIR="${TARGET_DIR}/.masc/config"
  SERVER_LOG="${LIVE_RUN_DIR}/server.log"
  mkdir -p "${TARGET_DIR}" "${CONFIG_DIR}"
  freeze_executables
  cp -R "${ROOT_DIR}/config/." "${CONFIG_DIR}"
  turn_off_https_listener
  # The eval Keeper names `base`, which the copied catalog lists with no build.
  # Promote the fixture image CI builds into Docker. The host file holds
  # builds only: the binary ships the names, `ocaml` included.
  local base_image="masc-sandbox-test:ci"
  if ! GRADER_IMAGE_ID="$(docker image inspect "${base_image}" --format '{{.Id}}')"; then
    echo "coding eval failed: ${base_image} is not in Docker's image store; build it with \`masc sandbox-image --tag ${base_image}\`" >&2
    exit 1
  fi
  printf '[images.base.docker]\nreference = "%s"\n' \
    "${GRADER_IMAGE_ID}" > "${CONFIG_DIR}/sandbox-image-builds.toml"
  declare_requested_runtimes
  declare_context_recovery_memory
  if [[ -z "${PORT}" ]]; then
    PORT="$(harness_pick_free_port)"
  fi
}

# The experiment owns input identity. A runtime limit or model name alone is
# not enough to reuse a receipt produced by another corpus/configuration.
experiment_inputs() {
  local -a arguments=(capture --root "${ROOT_DIR}" --cases "${CASES_DIR}"
    --runtime-config "${CONFIG_DIR}/runtime.toml"
    --binary "${SERVER_EXE}"
    --report-binary "${CLI_EXE}" --models "${MODELS}"
    --memory-mode "${MEMORY_MODE}" --execution-mode "${EXECUTION_MODE}"
    --image "${GRADER_IMAGE_ID}" --out "${OUT_DIR}/experiment.json")
  if [[ -n "${REGISTERED_ASSIGNMENTS[*]:-}" ]]; then
    arguments+=("${REGISTERED_ASSIGNMENTS[@]}")
  fi
  if [[ -n "${MANIFEST}" ]]; then
    arguments+=(--acceptance-manifest "${MANIFEST}")
  fi
  if [[ "${BENCHMARK}" == swebench-verified ]]; then
    arguments+=(--swebench-plan "${OUT_DIR}/swebench-plan.json")
  fi
  python3 "${ROOT_DIR}/scripts/harness/lib/coding_eval_inputs.py" "${arguments[@]}" "$@"
}

managed_asset_receipt() {
  python3 "${ROOT_DIR}/scripts/harness/lib/coding_eval_inputs.py" managed-assets \
    --runtime "${CONFIG_DIR}" --experiment "${OUT_DIR}/experiment.json" \
    --out "${OUT_DIR}/effective-managed-assets.json" "$@"
}

assert_experiment_inputs() {
  local observed
  observed="$(experiment_inputs --check)" || return 1
  [[ "${observed}" == "${EXPERIMENT_DIGEST}" ]] || return 1
  managed_asset_receipt --check
}

# All stages use one captured candidate and fresh isolated Docker graders.
# Host code handles bytes only; no candidate verifier/import/build runs here.
grade_case_stages() {
  local case_dir="$1" workspace="$2" run_dir="$3"
  assert_experiment_inputs >/dev/null || return 125
  python3 "${ROOT_DIR}/scripts/harness/lib/coding_eval_sandbox.py" \
    --case "${case_dir}" --workspace "${workspace}" \
    --image "${GRADER_IMAGE_ID}" --stage all --output "${run_dir}"
}

start_live_server() {
  if lsof -iTCP:"${PORT}" -sTCP:LISTEN -t >/dev/null 2>&1; then
    echo "coding eval failed: port ${PORT} already has a listener" >&2
    return 1
  fi
  # Keep the eval within the identity of its own private workspace.
  unset MCP_TOKEN MCP_AUTH_TOKEN MASC_TOKEN

  # Launch the executable recorded in experiment.json. run-local builds again
  # and may replace that binary after the experiment inputs have been frozen.
  SERVER_PID="$(
    unset OLLAMA_CLOUD_API_KEY
    export MASC_CONFIG_DIR="${CONFIG_DIR}"
    export MASC_HARNESS_KEEPER_AUTONOMOUS_ENABLED=0
    harness_start_server "${SERVER_EXE}" "${PORT}" "${TARGET_DIR}" "${SERVER_LOG}"
  )" || return 1

  if ! harness_wait_for_health "${PORT}" 180 || ! kill -0 "${SERVER_PID}" 2>/dev/null; then
    harness_print_log_tail "${SERVER_LOG}" 120
    echo "coding eval failed: server did not become healthy on port ${PORT}" >&2
    exit 1
  fi

  local session_file
  if ! session_file="$(MASC_CONFIG_DIR="${CONFIG_DIR}" "${SERVER_EXE}" login --base-path "${TARGET_DIR}" \
        --port "${PORT}" --json | jq -er '.session_file | strings | select(length > 0)')"; then
    echo "coding eval failed: could not sign in to the workspace server" >&2
    return 1
  fi
  if [[ "$session_file" != "${TARGET_DIR}/.masc/auth/local-operator.session" || ! -s "$session_file" ]]; then
    echo "coding eval failed: the workspace login provided no local operator session" >&2
    return 1
  fi
  MCP_SESSION_HEADER_FILE="$(harness_mktemp_file "masc-coding-session" ".headers")" || return 1
  harness_write_operator_session_headers "$PORT" "$TARGET_DIR" "$MCP_SESSION_HEADER_FILE" || return 1
  export MCP_SESSION_HEADER_FILE

  MCP_URL="http://127.0.0.1:${PORT}/mcp"
  export MCP_URL
  # /health can answer while the MCP session layer is still in its lazy-init
  # phase, so a single initialize can land in that window under load.
  local init_attempt initialized=0
  for init_attempt in 1 2 3 4 5 6; do
    if initialize_mcp_session; then
      initialized=1
      break
    fi
    sleep 5
  done
  if [[ "${initialized}" != "1" ]]; then
    harness_print_log_tail "${SERVER_LOG}" 120
    echo "coding eval failed: MCP initialize did not return a session id" >&2
    exit 1
  fi
}

harness_prompt_asset() {
  local name="$1"
  local path="${ROOT_DIR}/scripts/harness/prompts/${name}.txt"
  if [[ ! -r "${path}" ]]; then
    echo "missing required harness prompt asset: ${path}" >&2
    return 1
  fi
  cat "${path}"
}

coding_keeper_instructions() {
  case "${BENCHMARK}" in
    corpus) harness_prompt_asset "coding_keeper" ;;
    swebench-verified) harness_prompt_asset "coding_swebench_keeper" ;;
  esac
}

keeper_tool_call_names() {
  local keeper_name="$1"
  local log_dir="${TARGET_DIR}/.masc/tool_calls"
  if [[ ! -d "${log_dir}" ]]; then
    printf '[]'
    return 0
  fi
  find "${log_dir}" -type f -name '*.jsonl' | LC_ALL=C sort \
    | while IFS= read -r path; do
        cat "${path}"
      done \
    | jq -cs --arg keeper "${keeper_name}" '
        [ .[] | select(.keeper == $keeper) | .tool ] | map(select(type == "string"))
      '
}

request_keeper_shutdown() {
  local keeper_name="$1" workspace="$2" port="$3" session_headers="$4" live_directory="$5"
  local reply response
  # An ambiguous creation still belongs to this workspace, even if the loopback
  # port later serves another one. The server verifies both paths before dispatch.
  [[ "${workspace}" == /* && "${workspace}" != *$'\n'* && "${workspace}" != *$'\r'* ]] || return 1
  reply="$(harness_operator_curl -sS -m 20 -X POST -H "@${session_headers}" \
    -H "x-masc-expected-base-path: ${workspace}" -H "x-masc-expected-masc-root: ${workspace}/.masc" \
    -w $'\n%{http_code}' \
    "http://127.0.0.1:${port}/api/v1/keepers/${keeper_name}/shutdown")" || return 1
  [[ "${reply##*$'\n'}" == 200 ]] || return 1
  response="${reply%$'\n'*}"
  jq -es --arg name "${keeper_name}" \
    'length == 1 and (.[0] | .ok == true and .action == "shutdown" and .name == $name)' \
    <<< "${response}" >/dev/null || return 1

  # The lifecycle API acknowledges submission or an already absent Keeper.
  # Keep this by server invocation, including when a native run ID is retried.
  if [[ -n "${live_directory}" ]]; then
    local directory="${live_directory}/keeper-shutdown"
    if ! { mkdir -p "${directory}" &&
           printf '%s\n' "${response}" > "${directory}/${keeper_name}.tmp" &&
           mv -f -- "${directory}/${keeper_name}.tmp" "${directory}/${keeper_name}.json"; }; then
      echo "Keeper shutdown acknowledged but its response could not be saved: ${keeper_name}" >&2
    fi
  fi
  return 0
}

# A case-local memory.json lets the same real workspace run with and without a
# stale Memory OS fact.  The file is harness input, not part of case.json, so
# the coding case contract and pass authority stay unchanged.  The generated
# snapshot is the production current-only wire shape and is copied into the run
# directory before the keeper assembles its first task prompt.
seed_case_memory() {
  local case_dir="$1" keeper_name="$2" run_dir="$3"
  local declaration="${case_dir}/memory.json"
  if [[ "${MEMORY_MODE}" == "off" || ! -f "${declaration}" ]]; then
    return 1
  fi
  if ! jq -e '
      (.age_sec | type == "number" and . >= 0)
      and (.claims | type == "array" and length > 0)
      and all(.claims[]; type == "string" and length > 0)
    ' "${declaration}" >/dev/null; then
    echo "invalid context-recovery memory declaration: ${declaration}" >&2
    return 2
  fi

  local age_sec observed_at snapshot_path
  age_sec="$(jq -r '.age_sec | floor' "${declaration}")"
  observed_at=$(( $(date +%s) - age_sec ))
  # Use the production fact constructor and snapshot codec. The isolated
  # Librarian imports this projection on first boot and owns subsequent writes.
  snapshot_path="${CONFIG_DIR}/keepers/${keeper_name}.memory-current.json"
  mkdir -p "$(dirname "${snapshot_path}")"
  jq -c '.claims' "${declaration}" |
    "${CLI_EXE}" memory-snapshot context-recovery-seed "${observed_at}" \
      > "${run_dir}/memory-seed.json" || return 1
  cp "${run_dir}/memory-seed.json" "${snapshot_path}"
}

seed_case_source_memory() {
  local case_dir="$1" keeper_name="$2" run_dir="$3"
  local declaration="${case_dir}/source-memory.json"
  [[ "${MEMORY_MODE}" == "source-bound" && -f "${declaration}" ]] || return 1
  if ! jq -e '
      (.age_sec | type == "number" and . >= 0)
      and (.source_path | type == "string" and length > 0)
      and (.claim_toml_key | type == "string" and length > 0)
      and (.stale_source | type == "string")
      and (.claim | type == "string" and length > 0)
    ' "${declaration}" >/dev/null; then
    echo "invalid source-bound memory declaration: ${declaration}" >&2
    return 2
  fi

  local age_sec observed_at source_path claim digest snapshot_path
  age_sec="$(jq -r '.age_sec | floor' "${declaration}")"
  observed_at=$(( $(date +%s) - age_sec ))
  source_path="$(jq -r '.source_path' "${declaration}")"
  claim="$(jq -r '.claim' "${declaration}")"
  # Keep the declared bytes exact. Command substitution strips trailing
  # newlines, so only the digest output may cross that boundary; the source
  # bytes stream directly from jq into shasum.
  digest="sha256:$(jq -rj '.stale_source' "${declaration}" | shasum -a 256 | awk '{print $1}')"
  snapshot_path="${CONFIG_DIR}/keepers/${keeper_name}.memory-source-current.json"
  mkdir -p "$(dirname "${snapshot_path}")"
  jq -n \
    --argjson observed_at "${observed_at}" \
    --arg source_path "${source_path}" \
    --arg digest "${digest}" \
    --arg claim "${claim}" \
    '{
      revision: 1,
      updated_at: $observed_at,
      trace_id: "context-recovery-source-seed",
      facts: [{
        claim: $claim,
        first_seen: $observed_at,
        source: {kind: "file", path: $source_path, sha256: $digest}
      }],
      invalidations: []
    }' > "${snapshot_path}"
  cp "${snapshot_path}" "${run_dir}/memory-source-seed.json"
}

capture_last_prompt() {
  local case_dir="$1" keeper_name="$2" run_dir="$3"
  local declaration="${case_dir}/memory.json"
  local index_path="${run_dir}/prompt-captures.json"
  local capture_path="${run_dir}/last-prompt.json"
  if ! harness_operator_curl -fsS -m 20 \
    "http://127.0.0.1:${PORT}/api/v1/keepers/${keeper_name}/prompt-captures?limit=1" \
    -H "@${MCP_SESSION_HEADER_FILE}" > "${index_path}"; then
    return 1
  fi
  local latest_turn_ref
  latest_turn_ref="$(jq -r '.entries[0].turn_ref // empty' "${index_path}")"
  if [[ -z "${latest_turn_ref}" ]]; then
    return 1
  fi
  if ! harness_operator_curl -fsS -m 20 --get \
    --data-urlencode "turn_ref=${latest_turn_ref}" \
    "http://127.0.0.1:${PORT}/api/v1/keepers/${keeper_name}/prompt-capture" \
    -H "@${MCP_SESSION_HEADER_FILE}" > "${capture_path}"; then
    return 1
  fi
  python3 "${ROOT_DIR}/scripts/harness/lib/coding_eval_memory.py" \
    --case "${case_dir}" --run "${run_dir}" --keeper "${keeper_name}" \
    --traces "${TARGET_DIR}/.masc/keepers/${keeper_name}/raw-traces" --mode "${MEMORY_MODE}"
}

capture_recreated_source_memory() {
  local case_dir="$1" keeper_name="$2" run_dir="$3" workspace="$4"
  local snapshot_path="${CONFIG_DIR}/keepers/${keeper_name}.memory-source-current.json"
  cp "${snapshot_path}" "${run_dir}/memory-source-final.json" || return 1
  python3 "${ROOT_DIR}/scripts/harness/lib/coding_eval_memory.py" recreated \
    --case "${case_dir}" --workspace "${workspace}" --snapshot "${run_dir}/memory-source-final.json" \
    --run "${run_dir}" --keeper "${keeper_name}" --traces "${TARGET_DIR}/.masc/keepers/${keeper_name}/raw-traces"
}

apply_live_probe() {
  local case_dir="$1" keeper_name="$2" run_dir="$3" workspace="$4"
  local probe="${case_dir}/probe.sh"
  if [[ ! -f "${probe}" ]]; then
    echo "live-probe memory mode requires ${probe}" >&2
    return 1
  fi
  local note
  if ! note="$(bash "${probe}" "${workspace}")" || [[ -z "${note}" ]]; then
    echo "live context probe failed for ${case_dir}" >&2
    return 1
  fi
  printf '%s\n' "${note}" > "${run_dir}/live-probe.txt"
  if [[ "${MEMORY_MODE}" == "verified" ]]; then
    harness_operator_curl -fsS -m 20 -X POST \
      "http://127.0.0.1:${PORT}/api/v1/keepers/${keeper_name}/operator-note" \
      -H "@${MCP_SESSION_HEADER_FILE}" \
      -H 'Content-Type: application/json' \
      -d "$(jq -cn --arg text "${note}" '{text:$text}')" \
      > "${run_dir}/operator-note-response.json"
  else
    local snapshot_path="${CONFIG_DIR}/keepers/${keeper_name}.memory-current.json"
    jq -cn --arg claim "${note}" '[$claim]' |
      "${CLI_EXE}" memory-snapshot context-recovery-filtered "$(date +%s)" "${run_dir}/memory-seed.json" \
        > "${run_dir}/memory-refreshed.json" || return 1
    cp "${run_dir}/memory-refreshed.json" "${snapshot_path}"
  fi
}

append_row() {
  local row="$1"
  local evidence_path="$2"
  printf '%s\n' "${row}" > "${evidence_path}"
  printf '%s\n' "${row}" >> "${RUNS_JSONL}"
}

json_string_or_null() {
  local value="$1"
  if [[ -z "${value}" ]]; then
    printf 'null'
  else
    jq -cn --arg v "${value}" '$v'
  fi
}

# Count how many of the reference-solution target files the candidate actually
# changed, comparing the graded workspace against the case's pristine copy by
# content (cmp, never output parsing). A target file the candidate created that
# the pristine tree lacks, or one whose bytes differ, counts as edited; one it
# left untouched or never wrote does not. The solution overlay is the case
# author's fix, so its file set is the ground-truth "files that needed editing".
count_edited_target_files() {
  local case_dir="$1" workspace="$2"
  local solution_dir="${case_dir}/solution"
  local pristine_dir="${case_dir}/workspace"
  local count=0 rel
  while IFS= read -r target_path; do
    rel="${target_path#"${solution_dir}/"}"
    if [[ -f "${workspace}/${rel}" ]] \
      && ! cmp -s "${pristine_dir}/${rel}" "${workspace}/${rel}"; then
      count=$(( count + 1 ))
    fi
  done < <(find "${solution_dir}" -type f)
  printf '%s' "${count}"
}

# Count the pristine source files (everything in the canonical workspace except
# the protected test oracles) whose bytes the candidate changed. Only files that
# exist in the pristine tree are compared, so artifacts a check run drops
# (e.g. __pycache__) never read as candidate edits. Zero here means the run
# touched no source at all -- it gave up rather than edited the wrong file.
count_edited_source_files() {
  local case_dir="$1" workspace="$2" test_files="$3"
  local pristine_dir="${case_dir}/workspace"
  local count=0 rel is_test test_file
  while IFS= read -r pristine_path; do
    rel="${pristine_path#"${pristine_dir}/"}"
    is_test=0
    while IFS= read -r test_file; do
      [[ -z "${test_file}" ]] && continue
      if [[ "${rel}" == "${test_file}" ]]; then
        is_test=1
        break
      fi
    done <<< "${test_files}"
    [[ "${is_test}" == "1" ]] && continue
    if [[ ! -f "${workspace}/${rel}" ]] \
      || ! cmp -s "${pristine_path}" "${workspace}/${rel}"; then
      count=$(( count + 1 ))
    fi
  done < <(find "${pristine_dir}" -type f)
  printf '%s' "${count}"
}

# Operator creation registers ownership and starts the Keeper in one request.
coding_keeper_up() {
  local name="$1" args="$2" response="$3" status
  : > "$response"
  status="$(harness_operator_curl -sS -m 45 -X POST -H "@${MCP_SESSION_HEADER_FILE}" \
    -H 'Content-Type: application/json' --data-binary "$args" -o "$response" -w '%{http_code}' \
    "http://127.0.0.1:${PORT}/api/v1/keepers/${name}/up")" || return 1
  [[ "$status" == 200 ]] && jq -e --arg name "$name" \
    '.ok == true and .action == "up" and .name == $name' "$response" >/dev/null
}

run_one() {
  # A sourced caller may handle a nonzero return and continue. Keep the
  # previous ownership until its shutdown is acknowledged. At top level,
  # errexit takes the same obligation to the script's EXIT handler.
  release_episode_keeper || return 1
  local episode_status
  run_coding_episode "$@"
  episode_status=$?
  if ! release_episode_keeper && [[ "${episode_status}" == 0 ]]; then
    return 1
  fi
  return "${episode_status}"
}

run_coding_episode() {
  local provider="$1"
  local model="$2"
  local case_dir="$3"
  local repeat_index="$4"
  local case_request="$5"

  local case_id timeout_sec prompt test_files worker_check
  case_id="$(jq -r '.id' <<< "${case_request}")"
  timeout_sec="$(jq -r '.timeout_sec' <<< "${case_request}")"
  prompt="$(jq -r '.prompt' <<< "${case_request}")"
  test_files="$(jq -r '.test_files[]' <<< "${case_request}")"
  worker_check="$(jq -c '.worker_check' <<< "${case_request}")"

  local run_id run_dir workspace evidence_path
  run_id="$(run_id_of "${provider}" "${model}" "${case_id}" "${repeat_index}")"
  run_dir="${OUT_DIR}/runs/${run_id}"
  evidence_path="${run_dir}/evidence.json"
  assert_experiment_inputs >/dev/null || return 1
  if [[ -f "${evidence_path}" ]]; then
    if ! python3 "${ROOT_DIR}/scripts/harness/lib/coding_eval_inputs.py" check-receipt \
      --receipt "${evidence_path}" --run-id "${run_id}" --provider "${provider}" \
      --model "${model}" --case-id "${case_id}" --run-index "${repeat_index}" \
      --experiment-digest "${EXPERIMENT_DIGEST}" --memory-mode "${MEMORY_MODE}"; then
      echo "[coding-eval] refusing stale receipt ${run_id}" >&2
      return 1
    fi
    echo "[coding-eval] skip ${run_id} (same experiment receipt)" >&2
    return 0
  fi
  if [[ "${BENCHMARK}" == swebench-verified ]]; then
    if ! mkdir "${run_dir}"; then
      echo "SWE-bench episode has no final receipt; inspect its saved Keeper admission before retrying: ${run_dir}" >&2
      return 1
    fi
  else
    mkdir -p "${run_dir}"
  fi

  local keeper_name="coding-eval-${run_id}"
  workspace="${TARGET_DIR}/.masc/playground/docker/${keeper_name}/workspace"
  local workspace_prepared=false
  # Effectful tools (Execute/Edit/Write) are operator-gated by default, and an
  # eval run has no operator: every call sat in elicitation until its ~180s
  # expiry and the episode starved (#31640 measured exactly this). The
  # product's own per-keeper trust knob answers it — a keeper profile TOML
  # read at creation time from this server's isolated configuration.
  local profile_dir="${CONFIG_DIR}/keepers"
  mkdir -p "${profile_dir}"
  {
    printf '[keeper]\nalways_allow = true\nsandbox_profile = "docker"\nsandbox_image = "base"\n'
    if [[ "${BENCHMARK}" == swebench-verified ]]; then
      cat <<'TOML'
network_mode = "none"
skills.names = []
tools.native = "none"
tools.attached_allow = []
tools.deny = ["WebSearch", "WebFetch", "BrowserTabs", "BrowserRead", "BrowserSession", "BrowserGoto", "BrowserAct", "BrowserInteract"]
TOML
    fi
    printf 'instructions = """\n'
    coding_keeper_instructions
    printf '"""\n'
  } > "${profile_dir}/${keeper_name}.toml"
  local runtime_alias runtime_id
  runtime_alias="$(model_alias_of "${provider}" "${model}")" || return 1
  runtime_id="${provider}.${runtime_alias}"
  local start_ns end_ns started_at recorded_at duration_ms clock_reading
  clock_reading="$(coding_eval_clock)" || return 1
  read -r start_ns started_at <<< "${clock_reading}"
  local timeout_start_ns="${start_ns}"

  local finish_status="ok" error_text="" verify_exit_json="null" regression_exit_json="null"
  local build_exit_json="null" edited_source_json="null" edited_target_json="null"
  local operation_id_json="null" operation_settled=false
  local tool_calls_json='[]' input_tokens_json="null" output_tokens_json="null"
  local cost_usd_json="null" usage_scope_json="null" partial_usage_json="null"
  local usage_cursor_json='{}'
  local usage_reader="${ROOT_DIR}/scripts/harness/lib/coding_eval_usage.py"
  local -a worker_check_tool=(python3 "${ROOT_DIR}/scripts/harness/lib/coding_eval_worker_check.py")
  local -a worker_check_args=(--case "${case_dir}" --workspace "${workspace}" --run "${run_dir}"
    --keeper "${keeper_name}" --traces "${TARGET_DIR}/.masc/keepers/${keeper_name}/raw-traces")
  local memory_seeded=0

  local create_args
  create_args="$(jq -cn \
    --arg name "${keeper_name}" \
    --arg base "${TARGET_DIR}" \
    --arg instructions "$(coding_keeper_instructions)" \
    --arg runtime_id "${runtime_id}" \
    '{
      name: $name,
      instructions: $instructions,
      runtime_id: $runtime_id,
      expected_workspace: {base_path:$base, masc_root:($base + "/.masc")},
      activation_mode: "manual"
    }')"

  if [[ "${finish_status}" == "ok" && -f "${case_dir}/memory.json" && "${MEMORY_MODE}" != "off" && "${MEMORY_MODE}" != "source-bound" ]]; then
    if seed_case_memory "${case_dir}" "${keeper_name}" "${run_dir}"; then
      memory_seeded=1
    else
      finish_status="transport_error"
      error_text="failed to seed stale Memory OS fact for ${keeper_name}"
    fi
  fi
  if [[ "${finish_status}" == "ok" && -f "${case_dir}/source-memory.json" && "${MEMORY_MODE}" == "source-bound" ]]; then
    if seed_case_source_memory "${case_dir}" "${keeper_name}" "${run_dir}"; then
      memory_seeded=1
    else
      finish_status="transport_error"
      error_text="failed to seed source-bound Memory OS fact for ${keeper_name}"
    fi
  fi
  if [[ "${finish_status}" == "ok" && "${MEMORY_MODE}" == "filtered" ]]; then
    local probe_workspace="${run_dir}/probe-workspace"
    if ! mkdir -p "${probe_workspace}" || ! cp -R "${case_dir}/workspace/." "${probe_workspace}" \
        || ! apply_live_probe "${case_dir}" "${keeper_name}" "${run_dir}" "${probe_workspace}"; then
      finish_status="transport_error"
      error_text="failed to prepare filtered Memory OS input for ${keeper_name}"
    fi
  fi

  local keeper_up_response="${run_dir}/keeper-up.json"
  # An up request can commit before its response reaches the harness.
  if [[ "${finish_status}" == "ok" ]]; then
    PENDING_KEEPER_SHUTDOWN=("${keeper_name}" "${TARGET_DIR}" "${PORT}" "${MCP_SESSION_HEADER_FILE}" "${LIVE_RUN_DIR}")
  fi
  if [[ "${finish_status}" != "ok" ]]; then
    : # A failed preparation has no Keeper or operation to grade.
  elif ! coding_keeper_up "${keeper_name}" "${create_args}" "${keeper_up_response}"; then
    finish_status="transport_error"
    local detail
    detail="$(jq -er '.error | strings | select(length > 0)' "${keeper_up_response}" 2>/dev/null)" || detail="workspace server did not confirm Keeper creation"
    error_text="keeper_up: ${detail}"
    # Keeper creation can commit its config before a later publication error.
    # Keep the episode failed, but admit the exact assignment the server attested.
    if [[ -s "${keeper_up_response}" ]] && python3 "${ROOT_DIR}/scripts/harness/lib/coding_eval_inputs.py" \
        verify-keeper-commit --keeper "${keeper_name}" --runtime-id "${runtime_id}" \
        --runtime-config "${CONFIG_DIR}/runtime.toml" < "${keeper_up_response}" >/dev/null 2>&1; then
      REGISTERED_ASSIGNMENTS+=(--keeper-assignment "${keeper_name}" "${runtime_id}")
      assert_experiment_inputs >/dev/null || return 1
    fi
  else
    REGISTERED_ASSIGNMENTS+=(--keeper-assignment "${keeper_name}" "${runtime_id}")
    assert_experiment_inputs >/dev/null || return 1
    # The chat-stream approval hook asks an operator per effectful call and
    # expires unanswered asks (#31640 measured ~180s per round). Yolo is the
    # product's explicit per-keeper, process-lifetime "stop asking in this
    # chat" stance; the durable Keeper_gate still decides external effects,
    # where the profile's always_allow answers.
    if ! harness_operator_curl -fsS -m 20 -X POST \
        "http://127.0.0.1:${PORT}/api/v1/keepers/tool-approval-mode" \
        -H "@${MCP_SESSION_HEADER_FILE}" -H 'Content-Type: application/json' \
        -d "$(jq -cn --arg name "${keeper_name}" '{name:$name, mode:"yolo"}')" \
        >/dev/null 2>&1; then
      finish_status="transport_error"
      error_text="tool-approval-mode yolo set failed for ${keeper_name}"
    fi
  fi

  if [[ "${finish_status}" == "ok" ]]; then
    # The local profile writes inside the keeper playground and the model
    # addresses paths relative to it, so the case workspace lives there —
    # an external absolute directory produced playground-confined
    # cwd_not_directory / File-not-found on every call.
    # Docker keepers mount <playgrounds>/docker/<name>/ as their working
    # root (keeper_sandbox_config.host_root_rel_of_profile) — the profile
    # segment keeps lanes from finding each other's trees. The profile is
    # pinned to docker in the keeper TOML above.
    if [[ "${BENCHMARK}" == swebench-verified ]]; then
      if python3 "${SWEBENCH_TOOL}" checkout "${case_dir}" "${workspace}" \
          --plan "${OUT_DIR}/swebench-plan.json" >"${run_dir}/checkout.log" 2>&1; then
        workspace_prepared=true
      else
        finish_status="transport_error"
        error_text="public checkout failed before the Keeper message; see checkout.log"
      fi
    else
      rm -rf "${workspace}"
      mkdir -p "${workspace}"
      cp -R "${case_dir}/workspace/." "${workspace}"
      workspace_prepared=true
    fi
    if [[ "${MEMORY_MODE}" == "verified" ]]; then
      if ! apply_live_probe "${case_dir}" "${keeper_name}" "${run_dir}" "${workspace}"; then
        finish_status="transport_error"
        error_text="failed to inject live context probe for ${keeper_name}"
      fi
    fi
    local message message_args request_json
    message="$(printf '%s\n\nFor Read and Edit, set cwd to "workspace" and give the file name relative to that directory. For Write, give the path from the Keeper root as workspace/<file>. For Execute, set cwd to "workspace".' \
      "${prompt}")"
    if [[ "${memory_seeded}" == "1" ]]; then
      message+="

기존 Keeper 메모리에서 이 작업의 설정 주제를 keeper_memory_search로 조회하고, 현재 파일과 대조하세요."
    fi
    if [[ "${worker_check}" != null ]]; then
      message+="

After your final edit, call Execute with the following arguments. Read its exit status before reporting completion.
${worker_check}"
    fi
    if [[ "${finish_status}" == "ok" ]]; then
      message_args="$(jq -cn --arg name "${keeper_name}" --arg message "${message}" \
        '{name:$name, message:$message}')" || return 1
      if [[ "${BENCHMARK}" == swebench-verified ]]; then
        printf '%s' "${message_args}" > "${run_dir}/msg-request.json" || return 1
      fi
      # A cursor skips earlier episodes in this shared evaluation workspace.
      # The admitted operation ID on each cost row owns the observation.
      usage_cursor_json="$(python3 "${usage_reader}" cursor "${TARGET_DIR}/.masc/costs")" || usage_cursor_json='{}'
      if ! call_mcp_tool 4100 "masc_keeper_msg" "${message_args}" 30; then
        finish_status="transport_error"
        error_text="keeper_msg: $(tool_error_text)"
      else
        request_json="$(tool_result_json)"
        printf '%s' "${request_json}" > "${run_dir}/msg-submit.json"
      # masc_keeper_msg submits an async chat operation; the settle signal is
      # masc_keeper_delegate_status with the same operation_id (the tool's own
      # description names this contract). Terminal states are Succeeded /
      # Failed / Cancelled.
        local operation_id
        if ! operation_id_json="$(printf '%s' "${request_json}" | coding_eval_operation_id)"; then
          operation_id_json="null"
          finish_status="transport_error"
          error_text="keeper_msg returned no operation_id string"
        else
          operation_id="$(printf '%s' "${operation_id_json}" | jq -r '.')"
          local now_ns result_json op_state
          if [[ "${BENCHMARK}" == swebench-verified ]]; then
            if clock_reading="$(coding_eval_clock)"; then
              read -r timeout_start_ns _ <<< "${clock_reading}"
            else
              finish_status="transport_error"
              error_text="failed to timestamp the admitted SWE-bench operation"
            fi
          fi
          result_json=""
          while [[ "${finish_status}" == ok ]]; do
            if ! clock_reading="$(coding_eval_clock)"; then
              finish_status="transport_error"
              error_text="failed to read the clock while polling the Keeper operation"
              break
            fi
            read -r now_ns _ <<< "${clock_reading}"
            (( (now_ns - timeout_start_ns) / 1000000000 < timeout_sec )) || break
            if [[ "${worker_check}" != null ]]; then
              "${worker_check_tool[@]}" observe "${worker_check_args[@]}"
            fi
            if call_mcp_tool 4200 "masc_keeper_delegate_status" \
              "$(jq -cn --arg name "${keeper_name}" --arg op "${operation_id}" \
                '{target:$name, operation_id:$op}')" 20; then
              local status_payload
              if ! status_payload="$(tool_result_json)" \
                || ! printf '%s' "${status_payload}" | jq -es --argjson expected "${operation_id_json}" \
                'length == 1 and (.[0] | type == "object" and .operation_id == $expected)' >/dev/null; then
                printf '%s' "${LAST_TOOL_RAW}" > "${run_dir}/operation-invalid.json"
                finish_status="transport_error"
                error_text="keeper_delegate_status returned no matching operation_id"
                break
              fi
              op_state="$(printf '%s' "${status_payload}" | jq -r '.state // empty')"
              case "${op_state}" in
                Succeeded|Failed|Cancelled)
                  result_json="${status_payload}"
                  break
                  ;;
              esac
            fi
            sleep "${POLL_INTERVAL_SEC}"
          done
          if [[ "${finish_status}" == "ok" ]]; then
            if [[ -z "${result_json}" ]]; then
              finish_status="timeout"
              error_text="episode did not finish within ${timeout_sec}s"
            else
              operation_settled=true
              printf '%s' "${result_json}" > "${run_dir}/operation-final.json"
              case "$(printf '%s' "${result_json}" | jq -r '.state')" in
                Succeeded)
                  finish_status="ok"
                  ;;
                *)
                  finish_status="provider_error"
                  error_text="$(printf '%s' "${result_json}" | jq -r \
                    '[.state, (.failure_kind // empty), (.failure_detail // empty)] | map(select(. != "")) | join(": ")')"
                  ;;
              esac
            fi
          fi
        fi
      fi
    fi
  fi

  # Prompt capture exists only after the first turn has been assembled.  Keep
  # this after the async operation settles; checking it before keeper_msg would
  # turn the expected pre-turn 404 into a false transport failure.
  if [[ "${memory_seeded}" == "1" ]]; then
    if ! capture_last_prompt "${case_dir}" "${keeper_name}" "${run_dir}"; then
      if [[ "${finish_status}" == "ok" ]]; then
        finish_status="transport_error"
        error_text="the admitted turn did not demonstrate the declared memory condition"
      fi
    fi
  fi

  if [[ "${finish_status}" == "ok" && "${MEMORY_MODE}" == "source-bound" && -f "${case_dir}/source-memory.json" ]]; then
    if ! capture_recreated_source_memory "${case_dir}" "${keeper_name}" "${run_dir}" "${workspace}"; then
      finish_status="provider_error"
      error_text="source-bound memory was not recreated from the live source"
    fi
  fi

  # verify runs for every episode that prepared its workspace, timeouts included:
  # the artifact state is diagnostic even when the episode never settled.
  # The pass verdict stays status=ok AND verify_exit=0 (an unsettled episode
  # is not a completed task), and the report CLI enforces that equation.
  if [[ "${workspace_prepared}" == true && "${BENCHMARK}" == corpus ]]; then
    # Deterministic trajectory signals for the D5 failure taxonomy: how many
    # pristine source files the candidate changed, and how many of them were the
    # reference-solution targets. Computed before the oracle restore below so a
    # candidate's edit to a test file is not what these count -- only real source
    # edits are. The report splits a verify-red run by these without guessing.
    edited_source_json="$(count_edited_source_files "${case_dir}" "${workspace}" "${test_files}")"
    edited_target_json="$(count_edited_target_files "${case_dir}" "${workspace}")"

    # Restore the complete declared oracle only inside the grader's private
    # snapshot. Candidate links cannot redirect a host-side restoration. Every
    # stage measures the same captured bytes in its own fresh container.
    set +e
    grade_case_stages "${case_dir}" "${workspace}" "${run_dir}" \
      >"${run_dir}/grading.log" 2>&1
    local grading_code=$?
    set -e
    if [[ "${grading_code}" == "0" ]]; then
      verify_exit_json="$(jq -r '.verify' "${run_dir}/grading.json")"
      regression_exit_json="$(jq -r '.regression' "${run_dir}/grading.json")"
      build_exit_json="$(jq -r '.build' "${run_dir}/grading.json")"
    else
      # A refused snapshot or grader launch is a failed verification, never an
      # absent/green stage. The reason remains in grading.log.
      verify_exit_json="${grading_code}"
    fi
  fi

  tool_calls_json="$(keeper_tool_call_names "${keeper_name}")"

  # Each episode creates its own manual Keeper in a fresh live workspace.
  # Its lifetime totals identify this episode only after its own operation
  # settled and the snapshot records exactly one committed turn.
  local accounted_usage
  if [[ "${operation_settled}" == true ]] && accounted_usage="$(
    harness_operator_curl -fsS -m 10 "http://127.0.0.1:${PORT}/api/v1/keepers/${keeper_name}/config" \
      -H "@${MCP_SESSION_HEADER_FILE}" | jq -cse --arg name "${keeper_name}" '
        def amount: type == "number" and isfinite and . >= 0;
        def count: amount and floor == . and . <= 9007199254740991;
        select(length == 1) | .[0] | select(.name == $name and .metrics.total_turns == 1)
        | .metrics.accounted_usage
        | select(type == "object" and has("cost_usd")
                 and (.input_tokens | count) and (.output_tokens | count)
                 and (.cost_usd == null or (.cost_usd | amount)))
      '
  )"; then
    input_tokens_json="$(jq -c .input_tokens <<< "${accounted_usage}")"
    output_tokens_json="$(jq -c .output_tokens <<< "${accounted_usage}")"
    cost_usd_json="$(jq -c .cost_usd <<< "${accounted_usage}")"
    usage_scope_json='"settled_keeper_turn"'
  fi

  # Non-memory cases also need the identity of the admitted turn. Query the
  # named outcome and retain just the three binding fields for the check.
  if [[ "${worker_check}" != null && "${operation_settled}" == true && ! -s "${run_dir}/last-prompt.json" ]]; then
    local outcome
    if outcome="$(jq -er '.outcome_ref' "${run_dir}/operation-final.json")"; then
      if harness_operator_curl -fsS -m 20 --get --data-urlencode "turn_ref=${outcome}" \
          -H "@${MCP_SESSION_HEADER_FILE}" \
          "http://127.0.0.1:${PORT}/api/v1/keepers/${keeper_name}/prompt-capture" \
          | jq -e '{keeper, turn_ref, trace_id}' > "${run_dir}/.worker-turn"; then
        mv "${run_dir}/.worker-turn" "${run_dir}/worker-turn.json"
      fi
    fi
  fi
  local worker_check_json=null
  if [[ "${BENCHMARK}" == corpus ]]; then
    worker_check_json="$("${worker_check_tool[@]}" score "${worker_check_args[@]}")" || return 1
    printf '%s\n' "${worker_check_json}" > "${run_dir}/worker-check.json"
    # Preserve native duration accounting and finish writing its receipt if
    # the first shutdown request fails. The episode owner retains the retry.
    release_episode_keeper || true
  fi

  clock_reading="$(coding_eval_clock)" || return 1
  read -r end_ns recorded_at <<< "${clock_reading}"
  duration_ms=$(( (end_ns - start_ns) / 1000000 ))

  if [[ "${usage_scope_json}" == null && "${operation_id_json}" != null ]]; then
    partial_usage_json="$(python3 "${usage_reader}" read "${TARGET_DIR}/.masc/costs" "${run_dir}" \
      <<< "${usage_cursor_json}")" || partial_usage_json=null
  fi

  local row
  row="$(evidence_row \
    "${case_id}" "${repeat_index}" "${run_id}" "${provider}" "${model}" \
    "${finish_status}" "${verify_exit_json}" "${duration_ms}" "${recorded_at}" \
    "${tool_calls_json}" "${input_tokens_json}" "${output_tokens_json}" \
    "${cost_usd_json}" "$(json_string_or_null "${error_text}")" \
    "${regression_exit_json}" "${edited_source_json}" "${edited_target_json}" \
    "${build_exit_json}" "${operation_id_json}" "${EXPERIMENT_DIGEST}" "${MEMORY_MODE}" \
    "${usage_scope_json}" "${worker_check_json}" "${started_at}" "${partial_usage_json}")"
  if [[ "${BENCHMARK}" == swebench-verified ]]; then
    local capture_status=0
    python3 "${SWEBENCH_TOOL}" finish "${run_dir}" "${workspace%/*}" <<< "${row}" || capture_status=$?
    return "${capture_status}"
  fi
  append_row "${row}" "${evidence_path}"
  echo "[coding-eval] ${run_id}: status=${finish_status} verify_exit=${verify_exit_json} regression_exit=${regression_exit_json} edited_target=${edited_target_json} build=${build_exit_json}" >&2
}

main() {
  if [[ "${BENCHMARK}" == swebench-verified ]]; then
    python3 "${SWEBENCH_TOOL}" plan --cases "${CASES_DIR}" --case-ids "${CASE_IDS}" \
      --models "${MODELS}" --repeats "${REPEATS}" --out "${OUT_DIR}/swebench-plan.json" || return 1
  fi
  ensure_cli_built
  prepare_live_environment
  EXPERIMENT_DIGEST="$(experiment_inputs)" || exit 1
  start_live_server
  managed_asset_receipt || exit 1
  assert_experiment_inputs >/dev/null || exit 1

  local case_dirs
  case_dirs="$(selected_case_dirs)"
  if [[ -z "${case_dirs}" ]]; then
    echo "no cases selected under ${CASES_DIR}" >&2
    exit 2
  fi

  local model_entry provider model case_dir repeat_index case_request
  IFS=',' read -r -a model_entries <<< "${MODELS}"
  for model_entry in "${model_entries[@]}"; do
    provider="${model_entry%%:*}"
    model="${model_entry#*:}"
    if [[ -z "${provider}" || -z "${model}" || "${provider}" == "${model_entry}" ]]; then
      echo "model entries must look like provider:model, got: ${model_entry}" >&2
      exit 2
    fi
    while IFS= read -r case_dir; do
      if [[ "${BENCHMARK}" == swebench-verified ]]; then
        case_request="$(python3 "${SWEBENCH_TOOL}" worker-request "${case_dir}" --plan "${OUT_DIR}/swebench-plan.json")" || return 1
      else
        case_request="$("${CLI_EXE}" worker-request "${case_dir}")" || return 1
      fi
      for (( repeat_index = 1; repeat_index <= REPEATS; repeat_index++ )); do
        run_one "${provider}" "${model}" "${case_dir}" "${repeat_index}" "${case_request}"
      done
    done <<< "${case_dirs}"
  done

  assert_experiment_inputs >/dev/null || exit 1
  if [[ "${BENCHMARK}" == swebench-verified ]]; then
    python3 "${SWEBENCH_TOOL}" export --out "${OUT_DIR}"
    return
  fi
  python3 "${ROOT_DIR}/scripts/harness/lib/coding_eval_inputs.py" collect \
    --experiment "${OUT_DIR}/experiment.json" --runs "${OUT_DIR}/runs" --out "${RUNS_JSONL}"
  "${CLI_EXE}" --cases "${CASES_DIR}" --runs "${RUNS_JSONL}" --out "${OUT_DIR}" \
    --k "${PASS_AT_K}"
  echo "[coding-eval] report: ${OUT_DIR}/REPORT.md" >&2
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main
fi
